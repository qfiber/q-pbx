defmodule QPBX.Telephony.Placed do
  @moduledoc """
  A call the system places for a company to someone outside (or to one of its extensions): a Reach
  call (`ReachDial`), a queue callback (`Callbacks.Turn`). The number goes the way a phone's call
  does (dial rules, the route, its trunks in order, call admission, minutes, fraud protection); each
  carrier try is an `originate` parked when answered, whose result is FreeSWITCH's BACKGROUND_JOB
  (sent here by `QPBX.Telephony.Calls`). A carrier failure moves to the next trunk; busy and no
  answer end it. Answered: the call process takes over, the outside leg's costs with it
  (`QPBX.Telephony.Call.Reach`).
  """
  alias QPBX.Telephony.{Admission, Cache, Call, Media, Router}
  alias QPBX.Telephony.ESL.Connection

  @registry QPBX.Telephony.Registry

  @typedoc """
  `number`: E.164, or an extension's when `extension`; `from`: the company's number shown (nil: its
  first); `label`: the call record's note; `vars`: channel variables of its own, for the call
  process; `dialling`: run once it is admitted, before it rings.
  """
  @type t :: %{
          id: Ecto.UUID.t(),
          tenant_id: Ecto.UUID.t(),
          number: String.t(),
          from: String.t() | nil,
          ring_seconds: pos_integer,
          extension: boolean,
          label: String.t(),
          vars: keyword,
          dialling: (-> any)
        }

  @doc "What FreeSWITCH said of a try's originate (its BACKGROUND_JOB body)."
  def job(id, body) do
    for {pid, _} <- Registry.lookup(@registry, {:placed, id}), do: send(pid, {:job, body})
    :ok
  end

  @doc """
  Dials and waits for the result, in the calling process: `:answered`, `:full` (no line free: not
  dialled), or `{outcome, reason}`, the outcome `:busy`, `:no_answer`, `:failed` or `:refused`.
  """
  @spec dial(t) :: :answered | :full | {:busy | :no_answer | :failed | :refused, String.t()}
  def dial(p) do
    t = Cache.tenant(p.tenant_id)

    with %{} <- t || {:refused, "the organization is gone"},
         %{op: :dial} = action <- action(p, t),
         :ok <- Admission.admit_call(t, :internal, nil),
         {:ok, left} <- admit_outbound(t, action) do
      Registry.register(@registry, {:placed, p.id}, nil)
      p.dialling.()
      try_trunks(action, p, left)
    else
      %{op: :reject, cause: cause} = r -> {:refused, r[:note] || cause}
      # The last line of the plan went to another call meanwhile.
      {:reject, "NORMAL_CIRCUIT_CONGESTION"} -> :full
      {:reject, cause} -> {:refused, cause}
      {:refused, _} = refused -> refused
    end
  end

  @doc """
  Whether the company may call `number` (E.164) now, for a promise to call it later: not an
  emergency number or one of its own, allowed by its dial rules and its plan, with a route.
  """
  @spec callable?(map, String.t()) :: boolean
  def callable?(%{tenant: tenant, rule: rule} = t, number) do
    with false <- emergency?(number, rule),
         false <- Enum.any?(t.dids, &(&1.number == number)),
         %{op: :dial, trunk_call: %{class: class}} <- outbound(number, nil, t) do
      Admission.class_allowed?(class, tenant.plan)
    else
      _ -> false
    end
  end

  @doc "An emergency number of the country of `rule`, as dialled or written out in full."
  @spec emergency?(String.t(), map) :: boolean
  def emergency?(number, rule) do
    typed = String.replace(number, ~r/\D/, "")
    digits = String.replace_prefix(typed, rule.country_code || "", "")

    Enum.any?([digits, typed], &Router.emergency_route(Cache.platform(), %{rule: rule}, &1))
  end

  defp action(p, t) do
    with true <- p.extension, %{id: id} <- Cache.extension(t, :number, p.number) do
      case Router.click_legs(t, id) do
        {:ok, legs, _login} -> %{op: :dial, dial: legs, trunk_call: nil, failed: nil}
        _ -> {:refused, "the extension has no phone"}
      end
    else
      _ -> outbound(p.number, p.from, t)
    end
  end

  defp outbound(number, from, t) do
    ctx = %{tenant: t, platform: Cache.platform(), dids: Cache.dids(), in_use: MapSet.new()}
    Router.outbound(number, %{number: from, name: nil, external: from}, ctx)
  end

  defp admit_outbound(_t, %{trunk_call: nil}), do: {:ok, nil}
  defp admit_outbound(t, %{trunk_call: meta}), do: Admission.admit_outbound(t, meta, nil)

  defp try_trunks(action, p, left) do
    uuid = Ecto.UUID.generate()

    result =
      with {:ok, host} <- Media.pick(),
           {:ok, _} <-
             Connection.bgapi(
               host,
               "originate {#{vars(p, action, uuid, left)}}#{action.dial} &park()"
             ) do
        wait(host, uuid, p.ring_seconds)
      else
        other -> {:failed, inspect(other)}
      end

    case {result, action.failed} do
      {{:failed, _}, %{op: :dial} = next} -> try_trunks(next, p, left)
      {result, _} -> result
    end
  end

  defp wait(host, uuid, ring_seconds) do
    receive do
      {:job, "+OK" <> _} -> :answered
      {:job, "-ERR" <> cause} -> result(String.trim(cause))
    after
      # FreeSWITCH ends the ringing itself; this is for an answer that never comes.
      (ring_seconds + 15) * 1000 ->
        Connection.api(host, "uuid_kill #{uuid}")
        {:no_answer, "NO_ANSWER"}
    end
  end

  defp result(cause) do
    case Call.outcome(%{"variable_originate_disposition" => cause}) do
      :busy -> {:busy, cause}
      :failed -> {:failed, cause}
      _ -> {:no_answer, cause}
    end
  end

  # A carrier's dial string says who calls; an extension's phones are told here.
  defp shown(%{trunk_call: nil}, p),
    do: [
      origination_caller_id_name: "'#{p.label}'",
      origination_caller_id_number: p.from || p.label
    ]

  defp shown(_action, _p), do: []

  # Read back by the call process (Call.Reach) and the call record; every value is ours: ids,
  # E.164 numbers, a class's key, numbers (a label has spaces: quoted).
  defp vars(p, action, uuid, left) do
    [
      origination_uuid: uuid,
      originate_timeout: p.ring_seconds,
      ignore_early_media: true,
      qpbx_call: true,
      qpbx_source: "reach",
      qpbx_note: "'#{p.label}'",
      qpbx_tenant: p.tenant_id,
      qpbx_destination: p.number,
      qpbx_caller: p.from,
      qpbx_placed: p.id,
      qpbx_reach_class: action.trunk_call && action.trunk_call.class,
      qpbx_reach_left: left
    ]
    |> Kernel.++(p.vars)
    |> Kernel.++(shown(action, p))
    |> Enum.reject(fn {_, v} -> is_nil(v) end)
    |> Enum.map_join(",", fn {k, v} -> "#{k}=#{v}" end)
  end
end

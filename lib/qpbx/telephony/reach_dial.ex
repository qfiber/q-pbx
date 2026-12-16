defmodule QPBX.Telephony.ReachDial do
  @moduledoc """
  Oban worker (queue `reach`, on the cell's leader): places one of `QPBX.Reach`'s calls. The
  number goes the way a phone's call does (dial rules, the route, its trunks in order, call
  admission, minutes, fraud protection); each carrier try is an `originate` parked when answered,
  whose result is FreeSWITCH's BACKGROUND_JOB (sent here by `QPBX.Telephony.Calls`). Answered: the
  call process takes over (`QPBX.Telephony.Call.Reach`). A carrier failure moves to the next
  trunk; busy and no answer end it. A test call (#45) to one of the company's extensions rings its
  phones instead, as an internal call.
  """
  # Never placed twice: a job cut off with its server is not run again.
  use Oban.Worker, queue: :reach, max_attempts: 1
  require Logger
  alias QPBX.Reach
  alias QPBX.Telephony.{Admission, Cache, Call, Media, Prompts, Router}
  alias QPBX.Telephony.ESL.Connection

  @registry QPBX.Telephony.Registry

  @doc """
  Takes a company's call (`QPBX.Reach.submit/3`; the recording must be its own). `ReachPlacer` has
  it dialled when the company's rules let it.
  """
  def submit(scope, attrs, actor) do
    with :ok <- not_emergency(scope, attrs["number"]),
         :ok <- own_prompt(scope, attrs["prompt_id"]),
         do: Reach.submit(scope, attrs, actor)
  end

  # An emergency number of the company's country, as dialled or written out in full.
  defp not_emergency(scope, number) when is_binary(number) do
    rule = QPBX.Core.number_rule(scope)
    digits = number |> String.replace(~r/\D/, "") |> String.replace_prefix(rule.country_code, "")
    typed = String.replace(number, ~r/\D/, "")

    if Enum.any?([digits, typed], &Router.emergency_route(Cache.platform(), %{rule: rule}, &1)),
      do: invalid(:number, "is an emergency number"),
      else: :ok
  end

  defp not_emergency(_scope, _), do: :ok

  defp own_prompt(_scope, nil), do: :ok

  defp own_prompt(scope, id) do
    with {:ok, id} <- Ecto.UUID.cast(id), %{} <- Prompts.get(scope, id) do
      :ok
    else
      _ -> invalid(:prompt_id, "is not this organization's")
    end
  end

  defp invalid(field, message),
    do:
      {:error,
       %Reach.Call{} |> Ecto.Changeset.change() |> Ecto.Changeset.add_error(field, message)}

  @doc "What FreeSWITCH said of a try's originate (its BACKGROUND_JOB body)."
  def job(reach_id, body) do
    for {pid, _} <- Registry.lookup(@registry, {:reach, reach_id}), do: send(pid, {:job, body})
    :ok
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"reach_id" => id}}) do
    with %Reach.Call{} = call <- Reach.waiting(id) do
      case place(call) do
        # The call process tells the rest.
        :answered -> :ok
        :full -> Reach.put_back(id)
        {outcome, reason} -> Reach.step(id, :ended, %{outcome: outcome, reason: reason})
      end
    end

    :ok
  end

  defp place(call) do
    t = Cache.tenant(call.tenant_id)
    caller = %{number: call.from_number, name: nil, external: call.from_number}

    ctx = %{
      tenant: t,
      platform: Cache.platform(),
      dids: Cache.dids(),
      in_use: MapSet.new()
    }

    with %{} <- t || {:refused, "the organization is gone"},
         %{op: :dial} = action <- action(call, caller, ctx),
         :ok <- Admission.admit_call(t, :internal, nil),
         {:ok, left} <- admit_outbound(t, action) do
      Registry.register(@registry, {:reach, call.id}, nil)
      Reach.step(call.id, :placed)
      try_trunks(action, call, left)
    else
      %{op: :reject, cause: cause} = r -> {:refused, r[:note] || cause}
      # The last line of the plan went to another call since ReachPlacer looked.
      {:reject, "NORMAL_CIRCUIT_CONGESTION"} -> :full
      {:reject, cause} -> {:refused, cause}
      {:refused, _} = refused -> refused
    end
  end

  # shortcut: a sleeping mobile app is not woken (it rings only while connected), wake it with
  # PushWake as a wake-up call does when companies test that way.
  defp action(call, caller, ctx) do
    with true <- call.test, %{id: id} <- Cache.extension(ctx.tenant, :number, call.number) do
      case Router.click_legs(ctx.tenant, id) do
        {:ok, legs, _login} -> %{op: :dial, dial: legs, trunk_call: nil, failed: nil}
        _ -> {:refused, "the extension has no phone"}
      end
    else
      _ -> Router.outbound(call.number, caller, ctx)
    end
  end

  defp admit_outbound(_t, %{trunk_call: nil}), do: {:ok, nil}
  defp admit_outbound(t, %{trunk_call: meta}), do: Admission.admit_outbound(t, meta, nil)

  defp try_trunks(action, call, left) do
    uuid = Ecto.UUID.generate()

    result =
      with {:ok, host} <- Media.pick(),
           {:ok, _} <-
             Connection.bgapi(
               host,
               "originate {#{vars(call, action, uuid, left)}}#{action.dial} &park()"
             ) do
        wait(host, uuid, call.ring_seconds)
      else
        other -> {:failed, inspect(other)}
      end

    case {result, action.failed} do
      {{:failed, _}, %{op: :dial} = next} -> try_trunks(next, call, left)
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
  defp shown(%{trunk_call: nil}, %{from_number: from}),
    do: [origination_caller_id_name: "Reach", origination_caller_id_number: from || "Reach"]

  defp shown(_action, _call), do: []

  # Read back by the call process (Call.Reach) and the call record; every value is ours: ids,
  # E.164 numbers, a class's key, numbers.
  defp vars(call, action, uuid, left) do
    [
      origination_uuid: uuid,
      originate_timeout: call.ring_seconds,
      ignore_early_media: true,
      qpbx_call: true,
      qpbx_source: "reach",
      qpbx_note: "Reach",
      qpbx_tenant: call.tenant_id,
      qpbx_destination: call.number,
      qpbx_caller: call.from_number,
      qpbx_reach: call.id,
      qpbx_reach_ivr: call.ivr_id,
      qpbx_reach_prompt: call.prompt_id,
      qpbx_reach_class: action.trunk_call && action.trunk_call.class,
      qpbx_reach_left: left
    ]
    |> Kernel.++(shown(action, call))
    |> Enum.reject(fn {_, v} -> is_nil(v) end)
    |> Enum.map_join(",", fn {k, v} -> "#{k}=#{v}" end)
  end
end

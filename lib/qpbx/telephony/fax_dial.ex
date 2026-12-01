defmodule QPBX.Telephony.FaxDial do
  @moduledoc """
  Places one try of a fax: the number goes through the same outbound path as a call (dial
  rules, the route, its trunks in order, call admission and minutes), each carrier attempt is
  an `originate` running `txfax` with the trunk's fax settings (T.38 mode, ECM), and this
  process follows the channel's events (it registers the channel's id, as call processes do):
  `txfax` done, or the hang-up cause. A carrier failure moves to the next trunk; busy and no
  answer end the try. Returns the result for `QPBX.Fax.outcome/2`.
  """
  require Logger
  alias QPBX.Telephony.{Admission, Cache, Router, Usage}
  alias QPBX.Telephony.ESL.Connection

  @registry QPBX.Telephony.Registry
  # A try never waits longer (a long fax takes minutes; a stuck channel is hung up).
  @max_ms 20 * 60_000
  @vars ~w(fax_success fax_result_text fax_document_transferred_pages fax_remote_station_id
           fax_ecm_used)

  def run(%{tenant_id: tid, to: to, from: from, path: path, pages: pages}) do
    t = Cache.tenant(tid)
    platform = Cache.platform()
    ctx = %{tenant: t, platform: platform, dids: Cache.dids(), in_use: MapSet.new()}
    caller = %{number: from || "fax", name: nil, external: from}

    case t && Router.outbound(to, caller, ctx) do
      %{op: :dial, trunk_call: meta} = action ->
        admitted(
          Admission.admit_outbound(t, meta, nil),
          action,
          %{path: path, from: from, pages: pages},
          platform
        )

      %{op: :reject, cause: cause} = r ->
        %{status: :refused, result_text: r[:note] || cause}

      nil ->
        %{status: :refused, result_text: "the tenant is gone"}
    end
  end

  defp admitted({:reject, cause}, _action, _fax, _platform),
    do: %{status: :refused, result_text: cause}

  defp admitted({:ok, _left}, action, fax, platform) do
    since = DateTime.utc_now()
    result = attempt(action, fax, platform)

    if (result[:billsec] || 0) > 0,
      do: Usage.add(action_tenant(action), action.trunk_call.class, result.billsec, since)

    result
  after
    Admission.leave({:out, action_tenant(action)})
  end

  defp action_tenant(%{trunk_call: %{tenant_id: tid}}), do: tid

  # One carrier attempt; a carrier failure tries the next (`failed` is the next dial), the last
  # one's failure is the try's.
  defp attempt(%{op: :dial} = action, fax, platform) do
    uuid = Ecto.UUID.generate()
    Registry.register(@registry, uuid, nil)

    trunk = platform.trunks[action[:trunk_id]] || %{fax_mode: "t38", ecm: true}

    vars =
      Enum.join(
        [
          "origination_uuid=#{uuid}",
          "ignore_early_media=true",
          "fax_ident=#{ident(fax.from)}",
          "fax_header=#{ident(fax.from)}",
          "fax_use_ecm=#{trunk.ecm}",
          "fax_enable_t38=#{trunk.fax_mode != "g711"}",
          "fax_enable_t38_request=#{trunk.fax_mode == "t38"}"
        ],
        ","
      )

    result =
      case Connection.bgapi("originate {#{vars}}#{action.dial} &txfax(#{fax.path})") do
        {:ok, _} ->
          follow(uuid, %{answered: false, vars: %{}}, System.monotonic_time(:millisecond))

        other ->
          %{status: :failed, result_text: "originate: #{inspect(other)}", carrier_failure: true}
      end

    Registry.unregister(@registry, uuid)

    case {result, action.failed} do
      {%{carrier_failure: true}, %{op: :dial} = next} -> attempt(next, fax, platform)
      _ -> Map.delete(result, :carrier_failure)
    end
  end

  defp ident(nil), do: ""
  defp ident(number), do: String.replace(number, ~r/[^0-9+]/, "")

  defp follow(uuid, st, started) do
    left = @max_ms - (System.monotonic_time(:millisecond) - started)

    receive do
      {:event, "CHANNEL_ANSWER", _e} ->
        follow(uuid, %{st | answered: true}, started)

      {:event, "CHANNEL_EXECUTE_COMPLETE", %{"Application" => "txfax"} = e} ->
        follow(uuid, %{st | vars: take(e)}, started)

      {:event, "CHANNEL_HANGUP_COMPLETE", e} ->
        result(%{st | vars: Map.merge(take(e), st.vars)}, e)

      {:event, _, _} ->
        follow(uuid, st, started)
    after
      max(left, 0) ->
        Connection.api("uuid_kill #{uuid}")
        %{status: :failed, result_text: "the fax took too long", carrier_failure: false}
    end
  end

  defp take(e), do: for(v <- @vars, val = e["variable_" <> v], into: %{}, do: {v, val})

  defp result(%{answered: true, vars: v}, e) do
    %{
      status: if(v["fax_success"] == "1", do: :sent, else: :failed),
      pages: int(v["fax_document_transferred_pages"]),
      result_text: v["fax_result_text"],
      remote_station: v["fax_remote_station_id"],
      ecm: v["fax_ecm_used"] in ["on", "true", "1"],
      duration: int(e["variable_billsec"]),
      billsec: int(e["variable_billsec"]) || 0
    }
  end

  defp result(_st, e) do
    cause = e["Hangup-Cause"] || e["variable_hangup_cause"]

    case cause do
      c when c in ["USER_BUSY", "CALL_REJECTED"] ->
        %{status: :busy, result_text: c}

      c when c in ["NO_ANSWER", "NO_USER_RESPONSE", "ORIGINATOR_CANCEL"] ->
        %{status: :no_answer, result_text: c}

      c ->
        %{status: :failed, result_text: c, carrier_failure: true}
    end
  end

  defp int(nil), do: nil

  defp int(v) do
    case Integer.parse(to_string(v)) do
      {n, _} -> n
      :error -> nil
    end
  end
end

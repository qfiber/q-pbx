defmodule QPBX.Telephony.Call.Features do
  @moduledoc """
  Feature-code and parking steps of the call process (`QPBX.Telephony.Call.Steps.run/2`): the
  office-closed switch, do not disturb and forwarding, a queue agent's login and pause, call pickup, parking a call in a slot and
  taking it back.
  """
  require Logger

  alias QPBX.Telephony.{Cache, Calls, Parked}
  alias QPBX.Telephony.Call.{Events, Trail}
  alias QPBX.Telephony.ESL.Connection
  import QPBX.Telephony.Call.Lamps, only: [lamp: 6]
  import QPBX.Telephony.Call.Routing, only: [reroute: 2]
  import QPBX.Telephony.Call.Steps, only: [run: 2, say: 2, hold_music: 1]

  @doc "Runs one feature step; returns the call state."
  def run_feature(action, s)

  # *28<code>: switches the time condition, then says which way ("enabled": closed now).
  def run_feature(%{op: :toggle_time_condition, code: code}, s) do
    scope = %QPBX.Core.Scope{kind: :tenant, tenant_id: s.tenant_id}
    who = {:system, "phone #{s.caller_ext && s.caller_ext.number} (office closed, #{code})"}

    prompt =
      case QPBX.Core.toggle_time_condition(scope, code, who) do
        {:ok, %{override: nil}} -> "ivr/ivr-disabled.wav"
        {:ok, _} -> "ivr/ivr-enabled.wav"
        _ -> "ivr/ivr-no_route_destination.wav"
      end

    say(prompt, s)
  end

  # A feature code changing the calling extension (do not disturb, forwarding): said back.
  def run_feature(%{op: :feature, change: {field, value}}, %{caller_ext: %{id: ext_id}} = s) do
    scope = %QPBX.Core.Scope{kind: :tenant, tenant_id: s.tenant_id}
    who = {:system, "phone #{s.caller_ext.number} (feature code)"}

    prompt =
      with %{} = ext <- QPBX.Core.get_extension!(scope, ext_id),
           value = if(value == :toggle, do: not ext.dnd, else: value),
           {:ok, _} <- QPBX.Core.update_extension(scope, ext, %{field => value}, who) do
        if value in [nil, false], do: "ivr/ivr-disabled.wav", else: "ivr/ivr-enabled.wav"
      else
        # Refused (forwarding to itself, a number it may not use): an invalid entry.
        _ -> "ivr/ivr-that_was_an_invalid_entry.wav"
      end

    say(prompt, s)
  end

  def run_feature(%{op: :feature}, s), do: run(%{op: :reject, cause: "CALL_REJECTED"}, s)

  # A queue agent logging in or out, or pausing: only itself (the number after the code, when
  # there is one, is its own).
  def run_feature(%{op: :agent, what: what, for: number}, %{caller_ext: %{number: own} = ext} = s)
      when number in ["", own] do
    scope = %QPBX.Core.Scope{kind: :tenant, tenant_id: s.tenant_id}

    prompt =
      case QPBX.Core.toggle_agent(scope, ext.id, what, {:system, "phone #{own} (feature code)"}) do
        {:ok, %{status: "logged_out"}} -> "ivr/ivr-you_are_now_logged_out.wav"
        {:ok, _} when what == :login -> "ivr/ivr-you_are_now_logged_in.wav"
        # A pause on, or off.
        {:ok, %{status: "paused"}} -> "ivr/ivr-enabled.wav"
        {:ok, _} -> "ivr/ivr-disabled.wav"
        # Not an agent of any queue, or pausing while logged out.
        _ -> "ivr/ivr-that_was_an_invalid_entry.wav"
      end

    say(prompt, s)
  end

  def run_feature(%{op: :agent}, s), do: run(%{op: :reject, cause: "CALL_REJECTED"}, s)

  # A feature code picking up a ringing call: this channel takes the caller's (intercept).
  def run_feature(%{op: :pickup, ext_id: ext_id}, s) do
    case Calls.claim_ringing(s.tenant_id, ext_id, s.call.uuid, s.call.caller) do
      {:ok, uuid} ->
        for {app, arg} <- [{"answer", ""}, {"intercept", uuid}],
            do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate())

        Trail.add(%{s | action: nil}, %{type: "pickup"})

      :none ->
        run(%{op: :reject, cause: "UNALLOCATED_NUMBER"}, s)
    end
  end

  # Parked (a transfer to the park number or a slot): hold music in a slot, its lamp lit, a
  # timer back to whoever parked it (the extension this call was connected to).
  def run_feature(%{op: :park, slot: slot, slots: slots, lot: lot}, s) do
    parker = (s.action || %{})[:ext_number]
    domain = (s.action || %{})[:domain] || tenant_domain(s.tenant_id)
    info = %{caller: s.call.caller, parker: parker, since: DateTime.utc_now()}

    case Parked.claim(s.tenant_id, slot, slots, info) do
      {:ok, slot} ->
        Logger.info("call #{s.call.uuid}: parked in #{slot} by #{parker}")
        s = hold_music(s)
        sound = s.hold || "tone_stream://%(200,9800,440);loops=-1"
        id = Ecto.UUID.generate()
        Connection.execute(s.call.uuid, "endless_playback", sound, id)
        timer = Process.send_after(self(), :park_timeout, lot.timeout_seconds * 1000)

        %{
          s
          | pending: id,
            action: %{op: :park},
            parked: %{slot: slot, parker: parker, timer: timer, domain: domain}
        }
        |> lamp(slot, domain, s.call.caller, "recipient", "confirmed")
        |> Events.parked(slot)
        |> Trail.add(%{type: "park", slot: slot})

      _full_or_taken when is_binary(parker) ->
        run(reroute(s, parker), s)

      _ ->
        run(%{op: :reject, cause: "NORMAL_TEMPORARY_FAILURE"}, s)
    end
  end

  # A phone dialled a slot: it takes the parked call (intercept).
  def run_feature(%{op: :retrieve, slot: slot}, s) do
    with pid when is_pid(pid) <- Parked.holder(s.tenant_id, slot),
         {:ok, uuid} <- safe_unpark(pid, s.call.caller) do
      for {app, arg} <- [{"answer", ""}, {"intercept", uuid}],
          do: Connection.execute(s.call.uuid, app, arg, Ecto.UUID.generate())

      Trail.add(%{s | action: nil}, %{type: "retrieve", slot: slot, by: s.call.caller})
    else
      _ -> run(%{op: :reject, cause: "UNALLOCATED_NUMBER"}, s)
    end
  end

  defp safe_unpark(pid, by) do
    GenServer.call(pid, {:unpark, by}, 2_000)
  catch
    :exit, _ -> :no
  end

  defp tenant_domain(tid) do
    case Cache.tenant(tid) do
      %{tenant: %{sip_domain: d}} -> d
      _ -> nil
    end
  end
end

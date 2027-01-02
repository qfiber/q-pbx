defmodule QPBX.Telephony.PushJoin do
  @moduledoc """
  A woken app joins a call that already rings the extension's other phones (#124), for the call
  process. FreeSWITCH cannot add a phone to a running bridge, so the app is rung by an originate
  of its own (`ring/2`). Answered (`result/3`): the caller is answered and moved to it with
  `uuid_bridge`, which ends the dial and the other phones' ringing; its CHANNEL_BRIDGE then counts
  like any other answer. When the dial ends first, so does the app's ringing (`stop/2`).

  State: `push.legs`, the legs ringing; `push.joined`, the logins rung so (once each: an app that
  declined is left alone); `joined`, `{:joining, leg}` then `{:on, leg}` once bridged:
  the conversation is no longer the dial's, so its end is CHANNEL_UNBRIDGE (`ended/2`).
  """
  require Logger
  alias QPBX.Telephony.Call.{Reach, Routing}
  alias QPBX.Telephony.ESL.Connection
  alias QPBX.Telephony.{FsValue, Router}
  alias QPBX.Telephony.Router.Helpers

  @waiters QPBX.Telephony.PushWaiters

  @doc "Device `login` registered: rings it, when a dial of its extension runs and has not reached it."
  def ring(login, %{pending: id, push: p, joined: nil, action: %{dial: dial} = a} = s)
      when is_binary(login) and is_binary(id) do
    with false <- login in p.joined,
         {address, leg} <- Router.device_leg_of(dial, login),
         false <- rung?(s.call.uuid, address),
         uuid = Ecto.UUID.generate(),
         {:ok, _} <- Registry.register(@waiters, {:leg, uuid}, nil),
         {:ok, _} <- originate(uuid, leg, a, s) do
      Logger.info("call #{s.call.uuid}: #{login} registered while it rings, rung too")
      %{s | push: %{p | legs: [uuid | p.legs], joined: [login | p.joined]}}
    else
      _ -> s
    end
  end

  def ring(_login, s), do: s

  # An open app has this call already when it renews its registration. A leg no phone has answered
  # with "ringing" went to the connection the app had before it slept: it ends.
  defp rung?(call, address) do
    legs = legs_to(call, address)
    ringing? = Enum.any?(legs, &(&1["callstate"] in ~w(RINGING EARLY ACTIVE HELD)))
    unless ringing?, do: Enum.each(legs, &kill(call, &1["uuid"], "NO_USER_RESPONSE"))
    ringing?
  end

  defp legs_to(call, address) do
    with {:ok, body} <- Connection.api(call, "show channels like #{address} as json"),
         {:ok, %{"rows" => rows}} <- FsValue.json(body) do
      Enum.filter(rows, fn %{"uuid" => leg, "name" => name} ->
        String.ends_with?(String.downcase(name), "/" <> String.downcase(address)) and
          match?({:ok, ^call}, Connection.api(leg, "uuid_getvar #{leg} originating_leg_uuid"))
      end)
    else
      _ -> []
    end
  end

  defp originate(uuid, leg, a, s) do
    [_, globals] = Regex.run(~r/\A\{([^}]*)\}/, a.dial)

    vars =
      [
        origination_uuid: uuid,
        originate_timeout: a.timeout,
        ignore_early_media: true,
        # The bridge's own legs get these from the caller's channel (Cdrs.tags/3).
        originating_leg_uuid: s.call.uuid,
        qpbx_tenant: s.tenant_id,
        qpbx_caller: Reach.from(s.call),
        qpbx_destination: s.call.destination,
        qpbx_direction: s.direction,
        hold_music: s.hold || nil,
        qpbx_push_leg: uuid
      ]
      |> Enum.reject(fn {_, v} -> is_nil(v) end)
      |> Enum.map_join(",", fn {k, v} -> "#{k}=#{Helpers.fs_text(v)}" end)

    # An API command splits at spaces: a name with one is quoted.
    vars = Regex.replace(~r/=([^,]* [^,]*)/, "#{globals},#{vars}", "='\\1'")
    Connection.bgapi(s.call.media, "originate {#{vars}}#{leg} &park()")
  end

  @doc "What FreeSWITCH said of a leg's originate (its BACKGROUND_JOB), to the call it rings for."
  def job(leg, body, host) do
    case Registry.lookup(@waiters, {:leg, leg}) do
      [{pid, _} | _] -> send(pid, {:push_leg, leg, body})
      [] -> orphan(leg, ok?(body), host)
    end
  end

  # Answered as its call ended. Not from this process: it is the connection's own.
  defp orphan(leg, true, host), do: Task.start(fn -> kill(host, leg, "ORIGINATOR_CANCEL") end)
  defp orphan(_leg, false, _host), do: :ok

  @doc "The app answered, or did not (declined, no answer: the other phones ring on)."
  def result(leg, body, %{push: %{legs: legs} = p} = s) do
    cond do
      leg not in legs -> late(leg, body, s)
      ok?(body) -> connect(leg, s)
      true -> %{s | push: %{p | legs: List.delete(legs, leg)}}
    end
  end

  def result(leg, body, s), do: late(leg, body, s)

  defp late(leg, body, s) do
    if ok?(body), do: kill(s.call.media, leg, "LOSE_RACE")
    s
  end

  # The caller is answered first: uuid_bridge makes the answered channel the one the bridge's
  # events are about, and they must be the caller's.
  defp connect(leg, %{call: %{uuid: uuid}, push: p} = s) do
    # No longer one to stop: another phone's answer reported meanwhile must not end it.
    s = %{s | push: %{p | legs: List.delete(p.legs, leg)}}

    with {:ok, _} <- Connection.api(uuid, "uuid_answer #{uuid}"),
         {:ok, _} <- Connection.api(uuid, "uuid_bridge #{uuid} #{leg}") do
      %{s | joined: {:joining, leg}}
    else
      error ->
        Logger.error("call #{uuid}: woken app not connected: #{inspect(error)}")
        kill(s.call.media, leg, "NORMAL_TEMPORARY_FAILURE")
        s
    end
  end

  @doc "Ends the ringing of its legs."
  def stop(%{push: %{legs: legs}} = s, cause) do
    for leg <- legs do
      Registry.unregister(@waiters, {:leg, leg})
      kill(s.call.media, leg, cause)
    end

    s
  end

  @doc "The caller is bridged: with the app, the history so far is not a transfer (uuid_bridge adds to it)."
  def bridged(%{joined: {:joining, leg}, peer: %{uuid: leg}} = s, e),
    do: %{s | joined: {:on, leg}, transfer_history: e["variable_transfer_history"]}

  def bridged(s, _e), do: s

  @doc "The conversation with the app ended: the app transferred the call (parked next), or it is over."
  def ended(s, e) do
    history = e["variable_transfer_history"]

    if Routing.transferred?(history, s.transfer_history) do
      s = Routing.leave_current(s)
      %{s | joined: nil, awaiting_transfer: true, transfer_history: history}
    else
      Connection.hangup(s.call.uuid, "NORMAL_CLEARING")
      s
    end
  end

  defp kill(target, leg, cause), do: Connection.api(target, "uuid_kill #{leg} #{cause}")
  defp ok?(body), do: String.starts_with?(body, "+OK")
end

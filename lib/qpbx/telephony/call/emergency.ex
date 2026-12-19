defmodule QPBX.Telephony.Call.Emergency do
  @moduledoc """
  An emergency call's privacy: whoever controls the company's phones may be who the caller fears.
  Nobody listens to it (`QPBX.Telephony.Listen`), hangs it up or transfers it from the portal or
  the API (`ClickToCall`), and it is recorded only when the platform's `record_emergency_calls`
  says so (`Call.Recorder`). The same for the emergency service calling back, and for any other
  call of the extension meanwhile: its phone may have joined the two.
  """
  alias QPBX.Core
  alias QPBX.Telephony.{Cache, Calls}
  alias QPBX.Telephony.ESL.Connection

  @doc "The call (in its process) is an emergency call of extension `ext_id`."
  def begin(s, ext_id) do
    if ext_id, do: Calls.mark_emergency(ext_id)
    # Apart from the call, so nothing there can hold it up.
    Task.start(fn -> protect(s.tenant_id) end)
    %{s | emergency: true}
  end

  @doc "Before a dial: the emergency service calling back rings the extension that called it."
  def callback(%{emergency: false} = s, %{ext_id: ext_id}) when is_binary(ext_id) do
    if Enum.any?(s[:path] || [], &(&1[:type] == "emergency_callback")),
      do: begin(s, ext_id),
      else: s
  end

  def callback(s, _action), do: s

  @doc "Whether a live call (`Calls.summary/1`) is, or may carry, an emergency call."
  def private?(call),
    do: call[:emergency] == true or Calls.on_emergency?([call.extension_id | call.rung])

  @doc "Whether the call (in its process; `action`: its dial) must not be recorded now."
  def unrecorded?(s, action) do
    exts =
      [s.caller_ext && s.caller_ext.id, action[:ext_id] | s.rung] ++
        Map.values(action[:ring_exts] || %{})

    (s.emergency or Calls.on_emergency?(exts)) and not Cache.platform().record_emergency_calls
  end

  @doc "Ends the listening to, and the recording of, the tenant's calls that are private now."
  def protect(tid) do
    calls = Enum.filter(Calls.summaries(), &(&1.tenant_id == tid))
    private = for c <- calls, private?(c), do: c.call_id

    for id <- private,
        [{pid, _}] <- [Registry.lookup(QPBX.Telephony.Registry, id)],
        do: send(pid, :emergency)

    for %{listening: id, call_id: uuid} <- calls, id in private do
      Connection.api(uuid, "uuid_kill #{uuid} NORMAL_CLEARING")

      Core.audit({:system, "telephony"}, "call.listen_ended", %Core.Tenant{id: tid}, %{
        call_id: id,
        supervisor_call: uuid
      })
    end

    :ok
  end
end

defmodule QPBX.Telephony.PushWake do
  @moduledoc """
  Waking a mobile app (Meow) before ringing an extension, the way the FreePBX Meow Push module
  does it (an extension with `push_wake`, a tenant with its relay token: `QPBX.Notify.push_ready?/1`):

  1. Before the first dial: a call token (`qpbx-<call uuid>`), the wake-up through
     `QPBX.Notify.push_wake/1` (in the background, at most 6 a minute per extension: past that
     the call still rings, only the wake-up is skipped), ringing to the caller (`ring_ready`,
     when the tenant's `ringback` is on) and `X-Meow-Push: <token>` on the INVITE, which the
     app matches to the push.
  2. The dial goes out at once: an app that is open and registered rings now.
  3. A dial that never reached a phone (by its result, `dialled/2`: Kamailio answered 480 for
     no contact, or 477 when the contact of a sleeping app is gone) waits for the extension to register (Kamailio reports
     every REGISTER, renewals too: `registration_seen/2`), at most the tenant's
     `wait_seconds` from the wake-up, then dials once more. Nothing in time: the cancel
     (`timeout`) and the extension's no-answer steps.
  4. Cancel (`QPBX.Notify.push_cancel/1`, in the background) only while no INVITE reached the
     phone: `timeout`, or `caller_gone` when the caller hung up or the second dial failed too.
     Once the phone rang, SIP's CANCEL does it.

  The call process keeps the state (`push`) and calls `prepare/2`, `after_dial/2`,
  `registered/1`, `timeout/1` and `hangup/1`. This process owns the rate table.
  """
  use GenServer
  require Logger
  alias QPBX.Notify
  alias QPBX.Telephony.ESL.Connection

  @waiters QPBX.Telephony.PushWaiters
  @rate :qpbx_push_rate
  @per_minute 6

  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    :ets.new(@rate, [:named_table, :public, write_concurrency: true])
    {:ok, nil}
  end

  @doc "Kamailio saw a REGISTER of one of the extension's devices: calls waiting for it dial."
  def registration_seen(tenant_id, extension_id) do
    Registry.dispatch(@waiters, {tenant_id, extension_id}, fn entries ->
      for {pid, _} <- entries, do: send(pid, :push_registered)
    end)
  end

  @doc """
  Before a dial: when the action is for a push extension (`push: %{ext_id, number}`) and the
  tenant can push, starts the wake-up and returns the dial with the header and the call's push
  state; otherwise both unchanged.
  """
  def prepare(
        %{push: %{ext_id: ext_id, number: number}} = action,
        %{push: nil, tenant_id: tid} = s
      )
      when is_binary(tid) do
    if Notify.push_ready?(tid) do
      settings = QPBX.Core.push_settings_of(tid)
      token = "qpbx-" <> s.call.uuid
      Registry.register(@waiters, {tid, ext_id}, nil)
      woke = if allow?(ext_id), do: wake(tid, number, token, s.call), else: false

      if settings.ringback,
        do: Connection.execute(s.call.uuid, "ring_ready", "", Ecto.UUID.generate())

      p = %{
        token: token,
        tenant_id: tid,
        ext_id: ext_id,
        extension: number,
        wait_ms: settings.wait_seconds * 1000,
        at: now(),
        woke: woke,
        registered: false,
        redialed: false,
        reached: false,
        waiting: nil,
        timer: nil
      }

      {%{action | dial: String.replace_prefix(action.dial, "{", "{sip_h_X-Meow-Push=#{token},")},
       %{s | push: p}}
    else
      {action, s}
    end
  end

  # A ring group's step with members whose app wakes by push: all of them are woken, and the
  # whole step waits (`{:hold, action, s}`) until one registers or the tenant's wait runs out,
  # then dials once (a woken phone cannot join a dial already running). The caller hears
  # ringing (or the group's music) meanwhile.
  def prepare(
        %{push_members: [_ | _] = members} = action,
        %{push: nil, tenant_id: tid} = s
      )
      when is_binary(tid) do
    if Notify.push_ready?(tid) do
      settings = QPBX.Core.push_settings_of(tid)
      token = "qpbx-" <> s.call.uuid
      for m <- members, do: Registry.register(@waiters, {tid, m.ext_id}, nil)
      woken = for m <- members, allow?(m.ext_id), do: wake(tid, m.number, token, s.call)

      if settings.ringback,
        do: Connection.execute(s.call.uuid, "ring_ready", "", Ecto.UUID.generate())

      p = %{
        token: token,
        tenant_id: tid,
        ext_id: nil,
        group: members,
        extension: Enum.map_join(members, ", ", & &1.number),
        wait_ms: settings.wait_seconds * 1000,
        at: now(),
        woke: if(woken == [], do: false, else: :unknown),
        registered: false,
        redialed: false,
        reached: false,
        waiting: :group,
        timer: Process.send_after(self(), :push_timeout, settings.wait_seconds * 1000)
      }

      {:hold,
       %{action | dial: String.replace_prefix(action.dial, "{", "{sip_h_X-Meow-Push=#{token},")},
       %{s | push: p}}
    else
      {action, s}
    end
  end

  def prepare(action, s), do: {action, s}

  # What a dial that reached no phone ends with: Kamailio's 480 (no contact), a contact whose
  # connection is gone (477, which FreeSWITCH reports as NORMAL_UNSPECIFIED: a sleeping app's
  # old connection), a timeout before any answer.
  @unreached ~w(NO_USER_RESPONSE USER_NOT_REGISTERED SUBSCRIBER_ABSENT DESTINATION_OUT_OF_ORDER
                NETWORK_OUT_OF_ORDER RECOVERY_ON_TIMER_EXPIRE NORMAL_TEMPORARY_FAILURE
                NORMAL_UNSPECIFIED)

  @doc """
  A dial's result (its CHANNEL_EXECUTE_COMPLETE): whether it reached a phone. Not from the
  call's ringing: `ring_ready` makes the caller's own channel ring.
  """
  def dialled(%{push: %{} = p} = s, e) do
    d = e["variable_originate_disposition"] || e["variable_DIALSTATUS"]
    %{s | push: %{p | reached: d not in @unreached}}
  end

  def dialled(s, _e), do: s

  @doc """
  A dial ended (`outcome` from the call process): `{:go_on, s}` (the usual next step),
  `{:redial, s}` or `{:wait, s}` (until `registered/1` or `timeout/1`).
  """
  def after_dial(outcome, %{push: p} = s) do
    cond do
      outcome in [:answered, :busy] or p.reached ->
        {:go_on, done(s)}

      outcome == :cancelled ->
        {:go_on, done(cancel(s, "caller_gone"))}

      p.redialed ->
        {:go_on, done(cancel(s, "caller_gone"))}

      p.registered ->
        {:redial, put(s, redialed: true, registered: false)}

      left(p) <= 0 ->
        {:go_on, done(cancel(s, "timeout"))}

      true ->
        {:wait,
         put(s, waiting: outcome, timer: Process.send_after(self(), :push_timeout, left(p)))}
    end
  end

  @doc "The extension registered: `{:redial, s}` when the call waits for it, else `{:noted, s}`."
  # A ring group's held step: the first woken member is in, the step dials (push done).
  def registered(%{push: %{waiting: :group, timer: t}} = s) do
    Process.cancel_timer(t)
    Logger.info("call #{s.call.uuid}: a woken member registered after #{now() - s.push.at} ms")
    {:redial, s |> done() |> woken_once()}
  end

  def registered(%{push: %{waiting: o, timer: t}} = s) when o != nil do
    Process.cancel_timer(t)

    Logger.info(
      "call #{s.call.uuid}: #{s.push.extension} registered after #{now() - s.push.at} ms"
    )

    {:redial, put(s, redialed: true, waiting: nil, timer: nil)}
  end

  def registered(%{push: %{} = _p} = s), do: {:noted, put(s, registered: true)}
  def registered(s), do: {:noted, s}

  @doc "The wait ran out: `{:go_on, outcome, s}` (the dial's outcome, for the usual next step), or nil."
  # A ring group's held step: no woken member in time; the others ring now.
  def timeout(%{push: %{waiting: :group}} = s) do
    Logger.info("call #{s.call.uuid}: woken members #{s.push.extension} did not register in time")
    {:redial, s |> cancel("timeout") |> done() |> woken_once()}
  end

  def timeout(%{push: %{waiting: o}} = s) when o != nil do
    Logger.info("call #{s.call.uuid}: #{s.push.extension} did not register in time")
    {:go_on, o, done(cancel(s, "timeout"))}
  end

  def timeout(_s), do: nil

  @doc """
  The caller hung up while the push was in play: the woken phone stops ringing (one that has
  the INVITE ignores the cancel; SIP's CANCEL ends that).
  """
  def hangup(%{push: %{}} = s), do: done(cancel(s, "caller_gone"))

  def hangup(s), do: s

  @doc "The wake-up's answer: whether a phone was woken (a cancel is sent only then)."
  def woke(%{push: %{} = p} = s, {:ok, %{sent: n}}), do: %{s | push: %{p | woke: n > 0}}
  def woke(%{push: %{} = p} = s, _), do: %{s | push: %{p | woke: false}}
  def woke(s, _), do: s

  defp wake(tid, number, token, call) do
    pid = self()

    Task.start(fn ->
      result =
        Notify.push_wake(%{
          tenant_id: tid,
          extension: number,
          call_token: token,
          caller_number: call.caller,
          caller_name: call[:caller_name]
        })

      send(pid, {:push_woke, result})
    end)

    Logger.info("call #{call.uuid}: waking #{number}")
    # Until the answer comes, a cancel is sent (the phone ignores one it does not need).
    :unknown
  end

  defp cancel(%{push: %{woke: false}} = s, _reason), do: s

  defp cancel(%{push: p} = s, reason) do
    Task.start(fn ->
      Notify.push_cancel(%{
        tenant_id: p.tenant_id,
        extension: p.extension,
        call_token: p.token,
        reason: reason
      })
    end)

    Logger.info("call #{s.call.uuid}: #{p.extension} not dialled: cancel #{reason}")
    s
  end

  defp done(%{push: %{} = p} = s) do
    for ext_id <- [p.ext_id | Enum.map(Map.get(p, :group, []), & &1.ext_id)],
        ext_id != nil,
        do: Registry.unregister(@waiters, {p.tenant_id, ext_id})

    %{s | push: nil}
  end

  # The held step dials now: its members were woken once, not again.
  defp woken_once(%{action: %{} = a} = s), do: %{s | action: %{a | push_members: []}}

  defp put(%{push: p} = s, kv), do: %{s | push: Enum.into(kv, p)}
  defp left(p), do: p.wait_ms - (now() - p.at)
  defp now, do: System.monotonic_time(:millisecond)

  # At most 6 wake-ups a minute per extension (a caller ringing and hanging up over and over
  # would otherwise use up the relay's limit for every phone of the tenant).
  defp allow?(ext_id) do
    minute = div(System.system_time(:second), 60)
    :ets.select_delete(@rate, [{{{ext_id, :"$1"}, :_}, [{:<, :"$1", minute}], [true]}])
    :ets.update_counter(@rate, {ext_id, minute}, 1, {{ext_id, minute}, 0}) <= @per_minute
  rescue
    ArgumentError -> true
  end

  @doc """
  For a call the app places itself (a wake-up call, `QPBX.Telephony.Wakeups.Attempt`): when the
  extension's app wakes by push and the tenant can push, wakes it with `token` (the rate limit as
  above) and makes the calling process a waiter for the extension's next registration
  (`:push_registered`). `{:ok, %{wait_ms, woke}}`, or `:no_push`.
  """
  def wake_app(tid, ext, token, caller_number, caller_name) do
    if Map.get(ext, :push_wake) && Notify.push_ready?(tid) do
      Registry.register(@waiters, {tid, ext.id}, nil)

      woke =
        allow?(ext.id) &&
          match?(
            {:ok, %{sent: n}} when n > 0,
            Notify.push_wake(%{
              tenant_id: tid,
              extension: ext.number,
              call_token: token,
              caller_number: caller_number,
              caller_name: caller_name
            })
          )

      {:ok, %{wait_ms: QPBX.Core.push_settings_of(tid).wait_seconds * 1000, woke: woke}}
    else
      :no_push
    end
  end

  @doc "The woken app was never reached (`wake_app/5`): its push is cancelled, in the background."
  def cancel_app(tid, number, token, reason) do
    Task.start(fn ->
      Notify.push_cancel(%{tenant_id: tid, extension: number, call_token: token, reason: reason})
    end)

    :ok
  end

  @doc "Whether a dial ending with this hangup cause reached no phone."
  def unreached?(cause), do: cause in @unreached

  @doc false
  # Tests.
  def reset_rate, do: :ets.delete_all_objects(@rate)
end

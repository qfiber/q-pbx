defmodule QPBX.Telephony.Wakeups.Attempt do
  @moduledoc """
  One try of a wake-up call (#52), in its own process: the originate, and what FreeSWITCH says
  of it (its BACKGROUND_JOB, sent here by `QPBX.Telephony.Calls` for an originate with
  `qpbx_wakeup`). An extension whose app wakes by push is woken first and dialled at once with
  the push token, as `QPBX.Telephony.PushWake` does for a call; a dial that reached no phone
  waits for the app to register (the tenant's wait), then dials once more. Answered: the call
  process takes the call over (`WakeupFlow`). Not reached, not answered or busy: a missed try at
  once (`Wakeups.result/2`); the scheduler's 75 seconds without a result stay the fallback.
  """
  require Logger
  alias QPBX.Telephony.ESL.Connection
  alias QPBX.Telephony.{PushWake, Wakeups}

  @registry QPBX.Telephony.Registry
  # Longer than any try: the ring (60 s at most) plus a push wait; the scheduler's fallback covers the rest.
  @give_up 120_000

  @doc "Starts the try: `w` the wake-up, `ext` its extension, `legs` its dial, `vars` the originate's variables."
  def start(w, ext, from, host, legs, vars) do
    Task.start(fn ->
      Registry.register(@registry, {:wakeup, w.id}, nil)
      token = "qpbx-" <> Ecto.UUID.generate()
      push = PushWake.wake_app(w.tenant_id, ext, token, from, "Wake-up")
      header = if push == :no_push, do: "", else: "sip_h_X-Meow-Push=#{token},"
      dial = fn -> Connection.bgapi(host, "originate {#{header}#{vars}}#{legs} &park()") end
      t = %{w: w, ext: ext, token: token, push: push, dial: dial, at: now()}
      t = Map.merge(t, %{registered: false, redialed: nil})

      case dial.() do
        {:ok, _} -> wait(t)
        error -> missed(t, "not placed: #{inspect(error)}")
      end
    end)
  end

  @doc "What FreeSWITCH said of a wake-up's originate (its BACKGROUND_JOB body)."
  def job(wakeup_id, body) do
    case Registry.lookup(@registry, {:wakeup, wakeup_id}) do
      [{pid, _}] -> send(pid, {:job, body})
      [] -> :ok
    end
  end

  defp wait(t) do
    receive do
      {:push_registered, _login} -> wait(%{t | registered: true})
      {:job, "+OK" <> _} -> :ok
      {:job, "-ERR" <> cause} -> failed(t, String.trim(cause))
    after
      @give_up -> :ok
    end
  end

  # Not reached, the app woken by push, a first dial: once it registers, dialled once more.
  defp failed(%{push: {:ok, p}, redialed: nil} = t, cause) do
    if PushWake.unreached?(cause), do: after_wake(t, p), else: missed(t, cause)
  end

  defp failed(%{push: {:ok, %{woke: true}}} = t, cause) do
    if PushWake.unreached?(cause),
      do: PushWake.cancel_app(t.w.tenant_id, t.ext.number, t.token, "timeout")

    missed(t, cause)
  end

  defp failed(t, cause), do: missed(t, cause)

  defp after_wake(t, p) do
    left = max(p.wait_ms - (now() - t.at), 0)

    registered =
      t.registered ||
        receive do
          {:push_registered, _login} -> true
        after
          left -> false
        end

    if registered do
      # The wait for a result starts again with this dial.
      Wakeups.answered(t.w.id)
      t = Map.put(t, :redialed, true)

      case t.dial.() do
        {:ok, _} -> wait(t)
        error -> failed(t, "not placed: #{inspect(error)}")
      end
    else
      failed(Map.put(t, :redialed, true), "USER_NOT_REGISTERED")
    end
  end

  defp missed(t, why) do
    Logger.info("wake-up #{t.w.id} to #{t.ext.number}: #{why}")
    Wakeups.result(t.w.id, :missed)
  end

  defp now, do: System.monotonic_time(:millisecond)
end

defmodule QPBX.Notify.Push do
  @moduledoc """
  Mobile push, one provider per installation (platform settings, `push_provider`), behind
  this behaviour: `gateway` (`QPBX.Notify.Push.Gateway`: a push gateway holding the APNs and
  FCM keys, qFiber's by default) or `none`. The same provider wakes phones for calls (`wake/1`,
  `cancel/1`, used by the SIP edge) and delivers notification pushes (`notify/1`, when
  `push_notifications` is on). Every request is to one extension of one tenant's SIP domain.

  Failures are counted (`QPBX.Notify.Push.Breaker`): after 5 in a row, requests are skipped for
  30 seconds (`{:error, :paused}`), so a gateway that is down adds no wait to every call.
  """
  alias QPBX.Notify.Push.{Breaker, Gateway}

  @type config :: %{url: String.t(), token: String.t() | nil}
  @type counts :: %{
          sent: non_neg_integer(),
          failed: non_neg_integer(),
          removed: non_neg_integer()
        }

  @doc "Wake the phones of an extension for a call: `domain, extension, call_token, caller_number, caller_name`."
  @callback wake(config(), map()) :: {:ok, counts()} | {:error, term()}
  @doc "Stop a wake-up before the call reached the phone: `domain, extension, call_token, reason`."
  @callback cancel(config(), map()) :: :ok | {:error, term()}
  @doc "A notification: `domain, extension, id, kind, title, body`."
  @callback notify(config(), map()) :: {:ok, counts()} | {:error, term()}
  @doc "Whether the provider accepts the settings, without pushing anything (plain words when not)."
  @callback test(config()) :: :ok | {:error, String.t()}

  @cancel_reasons ~w(answered_elsewhere caller_gone timeout)

  @doc "Whether push is set up (a provider other than none)."
  def enabled?, do: adapter(settings()) != nil

  @doc "Whether notification pushes go out (push set up and switched on)."
  def notifications?, do: enabled?() and settings().push_notifications == true

  def wake(w), do: send_through(:wake, w)

  def cancel(%{reason: r} = c) when r in @cancel_reasons, do: send_through(:cancel, c)

  def notify(n) do
    if notifications?(), do: send_through(:notify, n), else: {:error, :off}
  end

  @doc "Checks the saved settings with the provider now (not paused by failures)."
  def test do
    s = settings()

    case adapter(s) do
      nil -> {:error, :off}
      mod -> mod.test(config(s))
    end
  end

  defp send_through(what, args) do
    s = settings()

    with mod when is_atom(mod) <- adapter(s) || {:error, :off},
         true <- Breaker.allow?() || {:error, :paused} do
      result = apply(mod, what, [config(s), args])
      Breaker.record(result)
      result
    end
  end

  defp settings, do: QPBX.Core.platform_settings()

  defp adapter(%{push_provider: "gateway"}),
    do: Application.get_env(:qpbx, :push_gateway, Gateway)

  defp adapter(_), do: nil

  defp config(s),
    do: %{url: s.push_url || QPBX.Core.PlatformSettings.default_push_url(), token: s.push_token}
end

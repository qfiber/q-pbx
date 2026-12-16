defmodule QPBX.Notify.Push do
  @moduledoc """
  Mobile push, one provider per installation (platform settings, `push_provider`), behind
  this behaviour: `gateway` (`QPBX.Notify.Push.Gateway`, the Meow relay's protocol, qFiber's by
  default) or `none`. As with the FreePBX Meow Push module, each tenant is its own PBX to the
  relay: it uses its own token (`QPBX.Core.PushSettings`, made for its SIP domain in the
  licence portal), sent only to the gateway host it was saved for. Every request names the
  tenant (`tenant_id`) and one extension.

  The same provider wakes phones for calls (`wake/1`, `cancel/1`, used by call control) and
  delivers notification pushes (`notify/1`, when `push_notifications` is on). Wake-ups also go
  straight to the extension's devices that have a UnifiedPush address (`Push.WebPush`, #28),
  with or without a provider: a tenant can wake phones when either is set up.

  Failures are counted (`QPBX.Notify.Push.Breaker`): after 5 in a row, requests are skipped for
  30 seconds (`{:error, :paused}`), so a gateway that is down adds no wait to every call.
  """
  alias QPBX.Core
  alias QPBX.Core.PlatformSettings
  alias QPBX.Notify.Push.{Breaker, Gateway, WebPush}

  @type config :: %{url: String.t(), token: String.t()}
  @type counts :: %{
          sent: non_neg_integer(),
          failed: non_neg_integer(),
          removed: non_neg_integer()
        }

  @doc "Wake the phones of an extension for a call: `extension, call_token, caller_number, caller_name`."
  @callback wake(config(), map()) :: {:ok, counts()} | {:error, term()}
  @doc "Stop a wake-up before the call reached the phone: `extension, call_token, reason`."
  @callback cancel(config(), map()) :: :ok | {:error, term()}
  @doc "A notification: `extension, id, kind, title, body`."
  @callback notify(config(), map()) :: {:ok, counts()} | {:error, term()}
  @doc "Whether the provider accepts the token, without pushing anything (plain words when not)."
  @callback test(config()) :: :ok | {:error, String.t()}

  @cancel_reasons ~w(answered_elsewhere caller_gone timeout)

  @doc "Whether the installation has a push provider."
  def enabled?, do: adapter(Core.platform_settings()) != nil

  @doc """
  Whether a tenant can wake phones: a provider and its token saved for this gateway, or a device
  with a UnifiedPush address.
  """
  def ready?(tenant_id), do: relay?(tenant_id) or WebPush.any?(tenant_id)

  defp relay?(tenant_id), do: match?({:ok, _, _}, setup(tenant_id))

  @doc "Whether notification pushes go out (a provider, and switched on)."
  def notifications?, do: enabled?() and Core.platform_settings().push_notifications == true

  def wake(%{tenant_id: tid} = w), do: merge(relay(tid, :wake, w), WebPush.wake(w))

  def cancel(%{tenant_id: tid, reason: r} = c) when r in @cancel_reasons do
    case merge(relay(tid, :cancel, c), WebPush.cancel(c)) do
      {:ok, _} -> :ok
      other -> other
    end
  end

  defp relay(tid, what, args), do: send_through(tid, what, args)

  # One result for both ways: the counts added up; the relay's error (not set up, refused) only
  # when no phone was reached directly.
  defp merge(:ok, {:ok, d}), do: {:ok, d}
  defp merge({:ok, r}, {:ok, d}), do: {:ok, Map.merge(r, d, fn _, a, b -> a + b end)}
  defp merge(error, {:ok, %{sent: 0}}), do: error
  defp merge(_error, direct), do: direct

  def notify(%{tenant_id: tid} = n) do
    if notifications?(), do: send_through(tid, :notify, n), else: {:error, :off}
  end

  @doc "Checks a tenant's token with the gateway now (not paused by failures)."
  def test(tenant_id) do
    with {:ok, mod, config} <- setup(tenant_id), do: mod.test(config)
  end

  defp send_through(tid, what, args) do
    with {:ok, mod, config} <- setup(tid),
         true <- Breaker.allow?() || {:error, :paused} do
      result = apply(mod, what, [config, args])
      Breaker.record(result)
      result
    end
  end

  # `{:ok, adapter, config}`, or `{:error, :off | :no_token}` (none saved, or saved for another
  # gateway host: a changed address never receives it).
  defp setup(tid) do
    s = Core.platform_settings()
    p = Core.push_settings_of(tid)

    cond do
      adapter(s) == nil ->
        {:error, :off}

      p.push_token in [nil, ""] or p.push_token_host != PlatformSettings.push_host(s) ->
        {:error, :no_token}

      true ->
        {:ok, adapter(s), %{url: s.push_url, token: p.push_token}}
    end
  end

  defp adapter(%{push_provider: "gateway", push_url: url}) when is_binary(url),
    do: Application.get_env(:qpbx, :push_gateway, Gateway)

  defp adapter(_), do: nil
end

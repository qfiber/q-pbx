defmodule QPBX.Notify.Push.WebPush do
  @moduledoc """
  Wakes Meow phones through UnifiedPush (#28), straight from the server: each device of the
  extension with an address (`QPBX.Core.DevicePush`) gets the relay's own message, encrypted
  for that phone (WebPush, RFC 8291 `aes128gcm`, one record), posted to its push server
  (`QPBX.Integrations.request/3`: HTTPS, public addresses, time limits) with `Urgency: high` and
  `TTL: 30`. No VAPID: UnifiedPush servers (ntfy) take the message as it is; the phone drops
  anything that does not decrypt. The messages (Meow's `docs/mobile-architecture.md` 5.2):

      {v: "1", type: "call", callToken, callerNumber, callerName, sipDomain, extension, sentAt}
      {v: "1", type: "cancel", callToken, reason, sipDomain, extension, sentAt}

  `extension` is the device's own SIP login, which the app matches to its line. A push server
  that answers 404 or 410 has dropped the address (the phone has a new one to paste): it is
  removed from the device and logged.
  """
  require Logger
  alias QPBX.Core
  alias QPBX.Notify.Push.Fields

  @record_size 4096
  @limits [timeout: 3_000, connect_timeout: 2_000, max_redirects: 0, max_body: 8_000]
  @actor {:system, "unifiedpush"}

  @doc "Wakes the devices of `extension` (a number, or numbers joined by \", \"); counts like the relay's."
  def wake(%{tenant_id: tid} = w) do
    send_all(tid, w.extension, fn login ->
      %{
        type: "call",
        callToken: w.call_token,
        callerNumber: Fields.caller_number(w[:caller_number]),
        callerName: Fields.text(w[:caller_name], 128) || ""
      }
      |> with_account(tid, login)
    end)
  end

  @doc "Stops a wake-up on those devices: `reason` answered_elsewhere, caller_gone or timeout."
  def cancel(%{tenant_id: tid} = c) do
    send_all(tid, c.extension, fn login ->
      with_account(%{type: "cancel", callToken: c.call_token, reason: c.reason}, tid, login)
    end)
  end

  @doc "Whether a tenant has a phone that wakes this way."
  def any?(tid), do: Core.device_push_any?(tid)

  defp send_all(tid, extension, message) do
    results =
      for number <- String.split(to_string(extension), ", ", trim: true),
          t <- Core.device_push_targets(tid, number) do
        post(t, message.(t.login))
      end

    {:ok,
     %{
       sent: Enum.count(results, &(&1 == :sent)),
       failed: Enum.count(results, &(&1 == :failed)),
       removed: Enum.count(results, &(&1 == :removed))
     }}
  end

  defp with_account(m, tid, login) do
    Map.merge(m, %{
      v: "1",
      sipDomain: domain(tid),
      extension: Fields.extension(login),
      sentAt: Integer.to_string(System.os_time(:millisecond))
    })
  end

  defp domain(tid), do: Core.get_tenant!(tid).sip_domain

  defp post(t, message) do
    body = encrypt(Jason.encode!(message), t.p256dh, t.auth)

    headers = [
      {"content-encoding", "aes128gcm"},
      {"content-type", "application/octet-stream"},
      {"ttl", "30"},
      {"urgency", "high"}
    ]

    case QPBX.Integrations.request(:post, t.endpoint, [headers: headers, body: body] ++ @limits) do
      {:ok, %{status: s}} when s in 200..299 ->
        :sent

      {:ok, %{status: s}} when s in [404, 410] ->
        Logger.warning("unifiedpush: #{t.login}'s push address is gone (#{s}); removed")
        Core.device_push_gone(t.device_id, @actor)
        :removed

      other ->
        Logger.warning("unifiedpush: #{t.login} not woken: #{inspect(failure(other))}")
        :failed
    end
  end

  defp failure({:ok, %{status: s}}), do: {:status, s}
  defp failure(other), do: other

  @doc """
  RFC 8291 section 3 (RFC 8188, one record, no padding) for the phone's `p256dh` and `auth`
  (base64url). `sender` (`{public, private}`) and `salt` only for the RFC's test vector.
  """
  def encrypt(plaintext, p256dh, auth, sender \\ nil, salt \\ nil) do
    ua_public = Base.url_decode64!(p256dh, padding: false)
    auth = Base.url_decode64!(auth, padding: false)
    {as_public, as_private} = sender || :crypto.generate_key(:ecdh, :prime256v1)
    salt = salt || :crypto.strong_rand_bytes(16)
    ecdh = :crypto.compute_key(:ecdh, ua_public, as_private, :prime256v1)
    ikm = hmac(hmac(auth, ecdh), "WebPush: info" <> <<0>> <> ua_public <> as_public <> <<1>>)
    prk = hmac(salt, ikm)
    <<cek::binary-16, _::binary>> = hmac(prk, "Content-Encoding: aes128gcm" <> <<0, 1>>)
    <<nonce::binary-12, _::binary>> = hmac(prk, "Content-Encoding: nonce" <> <<0, 1>>)

    {sealed, tag} =
      :crypto.crypto_one_time_aead(:aes_128_gcm, cek, nonce, plaintext <> <<2>>, <<>>, true)

    salt <> <<@record_size::32, byte_size(as_public)>> <> as_public <> sealed <> tag
  end

  defp hmac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)
end

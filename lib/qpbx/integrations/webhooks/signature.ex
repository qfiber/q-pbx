defmodule QPBX.Integrations.Webhooks.Signature do
  @moduledoc """
  How deliveries are signed, and how a receiver checks them. Each request carries
  `x-qpbx-event-id`, `x-qpbx-timestamp` (Unix seconds) and
  `x-qpbx-signature: v1=<hex HMAC-SHA256 of "<timestamp>.<body>" with the endpoint's secret>`.
  A receiver recomputes it over the raw body, compares in constant time, and refuses old
  timestamps (5 minutes is a good limit) so a captured request cannot be replayed later.
  """

  alias QPBX.Integrations.OutboundHTTP

  # Of a receiver's answer, the first this many characters go in the attempt's log.
  @keep_response 2_000

  @doc """
  POSTs a JSON `body` to `url`, signed afresh with `secret` (its own timestamp), with `headers`
  besides: `{:ok, log}` when it answers 2xx, else `{:error, log}`. `log` is the attempt as
  deliveries keep it: `at`, `duration_ms`, `status`, the answer's start or the `error`.
  """
  @spec post(String.t(), String.t(), binary(), [{String.t(), String.t()}]) ::
          {:ok | :error, map()}
  def post(url, secret, body, headers) do
    ts = System.os_time(:second)
    started = System.monotonic_time(:millisecond)

    headers =
      [{"content-type", "application/json"} | headers] ++
        [
          {"x-qpbx-timestamp", Integer.to_string(ts)},
          {"x-qpbx-signature", sign(secret, ts, body)}
        ]

    result = OutboundHTTP.request(:post, url, headers: headers, body: body)
    log = entry(result, started)

    case result do
      {:ok, %{status: s}} when s in 200..299 -> {:ok, log}
      _ -> {:error, log}
    end
  end

  defp entry(result, started) do
    base = %{
      "at" => DateTime.utc_now(),
      "duration_ms" => System.monotonic_time(:millisecond) - started
    }

    case result do
      {:ok, %{status: s, body: b}} ->
        Map.merge(base, %{"status" => s, "response" => String.slice(utf8(b), 0, @keep_response)})

      {:error, reason} ->
        Map.merge(base, %{"status" => nil, "error" => error_text(reason)})
    end
  end

  defp utf8(b), do: if(String.valid?(b), do: b, else: "(binary response)")

  defp error_text({:blocked_address, ip}), do: "refused: #{ip} is an internal address"

  defp error_text({:connect, %{reason: r}}),
    do: "connection failed: #{inspect(r)}" |> String.slice(0, 300)

  defp error_text(reason), do: reason |> inspect() |> String.slice(0, 300)

  def sign(secret, timestamp, body),
    do:
      "v1=" <>
        Base.encode16(:crypto.mac(:hmac, :sha256, secret, "#{timestamp}.#{body}"), case: :lower)

  @doc "True when `signature` matches and `timestamp` is within `tolerance` seconds of `now`."
  def valid?(secret, signature, timestamp, body, now \\ System.os_time(:second), tolerance \\ 300) do
    with {ts, ""} <- Integer.parse(to_string(timestamp)),
         true <- abs(now - ts) <= tolerance do
      Plug.Crypto.secure_compare(sign(secret, ts, body), signature)
    else
      _ -> false
    end
  end

  @doc "A new secret (`whsec_` and 32 random bytes)."
  def new_secret, do: "whsec_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
end

defmodule QPBX.Notify.Push.Gateway do
  @moduledoc """
  The push gateway client (`QPBX.Notify.Push`): one URL, `POST` JSON with
  `Authorization: Bearer <token>`; the gateway holds the APNs and FCM keys and the phones'
  push tokens (each phone registers its SIP domain and extension with it).

  Requests (every one names the tenant's SIP domain, so one token can serve many tenants):

    * wake: `{extension, sipDomain, callToken, callerNumber, callerName?}`
    * cancel: `{extension, sipDomain, callToken, cancel}` (`answered_elsewhere`, `caller_gone`,
      `timeout`)
    * notification: `{extension, sipDomain, notification: {id, kind, title, body}}`

  Answer 202 `{sent, failed, removed}`. Values are filtered to what the gateway accepts
  (extension `[A-Za-z0-9._+*-]{1,64}`, call token `[A-Za-z0-9-]{8,64}`, caller number at most 64
  of `[A-Za-z0-9+*#._@:() -]`, names and texts without control characters). Through
  `QPBX.Integrations.request/3` (HTTPS, public addresses), 3 seconds at most, no redirects.
  """
  @behaviour QPBX.Notify.Push

  @limits [timeout: 3_000, connect_timeout: 2_000, max_redirects: 0, max_body: 64_000]

  @impl true
  def wake(config, w) do
    %{
      extension: extension(w.extension),
      sipDomain: w.domain,
      callToken: w.call_token,
      callerNumber: caller_number(w[:caller_number]),
      callerName: text(w[:caller_name], 128)
    }
    |> drop_nil([:callerName])
    |> post(config)
    |> counts()
  end

  @impl true
  def cancel(config, c) do
    case post(
           %{
             extension: extension(c.extension),
             sipDomain: c.domain,
             callToken: c.call_token,
             cancel: c.reason
           },
           config
         ) do
      {:ok, %{status: s}} when s in 200..299 -> :ok
      other -> counts(other)
    end
  end

  @impl true
  def notify(config, n) do
    %{
      extension: extension(n.extension),
      sipDomain: n.domain,
      notification: %{id: n.id, kind: n.kind, title: text(n.title, 120), body: text(n.body, 500)}
    }
    |> post(config)
    |> counts()
  end

  # The gateway checks the token before the body: an empty body answers 400 when the token
  # is good, and wakes nobody.
  @impl true
  def test(config) do
    case post(%{}, config) do
      {:ok, %{status: 400}} ->
        :ok

      {:ok, %{status: s}} when s in 200..299 ->
        :ok

      {:ok, %{status: 401}} ->
        {:error, "the gateway refused the token (wrong, disabled or revoked)"}

      {:ok, %{status: 404}} ->
        {:error, "nothing answers at that address (a wrong address, or push is off there)"}

      {:ok, %{status: 429}} ->
        {:error, "too many requests: the gateway asks to wait"}

      {:ok, %{status: s}} ->
        {:error, "the gateway answered #{s}"}

      {:error, :no_token} ->
        {:error, "no token is saved"}

      {:error, reason} ->
        {:error, "no answer: #{inspect(reason)}"}
    end
  end

  defp post(_body, %{token: t}) when t in [nil, ""], do: {:error, :no_token}

  defp post(body, %{url: url, token: token}) do
    QPBX.Integrations.request(
      :post,
      url,
      [
        headers: [{"authorization", "Bearer " <> token}, {"content-type", "application/json"}],
        body: Jason.encode!(body)
      ] ++ @limits
    )
  end

  defp counts({:ok, %{status: s, body: body}}) when s in 200..299 do
    case Jason.decode(body) do
      {:ok, %{} = m} ->
        {:ok, %{sent: m["sent"] || 0, failed: m["failed"] || 0, removed: m["removed"] || 0}}

      _ ->
        {:ok, %{sent: 0, failed: 0, removed: 0}}
    end
  end

  defp counts({:ok, %{status: s}}), do: {:error, {:status, s}}
  defp counts({:error, _} = e), do: e

  defp drop_nil(map, keys),
    do: Enum.reduce(keys, map, &if(map[&1] in [nil, ""], do: Map.delete(&2, &1), else: &2))

  defp extension(e),
    do: e |> to_string() |> String.replace(~r/[^A-Za-z0-9._+*-]/, "") |> String.slice(0, 64)

  defp caller_number(nil), do: ""

  defp caller_number(n),
    do: n |> to_string() |> String.replace(~r/[^A-Za-z0-9+*#._@:() -]/, "") |> String.slice(0, 64)

  defp text(nil, _), do: nil

  defp text(t, max),
    do: t |> to_string() |> String.replace(~r/[\x00-\x1f\x7f]/u, " ") |> String.slice(0, max)
end

defmodule QPBX.Directory.Client do
  @moduledoc "A JSON request between a cell and its directory, either way, with the asking side's certificate."
  alias QPBX.Core

  # As `QPBX.Integrations.OutboundHTTP`.
  @max_body 1_000_000

  @doc """
  The answer (a map), `{:error, {status, error}}` for another status with its `error`, or a text.
  Verified like every connection the app opens; `identity`: `cert` and `key`, or none. `opts`:
  `connect_timeout`, `receive_timeout`, `request_timeout` and `max_body` over the usual ones.
  """
  @spec post(String.t(), String.t(), map(), keyword(), keyword()) ::
          {:ok, map()} | {:error, String.t() | {pos_integer(), term()}}
  def post(address, path, body, identity, opts \\ []) do
    ca = Application.get_env(:qpbx, QPBX.Directory, [])[:ca_file]
    tls = Core.TLS.client_opts(URI.parse(address).host, ca) ++ identity
    max = opts[:max_body] || @max_body

    [
      url: address <> path,
      json: body,
      # A pool kept open would go on with the certificate it connected with.
      headers: [connection: "close"],
      into: &collect(&1, &2, max),
      retry: false,
      redirect: false,
      receive_timeout: opts[:receive_timeout] || 10_000,
      request_timeout: opts[:request_timeout] || 15_000,
      connect_options: [timeout: opts[:connect_timeout] || 5_000, transport_opts: tls]
    ]
    |> Req.post()
    |> answer(max)
  end

  defp answer({:ok, %{body: :too_large}}, max),
    do: {:error, "the answer is larger than #{size(max)}"}

  defp answer({:ok, %{status: 200, body: %{} = reply}}, _), do: {:ok, reply}
  defp answer({:ok, %{status: status, body: %{"error" => e}}}, _), do: {:error, {status, e}}
  defp answer({:ok, %{status: status}}, _), do: {:error, {status, nil}}
  defp answer({:error, e}, _), do: {:error, e |> Exception.message() |> String.slice(0, 300)}

  defp size(bytes) when bytes < 1_000_000, do: "#{div(bytes, 1_000)} KB"
  defp size(bytes), do: "#{div(bytes, 1_000_000)} MB"

  defp collect({:data, data}, {request, response}, max) do
    if byte_size(response.body) + byte_size(data) > max,
      do: {:halt, {request, %{response | body: :too_large}}},
      else: {:cont, {request, update_in(response.body, &(&1 <> data))}}
  end
end

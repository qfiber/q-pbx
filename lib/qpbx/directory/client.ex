defmodule QPBX.Directory.Client do
  @moduledoc "A JSON request between a cell and its directory, either way, with the asking side's certificate."
  alias QPBX.Core

  # As `QPBX.Integrations.OutboundHTTP`.
  @max_body 1_000_000
  # To an address that is not the last one left to try.
  @quick_connect 2_000
  # A directory has two servers at most; a name's further addresses are not asked.
  @addresses 2

  @doc """
  The answer (a map), `{:error, {status, error}}` for another status with its `error`, or a text.
  Verified like every connection the app opens; `identity`: `cert` and `key`, or none. `opts`:
  `connect_timeout`, `receive_timeout`, `request_timeout` and `max_body` over the usual ones; `share: false`: an address that
  connects has all of the time.

  A name with two addresses (a directory with a standby; more are left out) is asked at the one that answered last, then
  at the other: when one does not answer in its part of `request_timeout`, or with a 5xx. So a request may arrive twice, as
  when its answer is lost.
  """
  @spec post(String.t(), String.t(), map(), keyword(), keyword()) ::
          {:ok, map()} | {:error, String.t() | {pos_integer(), term()}}
  def post(address, path, body, identity, opts \\ []) do
    ca = Application.get_env(:qpbx, QPBX.Directory, [])[:ca_file]
    uri = URI.parse(address <> path)
    tls = Core.TLS.client_opts(uri.host, ca) ++ identity
    max = opts[:max_body] || @max_body

    request = [
      json: body,
      # A pool kept open would go on with the certificate it connected with.
      headers: [connection: "close"],
      into: &collect(&1, &2, max),
      retry: false,
      redirect: false
    ]

    timeouts = {
      opts[:connect_timeout] || 5_000,
      opts[:receive_timeout] || 10_000,
      now() + (opts[:request_timeout] || 15_000),
      Keyword.get(opts, :share, true)
    }

    case addresses(uri.host) do
      {:ok, ips} -> ask(ips, uri, request, tls, timeouts, max)
      {:error, reason} -> answer({:error, %Req.TransportError{reason: reason}}, max)
    end
  end

  # IPv4 only, as Mint does by itself.
  defp addresses(host) do
    with {:ok, ips} <- host |> String.to_charlist() |> :inet.getaddrs(:inet) do
      last = :persistent_term.get({__MODULE__, host}, nil)
      {:ok, ips |> Enum.uniq() |> Enum.sort_by(&(&1 != last)) |> Enum.take(@addresses)}
    end
  end

  defp ask([ip | others], uri, request, tls, {connect, receive, deadline, share} = timeouts, max) do
    # The rest of the time is shared with the addresses still to try.
    left = max(div(deadline - now(), if(share, do: length(others) + 1, else: 1)), 1)
    # One of two values: Req keeps a connection pool for each.
    connect = if others == [], do: connect, else: min(connect, @quick_connect)

    result =
      Req.post(
        [
          url: %{uri | host: ip |> :inet.ntoa() |> to_string()},
          receive_timeout: min(receive, left),
          request_timeout: left,
          connect_options: [timeout: connect, hostname: uri.host, transport_opts: tls]
        ] ++ request
      )

    if answered?(result), do: :persistent_term.put({__MODULE__, uri.host}, ip)

    if answered?(result) or others == [],
      do: answer(result, max),
      else: ask(others, uri, request, tls, timeouts, max)
  end

  defp answered?({:ok, %{status: status}}), do: status < 500
  defp answered?({:error, _}), do: false

  defp now, do: System.monotonic_time(:millisecond)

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

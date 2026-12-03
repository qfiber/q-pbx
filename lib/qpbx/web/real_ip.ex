defmodule QPBX.Web.RealIP do
  @moduledoc """
  Sets `conn.remote_ip` to the client's address. nginx overwrites `X-Real-IP` with the
  client address (after resolving a trusted CDN's header), and the app listens on localhost
  only, so the header is trusted only when the request comes from a loopback address.
  """
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{remote_ip: peer} = conn, _opts),
    do: %{conn | remote_ip: client_ip(peer, conn.req_headers)}

  @doc """
  The client's address from the peer's and the request headers (`[{name, value}]`, lower-case
  names): `X-Real-IP` when the peer is loopback (nginx), else the peer. Also for live sockets
  (their `:peer_data` and `:x_headers` connect info).
  """
  def client_ip(peer, headers) do
    with true <- loopback?(peer),
         [value] <- for({"x-real-ip", v} <- headers, do: v),
         {:ok, ip} <- :inet.parse_strict_address(String.to_charlist(String.trim(value))) do
      ip
    else
      _ -> peer
    end
  end

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback?(_), do: false
end

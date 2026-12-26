defmodule QPBX.DirectoryNginx do
  @moduledoc """
  The nginx in front of a directory, for tests where one installation is both the directory and a
  cell: ends TLS, checks the client's certificate (the listener does) and passes it on.
  """
  use Boundary, top_level?: true, check: [in: false, out: false]
  @behaviour Plug
  import ExUnit.Callbacks
  alias QPBX.Directory
  alias QPBX.Web.Endpoint

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _) do
    conn = Plug.Conn.delete_req_header(conn, "x-cell-certificate")

    conn =
      case Plug.Conn.get_peer_data(conn).ssl_cert do
        nil -> conn
        der -> Plug.Conn.put_req_header(conn, "x-cell-certificate", escaped(der))
      end

    Endpoint.call(conn, Endpoint.init([]))
  end

  @doc "As `$ssl_client_escaped_cert`."
  def escaped(der, type \\ :Certificate) do
    [{type, der, :not_encrypted}]
    |> :public_key.pem_encode()
    |> URI.encode(&URI.char_unreserved?/1)
  end

  @doc "Makes this installation a directory, and no longer a cell, until the test ends."
  def setup_directory do
    old = Application.get_env(:qpbx, Directory)

    on_exit(fn ->
      Application.put_env(:qpbx, Directory, old || [])
      :persistent_term.erase({Directory.Reservations, :member})
      :persistent_term.erase({Directory.Nginx, :left})
    end)

    Application.put_env(:qpbx, Directory, enabled: true)
  end

  @doc "Starts it, or another HTTPS server (`QPBX.HttpsReceiver`), in the directory's place: its address."
  def start do
    start(__MODULE__,
      verify: :verify_peer,
      fail_if_no_peer_cert: false,
      cacerts: [Directory.Authority.get().certificate]
    )
  end

  def start(plug, tls \\ []) do
    url = QPBX.HttpsReceiver.start(plug, tls)
    ca = Application.get_env(:qpbx, QPBX.Integrations)[:ca_file]
    Application.put_env(:qpbx, Directory, enabled: true, ca_file: ca)
    url
  end

  @doc "An address nobody listens on."
  def closed do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    "https://127.0.0.1:#{port}"
  end
end

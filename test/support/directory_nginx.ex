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

  defmodule Elsewhere do
    @moduledoc false
    @behaviour Plug
    import Plug.Conn

    @impl true
    def init(opts), do: opts

    @impl true
    def call(conn, {test, version, part}) do
      {:ok, body, conn} = read_body(conn)
      body = Jason.decode!(body)

      case conn.request_path do
        "/directory/heartbeat" ->
          send(test, {:heartbeat, body})
          answer(conn, version |> fields() |> Map.put(:time, "now"))

        "/directory/reseller" ->
          send(test, {:asked_reseller, body["id"], body["part"]})

          case Application.fetch_env!(:qpbx, __MODULE__).(body["id"], body["part"]) do
            %{} = reply -> answer(conn, reply)
            status -> send_resp(conn, status, "{}")
          end

        "/directory/shares" ->
          send(test, {:shares, body["shares"]})
          shares(conn, version, body["shares"])

        "/directory/pass" ->
          answer(conn, part.(nil))

        "/directory/settings" ->
          send(test, {:asked, body["part"]})
          answer(conn, part.(body["part"]))

        "/directory/index/" <> _ ->
          answer(conn, %{taken: [], new: []})
      end
    end

    defp fields(%{} = version), do: version |> Map.delete(:shares) |> given()
    defp fields(version), do: given(%{settings: version})
    defp given(fields), do: Map.reject(fields, fn {_, v} -> v == nil end)

    # `version`: a map with a `shares` function, or an older directory.
    defp shares(conn, %{shares: shares}, asked), do: answer(conn, %{shares: shares.(asked)})
    defp shares(conn, _version, _asked), do: send_resp(conn, 404, "{}")

    defp answer(conn, reply) do
      conn |> put_resp_content_type("application/json") |> send_resp(200, Jason.encode!(reply))
    end
  end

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
      :persistent_term.erase({Directory.Settings, :taken})
      Directory.Settings.changing()
    end)

    Directory.Settings.changing()

    Application.put_env(:qpbx, Directory, enabled: true)
    for child <- Directory.children(), do: start_supervised!(child)
    :ok
  end

  @doc "What `make` makes here, as from before this installation became a directory, which makes no company or number."
  def older(make) do
    config = Application.get_env(:qpbx, Directory)
    cell()
    made = make.()
    Application.put_env(:qpbx, Directory, config)
    made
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

  @doc """
  From here on this installation is a cell only, of a directory elsewhere whose settings are `content`
  (as `content/0` gives them): each request for them is sent to the test as `{:asked, part}`.
  """
  def cell_of(content, parts \\ 1) do
    json = Jason.encode!(content)
    version = :sha256 |> :crypto.hash(json) |> Base.encode16(case: :lower)
    size = div(byte_size(json) - 1, parts) + 1

    cell_at(version, fn n ->
      from = n * size
      part = binary_part(json, from, min(size, byte_size(json) - from))
      %{version: version, parts: parts, part: Base.encode64(part)}
    end)

    version
  end

  @doc """
  The same with any `version` in the heartbeat's answer (nil: an older directory; a map: the
  answer's fields) and `part`, its answer for each.
  """
  def cell_at(version, part) do
    address = start({Elsewhere, {self(), version, part}})
    QPBX.Repo.update_all(Directory.Membership, set: [address: address])
    cell()
  end

  @doc "What the directory elsewhere answers for a reseller's id and part: a map, or an error's status."
  def reseller_parts(answer) do
    Application.put_env(:qpbx, Elsewhere, answer)
    on_exit(fn -> Application.delete_env(:qpbx, Elsewhere) end)
  end

  @doc "`cell_of/2` and a heartbeat: the membership after it."
  def copy(content) do
    cell_of(content)
    Directory.Membership.beat()
    Directory.membership()
  end

  @doc "From here on this installation is no directory any more."
  def cell do
    config = Application.get_env(:qpbx, Directory)
    Application.put_env(:qpbx, Directory, Keyword.put(config, :enabled, false))
  end

  @doc "The settings of this installation as its cells get them."
  def content do
    Directory.Settings.changing()
    {:ok, %{parts: 1, part: part}} = Directory.settings_part(0)
    part |> Base.decode64!() |> Jason.decode!()
  end

  @doc "This installation joins itself, as the cell `here`."
  def join do
    actor = {:system, "test"}
    cell = %{name: "here", address: "https://here.example.test"}
    {:ok, _, token} = Directory.invite_cell(cell, actor)
    {:ok, _} = Directory.join(start(), token, actor)
    :ok
  end

  @doc "An address nobody listens on."
  def closed do
    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    "https://127.0.0.1:#{port}"
  end
end

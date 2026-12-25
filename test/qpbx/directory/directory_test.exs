defmodule QPBX.DirectoryTest do
  # One installation plays both parts: the directory behind a stand-in for its nginx, and the cell.
  use QPBX.Web.ConnCase, async: false
  import Ecto.Query
  import ExUnit.CaptureIO
  alias QPBX.Core.AuditLog
  alias QPBX.Directory
  alias QPBX.Directory.{Authority, Cell, Heartbeat, Membership, X509}
  alias QPBX.Repo
  alias QPBX.Web.Endpoint

  @actor {:system, "t"}

  defmodule Nginx do
    @moduledoc false
    # Ends TLS, checks the client's certificate (the listener does), passes it on.
    @behaviour Plug
    def init(opts), do: opts

    def call(conn, _) do
      conn = Plug.Conn.delete_req_header(conn, "x-cell-certificate")

      conn =
        case Plug.Conn.get_peer_data(conn).ssl_cert do
          nil -> conn
          der -> Plug.Conn.put_req_header(conn, "x-cell-certificate", escaped(der))
        end

      Endpoint.call(conn, Endpoint.init([]))
    end

    # As `$ssl_client_escaped_cert`.
    def escaped(der, type \\ :Certificate) do
      [{type, der, :not_encrypted}]
      |> :public_key.pem_encode()
      |> URI.encode(&URI.char_unreserved?/1)
    end
  end

  setup do
    old = Application.get_env(:qpbx, Directory)
    on_exit(fn -> Application.put_env(:qpbx, Directory, old || []) end)
    Application.put_env(:qpbx, Directory, enabled: true)
  end

  defp invite(name \\ "cell-1") do
    {:ok, cell, token} =
      Directory.invite_cell(%{name: name, address: "https://#{name}.example.test/"}, @actor)

    {cell, token}
  end

  defp trust(url) do
    ca = Application.get_env(:qpbx, QPBX.Integrations)[:ca_file]
    Application.put_env(:qpbx, Directory, enabled: true, ca_file: ca)
    url
  end

  defp nginx do
    trust(
      QPBX.HttpsReceiver.start(Nginx,
        verify: :verify_peer,
        fail_if_no_peer_cert: false,
        cacerts: [Authority.get().certificate]
      )
    )
  end

  defp joined_cell do
    {cell, token} = invite()
    key = X509.new_key()
    {:ok, certificate, _} = Directory.accept_cell(token, X509.request(key))
    {cell, certificate}
  end

  defp beat_from(peer, certificate) do
    build_conn()
    |> Plug.Test.put_peer_data(%{address: peer, port: 1, ssl_cert: nil})
    |> put_req_header("x-cell-certificate", certificate)
    # The client's address as nginx names it, or as a caller claims it.
    |> put_req_header("x-real-ip", "127.0.0.1")
    |> post("/directory/heartbeat")
  end

  defp audit(action), do: Repo.one(from a in AuditLog, where: a.action == ^action)

  test "a cell joins over TLS, its certificate carries its heartbeat, and removed it is refused" do
    url = nginx()
    {cell, token} = invite()
    assert cell.address == "https://cell-1.example.test"

    assert {:ok, %Membership{} = m} = Membership.join(url, token, @actor)
    assert X509.issued?(m.certificate, m.authority, m.private_key)
    refute X509.issued?(m.certificate, m.authority, X509.new_key())
    refute X509.issued?(m.certificate, X509.authority(X509.new_key()), m.private_key)

    [joined] = Directory.list_cells()
    assert joined.fingerprint == X509.fingerprint(m.certificate)
    assert joined.joined_at && joined.token_hash == nil && joined.last_seen_at == nil

    assert Membership.beat() == :ok
    assert %{last_success_at: %DateTime{}, last_error: nil} = Directory.membership()
    assert [%{last_seen_at: %DateTime{}}] = Directory.list_cells()

    assert {:ok, _} = Directory.remove_cell("cell-1", @actor)
    assert Membership.beat() == :ok
    assert %{last_success_at: %DateTime{}, last_error: error} = Directory.membership()
    assert error =~ "refused by the directory"

    assert audit("directory.cell_invited").target_label == "cell-1"
    assert audit("directory.cell_joined").changes["fingerprint"] == joined.fingerprint
    assert audit("directory.cell_removed").target_label == "cell-1"
    assert audit("directory.joined").changes == %{"address" => url}
  end

  test "private keys are encrypted in the database, the token only a hash" do
    {_, token} = invite()
    url = nginx()
    {:ok, m} = Membership.join(url, token, @actor)

    for {table, key} <- [
          {"directory_membership", m.private_key},
          {"directory_authority", Authority.get().private_key}
        ] do
      stored = Repo.one(from t in table, select: t.private_key)
      assert byte_size(stored) > byte_size(key)
      assert :binary.match(stored, key) == :nomatch
    end

    {cell, token} = invite("cell-2")
    [_, secret] = String.split(token, ".", parts: 2)
    assert Repo.get(Cell, cell.id).token_hash == :crypto.hash(:sha256, secret)
  end

  test "the command for nginx prints the authority's certificate, the same each time, and no key" do
    print = fn -> capture_io(&QPBX.Release.directory_authority/0) end
    pem = print.()
    assert [{:Certificate, der, :not_encrypted}] = :public_key.pem_decode(pem)
    assert der == Authority.get().certificate
    refute pem =~ "KEY"
    assert print.() == pem
  end

  test "a token works once, for a day, and only whole" do
    {cell, token} = invite()
    request = X509.request(X509.new_key())

    for bad <- [nil, 1, "", "x", cell.id, cell.id <> ".", cell.id <> ".wrong", "x." <> token],
        do: assert({:error, :invalid_token} = Directory.accept_cell(bad, request))

    # A request that is refused leaves the token usable.
    assert {:error, :invalid_request} = Directory.accept_cell(token, "not a request")
    assert {:ok, _, _} = Directory.accept_cell(token, request)
    assert {:error, :invalid_token} = Directory.accept_cell(token, request)

    {cell, token} = invite("cell-2")
    assert_in_delta DateTime.diff(cell.token_expires_at, DateTime.utc_now()), 86_400, 5
    past = DateTime.add(DateTime.utc_now(:second), -1)
    Repo.update_all(from(c in Cell, where: c.id == ^cell.id), set: [token_expires_at: past])
    assert {:error, :invalid_token} = Directory.accept_cell(token, request)
  end

  test "a request must be signed with the key it asks a certificate for" do
    [mine, other] = [X509.new_key(), X509.new_key()]
    assert {:ok, point} = X509.requested_key(X509.request(mine))

    {:CertificationRequest, info, alg, _} =
      :public_key.der_decode(:CertificationRequest, X509.request(mine))

    {_, _, _, signature} = :public_key.der_decode(:CertificationRequest, X509.request(other))

    forged =
      :public_key.der_encode(
        :CertificationRequest,
        {:CertificationRequest, info, alg, signature}
      )

    assert X509.requested_key(forged) == {:error, :invalid_request}
    assert byte_size(point) == 65
  end

  test "names and addresses are checked" do
    {_, _} = invite()

    for {name, address} <- [
          {"cell-1", "https://a.test"},
          {"Bad name", "https://a.test"},
          {"a", "http://a.test"},
          {"a", "https://a.test/path"},
          {"a", "https://u:p@a.test"},
          {"a", nil}
        ],
        do:
          assert(
            {:error, %Ecto.Changeset{}} =
              Directory.invite_cell(%{name: name, address: address}, @actor)
          )

    assert {:error, :not_found} = Directory.remove_cell("nobody", @actor)
  end

  test "the certificate counts only from this server's nginx, whatever the caller claims" do
    {_, der} = joined_cell()
    certificate = Nginx.escaped(der)
    assert %{"time" => time} = beat_from({127, 0, 0, 1}, certificate) |> json_response(200)
    assert {:ok, _, 0} = DateTime.from_iso8601(time)

    for peer <- [{203, 0, 113, 9}, {10, 0, 0, 2}, {0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 1}],
        do: assert(beat_from(peer, certificate).status == 401)

    assert post(build_conn(), "/directory/heartbeat").status == 401

    {:ok, _} = Directory.remove_cell("cell-1", @actor)
    assert beat_from({127, 0, 0, 1}, certificate).status == 401
  end

  test "a certificate that cannot be read, or that another authority signed, is refused" do
    {cell, der} = joined_cell()
    certificate = Nginx.escaped(der)

    for bad <- [
          "",
          "%",
          "%zz",
          "%FF%00",
          "x",
          X509.fingerprint(der),
          binary_part(certificate, 0, 300),
          certificate <> certificate,
          certificate <> String.duplicate("%20", 3_000),
          Nginx.escaped(binary_part(der, 0, 100)),
          Nginx.escaped(der <> <<0>>),
          Nginx.escaped("junk"),
          Nginx.escaped(der, :CertificationRequest)
        ],
        do: assert(beat_from({127, 0, 0, 1}, bad).status == 401)

    # Even one whose fingerprint were known.
    other = X509.new_key()
    {:ok, public} = X509.requested_key(X509.request(other))
    forged = X509.issue("cell-1", public, other)

    Repo.update_all(from(c in Cell, where: c.id == ^cell.id),
      set: [fingerprint: X509.fingerprint(forged)]
    )

    assert beat_from({127, 0, 0, 1}, Nginx.escaped(forged)).status == 401
  end

  test "a certificate is valid from the day before" do
    {_, der} = joined_cell()
    tbs = der |> :public_key.pkix_decode_cert(:otp) |> elem(1)
    {:Validity, {:utcTime, from}, _} = elem(tbs, 5)
    assert to_string(from) =~ ~r/\A\d{6}000000Z\z/
    <<y::binary-2, m::binary-2, d::binary-2, _::binary>> = to_string(from)
    assert Date.diff(Date.utc_today(), Date.from_iso8601!("20#{y}-#{m}-#{d}")) == 1
  end

  @tag :capture_log
  test "without a leader the cell joins all the same" do
    url = nginx()
    {_, token} = invite()
    :ok = Supervisor.terminate_child(QPBX.Supervisor, QPBX.Core.Leader)
    on_exit(fn -> Supervisor.restart_child(QPBX.Supervisor, QPBX.Core.Leader) end)
    assert {:ok, %Membership{address: ^url}} = Directory.join(url, token, @actor)
    # What the next leader does.
    assert {:ok, pid} = Heartbeat.start_link([])
    GenServer.stop(pid)
  end

  test "an answer over 1 MB is not read" do
    body = Jason.encode!(%{time: String.duplicate("x", 1_000_000)})

    url =
      trust(QPBX.HttpsReceiver.start(fn _conn, _body -> {200, body} end))

    assert {:error, error} = Membership.join(url, "x.y", @actor)
    assert error =~ "larger than 1 MB"
  end

  test "joining over HTTP: refusals" do
    join = fn params -> post(build_conn(), "/directory/join", params) end
    assert join.(%{}).status == 401
    assert join.(%{token: %{a: 1}, request: %{a: 1}}).status == 401
    {_, token} = invite()
    assert join.(%{token: token, request: "%"}).status == 422
    assert join.(%{token: token, request: Base.encode64("x")}).status == 422
  end

  test "a directory that is down leaves an error, and the last success stays" do
    url = nginx()
    {_, token} = invite()
    {:ok, _} = Membership.join(url, token, @actor)
    Membership.beat()

    {:ok, socket} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    Repo.update_all(Membership, set: [address: "https://127.0.0.1:#{port}"])

    pid = start_supervised!(Heartbeat)
    send(pid, :beat)
    :sys.get_state(pid)
    m = Directory.membership()
    assert m.last_success_at && m.last_error_at && m.last_error =~ "refused"
    assert capture_io(&QPBX.Release.directory_status/0) =~ m.last_error

    assert {:error, _} = Membership.join("https://127.0.0.1:#{port}", "x.y", @actor)
    assert {:error, _} = Membership.join("http://directory.example.test", "x.y", @actor)
    assert Directory.membership().certificate == m.certificate
  end

  test "a directory that never answers does not hold up the heartbeat's end" do
    me = self()

    url =
      trust(
        QPBX.HttpsReceiver.start(fn _conn, _body ->
          send(me, {:asked, self()})
          receive(do: (:answer -> {200, "{}"}))
        end)
      )

    key = X509.new_key()
    {:ok, public} = X509.requested_key(X509.request(key))

    Repo.insert!(%Membership{
      id: true,
      address: url,
      private_key: key,
      certificate: X509.issue("cell-1", public, key),
      authority: X509.authority(key)
    })

    send(start_supervised!(Heartbeat), :beat)
    assert_receive {:asked, server}, 5_000
    {micros, :ok} = :timer.tc(fn -> stop_supervised(Heartbeat) end)
    assert micros < 1_000_000
    send(server, :answer)
  end

  test "an installation without any of this has no process, no routes and makes no cells" do
    Application.put_env(:qpbx, Directory, [])
    refute Directory.enabled?()
    assert Heartbeat.start_link([]) == :ignore
    assert Membership.beat() == :ok

    unknown = post(build_conn(), "/no-such")

    for path <- ["/directory/join", "/directory/heartbeat"] do
      conn = post(build_conn(), path)
      assert {conn.status, conn.resp_body} == {404, unknown.resp_body}
    end

    out =
      capture_io(fn ->
        assert {:error, _} = QPBX.Release.directory_invite("cell-1", "https://a.test")
        assert {:error, _} = QPBX.Release.directory_cells()
        assert {:error, _} = QPBX.Release.directory_remove("cell-1")
        QPBX.Release.directory_status()
      end)

    assert out =~ "this installation is not the directory"
    assert out =~ "in no directory"
    assert Directory.list_cells() == []
    refute Repo.exists?(Authority)
  end

  @tag :capture_log
  test "the release commands: invite, list, join, remove" do
    url = nginx()

    token =
      capture_io(fn -> QPBX.Release.directory_invite("cell-1", "https://a.test") end)
      |> String.trim()

    assert capture_io(&QPBX.Release.directory_cells/0) =~ ~r/cell-1\thttps:\/\/a.test\tinvited/

    # The test's leader has no heartbeat among its children: the join stands all the same.
    leader = :global.whereis_name(QPBX.Core.Leader)
    join = fn input -> capture_io(input, fn -> QPBX.Release.directory_join(url) end) end
    assert join.("") =~ "error: no token given"
    assert join.(token <> "\n") =~ "joined #{url}\n"
    assert join.(token <> "\n") =~ ~r/error: refused.*Remove the cell .* invite it again/
    assert :global.whereis_name(QPBX.Core.Leader) == leader
    assert capture_io(&QPBX.Release.directory_cells/0) =~ "joined 2"
    assert capture_io(&QPBX.Release.directory_status/0) =~ url
    assert capture_io(fn -> QPBX.Release.directory_remove("cell-1") end) == "removed cell-1\n"
    assert capture_io(fn -> QPBX.Release.directory_remove("cell-1") end) =~ "error: no cell"
    assert capture_io(fn -> QPBX.Release.directory_invite("X Y", "a") end) =~ "error: "
  end
end

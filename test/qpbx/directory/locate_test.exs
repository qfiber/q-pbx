defmodule QPBX.Directory.LocateTest do
  @moduledoc "Which cell a request is for, as the directory's nginx asks, and what the two nginx get."
  use QPBX.Web.ConnCase, async: false
  import ExUnit.CaptureIO
  alias QPBX.Directory
  alias QPBX.Directory.{Authority, Membership, Nginx, X509}
  alias QPBX.DirectoryNginx

  @actor {:system, "t"}
  @mac "000b82aabbcc"
  @org "7d9f1c1e-6f0c-4b7e-9a59-0d6a4c1f2b3d"

  setup do
    DirectoryNginx.setup_directory()
    {:ok, a: cell("cell-a"), b: cell("cell-b", ":8443")}
  end

  defp cell(name, port \\ "") do
    attrs = %{name: name, address: "https://#{name}.example.test#{port}"}
    {:ok, cell, _} = Directory.invite_cell(attrs, @actor)
    cell
  end

  defp has(cell, kind, value, organization \\ nil) do
    entry = %{"kind" => kind, "value" => value, "organization" => organization}
    {:ok, %{taken: []}} = Directory.reserve_names(cell, [entry], 1)
  end

  defp hash(key), do: :sha256 |> :crypto.hash(key) |> Base.encode16(case: :lower)

  defp ask(uri, headers, client \\ nil) do
    conn = put_req_header(build_conn(), "x-original-uri", uri)
    conn = if client, do: put_req_header(conn, "x-real-ip", client), else: conn

    headers
    |> Enum.reduce(conn, fn {k, v}, conn -> put_req_header(conn, k, v) end)
    |> get("/internal/directory/cell")
  end

  defp located(uri, headers \\ []) do
    conn = ask(uri, headers)
    assert {conn.status, conn.resp_body} == {200, ""}
    List.first(get_resp_header(conn, "x-qpbx-cell"))
  end

  defp bearer(key, more \\ []), do: [{"authorization", "Bearer " <> key} | more]

  defp socket(key) do
    encoded = Base.encode64(key, padding: false)
    [{"sec-websocket-protocol", "phoenix, base64url.bearer.phx." <> encoded}]
  end

  test "an API key's cell, for the API, MCP and the event stream", %{a: a, b: b} do
    has(a, "api_key", hash("qpbx_a"))
    has(b, "api_key", hash("qpbx_b"))

    for uri <- ["/v1/me", "/v1/calls?from=1&x=/prov/", "/mcp", "//v1//me/", "/%761/me"] do
      assert located(uri, bearer("qpbx_a")) == "cell-a.example.test"
      assert located(uri, bearer(" qpbx_b ")) == "cell-b.example.test:8443"
      assert located(uri, bearer("qpbx_c")) == nil
      assert located(uri) == nil
      assert located(uri, [{"authorization", "Basic cXBieF9h"}]) == nil
    end

    assert located("/v1/socket/websocket?vsn=2.0.0", socket("qpbx_a")) == "cell-a.example.test"
    assert located("/v1/socket/websocket", socket("qpbx_c")) == nil
    assert located("/v1/socket/websocket", bearer("qpbx_a")) == nil
    bad = [{"sec-websocket-protocol", "phoenix, base64url.bearer.phx.%%"}]
    assert located("/v1/socket/websocket", bad) == nil
    assert located("/v1/me", socket("qpbx_a")) == nil
    # An API key is no SCIM token.
    assert located("/scim/v2/Users", bearer("qpbx_a")) == nil
  end

  test "a SCIM token's cell", %{b: b} do
    has(b, "scim_token", hash("scim_b"))
    assert located("/scim/v2/Users?startIndex=1", bearer("scim_b")) == "cell-b.example.test:8443"
    assert located("/v1/me", bearer("scim_b")) == nil
    assert located("/scim/Users", bearer("scim_b")) == nil
  end

  test "X-Tenant leads a known key to the cell of that organization only", %{a: a, b: b} do
    has(a, "api_key", hash("qpbx_a"))
    has(b, "slug", "theirs", @org)
    to = fn key, org -> located("/v1/me", bearer(key, [{"x-tenant", org}])) end

    assert to.("qpbx_a", @org) == "cell-b.example.test:8443"
    assert to.("qpbx_a", String.upcase(@org)) == "cell-b.example.test:8443"
    assert to.("qpbx_a", Ecto.UUID.generate()) == "cell-a.example.test"
    assert to.("qpbx_a", "' or 1=1") == "cell-a.example.test"
    assert to.("qpbx_c", @org) == nil

    # The key's own cell has something of it, though no slug: another's claim changes nothing.
    claimed = Ecto.UUID.generate()
    has(a, "number", "+12025550123", claimed)
    has(b, "slug", "claimed-too", claimed)
    assert to.("qpbx_a", claimed) == "cell-a.example.test"

    # Two cells say it is theirs: no key goes to another cell for that, nor once one is removed.
    has(cell("cell-c"), "slug", "claimed", @org)
    assert to.("qpbx_a", @org) == "cell-a.example.test"
    {:ok, _} = Directory.remove_cell("cell-b", @actor)
    assert to.("qpbx_a", @org) == "cell-a.example.test"
  end

  test "a phone's files and phonebook lead to the cell of its MAC", %{a: a} do
    has(a, "mac", @mac)
    yealink = [{"user-agent", "Yealink SIP-T46U 108.86.0.45 #{@mac}"}]

    for {uri, headers} <- [
          {"/prov/cfg#{@mac}.xml", []},
          {"/prov/cfg#{String.upcase(@mac)}.xml?x=1", []},
          {"/prov/%63fg#{@mac}.xml", []},
          {"/prov//#{@mac}.cfg", yealink},
          {"/prov/#{@mac}.cfg", []},
          {"/prov/pb/#{@mac}/phonebook.xml", []},
          {"/prov/pb/#{String.upcase(@mac)}/yealink.xml", []}
        ],
        do: assert(located(uri, headers) == "cell-a.example.test", uri)

    for uri <- [
          "/prov/cfg000b82000000.xml",
          "/prov/000000000000.cfg",
          "/prov/logo.png",
          "/prov/pb/#{@mac}",
          "/prov/pb/x%00%FF/phonebook.xml",
          "/prov/pb/#{@mac}%0A/phonebook.xml",
          "/prov/pb%2F#{@mac}%2Fphonebook.xml"
        ],
        do: assert(located(uri) == nil, uri)
  end

  test "anything else stays on the directory, also what cannot be read", %{a: a} do
    has(a, "api_key", hash("qpbx_a"))

    for uri <- [
          "",
          "/",
          "?",
          "/%",
          "/v1%zz/me",
          "/V1/me",
          "/login",
          "/setup/x",
          "/DeploymentService/LoginService",
          # The router of a cell knows no dots either.
          "/x/../v1/me",
          "/internal/directory/cell"
        ],
        do: assert(located(uri, bearer("qpbx_a")) == nil, uri)
  end

  test "a removed cell is nowhere to send anyone", %{a: a} do
    has(a, "api_key", hash("qpbx_a"))
    has(a, "mac", @mac)
    {:ok, _} = Directory.remove_cell("cell-a", @actor)
    assert located("/v1/me", bearer("qpbx_a")) == nil
    assert located("/prov/cfg#{@mac}.xml") == nil
  end

  test "only this server's own nginx may ask, and only on a directory", %{a: a} do
    has(a, "api_key", hash("qpbx_a"))
    # Passed on by nginx for a client, or not through it at all.
    conn = ask("/v1/me", bearer("qpbx_a"), "203.0.113.9")
    assert {conn.status, get_resp_header(conn, "x-qpbx-cell")} == {403, []}

    conn = %{build_conn() | remote_ip: {10, 0, 0, 2}}
    assert get(conn, "/internal/directory/cell").status == 403

    Application.put_env(:qpbx, Directory, [])
    assert get(build_conn(), "/internal/directory/cell").status == 404
  end

  test "the certificate for the cells: a new one each time, by the authority, under a name no cell can have" do
    print = fn -> capture_io(&QPBX.Release.directory_front_certificate/0) end

    [{:Certificate, der, _}, {:ECPrivateKey, key, _}] = :public_key.pem_decode(print.())
    assert X509.issued?(der, Authority.get().certificate, key)
    subject = der |> :public_key.pkix_decode_cert(:otp) |> elem(1) |> elem(6)

    assert {:rdnSequence, [[{_, _, {:utf8String, "Q-PBX directory front"}}]]} = subject
    attrs = %{name: "Q-PBX directory front", address: "https://a.test"}
    assert {:error, %Ecto.Changeset{}} = Directory.invite_cell(attrs, @actor)

    refute print.() == print.()
    # It is no cell's.
    assert {:error, :unknown_cell} = Directory.cell_seen(DirectoryNginx.escaped(der))
  end

  test "a cell leaves its directory's authority for nginx once, again after an hour and when it changes" do
    dir = Path.join(System.tmp_dir!(), "authority-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    Application.put_env(:qpbx, Directory, enabled: true, authority_dir: dir)

    left = Path.join(dir, "authority.pem")
    # A directory in no directory.
    assert Nginx.leave() == :ok
    refute File.exists?(left)

    # On a directory nginx keeps its own.
    member(X509.authority(X509.new_key()))
    Nginx.leave()
    refute File.exists?(left)

    Application.put_env(:qpbx, Directory, authority_dir: dir)
    Nginx.leave()
    assert taken(left) == Directory.membership().authority
    Nginx.leave()
    refute File.exists?(left)

    # Root's job may have failed.
    {authority, at} = :persistent_term.get({Nginx, :left})
    :persistent_term.put({Nginx, :left}, {authority, at - 3600})
    Nginx.leave()
    assert taken(left) == authority
    Nginx.leave()
    refute File.exists?(left)

    member(X509.authority(X509.new_key()))
    Nginx.leave()
    assert taken(left) == Directory.membership().authority
  end

  defp member(authority) do
    QPBX.Repo.insert!(
      %Membership{
        id: true,
        address: "https://directory.example.test",
        private_key: X509.new_key(),
        certificate: "x",
        authority: authority
      },
      on_conflict: :replace_all,
      conflict_target: :id
    )
  end

  defp taken(path) do
    [{:Certificate, der, :not_encrypted}] = path |> File.read!() |> :public_key.pem_decode()
    File.rm!(path)
    der
  end
end

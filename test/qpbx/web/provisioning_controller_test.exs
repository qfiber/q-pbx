defmodule QPBX.Web.ProvisioningControllerTest do
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Repo}

  @actor {:system, "test"}

  setup do
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Desk"}, @actor)

    mac =
      "000b82" <>
        (System.unique_integer([:positive])
         |> Integer.to_string(16)
         |> String.pad_leading(6, "0")
         |> String.slice(-6, 6)
         |> String.downcase())

    {:ok, dev, _} =
      Core.add_device(scope, ext, %{label: "", kind: "desk_phone", mac: mac}, @actor)

    %{dev: dev, mac: mac, scope: scope}
  end

  test "the config by MAC (any case), then a challenge once the window is closed", %{
    conn: conn,
    dev: dev,
    mac: mac
  } do
    conn1 = get(conn, "/prov/cfg#{String.upcase(mac)}.xml")
    assert conn1.status == 200
    assert get_resp_header(conn1, "content-type") |> hd() =~ "text/xml"
    assert conn1.resp_body =~ "<mac>#{mac}</mac>"

    secret = Repo.reload!(dev).prov_secret
    auth = "Basic " <> Base.encode64("phone:" <> secret)

    assert get(put_req_header(build_conn(), "authorization", auth), "/prov/cfg#{mac}.xml").status ==
             200

    c = get(build_conn(), "/prov/cfg#{mac}.xml")
    assert c.status == 401
    assert get_resp_header(c, "www-authenticate") == [~s(Basic realm="Q-PBX provisioning")]
  end

  test "an Alcatel's <mac>.cfg, as plain text; its model file is not served", %{
    conn: conn,
    mac: mac
  } do
    c = get(conn, "/prov/#{mac}.cfg")
    assert c.status == 200
    assert get_resp_header(c, "content-type") |> hd() =~ "text/plain"
    assert c.resp_body =~ "<<VOIP CONFIG FILE>>"
    assert get(build_conn(), "/prov/SP2503.cfg").status == 404
  end

  test "other file names: 404; an unknown MAC 401 as a known one; too many for one MAC: 429", %{
    conn: conn,
    mac: mac
  } do
    assert get(conn, "/prov/cfg.xml").status == 404
    assert get(build_conn(), "/prov/cfg000b82ffffff.xml").status == 401

    statuses = for _ <- 1..7, do: get(build_conn(), "/prov/cfg#{mac}.xml").status
    assert List.last(statuses) == 429
  end

  test "one address fetches at most the platform's files a minute (an office's phones share one)" do
    {:ok, _} =
      QPBX.Core.update_platform_limits(%{provisioning_requests_per_minute: 10}, @actor)

    ip = {203, 0, 113, :rand.uniform(250)}

    statuses =
      for n <- 11..21,
          do: get(%{build_conn() | remote_ip: ip}, "/prov/cfg000b82ffff#{n}.xml").status

    assert Enum.take(statuses, 10) |> Enum.uniq() == [401]
    assert List.last(statuses) == 429
  end

  test "an IPv6 network (/64) counts as one address" do
    {:ok, _} =
      QPBX.Core.update_platform_limits(%{provisioning_requests_per_minute: 10}, @actor)

    net = :rand.uniform(65_000)

    statuses =
      for n <- 11..21,
          do:
            get(
              %{build_conn() | remote_ip: {0x2001, 0xDB8, net, 1, 0, 0, 0, n}},
              "/prov/cfg000b82ffff#{n}.xml"
            ).status

    assert List.last(statuses) == 429
  end

  test "the phonebook: with the phone's password only; contacts, then the extensions", %{
    conn: conn,
    dev: dev,
    mac: mac,
    scope: scope
  } do
    {:ok, _} =
      Core.create_contact(
        scope,
        %{name: "Dana & Co <x>", company: "Acme", numbers: ["+972501234567"]},
        @actor
      )

    # The config points the phone at it, with its own password.
    config = get(conn, "/prov/cfg#{mac}.xml").resp_body
    assert config =~ "<P330>3</P330>"
    assert config =~ ~r{<P331>[^<]+/prov/pb/#{mac}</P331>}

    path = "/prov/pb/#{mac}/phonebook.xml"
    assert get(build_conn(), path).status == 401

    auth = "Basic " <> Base.encode64("phone:" <> Repo.reload!(dev).prov_secret)
    c = get(put_req_header(build_conn(), "authorization", auth), path)
    assert c.status == 200
    assert c.resp_body =~ "<FirstName>Dana &amp; Co &lt;x&gt;</FirstName><Company>Acme</Company>"
    assert c.resp_body =~ "<phonenumber>0501234567</phonenumber>"
    assert c.resp_body =~ "<FirstName>Desk</FirstName><Phone type=\"Work\"><phonenumber>101<"

    assert get(build_conn(), "/prov/pb/000b82ffffff/phonebook.xml").status == 401
    assert get(build_conn(), "/prov/pb/nope/phonebook.xml").status == 404
  end
end

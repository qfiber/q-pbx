defmodule QPBX.Web.KamailioControllerTest do
  use QPBX.Web.ConnCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Events.ExtensionRegistration
  alias QPBX.Telephony.DeviceFamilies

  @secret "kamailio-secret-0123456789"

  setup do
    old = Application.get_env(:qpbx, QPBX.Edge)
    Application.put_env(:qpbx, QPBX.Edge, Keyword.put(old || [], :event_secret, @secret))
    on_exit(fn -> Application.put_env(:qpbx, QPBX.Edge, old) end)

    t = tenant_fixture()

    {:ok, ext} =
      Core.create_extension(
        Core.scope_for(user_fixture(t)),
        %{number: "101", name: "A"},
        {:system, "t"}
      )

    QPBX.Events.subscribe(ExtensionRegistration)
    %{t: t, ext: ext}
  end

  defp report(conn, body, secret \\ @secret) do
    conn
    |> put_req_header("x-qpbx-secret", secret)
    |> put_req_header("content-type", "application/json")
    |> post("/internal/kamailio/registration", Jason.encode!(body))
  end

  test "a registration, an unregistration and an expiry become events", %{
    conn: conn,
    t: t,
    ext: ext
  } do
    aor = "101-desk@#{t.sip_domain}"

    assert report(conn, %{
             event: "registered",
             aor: aor,
             contact: "203.0.113.5:5062",
             ua_hex: Base.encode16("Meow 1.0")
           }).status == 204

    assert_receive {:event,
                    %ExtensionRegistration{
                      type: "registered",
                      device: "101-desk",
                      extension: "101",
                      contact: "203.0.113.5:5062",
                      user_agent: "Meow 1.0"
                    } = e}

    assert e.tenant_id == t.id and e.extension_id == ext.id

    assert report(conn, %{event: "unregistered", aor: aor}).status == 204
    assert_receive {:event, %ExtensionRegistration{type: "unregistered", reason: "unregister"}}

    # A login without a label is the extension number itself.
    assert report(conn, %{event: "expired", aor: "101@#{t.sip_domain}"}).status == 204

    assert_receive {:event,
                    %ExtensionRegistration{type: "unregistered", reason: "expired", device: "101"}}
  end

  test "a renewal reaches calls waiting for a woken phone, with no event", %{
    conn: conn,
    t: t,
    ext: ext
  } do
    # A call process waiting for the extension (QPBX.Telephony.PushWake).
    Registry.register(QPBX.Telephony.PushWaiters, {t.id, ext.id}, nil)

    assert report(conn, %{
             event: "refreshed",
             aor: "101-app@#{t.sip_domain}",
             contact: "203.0.113.5:40000",
             proto: "tls"
           }).status == 204

    # Told after its transport is known, so the dial it wakes offers SRTP.
    assert_receive {:push_registered, "101-app"}
    assert DeviceFamilies.tls?("101-app", t.sip_domain)
    refute_receive {:event, %ExtensionRegistration{}}, 50
    assert report(conn, %{event: "registered", aor: "101@#{t.sip_domain}"}).status == 204
    assert_receive {:push_registered, "101"}
  end

  test "a report from a cell's edge names that edge; from elsewhere it is refused", %{
    conn: conn,
    t: t
  } do
    Application.put_env(
      :qpbx,
      QPBX.Edge,
      Keyword.put(Application.get_env(:qpbx, QPBX.Edge), :cell_ips, ["10.0.0.2"])
    )

    aor = "101-desk@#{t.sip_domain}"
    body = %{event: "registered", aor: aor, contact: "203.0.113.5:5060"}
    assert report(%{conn | remote_ip: {10, 0, 0, 2}}, body).status == 204
    assert DeviceFamilies.edge("101-desk", t.sip_domain) == "10.0.0.2"
    assert report(%{build_conn() | remote_ip: {10, 0, 0, 3}}, body).status == 403
  end

  test "a login on IPv6 is dialled through the IPv6 profile until it is gone", %{conn: conn, t: t} do
    profile = fn -> DeviceFamilies.profile("101-desk", t.sip_domain) end
    aor = "101-desk@#{t.sip_domain}"
    report(conn, %{event: "registered", aor: aor, contact: "2001:db8::5:5062"})
    assert profile.() == "qpbx6"
    report(conn, %{event: "refreshed", aor: aor, contact: "203.0.113.5:5062"})
    assert profile.() == "qpbx"
    report(conn, %{event: "registered", aor: aor, contact: "2001:db8::5:5062"})
    report(conn, %{event: "unregistered", aor: aor})
    assert profile.() == "qpbx"
  end

  test "a login on TLS is known as such until it is gone or moves to UDP", %{conn: conn, t: t} do
    tls? = fn -> DeviceFamilies.tls?("101-desk", t.sip_domain) end
    aor = "101-desk@#{t.sip_domain}"
    report(conn, %{event: "registered", aor: aor, contact: "203.0.113.5:40000", proto: "tls"})
    assert tls?.()
    report(conn, %{event: "refreshed", aor: aor, contact: "203.0.113.5:5062", proto: "udp"})
    refute tls?.()
    report(conn, %{event: "registered", aor: aor, contact: "203.0.113.5:40000", proto: "tls"})
    report(conn, %{event: "expired", aor: aor, contact: "203.0.113.5:40000", proto: ""})
    refute tls?.()
  end

  test "unknown extensions and bad reports are refused without an event", %{conn: conn, t: t} do
    assert report(conn, %{event: "registered", aor: "999@#{t.sip_domain}"}).status == 422
    assert report(conn, %{event: "registered", aor: "101@other.example"}).status == 422
    assert report(conn, %{event: "rebooted", aor: "101@#{t.sip_domain}"}).status == 422
    refute_receive {:event, %ExtensionRegistration{}}, 50
  end

  test "only from this server and with the secret", %{conn: conn, t: t} do
    body = %{event: "registered", aor: "101@#{t.sip_domain}"}
    assert report(conn, body, "wrong-secret-0123456789").status == 403
    assert report(%{conn | remote_ip: {198, 51, 100, 1}}, body).status == 403
    Application.put_env(:qpbx, QPBX.Edge, event_secret: nil)
    assert report(conn, body).status == 403
    refute_receive {:event, %ExtensionRegistration{}}, 50
  end
end

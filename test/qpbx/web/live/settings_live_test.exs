defmodule QPBX.Web.SettingsLiveTest do
  @moduledoc "Platform settings: outgoing email and the sign-in check, in the portal and the API."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Swoosh.TestAssertions
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Notify.Mail
  alias QPBX.Web.Captcha

  setup %{conn: conn} do
    {conn, admin} = signed_in(conn, platform_admin_fixture())
    %{conn: conn, admin: admin}
  end

  test "email: saved settings apply to the next email; the password is kept and never shown; reset",
       %{conn: conn, admin: admin} do
    {:ok, view, html} = live(conn, ~p"/platform/settings")
    assert html =~ "Outgoing email"

    view
    |> form("#email-form",
      email: %{
        smtp_host: "mail.example.com",
        smtp_port: "2525",
        smtp_username: "relay",
        smtp_password: "s3cret",
        mail_from: "pbx@example.com"
      }
    )
    |> render_submit()

    s = Core.platform_settings()
    assert %{smtp_host: "mail.example.com", smtp_port: 2525, smtp_password: "s3cret"} = s

    assert Keyword.delete(Mail.smtp(s), :tls_options) ==
             [relay: "mail.example.com", port: 2525, auth: :always, tls: :always] ++
               [username: "relay", password: "s3cret"]

    assert Mail.smtp(s)[:tls_options][:server_name_indication] == ~c"mail.example.com"

    assert Mail.sender() == {"Q-PBX", "pbx@example.com"}
    refute render(view) =~ "s3cret"

    # An empty password keeps the saved one.
    view |> form("#email-form", email: %{smtp_port: "587", smtp_password: ""}) |> render_submit()
    assert %{smtp_port: 587, smtp_password: "s3cret"} = Core.platform_settings()

    [entry | _] = Core.list_audit_logs(limit: 1)
    assert entry.action == "platform_settings.update"
    refute Map.has_key?(entry.changes, "smtp_password")

    # A server without a login: none is sent (Swoosh needs strings, not nil).
    {:ok, s} = Core.update_platform_settings(%{smtp_username: nil}, admin)

    assert Keyword.delete(Mail.smtp(s), :tls_options) == [
             relay: "mail.example.com",
             port: 587,
             auth: :never,
             tls: :if_available,
             username: "",
             password: ""
           ]

    view |> element("#reset-email") |> render_click()
    s = Core.platform_settings()
    assert is_nil(s.smtp_host) and is_nil(s.smtp_password) and Mail.smtp(s) == []

    html = view |> form("#email-form", email: %{smtp_port: "99999"}) |> render_submit()
    assert html =~ "must be less than"
    _ = admin
  end

  test "a test email goes out now with the current settings", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/platform/settings")
    view |> form("#test-email-form", test: %{to: "ops@example.com"}) |> render_submit()
    assert has_element?(view, "#test-email-ok")
    assert_email_sent(fn e -> e.to == [{"", "ops@example.com"}] and e.subject =~ "test email" end)
  end

  test "sign-in check: the saved provider wins; an outside service needs its keys", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/platform/settings")
    refute has_element?(view, ~s(#captcha-form input[name="captcha[captcha_site_key]"]))

    # Choosing an outside service shows its key fields.
    view |> form("#captcha-form", captcha: %{captcha_provider: "turnstile"}) |> render_change()

    html =
      view
      |> form("#captcha-form", captcha: %{captcha_provider: "turnstile", captcha_site_key: ""})
      |> render_submit()

    assert html =~ "can&#39;t be blank"

    view
    |> form("#captcha-form",
      captcha: %{captcha_provider: "turnstile", captcha_site_key: "site", captcha_secret: "sec"}
    )
    |> render_submit()

    assert Captcha.provider() == :turnstile
    assert Captcha.config()[:secret] == "sec"

    # Proof of work: its strength is chosen here and reaches the challenge.
    view |> form("#captcha-form", captcha: %{captcha_provider: "pow"}) |> render_change()
    assert has_element?(view, "#pow-strength")

    view
    |> form("#captcha-form", captcha: %{captcha_provider: "pow", pow_max_number: "1000000"})
    |> render_submit()

    assert Captcha.Pow.challenge().maxnumber == 1_000_000

    # An outside captcha: proof of work as well only when asked, its strength shown then.
    view |> form("#captcha-form", captcha: %{captcha_provider: "turnstile"}) |> render_change()
    refute has_element?(view, "#pow-strength")

    view
    |> form("#captcha-form", captcha: %{captcha_provider: "turnstile", pow_with_captcha: "true"})
    |> render_submit()

    assert has_element?(view, "#pow-strength")
    assert Captcha.pow?()

    view |> element("#reset-captcha") |> render_click()
    assert Captcha.provider() == (Application.get_env(:qpbx, Captcha, [])[:provider] || :pow)
    assert Captcha.Pow.challenge().maxnumber == 500_000
  end

  test "the API reads and changes the settings, never returning secrets; a test email", %{
    conn: conn,
    admin: admin
  } do
    {:ok, _, key} =
      Core.create_api_key(Core.scope_for(admin), %{name: "s", scopes: ["read", "admin"]}, admin)

    api = fn c -> c |> recycle() |> put_req_header("authorization", "Bearer " <> key) end

    resp =
      conn
      |> api.()
      |> patch(~p"/v1/platform-settings", %{smtp_host: "relay.example.com", smtp_password: "pw"})
      |> json_response(200)

    assert resp["data"]["smtp_host"] == "relay.example.com"
    refute Map.has_key?(resp["data"], "smtp_password")

    body = conn |> api.() |> get(~p"/v1/platform-settings") |> json_response(200)
    refute inspect(body) =~ "pw\""

    assert conn
           |> api.()
           |> post(~p"/v1/platform-settings/test-email", %{to: "x@example.com"})
           |> response(204)
  end

  test "push: off or the gateway's address and notification pushes; no token here (each company has its own)",
       %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/platform/settings")
    assert html =~ "Mobile push"
    refute has_element?(view, "#push-gateway")
    view |> form("#push-form", push: %{push_provider: "gateway"}) |> render_change()
    assert has_element?(view, "#push-gateway")
    refute render(view) =~ "push_token"

    save = fn url ->
      view
      |> form("#push-form",
        push: %{push_provider: "gateway", push_url: url, push_notifications: "true"}
      )
      |> render_submit()
    end

    # There is no gateway of our own behind an empty address.
    assert save.("") =~ "can&#39;t be blank"
    assert %{push_provider: nil} = Core.platform_settings()
    save.("https://gw.test/notify")

    assert %{
             push_provider: "gateway",
             push_url: "https://gw.test/notify",
             push_notifications: true
           } = Core.platform_settings()
  end

  test "new organizations: the form starts with the saved time zone and language", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/platform/settings")
    save = &(view |> form("#defaults-form", defaults: &1) |> render_submit())
    assert save.(%{default_timezone: "Nowhere/At_all"}) =~ "is not a known time zone"
    save.(%{default_timezone: "Europe/Berlin", default_locale: "ar"})

    {:ok, view, _} = live(conn, ~p"/platform/tenants/new")
    assert has_element?(view, ~s|#tenant_timezone[value="Europe/Berlin"]|)
    assert has_element?(view, ~s|#tenant_locale option[value="ar"][selected]|)
    refute has_element?(view, "#no-country")
  end

  test "updates: automatic updates and their hour", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/platform/settings")
    assert html =~ "Automatic updates"

    view
    |> form("#update-form", update: %{auto_update: "all", auto_update_hour: "2"})
    |> render_submit()

    assert %{auto_update: "all", auto_update_hour: 2} = Core.platform_settings()
  end

  test "syslog: saved, a test line from the page and the API; a host is needed", %{
    conn: conn,
    admin: admin
  } do
    {:ok, sock} = :gen_udp.open(0, [:binary, active: true, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(sock)
    {:ok, view, html} = live(conn, ~p"/platform/settings")
    assert html =~ "Logs to an outside server (syslog)"

    html =
      view
      |> form("#syslog-form", syslog: %{syslog_enabled: "true", syslog_host: ""})
      |> render_submit()

    assert html =~ "can&#39;t be blank"

    view
    |> form("#syslog-form",
      syslog: %{syslog_enabled: "true", syslog_host: "127.0.0.1", syslog_port: "#{port}"}
    )
    |> render_submit()

    assert %{syslog_enabled: true, syslog_host: "127.0.0.1"} = Core.platform_settings()
    assert view |> element("#test-syslog") |> render_click() =~ "Sent."
    assert_receive {:udp, ^sock, _, _, line}, 2_000
    assert line =~ "qpbx - test - "

    {:ok, _, key} =
      Core.create_api_key(Core.scope_for(admin), %{name: "s", scopes: ["read", "admin"]}, admin)

    conn =
      conn |> recycle() |> put_req_header("authorization", "Bearer " <> key)

    assert conn |> post(~p"/v1/platform-settings/test-syslog") |> response(204)
    assert_receive {:udp, ^sock, _, _, _}, 2_000
  end
end

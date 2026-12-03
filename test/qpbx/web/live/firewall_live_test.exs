defmodule QPBX.Web.Platform.FirewallLiveTest do
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures

  setup %{conn: conn} do
    QPBX.FakeHelper.reset()
    {:ok, conn: signed_in_conn(conn, platform_admin_fixture())}
  end

  test "an allowlist entry added in the portal reaches the helper", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/platform/firewall")

    html =
      view
      |> form("#firewall-form",
        entry: %{cidr: "198.51.100.7", kind: "allow", scope: "ssh", reason: "office VPN"}
      )
      |> render_submit()

    assert html =~ "198.51.100.7"
    _ = QPBX.Firewall.sync_status()
    assert QPBX.FakeHelper.sets()["allow_ssh_v4"] == ["198.51.100.7"]

    [entry] = QPBX.Firewall.list_entries()
    html = view |> element("#delete-#{entry.id}") |> render_click()
    assert html =~ "last management IP"
  end

  test "an admin pages entry that would shut out this admin is refused", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/platform/firewall")
    entry = %{cidr: "198.51.100.9", kind: "allow", scope: "admin", reason: "office"}
    html = view |> form("#firewall-form", entry: entry) |> render_submit()
    assert html =~ "could no longer open the admin pages"
    assert QPBX.Firewall.list_entries() == []

    html =
      view
      |> form("#firewall-form", entry: %{entry | cidr: "127.0.0.1"})
      |> render_submit()

    assert html =~ "127.0.0.1 added"
    _ = QPBX.Firewall.sync_status()
  end

  test "a sign-in limits entry: offered in the form, listed as skipped", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/platform/firewall")
    assert html =~ ~s(<option value="login">Sign-in limits</option>)
    entry = %{cidr: "198.51.100.10", kind: "allow", scope: "login", reason: "office"}
    html = view |> form("#firewall-form", entry: entry) |> render_submit()
    _ = QPBX.Firewall.sync_status()
    assert html =~ "Sign-in limits: skipped"
    assert [%{scope: "login", level: "platform"}] = QPBX.Firewall.list_entries()
  end

  test "the form is empty again after a successful add", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/platform/firewall")
    attrs = %{cidr: "198.51.100.8", kind: "allow", scope: "sip", reason: "carrier"}
    view |> form("#firewall-form", entry: attrs) |> render_change()
    view |> form("#firewall-form", entry: attrs) |> render_submit()
    _ = QPBX.Firewall.sync_status()

    refute view
           |> element(~s(#firewall-form input[name="entry[cidr]"][value="198.51.100.8"]))
           |> has_element?()

    refute view
           |> element(~s(#firewall-form input[name="entry[reason]"][value="carrier"]))
           |> has_element?()
  end

  test "the platform menu links to the firewall page", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/platform")

    assert view
           |> element("#nav-firewall")
           |> render_click()
           |> follow_redirect(conn, ~p"/platform/firewall")
  end

  test "invalid input shows errors", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/platform/firewall")

    html =
      view |> form("#firewall-form", entry: %{cidr: "not-an-ip", reason: "x"}) |> render_submit()

    assert html =~ "is not a valid IP address or prefix"
  end
end

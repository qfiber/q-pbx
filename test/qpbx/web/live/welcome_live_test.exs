defmodule QPBX.Web.WelcomeLiveTest do
  @moduledoc "The platform's welcome steps (#89): the terms first, then the server's settings."
  use QPBX.Web.ConnCase, async: true
  import Ecto.Query
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  setup %{conn: conn} do
    admin = platform_admin_fixture(welcome: false)
    {conn, _} = signed_in(conn, admin)
    %{conn: conn, admin: admin}
  end

  test "until the terms are accepted every platform page opens the welcome page", %{
    conn: conn,
    admin: admin
  } do
    for path <- [~p"/platform", ~p"/platform/settings"] do
      assert {:error, {:redirect, %{to: "/platform/welcome"}}} = live(conn, path)
    end

    {:ok, view, html} = live(conn, ~p"/platform/welcome?step=email")
    refute html =~ "Outgoing email"
    assert html =~ "Provided as is" and html =~ "AGPL-3.0"
    refute has_element?(view, "#welcome-next")

    # The steps' events are refused before the terms, not only hidden.
    render_hook(view, "finish", %{})
    assert is_nil(Core.platform_settings().welcome_finished_at)

    assert view |> form("#terms-form") |> render_submit() =~ "Tick the box"
    refute Core.terms_accepted?(Core.get_platform_admin(admin.id))

    view |> form("#terms-form", %{agree: "true"}) |> render_submit()
    assert_redirect(view, "/platform/welcome?step=region")
    assert Core.terms_accepted?(Core.get_platform_admin(admin.id))

    assert [%{"version" => 1}] =
             QPBX.Repo.all(
               from a in QPBX.Core.AuditLog,
                 where: a.action == "platform_admin.accept_terms" and a.actor_id == ^admin.id,
                 select: a.changes
             )
  end

  test "after the terms the dashboard opens the steps until they are finished", %{
    conn: conn,
    admin: admin
  } do
    {:ok, _} = Core.accept_terms(admin)

    assert {:error, {:redirect, %{to: "/platform/welcome?step=region"}}} =
             live(conn, ~p"/platform")

    assert {:ok, _, _} = live(conn, ~p"/platform/settings")

    {:ok, view, html} = live(conn, ~p"/platform/welcome?step=email")
    assert html =~ "Outgoing email" and html =~ "Send test email"

    view |> form("#email-form", email: %{mail_from: "pbx@example.com"}) |> render_submit()
    assert Core.platform_settings().mail_from == "pbx@example.com"

    {:ok, view, html} = live(conn, ~p"/platform/welcome?step=emergency")
    assert html =~ "may break the law in some countries"
    refute Core.platform_settings().record_emergency_calls

    view
    |> form("#recording-form", recording: %{record_emergency_calls: "true"})
    |> render_submit()

    assert Core.platform_settings().record_emergency_calls

    {:ok, view, html} = live(conn, ~p"/platform/welcome?step=security")
    assert html =~ "Add a second platform admin"
    view |> element("#welcome-finish") |> render_click()
    assert_redirect(view, "/platform")
    assert Core.platform_settings().welcome_finished_at
    assert {:ok, _, _} = live(conn, ~p"/platform")
  end
end

defmodule QPBX.Web.TimeConditionsLiveTest do
  @moduledoc "The time conditions and holidays pages."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  defp signed_in(conn, account) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    QPBX.Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, ~p"/login", login: %{email: account.email, password: password()})
    {recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})), account}
  end

  setup %{conn: conn} do
    {conn, admin} = signed_in(conn, user_fixture(tenant_fixture(), "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Dana"}, {:system, "test"})
    %{conn: conn, s: s, ext: ext}
  end

  test "create with hours and destinations; close now and back; remove", %{
    conn: conn,
    s: s,
    ext: ext
  } do
    {:ok, view, html} = live(conn, ~p"/app/time-conditions/new")
    # A new condition starts with Sunday to Thursday, 09:00 to 17:00.
    assert html =~ ~s(value="09:00")

    params = %{
      "name" => "Office",
      "code" => "4",
      "use_holidays" => "true",
      "override" => "",
      "rules_sort" => ["0"],
      "rules" => %{"0" => %{"days" => ["", "5"], "from" => "08:00", "to" => "12:00"}},
      "open_type" => "extension",
      "open_id" => ext.id,
      "closed_type" => "external",
      "closed_number" => "050-123-4567"
    }

    render_change(view, "validate", %{"time_condition" => params})
    html = view |> form("#time-condition-form") |> render_submit(%{"time_condition" => params})
    assert html =~ "Office saved."

    assert [%{rules: [%{days: [5], from: "08:00"}], closed_number: "+972501234567"} = tc] =
             Core.list_time_conditions(s)

    assert view |> element("#close-#{tc.id}") |> render_click() =~ "set by hand"
    assert %{override: "closed"} = Core.get_time_condition!(s, tc.id)
    view |> element("#schedule-#{tc.id}") |> render_click()
    assert %{override: nil} = Core.get_time_condition!(s, tc.id)
    assert view |> element("#delete-#{tc.id}") |> render_click() =~ "Office removed."
  end

  test "a rule without days is refused", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/app/time-conditions/new")

    html =
      view
      |> form("#time-condition-form")
      |> render_submit(%{
        "time_condition" => %{
          "name" => "X",
          "rules_sort" => ["0"],
          "rules" => %{"0" => %{"days" => [""], "from" => "08:00", "to" => "12:00"}}
        }
      })

    assert html =~ "pick at least one day"
  end

  test "holidays: add one day, refuse a range ending first, remove", %{conn: conn, s: s} do
    {:ok, view, _} = live(conn, ~p"/app/holidays")

    html =
      view
      |> form("#holiday-form",
        holiday: %{name: "Bad", starts_on: "2026-12-25", ends_on: "2026-12-20"}
      )
      |> render_submit()

    assert html =~ "must be on or after the first day"

    html =
      view
      |> form("#holiday-form", holiday: %{name: "Party", starts_on: "2026-12-25", ends_on: ""})
      |> render_submit()

    assert html =~ "Party added."
    [h] = Core.list_holidays(s)
    assert view |> element("#delete-#{h.id}") |> render_click() =~ "Party removed."
  end
end

defmodule QPBX.Web.CallSettingsLiveTest do
  @moduledoc "The call settings page: the defaults, a value past its limit refused, saved."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias QPBX.Core
  alias QPBX.Web.Tenant.AgentStatus

  setup :sign_in_tenant_admin

  test "shows the defaults; refuses past the limit; saves", %{conn: conn, scope: scope} do
    {:ok, view, html} = live(conn, ~p"/app/call-settings")
    assert html =~ "Longest message" and html =~ ~s(value="180")

    form = &form(view, "#call-settings-form", call_settings: %{voicemail_max_seconds: &1})
    assert render_submit(form.("9999")) =~ "must be less than or equal to 600"
    assert Core.call_settings(scope).voicemail_max_seconds == 180

    assert render_submit(form.("60")) =~ "The next call follows it."
    assert Core.call_settings(scope).voicemail_max_seconds == 60
  end

  test "pause reasons, one per line; the translated ones keep their keys", c do
    conn = get(c.conn, "/locale/ar")
    {:ok, view, _} = live(conn, ~p"/app/call-settings")

    first =
      Gettext.with_locale(QPBX.Web.Gettext, "ar", fn -> AgentStatus.reason_name("break") end)

    assert first != "break"
    assert has_element?(view, "#call_settings_pause_reasons", first)

    view
    |> form("#call-settings-form", call_settings: %{pause_reasons: "#{first}\nSchool run\n"})
    |> render_submit()

    assert Core.call_settings(c.scope).pause_reasons == ["break", "School run"]
  end
end

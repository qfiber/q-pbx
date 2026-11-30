defmodule QPBX.Web.DialRulesLiveTest do
  @moduledoc "Who can call what: a rule with its live examples, presets, groups, try a number."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "t"}

  defp signed_in(conn, account) do
    secret = Core.new_totp_secret()
    {:ok, account} = Core.enable_totp(account, secret, totp_code(secret, -1))
    QPBX.Repo.update!(Ecto.Changeset.change(account, totp_last_used_at: ~U[2000-01-01 00:00:00Z]))
    conn = post(conn, ~p"/login", login: %{email: account.email, password: password()})
    {recycle(post(recycle(conn), ~p"/2fa", totp: %{code: totp_code(secret)})), account}
  end

  setup %{conn: conn} do
    t = tenant_fixture()
    {conn, admin} = signed_in(conn, user_fixture(t, "tenant_admin"))
    s = Core.scope_for(admin)
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Dana"}, @actor)
    %{conn: conn, s: s, ext: ext}
  end

  test "a rule: examples while typing, mistakes explained, added and removed", %{conn: conn, s: s} do
    {:ok, view, html} = live(conn, ~p"/app/dial-rules")
    assert html =~ "No rules: every number is allowed"

    html = view |> form("#rule-form", rule: %{pattern: "052-XXX-XXXX"}) |> render_change()
    assert html =~ "Matches numbers like" and html =~ "0521234567"

    html = view |> form("#rule-form", rule: %{pattern: "52XXX"}) |> render_change()
    assert html =~ "start with 0 for numbers at home, 00 for numbers abroad, or +"

    html =
      view
      |> form("#rule-form",
        rule: %{who: "tenant", action: "block", pattern: "00.", name: "Abroad"}
      )
      |> render_submit()

    assert html =~ "Rule added" and html =~ "Abroad"
    assert [%{pattern: "00.", action: "block", target_type: "tenant"}] = Core.list_dial_rules(s)

    [rule] = Core.list_dial_rules(s)
    view |> element("#rule-#{rule.id} button") |> render_click()
    assert [] = Core.list_dial_rules(s)
  end

  test "presets, a group with an extension, and try a number", %{conn: conn, s: s, ext: ext} do
    {:ok, view, _} = live(conn, ~p"/app/dial-rules")
    assert view |> element("#preset-mobiles_only") |> render_click() =~ "2 rules added"

    view |> form("#group-form", group: %{name: "Managers"}) |> render_submit()
    [g] = Core.list_dial_groups(s)
    view |> form("#members-#{g.id}", %{"group" => g.id, "add" => ext.id}) |> render_change()
    assert [_] = Core.get_dial_group!(s, g.id).extension_ids

    view
    |> form("#rule-form",
      rule: %{who: "group:#{g.id}", action: "allow", pattern: "00.", name: "Abroad"}
    )
    |> render_submit()

    QPBX.Telephony.Cache.clear()

    html =
      view
      |> form("#try-form", try: %{who: ext.id, number: "0044 20 1234 5678"})
      |> render_change()

    assert html =~ "allowed" and html =~ "the group&#39;s rule"

    html = view |> form("#try-form", try: %{who: "", number: "031234567"}) |> render_change()
    assert html =~ "blocked by the rule for everyone"

    html = view |> form("#try-form", try: %{who: "", number: "101"}) |> render_change()
    assert html =~ "inside the company"
  end
end

defmodule QPBX.Web.DialRulesLiveTest do
  @moduledoc "Who can call what: a rule with its live examples, presets, groups, try a number."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias QPBX.Core

  @actor {:system, "t"}

  setup :sign_in_tenant_admin

  setup %{scope: s} do
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Dana"}, @actor)
    %{s: s, ext: ext}
  end

  test "a rule: examples while typing, mistakes explained, added and removed", %{conn: conn, s: s} do
    {:ok, view, html} = live(conn, ~p"/app/dial-rules")
    assert html =~ "No rules yet: outside numbers are blocked."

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

  test "a rule held in a time condition's hours, asking for PINs (#88)", %{conn: conn, s: s} do
    rules = [%{days: [1, 2, 3, 4, 5], from: "09:00", to: "17:00"}]
    {:ok, tc} = Core.create_time_condition(s, %{name: "Office", code: 7, rules: rules}, @actor)
    {:ok, view, _html} = live(conn, ~p"/app/dial-rules")

    html =
      view
      |> form("#rule-form",
        rule: %{action: "allow", pattern: "00.", time_condition_id: tc.id, pins_text: "Dana 12"}
      )
      |> render_submit()

    assert html =~ "4 to 10 digits"

    html =
      view
      |> form("#rule-form",
        rule: %{
          action: "allow",
          pattern: "00.",
          time_condition_id: tc.id,
          pins_text: "Dana 4831\nLior Cohen 7290"
        }
      )
      |> render_submit()

    assert html =~ "Rule added" and html =~ "while Office is open" and
             html =~ "asks for a PIN (2 people)"

    refute html =~ ~r/\b7290\b/

    assert [%{time_condition_id: id, pins: [%{name: "Dana"}, %{name: "Lior Cohen"}]}] =
             Core.list_dial_rules(s)

    assert id == tc.id
  end

  test "presets, a group with an extension, and try a number", %{conn: conn, s: s, ext: ext} do
    {:ok, _} =
      Core.create_number_class(
        %Core.Scope{kind: :platform},
        %{prefix: "+9725", class: "mobile"},
        @actor
      )

    {:ok, view, _} = live(conn, ~p"/app/dial-rules")
    assert view |> element("#preset-only_mobile") |> render_click() =~ "2 rules added"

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
    assert html =~ "inside the organization"
  end
end

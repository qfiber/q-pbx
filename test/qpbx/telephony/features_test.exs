defmodule QPBX.Telephony.FeaturesTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.NumberRule
  alias QPBX.Telephony.Features

  defp t(codes \\ nil) do
    %{
      rule: struct(NumberRule, QPBX.Core.number_format_of("IL")),
      extensions: [%{id: "ext-101", number: "101"}, %{id: "ext-102", number: "102"}],
      time_conditions: [%{code: 3}],
      feature_codes: codes
    }
  end

  test "the default codes" do
    assert %{op: :voicemail_menu} = Features.plan("*97", t())
    assert %{op: :dial} = Features.plan("*43", t())
    assert %{op: :feature, change: {:dnd, true}} = Features.plan("*78", t())
    assert %{op: :feature, change: {:dnd, false}} = Features.plan("*79", t())
    assert %{op: :feature, change: {:dnd, :toggle}} = Features.plan("*76", t())
    assert %{op: :feature, change: {:forward_always, "102"}} = Features.plan("*72102", t())

    assert %{op: :feature, change: {:forward_busy, "+972501234567"}} =
             Features.plan("*900501234567", t())

    assert %{op: :feature, change: {:forward_no_answer, nil}} = Features.plan("*53", t())
    assert %{op: :feature, change: {:forward_always, nil}} = Features.plan("*73", t())
    assert %{op: :pickup, ext_id: nil} = Features.plan("*8", t())
    assert %{op: :pickup, ext_id: "ext-102"} = Features.plan("**102", t())
    assert %{op: :toggle_time_condition, code: 3} = Features.plan("*283", t())
    assert Features.plan("102", t()) == nil
    assert Features.plan("0501234567", t()) == nil
  end

  test "a code missing its number, or with a wrong one, is refused" do
    assert %{op: :reject} = Features.plan("*72", t())
    assert %{op: :reject} = Features.plan("*72abc", t())
    assert %{op: :reject} = Features.plan("**999", t())
    assert %{op: :reject} = Features.plan("*289", t())
  end

  test "a queue agent's login and pause, alone, with a reason, or as the lamp's name" do
    assert %{op: :agent, what: :login, for: ""} = Features.plan("*45", t())
    assert %{op: :agent, what: :login, for: "101"} = Features.plan("*45101", t())
    assert %{op: :agent, what: {:pause, nil}, for: ""} = Features.plan("*46", t())
    assert %{op: :agent, what: {:pause, "lunch"}, for: ""} = Features.plan("*462", t())
    assert %{op: :agent, what: {:pause, nil}, for: "101"} = Features.plan("*46101", t())
    assert %{op: :reject} = Features.plan("*460", t())
    assert %{op: :reject} = Features.plan("*469", t())
  end

  test "a code the tenant chose before wins over a default that came later" do
    codes = Map.put(QPBX.Core.feature_code_defaults(), "voicemail", "*45")
    assert %{op: :voicemail_menu} = Features.plan("*45", t(codes))
  end

  test "a tenant's own codes replace the defaults" do
    codes =
      Map.merge(QPBX.Core.feature_code_defaults(), %{"dnd_on" => "*21", "voicemail" => "*500"})

    assert %{op: :feature, change: {:dnd, true}} = Features.plan("*21", t(codes))
    assert %{op: :voicemail_menu} = Features.plan("*500", t(codes))
    assert Features.plan("*78", t(codes)) == nil
  end
end

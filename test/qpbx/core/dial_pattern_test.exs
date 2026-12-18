defmodule QPBX.Core.DialPatternTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.{DialPattern, NumberRule}

  @il struct(NumberRule, QPBX.Core.number_format_of("IL"))

  defp p(text, rule \\ @il) do
    {:ok, p} = DialPattern.compile(text, rule)
    p
  end

  defp m?(text, number), do: DialPattern.matches?(p(text), number)

  test "local form and E.164 form are the same rule" do
    assert m?("052XXXXXXX", "+972521234567")
    assert m?("+97252XXXXXXX", "+972521234567")
    refute m?("052XXXXXXX", "+972531234567")
    # Exact length unless open.
    refute m?("052XXXXXXX", "+9725212345678")
    assert m?("05.", "+9725212345678")
    assert m?("052-XXX-XXXX", "+972521234567")
  end

  test "00 means abroad: never the home country unless its code is written" do
    assert m?("00.", "+441234567890")
    refute m?("00.", "+97231234567")
    assert m?("001.", "+12125550100")
    assert m?("00972.", "+97231234567")
    # Another international prefix of the rule (Israeli carrier codes).
    assert m?("013.", "+441234567890")
    refute m?("013.", "+97231234567")
  end

  test "N, Z and ranges" do
    assert m?("0[2-4]XXXXXXX", "+97231234567")
    refute m?("0[2-4]XXXXXXX", "+97281234567")
    assert m?("0[238]XXXXXXX", "+97281234567")
    # Ranges and digits mixed, as FreePBX writes them.
    assert m?("0[2-489]XXXXXXX", "+97231234567")
    assert m?("0[2-489]XXXXXXX", "+97291234567")
    refute m?("0[2-489]XXXXXXX", "+97251234567")
    refute m?("0NXXXXXXX", "+97211234567")
    assert m?("+Z.", "+12125550100")
    assert m?("+.", "+97231234567")
  end

  test "mistakes are explained" do
    assert {:error, {"enter a pattern", []}} = DialPattern.compile(" ", @il)
    assert {:error, {"use digits" <> _, []}} = DialPattern.compile("05.X", @il)
    assert {:error, {"use digits" <> _, []}} = DialPattern.compile("05?", @il)
    assert {:error, {"use digits" <> _, []}} = DialPattern.compile("0[9-2]", @il)
    assert {:error, {"use digits" <> _, []}} = DialPattern.compile("0[2-]", @il)
    assert {:error, {"use digits" <> _, []}} = DialPattern.compile("0[]", @il)

    assert {:error, {"start with %{national}" <> _, [national: "0", international: "00"]}} =
             DialPattern.compile("52XXXXXXX", @il)

    # With an area code, a local number is fine.
    assert DialPattern.matches?(p("XXXXXXX", %{@il | area_code: "3"}), "+97231234567")
  end

  test "more exact patterns score higher; examples are dialable" do
    assert DialPattern.specificity(p("052XXXXXXX")) > DialPattern.specificity(p("05XXXXXXXX"))
    assert DialPattern.specificity(p("05XXXXXXXX")) > DialPattern.specificity(p("05."))
    assert DialPattern.specificity(p("0.")) > DialPattern.specificity(p("+."))
    assert ["0521234567", "0529876543"] = DialPattern.examples(p("052XXXXXXX"), @il)
    assert ["00441234567", _] = DialPattern.examples(p("00."), @il)
    assert ["031234567", "00441234567890"] = DialPattern.examples(p("+."), @il)

    for e <- DialPattern.examples(p("0[2-4]XXXXXXX"), @il),
        do: assert({:ok, _} = QPBX.Core.Numbers.to_e164(e, @il))
  end
end

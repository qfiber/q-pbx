defmodule QPBX.Telephony.FaxVarsTest do
  use ExUnit.Case, async: true
  alias QPBX.Telephony.FaxVars

  test "a trunk's fax mode and ECM; no trunk accepts T.38 without asking" do
    assert FaxVars.for_trunk(%{fax_mode: "t38", ecm: false}) ==
             ~w(fax_enable_t38=true fax_enable_t38_request=true fax_use_ecm=false)

    assert FaxVars.for_trunk(%{fax_mode: "g711", ecm: true}) ==
             ~w(fax_enable_t38=false fax_enable_t38_request=false fax_use_ecm=true)

    assert FaxVars.for_trunk(nil) ==
             ~w(fax_enable_t38=true fax_enable_t38_request=false fax_use_ecm=true)
  end

  test "station id: digits and +, at most 20" do
    assert FaxVars.ident("+972 3-111-0001") == "+97231110001"
    assert FaxVars.ident(String.duplicate("1", 25)) == String.duplicate("1", 20)
    assert FaxVars.ident(nil) == ""
  end
end

defmodule QPBX.Web.UIMacTest do
  use ExUnit.Case, async: true

  test "a MAC as people read it" do
    assert QPBX.Web.UI.mac("c074adbbc0ea") == "C0:74:AD:BB:C0:EA"
    assert QPBX.Web.UI.mac(nil) == "—"
  end
end

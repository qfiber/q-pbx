defmodule QPBX.Web.UIMacTest do
  use ExUnit.Case, async: true
  alias QPBX.Web.UI

  test "a MAC as people read it" do
    assert UI.mac("c074adbbc0ea") == "C0:74:AD:BB:C0:EA"
    assert UI.mac(nil) == "—"
  end
end

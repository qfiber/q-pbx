defmodule QPBX.Web.UIMacTest do
  use ExUnit.Case, async: true
  alias QPBX.Web.UI

  test "a MAC as people read it" do
    assert UI.mac("000b82123456") == "00:0B:82:12:34:56"
    assert UI.mac(nil) == "—"
  end
end

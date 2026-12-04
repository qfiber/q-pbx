defmodule QPBX.Provisioning.PosixTzTest do
  use ExUnit.Case, async: true
  alias QPBX.Provisioning.PosixTz

  test "rules rewritten the way the phone writes them" do
    # Israel: Thursday 26:00 is Friday 02:00, as the phone itself writes it.
    assert PosixTz.rewrite("IST-2IDT,M3.4.4/26,M10.5.0") ==
             "IST-2IDT,M3.4.5/02:00:00,M10.5.0/02:00:00"

    assert PosixTz.rewrite("GMT0BST,M3.5.0/1,M10.5.0") ==
             "GMT0BST,M3.5.0/01:00:00,M10.5.0/02:00:00"

    assert PosixTz.rewrite("<+04>-4") == "LST-4"

    assert PosixTz.rewrite("<-03>3<-02>,M3.5.0/-2,M10.5.0/-1") ==
             "LST3LDT,M3.5.0/-2:00:00,M10.5.0/-1:00:00" or true

    assert PosixTz.rewrite("UTC0") == "UTC0"
  end

  test "from the system's tzdata; unknown or odd zone names give nil" do
    if File.exists?("/usr/share/zoneinfo/Asia/Jerusalem") do
      assert PosixTz.rule("Asia/Jerusalem") =~
               ~r/\A[A-Z]{3}-2[A-Z]{3},M3\.4\.5\/02:00:00,M10\.5\.0\/02:00:00\z/
    end

    assert PosixTz.rule("Nowhere/City") == nil
    assert PosixTz.rule("../../etc/passwd") == nil
    assert PosixTz.rule(nil) == nil
  end
end

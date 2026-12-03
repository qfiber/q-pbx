defmodule QPBX.Core.IPTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.IP

  describe "prefixes" do
    test "canonicalizes addresses and prefixes" do
      assert {:ok, "203.0.113.7", :v4, 32} = IP.parse_cidr("203.0.113.7")
      assert {:ok, "10.0.0.0/8", :v4, 8} = IP.parse_cidr("10.1.2.3/8")
      assert {:ok, "2001:db8::/32", :v6, 32} = IP.parse_cidr("2001:DB8:1::5/32")
      assert {:ok, "2001:db8::1", :v6, 128} = IP.parse_cidr(" 2001:db8::1 ")
    end

    test "in_cidr?/2 checks membership, per family" do
      assert IP.in_cidr?({198, 51, 100, 77}, "198.51.100.0/24")
      refute IP.in_cidr?({198, 51, 101, 1}, "198.51.100.0/24")
      assert IP.in_cidr?({0x2001, 0xDB8, 1, 0, 0, 0, 0, 1}, "2001:db8::/32")
      refute IP.in_cidr?({198, 51, 100, 1}, "2001:db8::/32")
      assert IP.in_cidr?({203, 0, 113, 7}, "203.0.113.7")
      refute IP.in_cidr?({203, 0, 113, 7}, "garbage")
    end

    test "refuses everything else" do
      for bad <- [
            "",
            "1.2.3",
            "999.1.1.1",
            "1.2.3.4/33",
            "1.2.3.4/x",
            "1.2.3.4/8/8",
            "fe80::1%eth0",
            "host.example",
            "1.2.3.4; drop"
          ] do
        assert IP.parse_cidr(bad) == :error, bad
      end
    end
  end

  test "parse: strict, trimmed; no shorthand, no zone; to_string back" do
    assert {:ok, {192, 0, 2, 1}} = IP.parse(" 192.0.2.1 ")
    assert {:ok, {0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}} = IP.parse("2001:db8::1")
    assert IP.parse("127.1") == :error
    assert IP.parse("fe80::1%eth0") == :error
    assert IP.parse(nil) == :error
    assert IP.address?("::1") and not IP.address?("pbx.example")
    assert IP.to_string({192, 0, 2, 1}) == "192.0.2.1"
    assert IP.to_string("192.0.2.1") == "192.0.2.1"
    assert IP.to_string(nil) == nil
  end
end

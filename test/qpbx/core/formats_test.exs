defmodule QPBX.Core.FormatsTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.Formats

  test "email: something@something.tld; no spaces, no trailing newline" do
    assert Formats.email?("dana@acme.test")
    refute Formats.email?("dana@acme.test\n")
    refute Formats.email?("dana @acme.test")
    refute Formats.email?("dana@acme")
    refute Formats.email?(nil)
  end

  test "short numbers: 2 to 6 digits, not starting with 0" do
    assert Formats.short_number?("10") and Formats.short_number?("999999")
    refute Formats.short_number?("0123")
    refute Formats.short_number?("1")
    refute Formats.short_number?("1234567")
    refute Formats.short_number?("*97")
  end
end

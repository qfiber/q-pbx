defmodule QPBX.Core.TLSTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.TLS

  test "post-quantum first, classic groups after it, all known to OTP" do
    assert [:x25519mlkem768 | rest] = TLS.groups()
    assert :x25519 in rest
    assert Enum.all?(TLS.groups(), &(&1 in :ssl.groups()))
  end

  test "a client is verified by the system's authorities and the host's name" do
    opts = TLS.client_opts("mail.example.com")
    assert opts[:verify] == :verify_peer
    assert opts[:cacerts] != []
    assert opts[:server_name_indication] == ~c"mail.example.com"
    assert opts[:supported_groups] == TLS.groups()
  end
end

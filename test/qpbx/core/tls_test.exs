defmodule QPBX.Core.TLSTest do
  use ExUnit.Case, async: true
  alias QPBX.Core.TLS

  test "post-quantum first when this system has it, the classic groups always, nothing it lacks" do
    groups = TLS.groups()
    assert :x25519 in groups
    assert Enum.all?(groups, &(&1 in :ssl.groups()))

    if :x25519mlkem768 in :ssl.groups(),
      do: assert(hd(groups) == :x25519mlkem768),
      else: refute(:x25519mlkem768 in groups)
  end

  test "a client is verified by the system's authorities and the host's name" do
    opts = TLS.client_opts("mail.example.com")
    assert opts[:verify] == :verify_peer
    assert opts[:cacerts] != []
    assert opts[:server_name_indication] == ~c"mail.example.com"
    assert opts[:supported_groups] == TLS.groups()
  end
end

defmodule QPBX.Telephony.RouterCarrierFromTest do
  @moduledoc "The From host towards an IP carrier: the service IPv4 address."
  # Sets the service addresses, which are global.
  use ExUnit.Case, async: false
  alias QPBX.Telephony.Router.Helpers

  setup do
    Application.put_env(:qpbx, QPBX.Telephony.Service, ips: ["203.0.113.5", "2001:db8::5"])
    on_exit(fn -> Application.delete_env(:qpbx, QPBX.Telephony.Service) end)
  end

  test "IPv4 trunk: the service IPv4; IPv6 trunk: FreeSWITCH's own" do
    v4 = %{auth_mode: "ip", addresses: [%{host: "198.51.100.9"}]}
    v6 = %{auth_mode: "ip", addresses: [%{host: "2001:db8::50"}]}
    assert Helpers.carrier_from(v4) == %{"sip_invite_domain" => "203.0.113.5"}
    assert Helpers.carrier_from(v6) == %{}

    reg = %{auth_mode: "registration", addresses: [%{host: "2001:db8::50"}]}
    assert Helpers.carrier_from(reg) == %{}
  end
end

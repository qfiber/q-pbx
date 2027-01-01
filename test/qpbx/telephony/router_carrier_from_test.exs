defmodule QPBX.Telephony.RouterCarrierFromTest do
  @moduledoc "A carrier's leg: its From host (the service address in its family) and its request line."
  # Sets the service addresses, which are global.
  use ExUnit.Case, async: false
  alias QPBX.Telephony.Router.Helpers

  setup do
    Application.put_env(:qpbx, QPBX.Telephony.Service, ips: ["203.0.113.5", "2001:db8::5"])
    on_exit(fn -> Application.delete_env(:qpbx, QPBX.Telephony.Service) end)
  end

  test "IPv4 trunk: the service IPv4; IPv6 trunk: the service IPv6 (FreeSWITCH brackets it)" do
    v4 = %{auth_mode: "ip", addresses: [%{host: "198.51.100.9"}]}
    v6 = %{auth_mode: "ip", addresses: [%{host: "2001:db8::50"}]}
    assert Helpers.carrier_from(v4) == %{"sip_invite_domain" => "203.0.113.5"}
    assert Helpers.carrier_from(v6) == %{"sip_invite_domain" => "2001:db8::5"}

    reg = %{auth_mode: "registration", addresses: [%{host: "2001:db8::50"}]}
    assert Helpers.carrier_from(reg) == %{"sip_invite_domain" => "2001:db8::50"}

    # No service IPv6: FreeSWITCH's own.
    Application.put_env(:qpbx, QPBX.Telephony.Service, ips: ["203.0.113.5"])
    assert Helpers.carrier_from(v6) == %{}
  end

  test "a carrier's leg names the carrier (with its port when not 5060), an IPv6 one through Kamailio" do
    v4 = %{auth_mode: "ip", addresses: [%{host: "198.51.100.9", port: 5090}]}
    v6 = %{auth_mode: "ip", addresses: [%{host: "2001:db8::50", port: 5090}]}

    assert Helpers.carrier_leg(%{}, v4, "+15551234567") ==
             "[sip_route_uri=sip:127.0.0.1:5060]sofia/qpbx/+15551234567@198.51.100.9:5090"

    vars = Map.put(Helpers.carrier_from(v6), "origination_caller_id_number", "+97231234567")

    assert Helpers.carrier_leg(vars, v6, "+15551234567") ==
             "[origination_caller_id_number=+97231234567," <>
               "sip_invite_from_uri=<sip:+97231234567@[2001:db8::5]>," <>
               "sip_invite_to_uri=<sip:+15551234567@[2001:db8::50]:5090>]" <>
               "sofia/qpbx6/+15551234567@127.0.0.1:5060"
  end

  test "a registration trunk may name its account in From, the number shown beside it; SRTP required" do
    trunk = %QPBX.Core.Trunk{
      auth_mode: "registration",
      username: "100000_my office",
      from_account: true,
      srtp: true,
      addresses: [%{host: "sip.carrier.example", port: 5061}]
    }

    vars = &Helpers.carrier_vars(&1, "+15550001111", "t", "+15551234567", "local")
    dial = Helpers.carrier_leg(vars.(trunk), trunk, "15551234567")
    assert dial =~ "sip_invite_from_uri=<sip:100000_my%20office@sip.carrier.example>"
    assert dial =~ "sip_h_P-Asserted-Identity=<sip:+15550001111@sip.carrier.example>"
    assert dial =~ "rtp_secure_media=mandatory"

    v6 = %{trunk | addresses: [%{host: "2001:db8::50", port: 5061}]}

    assert Helpers.carrier_leg(vars.(v6), v6, "15551234567") =~
             "sip_invite_from_uri=<sip:100000_my%20office@[2001:db8::50]>"

    # Its account is a number at a domain that is not the address called (#116).
    ims = %{trunk | username: "+15550100116", domain: "ims.example"}
    dial = Helpers.carrier_leg(vars.(ims), ims, "15551234567")
    assert dial =~ "sip_invite_from_uri=<sip:+15550100116@ims.example>"
    assert dial =~ "sip_h_P-Asserted-Identity=<sip:+15550001111@ims.example>"
    assert dial =~ "sip_invite_domain=ims.example"
    assert dial =~ "/15551234567@sip.carrier.example"

    plain = Helpers.carrier_leg(vars.(%{trunk | from_account: false, srtp: false}), trunk, "1")
    refute plain =~ ~r/sip_invite_from_uri|P-Asserted|rtp_secure_media/
    # An IP trunk has no account to name.
    refute Map.has_key?(vars.(%{trunk | auth_mode: "ip"}), "sip_invite_from_uri")
  end

  test "only a SIP URI with an IPv6 host keeps its brackets in a dial string" do
    assert Helpers.leg(
             %{"a" => "<sip:+1@[2001:db8::5]>", "b" => "<sip:x]y@[1::2]>", "c" => "[1:2]"},
             "e"
           ) ==
             "[a=<sip:+1@[2001:db8::5]>,b=<sip:xy@1::2>,c=1:2]e"
  end
end

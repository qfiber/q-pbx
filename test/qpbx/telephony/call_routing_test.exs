defmodule QPBX.Telephony.Call.RoutingTest do
  use ExUnit.Case, async: true
  alias QPBX.Telephony.Call.Routing

  @redirect %{"variable_sip_redirect_contact_user_0" => "*97"}

  test "a 302 is followed from phones only, never when a carrier was rung" do
    device = %{
      op: :dial,
      dial: "{sip_route_uri=sip:127.0.0.1:5060}sofia/internal/101-desk@t.test"
    }

    carrier = %{
      op: :dial,
      dial: "[sip_h_X-QPBX-Trunk-Edge=7]sofia/external/15551234567@127.0.0.1:5060",
      trunk_call: %{e164: "+15551234567"}
    }

    mixed = %{device | dial: device.dial <> "," <> carrier.dial}

    assert Routing.redirect_target(@redirect, device) == "*97"
    assert Routing.redirect_target(@redirect, carrier) == nil
    assert Routing.redirect_target(@redirect, mixed) == nil
    agent = %{op: :dial, dial: "[sip_h_X-QPBX-Agent=tls;8.8.8.8;5061;a.b]sofia/qpbx/a@a.b"}
    assert Routing.redirect_target(@redirect, agent) == nil
    assert Routing.redirect_target(%{}, device) == nil
    assert Routing.redirect_target(%{"variable_sip_redirect_contact_user_0" => ""}, device) == nil
  end
end

defmodule QPBX.Notify.Sources.NetworkTest do
  use ExUnit.Case, async: true
  alias QPBX.Events.ExtensionRegistration
  alias QPBX.Notify.Sources.Network

  defp reg(type, device, contact, reason \\ nil, tid \\ "t1"),
    do: %ExtensionRegistration{
      type: type,
      reason: reason,
      tenant_id: tid,
      extension_id: "e-" <> device,
      at: ~U[2026-12-04 12:00:00Z],
      device: device,
      contact: contact
    }

  defp run(events), do: Enum.reduce(events, {[], Network.new()}, &step/2)

  defp step(e, {acts, st}) do
    {more, st} = Network.seen(e, st)
    {acts ++ more, st}
  end

  test "the office's address changes: the phones left at the old one, in one alert; resolved when the last is back" do
    {acts, st} =
      run([
        reg("registered", "90001", "198.51.100.7:56432"),
        reg("registered", "90002", "198.51.100.7:22835"),
        reg("registered", "90003", "198.51.100.7:5060"),
        # 90002 stopped answering: Kamailio reports it gone from where it was reached.
        reg("unregistered", "90002", "sip:198.51.100.7:22835", "expired"),
        # The app on the PC comes back from the new address: 90002 and 90003 are stranded.
        reg("registered", "90001", "sip:203.0.113.189:33576;transport=tls")
      ])

    assert [{:raise, a}] = acts
    assert a.kind == "address_changed" and a.key == "address:198.51.100.7" and a.tenant_id == "t1"
    assert %{from: "198.51.100.7", to: "203.0.113.189", devices: ["90002", "90003"]} = a.data

    # Another phone moving the same way is not a second alert.
    {acts, st} = Network.seen(reg("registered", "90003", "203.0.113.189:5060"), st)
    assert acts == []
    {acts, _st} = Network.seen(reg("registered", "90002", "203.0.113.189:22900"), st)
    assert acts == [{:resolve, "t1", "address:198.51.100.7"}]
  end

  test "nothing to say: a phone moving alone (a mobile app), a renewal, another tenant, one signed out" do
    {acts, _} =
      run([
        reg("registered", "99001", "100.64.1.2:5060"),
        reg("registered", "99001", "192.0.2.50:5060"),
        reg("registered", "90001", "198.51.100.7:5060"),
        reg("registered", "90001", "198.51.100.7:5060"),
        reg("registered", "90009", "198.51.100.7:5060", nil, "t2"),
        reg("registered", "90002", "198.51.100.7:5061"),
        reg("unregistered", "90002", "198.51.100.7:5061", "unregister"),
        reg("registered", "90001", "203.0.113.1:5060")
      ])

    assert acts == []
  end

  test "addresses from Kamailio's reports" do
    assert Network.ip("198.51.100.7:5060") == "198.51.100.7"
    assert Network.ip("sip:203.0.113.1:33576;transport=tls") == "203.0.113.1"
    assert Network.ip("sip:90002@10.255.0.102:22835") == "10.255.0.102"
    assert Network.ip("[2001:db8::1]:5060") == "2001:db8::1"
    assert Network.ip("2001:db8::1:5060") == "2001:db8::1"
    assert Network.ip(nil) == nil
    assert Network.ip("") == nil
  end
end

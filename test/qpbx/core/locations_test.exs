defmodule QPBX.Core.LocationsTest do
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Events.LocationChanged

  @actor {:system, "test"}

  setup do
    tenant = tenant_fixture()
    scope = Core.scope_for(user_fixture(tenant, "tenant_admin"))
    {:ok, ext} = Core.create_extension(scope, %{number: "101", name: "Dana"}, @actor)
    {:ok, phone, _} = Core.add_device(scope, ext, %{label: "desk", kind: "desk_phone"}, @actor)
    {:ok, app, _} = Core.add_device(scope, ext, %{label: "app", kind: "mobile"}, @actor)
    %{tenant: tenant, scope: scope, ext: ext, phone: phone, app: app}
  end

  defp location!(scope, attrs),
    do:
      elem({:ok, _} = Core.create_location(scope, Map.merge(%{country: "il"}, attrs), @actor), 1)

  test "a civic address, coordinates, networks; checked; audited and announced", %{scope: s} do
    QPBX.Events.subscribe(LocationChanged)

    l =
      location!(s, %{
        name: "Head office",
        city: "Haifa",
        street: "Herzl",
        house_number: "10",
        floor: "3",
        latitude: 32.81,
        longitude: 34.99,
        networks: ["198.51.100.0/24", " 2001:db8::/32 ", ""]
      })

    assert l.country == "IL" and l.networks == ["198.51.100.0/24", "2001:db8::/32"]
    assert_receive {:event, %LocationChanged{change: "created", location_id: id}} when id == l.id

    assert "location.create" in for(
             e <- Core.list_audit_logs(tenant_id: s.tenant_id),
             do: e.action
           )

    {:error, cs} = Core.create_location(s, %{name: "X", country: "Israel", latitude: 91}, @actor)
    assert errors_on(cs)[:country] == ["is a two-letter country code, e.g. GB"]
    assert errors_on(cs)[:longitude] == ["is needed with a latitude"]
    assert errors_on(cs)[:latitude]

    {:error, cs} =
      Core.create_location(s, %{name: "Y", country: "IL", networks: ["nope"]}, @actor)

    assert errors_on(cs)[:networks] == ["nope is not an address or prefix"]
    # The call-back number is one of the company's own.
    {:error, cs} =
      Core.create_location(
        s,
        %{name: "Z", country: "IL", callback_number: "+97221234567"},
        @actor
      )

    assert errors_on(cs)[:callback_number] == ["is not one of this organization's numbers"]
    {:error, cs} = Core.create_location(s, %{name: "Head office", country: "IL"}, @actor)
    assert errors_on(cs)[:name] == ["has already been taken"]
  end

  test "one default; a device's location: network, its own, its extension's, the default", %{
    scope: s,
    ext: ext,
    phone: phone
  } do
    home = location!(s, %{name: "Home"})
    hq = location!(s, %{name: "HQ", is_default: true})
    branch = location!(s, %{name: "Branch", networks: ["198.51.100.0/24"]})
    assert {%{id: id}, :default} = Core.device_location(phone)
    assert id == hq.id

    # A second default replaces the first.
    {:ok, _} = Core.update_location(s, home, %{is_default: true}, @actor)
    assert [%{name: "Home"}] = Enum.filter(Core.list_locations(s), & &1.is_default)

    {:ok, _} = Core.update_extension(s, ext, %{location_id: hq.id}, @actor)
    assert {%{name: "HQ"}, :extension} = Core.device_location(reload(phone))
    {:ok, _} = Core.set_device_location(s, phone.id, home.id, @actor)
    assert {%{name: "Home"}, :device} = Core.device_location(reload(phone))

    # Registered from the branch's network: there while it stays; elsewhere, back to its own.
    QPBX.Events.subscribe(LocationChanged)
    Core.device_registered(s.tenant_id, "101-desk", "sip:198.51.100.7:5060;transport=udp")
    assert {%{name: "Branch"}, :network} = Core.device_location(reload(phone))

    assert_receive {:event, %LocationChanged{change: "device", location_id: b}}
                   when b == branch.id

    Core.device_registered(s.tenant_id, "101-desk", "sip:192.0.2.9:5060")
    assert {%{name: "Home"}, :device} = Core.device_location(reload(phone))
    Core.device_registered(s.tenant_id, "101-desk", "sip:192.0.2.9:5061")
    # The same place again (a new port): nothing new.
    assert_receive {:event, %LocationChanged{change: "device"}}
    refute_receive {:event, %LocationChanged{change: "device"}}, 50

    # Another company's location cannot be set.
    other = Core.scope_for(user_fixture(tenant_fixture()))
    theirs = location!(other, %{name: "Theirs"})
    assert {:error, cs} = Core.update_extension(s, ext, %{location_id: theirs.id}, @actor)
    assert errors_on(cs)[:location_id]
    assert {:error, _} = Core.set_device_location(s, phone.id, theirs.id, @actor)
    assert {:error, :not_found} = Core.set_device_location(other, phone.id, theirs.id, @actor)

    # Deleted: devices and extensions fall back.
    {:ok, _} = Core.delete_location(s, home, @actor)
    assert {%{name: "HQ"}, :extension} = Core.device_location(reload(phone))
  end

  test "a user sets where their own devices are, not others'", %{
    tenant: t,
    scope: s,
    ext: ext,
    app: app
  } do
    here = location!(s, %{name: "Home"})
    user = user_fixture(t, "tenant_user")
    {:ok, _} = Core.set_user_extension(s, user.id, ext.id, @actor)
    me = Core.scope_for(user)
    assert {:ok, _} = Core.set_my_device_location(me, app.id, here.id, @actor)
    assert {%{name: "Home"}, :device} = Core.device_location(reload(app))

    {:ok, other} = Core.create_extension(s, %{number: "102", name: "Eli"}, @actor)
    {:ok, theirs, _} = Core.add_device(s, other, %{label: "", kind: "desk_phone"}, @actor)
    assert {:error, :not_found} = Core.set_my_device_location(me, theirs.id, here.id, @actor)
  end

  defp reload(d), do: QPBX.Repo.get!(QPBX.Core.Device, d.id)

  test "who rings on an emergency call: the company's own extension or ring group, audited", %{
    scope: s,
    ext: ext,
    phone: phone
  } do
    assert Core.emergency_notify(s) == %{type: nil, id: nil}

    assert {:ok, _} =
             Core.set_emergency_notify(
               s,
               %{emergency_notify_type: "extension", emergency_notify_id: ext.id},
               @actor
             )

    assert Core.emergency_notify(s) == %{type: "extension", id: ext.id}

    assert Enum.any?(
             Core.list_audit_logs(tenant_id: s.tenant_id),
             &(&1.action == "tenant.emergency_notify")
           )

    # Another company's, a ring-group type with an extension's id, no id, an unknown type.
    other = Core.scope_for(user_fixture(tenant_fixture()))
    {:ok, theirs} = Core.create_extension(other, %{number: "201", name: "X"}, @actor)

    for attrs <- [
          %{emergency_notify_type: "extension", emergency_notify_id: theirs.id},
          %{emergency_notify_type: "ring_group", emergency_notify_id: ext.id},
          %{emergency_notify_type: "extension", emergency_notify_id: nil},
          %{emergency_notify_type: "queue", emergency_notify_id: ext.id}
        ],
        do: assert({:error, _} = Core.set_emergency_notify(s, attrs, @actor))

    assert {:ok, _} =
             Core.set_emergency_notify(
               s,
               %{emergency_notify_type: nil, emergency_notify_id: ext.id},
               @actor
             )

    assert Core.emergency_notify(s) == %{type: nil, id: nil}

    # Where a device is, by its login (the call's).
    location!(s, %{name: "HQ", is_default: true})
    assert {%{name: "HQ"}, :default} = Core.login_location(s.tenant_id, "101-desk")
    assert {nil, nil} = Core.login_location(s.tenant_id, "nobody")
    assert phone.id
  end
end

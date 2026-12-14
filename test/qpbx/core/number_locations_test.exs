defmodule QPBX.Core.NumberLocationsTest do
  @moduledoc "The address a carrier keeps for each number (#62): Core, the event, the API, the CSV."
  use QPBX.Web.ConnCase, async: true
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Events.LocationChanged
  alias QPBX.Integrations.Webhooks.Event
  alias QPBX.Web.{CSV, NumberLocationsController}

  @actor {:system, "test"}

  setup do
    p = Core.scope_for(platform_admin_fixture())
    t = tenant_fixture(name: "Acme")
    s = Core.scope_for(user_fixture(t, "tenant_admin"))

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "C", auth_mode: "ip", addresses: [%{host: "192.0.2.70"}]},
        @actor
      )

    dids =
      for n <- ~w(+97248000001 +97248000002) do
        {:ok, d} = Core.create_did(p, %{number: n, trunk_id: trunk.id, tenant_id: t.id}, @actor)
        d
      end

    %{p: p, t: t, s: s, dids: dids}
  end

  test "a number's address: the location with its call-back number, else the default; the event names the numbers it moved",
       %{p: p, t: t, s: s, dids: [d1, d2]} do
    assert [%{number: "+97248000001", location: nil, source: nil}, _] = Core.number_locations(s)
    # The company's warning lists them (#60).
    assert Core.unlocated(s).numbers == [d1.number, d2.number]
    QPBX.Events.subscribe(LocationChanged)

    {:ok, hq} =
      Core.create_location(
        s,
        %{name: "HQ", country: "IL", city: "Haifa", is_default: true},
        @actor
      )

    # Both numbers get the default: both moved.
    assert_receive {:event, %LocationChanged{change: "created", numbers: moved}}

    assert moved == [
             %{number: d1.number, location_id: hq.id},
             %{number: d2.number, location_id: hq.id}
           ]

    {:ok, br} =
      Core.create_location(
        s,
        %{name: "Branch", country: "IL", city: "Eilat", callback_number: d2.number},
        @actor
      )

    assert_receive {:event,
                    %LocationChanged{change: "created", numbers: [%{number: n, location_id: id}]}}

    assert n == d2.number and id == br.id

    assert [
             %{number: "+97248000001", source: "default", location: %{name: "HQ"}},
             %{id: id2, number: "+97248000002", source: "callback", location: %{name: "Branch"}}
           ] = Core.number_locations(s)

    assert {:ok, %{source: "callback"}} = Core.number_location(s, id2)
    assert {:error, :not_found} = Core.number_location(s, Ecto.UUID.generate())
    assert {:error, :not_found} = Core.number_location(s, "x")
    # The platform sees every company's numbers.
    assert [%{tenant_id: tid}, _] = Core.number_locations(p)
    assert tid == t.id

    # The default's address changed: only the number it covers moved.
    {:ok, _} = Core.update_location(s, hq, %{street: "Herzl"}, @actor)
    assert_receive {:event, %LocationChanged{change: "updated", numbers: [%{number: n}]}}
    assert n == d1.number

    # A change that moves no number: none named.
    {:ok, _} = Core.update_location(s, br, %{name: "Branch office"}, @actor)
    assert_receive {:event, %LocationChanged{change: "updated", numbers: []}}

    # Its location deleted: back to the default.
    {:ok, _} = Core.delete_location(s, Core.get_location!(s, br.id), @actor)
    assert_receive {:event, %LocationChanged{change: "deleted", numbers: [%{location_id: id}]}}
    assert id == hq.id

    # The webhook carries them.
    assert {"location.changed", _, %{numbers: [_]}} =
             Event.from(%LocationChanged{
               tenant_id: t.id,
               change: "deleted",
               numbers: [%{number: d2.number, location_id: hq.id}],
               at: DateTime.utc_now()
             })
  end

  test "the CSV: every company's numbers for the platform, the company's own for it", %{
    p: p,
    s: s,
    dids: [_, d2]
  } do
    {:ok, _} =
      Core.create_location(
        s,
        %{
          name: "HQ",
          country: "IL",
          city: "Haifa",
          street: "Herzl",
          house_number: "10",
          floor: "3",
          postcode: "3303110",
          latitude: 32.8191,
          longitude: 34.9983,
          callback_number: d2.number
        },
        @actor
      )

    sample = """
    number,company,location,source,country,region,county,city,district,street,house_number,house_suffix,floor,room,postcode,extra,latitude,longitude\r
    +97248000001,Acme,,none,,,,,,,,,,,,,,\r
    +97248000002,Acme,HQ,callback,IL,,,Haifa,,Herzl,10,,3,,3303110,,32.8191,34.9983\r
    """

    assert Enum.map_join(NumberLocationsController.rows(p), &CSV.line/1) == sample
    assert Enum.map_join(NumberLocationsController.rows(s), &CSV.line/1) == sample
  end

  test "the CSV downloads: platform admins, company admins; not a company's user", %{
    conn: conn,
    t: t
  } do
    pconn = signed_in_conn(conn, platform_admin_fixture())
    assert response(get(pconn, ~p"/platform/numbers/addresses"), 200) =~ "+97248000001,Acme"

    aconn = signed_in_conn(build_conn(), user_fixture(t, "tenant_admin"))
    resp = get(aconn, ~p"/app/locations/numbers")
    assert response(resp, 200) =~ "+97248000002,Acme,,none"
    assert get_resp_header(resp, "content-type") == ["text/csv"]

    uconn = signed_in_conn(build_conn(), user_fixture(t, "tenant_user"))
    assert response(get(uconn, ~p"/app/locations/numbers"), 404)
  end
end

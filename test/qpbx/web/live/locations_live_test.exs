defmodule QPBX.Web.LocationsLiveTest do
  @moduledoc "Locations (#58): the page, a device's and an extension's location, a user's own devices."
  use QPBX.Web.ConnCase, async: true
  import Phoenix.LiveViewTest
  import QPBX.Fixtures
  alias QPBX.Core

  @actor {:system, "test"}

  setup :sign_in_tenant_admin

  test "a location saved with an address and networks; a wrong one refused; removed", %{
    conn: conn,
    scope: s
  } do
    {:ok, view, html} = live(conn, ~p"/app/locations")
    assert html =~ "No locations yet."
    view |> element("#new-location") |> render_click()
    assert_patch(view, ~p"/app/locations/new")

    html =
      view
      |> form("#location-form", location: %{name: "HQ", country: "Israel", networks_text: "x"})
      |> render_submit()

    assert html =~ "is a two-letter country code" and html =~ "x is not an address or prefix"

    html =
      view
      |> form("#location-form",
        location: %{
          name: "HQ",
          country: "il",
          city: "Haifa",
          street: "Herzl",
          house_number: "10",
          is_default: "true",
          networks_text: "198.51.100.0/24, 203.0.113.10"
        }
      )
      |> render_submit()

    assert html =~ "HQ saved." and html =~ "Herzl 10, Haifa, IL" and html =~ "Default"
    assert [%{networks: ["198.51.100.0/24", "203.0.113.10"]} = l] = Core.list_locations(s)

    {:ok, _view, html} = live(conn, ~p"/app/locations/#{l.id}")
    assert html =~ "198.51.100.0/24, 203.0.113.10"
    {:ok, view, _} = live(conn, ~p"/app/locations")
    view |> element("#delete-#{l.id}") |> render_click()
    assert Core.list_locations(s) == []
  end

  test "an extension's location and a device's own, on the extension's page", %{
    conn: conn,
    scope: s
  } do
    {:ok, hq} = Core.create_location(s, %{name: "HQ", country: "IL", is_default: true}, @actor)
    {:ok, home} = Core.create_location(s, %{name: "Home", country: "IL"}, @actor)
    {:ok, ext} = Core.create_extension(s, %{number: "170", name: "Dana"}, @actor)
    {:ok, d, _} = Core.add_device(s, ext, %{label: "app", kind: "mobile"}, @actor)

    {:ok, view, _} = live(conn, ~p"/app/extensions/#{ext.id}")
    assert view |> element("#location-now-#{d.id}") |> render() =~ "Now at HQ (the default)"

    view |> form("#extension-form", extension: %{location_id: home.id}) |> render_submit()

    assert view |> element("#location-now-#{d.id}") |> render() =~
             "Now at Home (the extension&#39;s)"

    view
    |> form("#location-form-#{d.id}", %{device: d.id, location_id: hq.id})
    |> render_change()

    assert view |> element("#location-now-#{d.id}") |> render() =~ "Now at HQ"
    assert {%{name: "HQ"}, :device} = Core.device_location(d)
  end

  test "a user says where their own device is now", %{tenant: t, scope: s} do
    {:ok, home} = Core.create_location(s, %{name: "Home", country: "IL"}, @actor)
    {:ok, ext} = Core.create_extension(s, %{number: "171", name: "Eli"}, @actor)
    {:ok, d, _} = Core.add_device(s, ext, %{label: "app", kind: "mobile"}, @actor)
    user = user_fixture(t, "tenant_user")
    {:ok, _} = Core.set_user_extension(s, user.id, ext.id, @actor)

    conn = signed_in_conn(build_conn(), Core.get_user(user.id))
    {:ok, view, _} = live(conn, ~p"/app/me")

    html =
      view
      |> form("#location-form-#{d.id}", %{device: d.id, location_id: home.id})
      |> render_change()

    assert html =~ "Location saved." and html =~ "Now at Home"
  end

  test "extensions and devices an emergency call would carry no location for, until a default (#60)",
       %{conn: conn, scope: s} do
    {:ok, e} = Core.create_extension(s, %{number: "201", name: "Dana"}, @actor)
    {:ok, _, _} = Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, @actor)
    {:ok, view, _} = live(conn, ~p"/app/locations")
    assert view |> element("#unlocated-extensions") |> render() =~ "201 Dana"
    assert view |> element("#unlocated-devices") |> render() =~ "201 (desk)"
    refute has_element?(view, "#unlocated-numbers")

    {:ok, hq} = Core.create_location(s, %{name: "HQ", country: "IL"}, @actor)
    {:ok, _} = Core.update_extension(s, e, %{location_id: hq.id}, @actor)
    {:ok, view, _} = live(conn, ~p"/app/locations")
    refute has_element?(view, "#unlocated")
    {:ok, _} = Core.update_extension(s, Core.get_extension!(s, e.id), %{location_id: nil}, @actor)
    {:ok, view, _} = live(conn, ~p"/app/locations")
    assert has_element?(view, "#unlocated")

    {:ok, _} = Core.update_location(s, hq, %{is_default: true}, @actor)
    {:ok, view, _} = live(conn, ~p"/app/locations")
    refute has_element?(view, "#unlocated")
  end
end

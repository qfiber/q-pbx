defmodule QPBX.Provisioning.Ht8xxTest do
  @moduledoc "An analog adapter: its ports are devices sharing its MAC, one config for both."
  use QPBX.DataCase, async: true
  import QPBX.Fixtures
  alias QPBX.{Core, Provisioning, Repo}

  @actor {:system, "test"}
  @mac "000b82aabbcc"

  setup do
    t = tenant_fixture()
    scope = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, e1} = Core.create_extension(scope, %{number: "201", name: "Fax"}, @actor)
    {:ok, e2} = Core.create_extension(scope, %{number: "202", name: "Lobby"}, @actor)
    %{scope: scope, e1: e1, e2: e2}
  end

  defp ata(scope, ext, attrs),
    do:
      Core.add_device(
        scope,
        ext,
        Map.merge(%{label: "ata", kind: "ata", mac: @mac}, attrs),
        @actor
      )

  defp fetch(password \\ nil),
    do:
      Provisioning.fetch(%{
        mac: @mac,
        password: password,
        ip: "198.51.100.7",
        user_agent: "Grandstream HT802 1.0.43.11",
        base_url: "https://portal.example.test"
      })

  defp has?(xml, p, v), do: xml =~ "<#{p}>#{v}</#{p}>"

  test "two ports on two extensions: one config, each port its account, fax-safe; one fetch password",
       %{scope: scope, e1: e1, e2: e2} do
    {:ok, p1, pw1} = ata(scope, e1, %{})
    {:ok, p2, pw2} = ata(scope, e2, %{port: 2})
    assert p1.port == 1 and p2.port == 2
    assert Repo.reload!(p1).prov_secret == Repo.reload!(p2).prov_secret

    {:ok, xml} = fetch()
    domain = Core.provisioning_device(@mac).tenant.sip_domain

    for {p, v} <- [
          # Port 1.
          {"P271", "1"},
          {"P35", "201-ata"},
          {"P34", pw1},
          {"P47", domain <> ":5061"},
          {"P130", "2"},
          {"P183", "1"},
          {"P228", "0"},
          {"P4416", "1"},
          {"P133", "0"},
          {"P132", "0"},
          {"P50", "0"},
          {"P57", "8"},
          {"P58", "0"},
          {"P98", "0"},
          # Port 2.
          {"P401", "1"},
          {"P735", "202-ata"},
          {"P734", pw2},
          {"P747", domain <> ":5061"},
          {"P830", "2"},
          {"P443", "1"},
          {"P710", "0"},
          {"P831", "0"},
          {"P757", "8"},
          {"P815", "0"},
          # The adapter.
          {"P212", "2"},
          {"P1361", Repo.reload!(p1).prov_secret},
          {"P20713", "1"},
          {"P64", "customize"}
        ],
        do: assert(has?(xml, p, v), "#{p} should be #{v}")

    # The adapter's fetch with its password closes the window for both ports.
    {:ok, _} = fetch(Repo.reload!(p1).prov_secret)
    assert Repo.reload!(p1).prov_until == nil and Repo.reload!(p2).prov_until == nil
    assert {:error, :unauthorized} = fetch()
  end

  test "a port with no device is switched off", %{scope: scope, e1: e1} do
    {:ok, _, _} = ata(scope, e1, %{port: 2})
    {:ok, xml} = fetch()
    assert has?(xml, "P271", "0") and has?(xml, "P401", "1")
    refute xml =~ "<P35>"
  end

  test "a new password on one port reopens the adapter's window", %{scope: scope, e1: e1, e2: e2} do
    {:ok, p1, _} = ata(scope, e1, %{})
    {:ok, p2, _} = ata(scope, e2, %{port: 2})
    {:ok, _} = fetch(Repo.reload!(p1).prov_secret)
    {:ok, _, _} = Core.reset_device_password(scope, p2.id, @actor)
    assert {:ok, _} = fetch()
  end

  test "a MAC: one device per port, only adapters share it, one organization",
       %{scope: scope, e1: e1, e2: e2} do
    {:ok, _, _} = ata(scope, e1, %{})
    assert {:error, cs} = ata(scope, e2, %{port: 1, label: "other"})
    assert "has already been taken" in errors_on(cs).mac
    assert {:error, cs} = ata(scope, e2, %{port: 3})
    assert "is 1 or 2" in errors_on(cs).port

    assert {:error, cs} = ata(scope, e2, %{kind: "desk_phone"})
    assert "has already been taken" in errors_on(cs).mac

    # Another organization, whose scope cannot see this one's devices.
    other = Core.scope_for(user_fixture(tenant_fixture(), "tenant_admin"))
    {:ok, e} = Core.create_extension(other, %{number: "201", name: "X"}, @actor)
    assert {:error, cs} = ata(other, e, %{port: 2})
    assert "has already been taken" in errors_on(cs).mac
  end

  test "a phone has no port unless a handset of a DECT base; nothing without a MAC",
       %{scope: scope, e1: e1, e2: e2} do
    add = &Core.add_device(scope, &1, Map.merge(%{kind: "desk_phone"}, &2), @actor)
    {:ok, phone, _} = add.(e1, %{label: "desk", mac: "805ec0000001"})
    {:ok, bare, _} = add.(e1, %{label: "bare", kind: "ata", port: 2})
    {:ok, soft, _} = add.(e1, %{label: "soft", kind: "softphone", mac: "805ec0000009", port: 2})
    assert phone.port == nil and bare.port == nil and soft.port == nil

    # A DECT base: its handsets share its MAC, each with its own number.
    {:ok, h1, _} = add.(e1, %{label: "h1", mac: "805ec0000002", port: 1})
    {:ok, h2, _} = add.(e2, %{label: "h2", mac: "805ec0000002", port: 2})
    assert {h1.port, h2.port} == {1, 2}
    assert {:error, cs} = add.(e2, %{label: "h3", mac: "805ec0000002", port: 2})
    assert "has already been taken" in errors_on(cs).mac
    assert {:error, cs} = add.(e2, %{label: "h3", mac: "805ec0000002"})
    assert "has already been taken" in errors_on(cs).mac
    assert {:error, cs} = add.(e2, %{label: "h3", mac: "805ec0000002", port: 11})
    assert errors_on(cs).port != []
    # A phone without a handset number keeps its MAC to itself.
    assert {:error, cs} = add.(e2, %{label: "h4", mac: "805ec0000001", port: 1})
    assert "has already been taken" in errors_on(cs).mac
  end
end

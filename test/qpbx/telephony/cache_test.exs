defmodule QPBX.Telephony.CacheTest do
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.Core
  alias QPBX.Telephony.Cache

  @actor {:system, "test"}

  setup do
    Cache.clear()
    on_exit(&Cache.clear/0)
    t = tenant_fixture()
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "Dana"}, @actor)
    {:ok, _, _} = Core.add_device(s, ext, %{label: "desk", kind: "desk_phone"}, @actor)
    p = %Core.Scope{kind: :platform}

    {:ok, trunk} =
      Core.create_trunk(
        p,
        %{name: "T", auth_mode: "ip", addresses: [%{host: "192.0.2.77"}]},
        @actor
      )

    {:ok, did} =
      Core.create_did(p, %{number: "+97221239876", trunk_id: trunk.id, tenant_id: t.id}, @actor)

    %{t: t, ext: ext, did: did}
  end

  test "a tenant's extensions are read one by one, not handed out with the snapshot", %{
    t: t,
    ext: ext
  } do
    snap = Cache.tenant(t.id)
    assert snap.extensions == {:cached, t.id}
    assert %{id: id, devices: [d]} = Cache.extension(snap, :id, ext.id)
    assert id == ext.id
    assert Cache.extension(snap, :number, "101").id == ext.id
    assert Cache.extension(snap, :login, d.sip_credential.username).id == ext.id
    assert Cache.logins(snap) == [d.sip_credential.username]
    assert Cache.extension(snap, :number, "999") == nil

    # A change drops the entries; a snapshot taken before still finds the extension.
    Cache.clear()
    assert Cache.extension(snap, :number, "101").id == ext.id
  end

  test "the DID index is read by number and by id", %{t: t, did: did} do
    dids = Cache.dids()
    assert dids == :cached
    assert Cache.did(dids, :number, "+97221239876").tenant_id == t.id
    assert Cache.did(dids, :id, did.id).number == "+97221239876"
    Cache.clear()
    assert Cache.did(dids, :id, did.id).id == did.id
    assert Cache.did(dids, :number, "+15550000000") == nil
  end
end

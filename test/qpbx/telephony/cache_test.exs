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

  test "a change during a load: nothing read before it is found after it", %{t: t, ext: ext} do
    me = self()

    # Stops the loading process between its reading of the database and its writing the cache.
    :telemetry.attach(
      "cache-race",
      [:qpbx, :repo, :query],
      fn _, _, %{source: source}, _ ->
        if self() != me and source == "extensions" and !Process.put(:held, true) do
          send(me, {:loading, self()})
          receive do: (:go -> :ok)
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach("cache-race") end)
    load = Task.async(fn -> Cache.tenant(t.id) end)
    assert_receive {:loading, pid}
    Cache.clear()
    send(pid, :go)
    snap = Task.await(load)

    # The old load's leftovers are not served: this reads the database again.
    Repo.update_all(from(e in Core.Extension, where: e.id == ^ext.id), set: [name: "New"])
    assert Cache.extension(snap, :number, "101").name == "New"
    assert Cache.extension(Cache.tenant(t.id), :id, ext.id).name == "New"
  end

  test "lookups while changes keep coming always find what exists", %{t: t, did: did} do
    churn = Task.async(fn -> for _ <- 1..300, do: Cache.clear() end)

    for _ <- 1..100 do
      assert %{number: "101"} = Cache.extension(Cache.tenant(t.id), :number, "101")
      assert [_] = Cache.logins(Cache.tenant(t.id))
      assert %{} = Cache.did(:cached, :number, did.number)
    end

    Task.await(churn)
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

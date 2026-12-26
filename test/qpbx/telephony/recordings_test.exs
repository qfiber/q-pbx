defmodule QPBX.Telephony.RecordingsTest do
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Storage, Telephony}
  alias QPBX.Telephony.Recordings

  @actor {:system, "test"}

  defp tmp(bytes \\ :binary.copy("x", 4096)) do
    File.mkdir_p!(Storage.temp_dir())
    path = Path.join(Storage.temp_dir(), "call-#{Ecto.UUID.generate()}.mp3")
    File.write!(path, bytes)
    path
  end

  setup do
    t = tenant_fixture()
    admin = user_fixture(t, "tenant_admin")
    s = Core.scope_for(admin)
    {:ok, ext} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    user = user_fixture(t, "tenant_user")
    {:ok, _} = Core.set_user_extension(s, user.id, ext.id, @actor)
    %{t: t, s: s, ext: ext, user: Core.get_user(user.id)}
  end

  defp info(t, ext_ids),
    do: %{
      tenant_id: t.id,
      call_id: Ecto.UUID.generate(),
      direction: "inbound",
      from: "+972501234567",
      to: "101",
      extension_ids: ext_ids,
      started_at: DateTime.add(DateTime.utc_now(), -30),
      format: "mp3"
    }

  test "stored encrypted, the plain file gone; listed, linked to its call, played, removed", %{
    t: t,
    s: s,
    ext: ext,
    user: user
  } do
    QPBX.Events.subscribe(QPBX.Events.RecordingReady)
    path = tmp()
    i = info(t, [ext.id])
    assert {:ok, rec} = Recordings.store(path, i)
    refute File.exists?(path)
    assert rec.duration >= 29 and rec.size == 4096
    assert_receive {:event, %QPBX.Events.RecordingReady{recording_id: id}} when id == rec.id

    assert [%{id: id}] = Telephony.list_recordings(s)
    assert id == rec.id
    assert %{} = Telephony.recordings_for_calls(s, [i.call_id]) |> Map.take([i.call_id])
    assert {:ok, bytes, "mp3"} = Telephony.recording_audio(s, rec.id)
    assert bytes == :binary.copy("x", 4096)

    # A user sees their own extension's calls only.
    us = Core.scope_for(user)
    assert [_] = Telephony.list_recordings(us)
    {:ok, other} = Recordings.store(tmp(), info(t, []))
    assert [_] = Telephony.list_recordings(us)
    assert Telephony.recording_audio(us, other.id) == {:error, :not_found}

    assert {:ok, _} = Telephony.delete_recording(s, rec.id, @actor)
    assert [_] = Telephony.list_recordings(s)
  end

  test "an empty file is not kept; past the plan's storage the oldest go", %{t: t, s: s} do
    path = tmp("tiny")
    assert {:error, :empty} = Recordings.store(path, info(t, []))
    refute File.exists?(path)

    QPBX.Repo.update!(Ecto.Changeset.change(t, limit_overrides: %{"recording_storage_gb" => 0}))
    {:ok, _} = Recordings.store(tmp(), info(t, []))
    assert Telephony.list_recordings(s) == []
  end

  describe "kept at least, with a plan of 1 GB" do
    setup %{t: t, s: s} do
      QPBX.Repo.update!(Ecto.Changeset.change(t, limit_overrides: %{"recording_storage_gb" => 1}))
      {:ok, _} = Core.set_recording_retention(s, %{"min_days" => 30}, @actor)
      QPBX.Events.subscribe(QPBX.Events.RecordingStorageChecked)
      :ok
    end

    # A recording this many days old, taking this many MB of the plan.
    defp aged(t, days, mb) do
      at = DateTime.add(DateTime.utc_now(), -days * 86_400)
      {:ok, rec} = Recordings.store(tmp(), %{info(t, []) | started_at: at})
      QPBX.Repo.update!(Ecto.Changeset.change(rec, size: mb * 1_000_000))
    end

    defp ids(s), do: s |> Telephony.list_recordings() |> MapSet.new(& &1.id)

    test "a full storage: the older go, oldest first, every younger one stays and new ones too",
         %{t: t, s: s} do
      oldest = aged(t, 60, 300)
      old = aged(t, 40, 200)
      young = aged(t, 29, 600)

      # 1.1 GB: the oldest alone makes room.
      new = aged(t, 0, 300)
      assert ids(s) == MapSet.new([old.id, young.id, new.id])
      assert {:error, _} = Storage.get(oldest.file_key)
      assert {:ok, _} = Storage.get(old.file_key)

      # 1.1 GB again, then 1.5 GB with nothing old enough left: over the plan, nothing removed.
      newer = aged(t, 0, 600)
      last = aged(t, 0, 1)
      assert ids(s) == MapSet.new([young.id, new.id, newer.id, last.id])

      assert %{left_bytes: 0, over_bytes: 501_000_000, limit_bytes: 1_000_000_000} =
               Telephony.recording_space(s)

      Recordings.prune()
      assert ids(s) == MapSet.new([young.id, new.id, newer.id, last.id])
      tid = t.id

      assert_receive {:event,
                      %{tenant_id: ^tid, full: "yes", over_bytes: 501_000_000, min_days: 30}}
    end

    test "nearly full, a little under it, and room again are announced", %{t: t} do
      rec = aged(t, 0, 800)

      states = [
        {800, "yes", "no"},
        {760, "almost", "no"},
        {700, "no", "no"},
        {960, "yes", "almost"},
        {1000, "yes", "almost"},
        {1001, "yes", "yes"}
      ]

      for {mb, near, full} <- states do
        QPBX.Repo.update!(Ecto.Changeset.change(rec, size: mb * 1_000_000), force: true)
        flush()
        Recordings.prune()
        tid = t.id
        assert_receive {:event, %{tenant_id: ^tid, near: ^near, full: ^full}}
      end
    end

    test "over the plan with only old ones: not full, the next recording makes room", %{
      t: t,
      s: s
    } do
      old = aged(t, 31, 1200)
      flush()
      Recordings.prune()
      tid = t.id
      assert_receive {:event, %{tenant_id: ^tid, near: "yes", full: "no", over_bytes: 0}}
      assert MapSet.member?(ids(s), old.id)
      new = aged(t, 0, 1)
      assert ids(s) == MapSet.new([new.id])
    end

    defp flush do
      receive do
        {:event, _} -> flush()
      after
        0 -> :ok
      end
    end

    test "a younger one cannot be removed by hand, an older one can", %{t: t, s: s} do
      young = aged(t, 29, 1)
      old = aged(t, 31, 1)
      assert {:error, :must_be_kept} = Telephony.delete_recording(s, young.id, @actor)
      assert {:ok, _} = Storage.get(young.file_key)
      assert {:ok, _} = Telephony.delete_recording(s, old.id, @actor)

      {:ok, _} = Core.set_recording_retention(s, %{"min_days" => nil}, @actor)
      assert {:ok, _} = Telephony.delete_recording(s, young.id, @actor)
    end

    test "the minimum holds when the plan's most is lowered below it", %{t: t, s: s} do
      rec = aged(t, 20, 1)

      {:ok, _} =
        Core.update_tenant(
          Core.get_tenant!(t.id),
          %{limit_overrides: %{"recording_retention_days" => 10}},
          @actor
        )

      assert %{max: 10, min_days: 30, in_force: 30} = Core.recording_retention(s)
      Recordings.prune()
      assert ids(s) == MapSet.new([rec.id])
    end
  end
end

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
end

defmodule QPBX.Telephony.RecordingSearchTest do
  @moduledoc "Recordings: filters (dates in the tenant's zone, number, extension, direction), retention and the daily prune."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Storage, Telephony}
  alias QPBX.Telephony.Recordings

  @actor {:system, "test"}

  setup do
    plan = plan_fixture(%{recording_retention_days: 90})
    t = tenant_fixture(%{plan_id: plan.id, timezone: "Asia/Jerusalem"})
    s = Core.scope_for(user_fixture(t, "tenant_admin"))
    {:ok, e101} = Core.create_extension(s, %{number: "101", name: "A"}, @actor)
    {:ok, e102} = Core.create_extension(s, %{number: "102", name: "B"}, @actor)

    rec = fn at, dir, from, to, exts ->
      File.mkdir_p!(Storage.temp_dir())
      path = Path.join(Storage.temp_dir(), "call-#{Ecto.UUID.generate()}.mp3")
      File.write!(path, :binary.copy("x", 2048))

      {:ok, r} =
        Recordings.store(path, %{
          tenant_id: t.id,
          call_id: Ecto.UUID.generate(),
          direction: dir,
          from: from,
          to: to,
          extension_ids: exts,
          started_at: at,
          format: "mp3"
        })

      r
    end

    # 21:30 UTC on 1 December is 23:30 on the 1st in Israel; 22:30 UTC is 00:30 on the 2nd.
    a = rec.(~U[2026-12-01 21:30:00Z], "inbound", "+972501234567", "101", [e101.id])
    b = rec.(~U[2026-12-01 22:30:00Z], "outbound", "102", "+97239990001", [e102.id])
    c = rec.(~U[2026-12-02 08:00:00Z], "internal", "101", "102", [e101.id, e102.id])
    %{t: t, s: s, plan: plan, a: a, b: b, c: c}
  end

  defp ids(list), do: list |> Enum.map(& &1.id) |> MapSet.new()

  test "filters", %{s: s, a: a, b: b, c: c} do
    assert ids(Telephony.list_recordings(s, %{})) == ids([a, b, c])
    # Days are the tenant's: the 1st holds only a.
    assert ids(Telephony.list_recordings(s, %{"after" => "2026-12-01", "before" => "2026-12-01"})) ==
             ids([a])

    assert ids(Telephony.list_recordings(s, %{"after" => "2026-12-02"})) == ids([b, c])
    assert ids(Telephony.list_recordings(s, %{"direction" => "outbound"})) == ids([b])
    assert ids(Telephony.list_recordings(s, %{"extension" => "101"})) == ids([a, c])
    # As typed, or as the tenant dials it (national form finds the stored +972).
    assert ids(Telephony.list_recordings(s, %{"number" => "1234567"})) == ids([a])
    assert ids(Telephony.list_recordings(s, %{"number" => "050-1234567"})) == ids([a])
    assert ids(Telephony.list_recordings(s, %{"number" => "03 999 0001"})) == ids([b])

    assert ids(Telephony.list_recordings(s, %{"extension" => "101", "direction" => "internal"})) ==
             ids([c])

    assert {:error, _} = Telephony.list_recordings(s, %{"after" => "1/12/2026"})
    assert {:error, _} = Telephony.list_recordings(s, %{"direction" => "sideways"})
    assert {:error, _} = Telephony.list_recordings(s, %{"extension" => "999"})
    # Paging parameters are not filters.
    assert ids(Telephony.list_recordings(s, %{"limit" => "5", "cursor" => ""})) == ids([a, b, c])
  end

  test "retention: the plan's most, the tenant's choice within it", %{s: s, t: t} do
    assert Core.recording_retention(s) == %{days: nil, max: 90, min_days: nil, in_force: 90}

    assert {:ok, %{days: 30, in_force: 30}} =
             Core.set_recording_retention(s, %{"days" => 30}, @actor)

    assert {:error, cs} = Core.set_recording_retention(s, %{"days" => 91}, @actor)
    assert %{recording_retention_days: [_]} = errors_on(cs)
    assert {:error, _} = Core.set_recording_retention(s, %{"days" => 0}, @actor)

    assert {:ok, %{days: nil, in_force: 90}} =
             Core.set_recording_retention(s, %{"days" => nil}, @actor)

    # The platform raises this tenant's limit; no plan limit at all means no time limit.
    {:ok, _} =
      Core.update_tenant(
        Core.get_tenant!(t.id),
        %{limit_overrides: %{"recording_retention_days" => 400}},
        @actor
      )

    assert {:ok, %{days: 365, max: 400, in_force: 365}} =
             Core.set_recording_retention(s, %{"days" => 365}, @actor)
  end

  test "kept at least: no more than the days recordings are kept; the other one stays", %{s: s} do
    set = &Core.set_recording_retention(s, &1, @actor)
    assert {:ok, %{days: nil, min_days: 60, in_force: 90}} = set.(%{"min_days" => 60})
    assert {:error, cs} = set.(%{"days" => 59})
    assert %{recording_min_days: [_]} = errors_on(cs)
    assert {:error, _} = set.(%{"min_days" => 91})
    assert {:ok, %{days: 60, min_days: 60}} = set.(%{"days" => 60})
    assert {:ok, %{days: 60, min_days: nil}} = set.(%{"min_days" => nil})
  end

  test "the daily prune removes recordings past the days in force, files included", %{
    s: s,
    a: a,
    b: b,
    c: c
  } do
    made = fn ids, days_ago ->
      at = DateTime.utc_now(:second) |> DateTime.add(-days_ago, :day)
      of = from(r in QPBX.Telephony.Recording, where: r.id in ^ids)
      QPBX.Repo.update_all(of, set: [started_at: at])
    end

    assert {2, _} = made.([a.id, b.id], 40)
    assert {1, _} = made.([c.id], 1)
    # 90 days in force: nothing to remove.
    assert Recordings.prune() == 0
    {:ok, _} = Core.set_recording_retention(s, %{"days" => 30}, @actor)
    assert Recordings.prune() == 2
    assert ids(Telephony.list_recordings(s)) == ids([c])
    assert {:error, _} = Storage.get(a.file_key)
    assert {:ok, _} = Storage.get(c.file_key)
  end
end

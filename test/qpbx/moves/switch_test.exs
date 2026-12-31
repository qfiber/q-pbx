defmodule QPBX.Moves.SwitchTest do
  @moduledoc "The switch: what the directory's row says, the pause in the old cell, and the company in the new one, or not at all."
  use QPBX.DataCase, async: false

  alias QPBX.{Core, Directory, DirectoryNginx, Fixtures, FullCompany, OldCell, Telephony}
  alias QPBX.Core.{Reservations, Scope}
  alias QPBX.Directory.{Cell, Entry}
  alias QPBX.Moves.{Follow, Move, Prepare, Switch}

  @moduletag :capture_log
  @actor {:system, "test"}

  # This installation is the directory and its cell `here`.
  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    here = Repo.one!(Cell)

    {:ok, there, _} =
      Directory.invite_cell(%{name: "there", address: "https://there.example.test"}, @actor)

    there =
      there |> Ecto.Changeset.change(joined_at: now(), fingerprint: "ab") |> Repo.update!()

    %{here: here, there: there}
  end

  defp named(cell, id \\ Ecto.UUID.generate()) do
    for {kind, value} <- [{"slug", "c"}, {"number", "+97231"}] do
      Repo.insert!(%Entry{
        kind: kind,
        value: "#{value}#{System.unique_integer([:positive])}",
        cell_id: cell.id,
        organization_id: id,
        ticket: 1
      })
    end

    id
  end

  defp cell_of(id),
    do:
      Repo.all(
        from e in Entry, where: e.organization_id == ^id, distinct: true, select: e.cell_id
      )

  defp row(id), do: Enum.find(Directory.list_moves(), &(&1.id == id))

  defp back(id, fields),
    do: Repo.update_all(from(m in Directory.Move, where: m.id == ^id), set: fields)

  defp now, do: DateTime.utc_now(:second)
  defp ago(minutes), do: DateTime.add(now(), -minutes, :minute)

  # What a cell says; the answer about this move.
  defp says(cell, id, said) do
    {:ok, %{moves: moves}} = Directory.moves_of(cell, [Map.put(said, "id", id)])
    Enum.find(moves, &(&1.id == id))
  end

  defp prepared(more \\ %{}),
    do: Map.merge(%{"prepared_at" => "now", "trunks" => [], "stands" => []}, more)

  # A move that is prepared and asked for: a first try.
  defp moving(%{here: here, there: there}, attrs \\ %{}) do
    {:ok, %{id: id}} = here |> named() |> Directory.start_move("there", @actor)
    says(here, id, %{"trunks" => []})
    says(there, id, prepared())
    {:ok, %{state: "moving", try: 1}} = Directory.switch_move(id, attrs, @actor)
    id
  end

  describe "the directory" do
    test "switches once, in order, for the cell it goes to only",
         %{here: here, there: there} = c do
      id = moving(c)
      org = row(id).organization_id
      assert %{state: "moving", try: 1, hold: false} = says(here, id, %{"trunks" => []})
      assert {:error, :not_found} = Directory.switch_move(id, %{}, @actor)

      # Not before both did their part, nor for another try or cell.
      assert {:error, :refused} = Directory.move_over(there, id, 1)
      assert %{hold: false} = says(here, id, %{"trunks" => [], "ready" => 1})
      assert %{hold: false} = says(there, id, prepared(%{"ready" => 0}))
      assert %{hold: false} = says(there, id, prepared(%{"ready" => 1}))
      assert {:error, :refused} = Directory.move_over(there, id, 1)
      assert %{hold: true, end_calls: false} = says(here, id, %{"trunks" => []})
      assert %{hold: true} = says(here, id, %{"trunks" => [], "ready" => 1})
      assert %{hold: true, role: "in"} = says(there, id, prepared(%{"ready" => 1}))
      assert {:error, :refused} = Directory.move_over(here, id, 1)
      assert {:error, :refused} = Directory.move_over(there, id, 2)
      assert {:error, :refused} = Directory.move_over(there, "x", 1)
      assert cell_of(org) == [here.id]

      assert :ok = Directory.move_over(there, id, 1)
      assert :ok = Directory.move_over(there, id, 1)
      assert cell_of(org) == [there.id]
      assert %{state: "moved", arrived_at: nil} = row(id)

      # For good.
      assert {:error, :not_found} = Directory.cancel_move(id, @actor)
      assert {:error, :refused} = Directory.give_up_move(there, id, 1, "no")
      back(id, held_at: ago(600))
      assert %{state: "moved"} = says(here, id, %{})

      # Its first list after it does not have the company yet: the names stay all the same.
      later = System.os_time(:microsecond) + 60_000_000
      assert {:ok, _} = Directory.replace_names(there, [], later, true)
      assert cell_of(org) == [there.id]
      assert %{state: "moved"} = says(there, id, prepared(%{"arrived" => true}))
      assert %{arrived_at: %DateTime{}} = row(id)
      assert {:ok, _} = Directory.replace_names(there, [], later, true)
      assert cell_of(org) == []
    end

    test "says what stands in the way", %{here: here, there: there} do
      {:ok, %{id: id}} = here |> named() |> Directory.start_move("there", @actor)

      refused = fn attrs ->
        assert {:error, {:blocked, blocked}} = Directory.switch_move(id, attrs, @actor)
        blocked
      end

      assert [%{code: "not_prepared"}] = refused.(%{})
      [ours, theirs] = [Ecto.UUID.generate(), Ecto.UUID.generate()]
      says(here, id, %{"trunks" => [%{"id" => ours, "name" => "Carrier\n1"}, %{"id" => "x"}, 1]})
      assert [%{code: "not_prepared"}, %{code: "trunks", names: ["Carrier 1"]}] = refused.(%{})

      says(
        there,
        id,
        prepared(%{
          "stands" => ["emergency", "nonsense"],
          "trunks" => [%{"id" => theirs, "name" => "B"}]
        })
      )

      assert [%{code: "emergency"}] = refused.(%{trunks: %{ours => theirs}})
      says(there, id, prepared(%{"trunks" => [%{"id" => theirs, "name" => "B"}]}))
      assert [%{code: "trunks"}] = refused.(%{trunks: %{ours => ours}})

      for attrs <- [%{wait_minutes: -1}, %{pause_minutes: 0}, %{pause_minutes: 121}, %{trunks: 1}],
          do: assert({:error, %Ecto.Changeset{}} = Directory.switch_move(id, attrs, @actor))

      assert %{state: "preparing", begin_at: nil} = row(id)

      # At a time: what then stands in the way ends it.
      asked = %{trunks: %{ours => theirs}, begin_at: DateTime.add(now(), 3600)}
      assert {:ok, %{state: "preparing"}} = Directory.switch_move(id, asked, @actor)
      back(id, begin_at: ago(1))

      assert %{state: "preparing"} =
               says(there, id, prepared(%{"stands" => ["plan"], "trunks" => []}))

      assert %{begin_at: nil, problem: "something stands in the way: plan, trunks"} = row(id)

      says(there, id, prepared(%{"trunks" => [%{"id" => theirs, "name" => "B"}]}))
      {:ok, _} = Directory.switch_move(id, asked, @actor)
      back(id, begin_at: ago(1))

      assert %{state: "moving", trunks: %{^ours => ^theirs}} =
               says(there, id, prepared(%{"trunks" => [%{"id" => theirs, "name" => "B"}]}))
    end

    test "ends a try that takes too long or fails, and the next one starts anew",
         %{here: here, there: there} = c do
      id = moving(c, %{wait_minutes: 5})
      says(there, id, prepared(%{"ready" => 1}))
      back(id, ready_at: ago(6))
      assert %{state: "moving"} = says(here, id, %{"trunks" => []})
      back(id, ready_at: ago(7))
      assert %{state: "preparing", hold: false} = says(here, id, %{"trunks" => []})
      assert %{problem: "it had calls" <> _} = row(id)

      # What was said of the first try does not count for the second.
      {:ok, _} = Directory.switch_move(id, %{wait_minutes: 5, end_calls: true}, @actor)
      assert %{try: 2, problem: nil} = row(id)
      assert %{hold: false} = says(there, id, prepared(%{"ready" => 1}))
      says(there, id, prepared(%{"ready" => 2}))
      assert %{end_calls: false} = says(here, id, %{"trunks" => [], "ready" => 1})
      back(id, ready_at: ago(5))
      assert %{end_calls: true, hold: true} = says(here, id, %{"trunks" => []})
      says(here, id, %{"trunks" => [], "ready" => 2})

      # Too late is noticed by the switch itself.
      back(id, held_at: ago(10))
      assert {:error, :refused} = Directory.move_over(there, id, 2)
      assert %{state: "preparing", problem: "the pause took too long"} = row(id)

      {:ok, _} = Directory.switch_move(id, %{}, @actor)
      assert {:error, :refused} = Directory.give_up_move(there, id, 2, "old news")
      assert :ok = Directory.give_up_move(there, id, 3, "no")
      assert %{state: "preparing", problem: "no"} = row(id)

      # More names than the new cell may hold.
      {:ok, _} = Directory.switch_move(id, %{}, @actor)
      says(there, id, prepared(%{"ready" => 4}))
      says(here, id, %{"trunks" => [], "ready" => 4})
      Repo.update_all(Core.PlatformLimits, set: [directory_names_per_cell: 1])
      assert {:error, :refused} = Directory.move_over(there, id, 4)
      assert %{state: "preparing", problem: "its names" <> _} = row(id)
      assert cell_of(row(id).organization_id) == [here.id]
    end
  end

  describe "the old cell" do
    setup %{there: there} do
      tenant = Fixtures.tenant_fixture()
      scope = %Scope{kind: :tenant, tenant_id: tenant.id}
      {:ok, %{id: id}} = Directory.start_move(tenant.id, "there", @actor)
      # It hears of it, then says what it knows.
      :ok = Follow.look()
      :ok = Follow.look()
      says(there, id, prepared())
      {:ok, _} = Directory.switch_move(id, %{}, @actor)
      says(there, id, prepared(%{"ready" => 1}))
      %{tenant: tenant, scope: scope, id: id}
    end

    defp settled(tenant),
      do:
        Repo.update_all(from(t in Core.Tenant, where: t.id == ^tenant.id),
          set: [moving_at: ago(1)]
        )

    test "waits for its calls, pauses it, and goes on when the switch fails", c do
      admin = Fixtures.user_fixture(c.tenant)
      call = Fixtures.live_call_fixture(c.tenant.id, "100", "101")

      emergency =
        Fixtures.live_call_fixture(c.tenant.id, "102", "112", %{
          emergency: true,
          extension_id: Ecto.UUID.generate()
        })

      :ok = Follow.look()
      assert %{moving_at: nil} = Core.get_tenant(c.tenant.id)
      Fixtures.end_live_call(call)
      wait_until(fn -> Telephony.at_work(c.tenant.id) == 0 end)

      :ok = Follow.look()
      assert Core.suspended?(Core.get_tenant!(c.tenant.id))

      assert {:error, :moving} =
               Core.create_extension(c.scope, %{number: "150", name: "New"}, admin)

      assert Core.list_extensions(c.scope) == []
      assert {:error, :moving} = Core.delete_tenant(Core.get_tenant!(c.tenant.id), admin)
      assert c.tenant.slug in for(%{kind: "slug", value: v} <- Reservations.all(), do: v)

      # Records of the last calls come in first.
      :ok = Follow.look()
      assert %{held_at: nil} = row(c.id)
      settled(c.tenant)
      :ok = Follow.look()
      :ok = Follow.look()
      assert %{held_at: %DateTime{}} = row(c.id)

      # The directory does not answer: it stays as it is.
      address = Directory.membership().address
      Repo.update_all(Directory.Membership, set: [address: DirectoryNginx.closed()])
      :ok = Follow.look()
      assert Core.suspended?(Core.get_tenant!(c.tenant.id))
      Repo.update_all(Directory.Membership, set: [address: address])

      :ok = Directory.give_up_move(c.there, c.id, 1, "no")
      :ok = Follow.look()
      refute Core.suspended?(Core.get_tenant!(c.tenant.id))
      assert {:ok, _} = Core.create_extension(c.scope, %{number: "150", name: "New"}, admin)
      Fixtures.end_live_call(emergency)
    end

    test "knows that it is gone, and never takes it back", c do
      :ok = Follow.look()
      settled(c.tenant)
      :ok = Follow.look()
      :ok = Follow.look()
      assert :ok = Directory.move_over(c.there, c.id, 1)
      :ok = Follow.look()
      assert %{moved_to: "there"} = gone = Core.get_tenant!(c.tenant.id)
      assert Core.suspended?(gone)
      assert Reservations.all() |> Enum.filter(&(&1.organization == c.tenant.id)) == []

      Core.resume_tenant_here(c.tenant.id)
      {:ok, _} = Directory.leave(@actor)
      :ok = Follow.look()
      assert Repo.all(Move) == []
      assert %{moved_to: "there", moving_at: %DateTime{}} = Core.get_tenant!(c.tenant.id)
    end

    test "cancelled during the pause, it goes on", c do
      :ok = Follow.look()
      assert Core.suspended?(Core.get_tenant!(c.tenant.id))
      {:ok, _} = Directory.cancel_move(c.id, @actor)
      :ok = Follow.look()
      refute Core.suspended?(Core.get_tenant!(c.tenant.id))
    end
  end

  test "nothing of a paused company is placed or sent on its own; in the new cell it is taken up" do
    tenant = FullCompany.make()
    id = tenant.id
    past = DateTime.add(now(), -60)

    [fax, hook, crm] =
      for {table, fields} <- [
            {"faxes", [direction: "out", status: "queued"]},
            {"webhook_deliveries", [status: "pending"]},
            {"crm_calls", [status: "pending"]},
            {"wakeup_calls", [next_at: past, calling_at: nil]},
            {"reach_calls", [due_at: past, status: "waiting"]},
            {"queue_calls", [callback_status: "waiting", callback_next_at: past]}
          ],
          mine = from(r in table, where: r.tenant_id == type(^id, :binary_id)),
          {1, [row]} <- [Repo.update_all(select(mine, [r], type(r.id, :binary_id)), set: fields)] do
        row
      end
      |> Enum.take(3)

    due = fn ->
      now = now()
      waiting = Telephony.Wakeups.due(now) ++ Telephony.Callbacks.due(now)

      Enum.count(waiting, &(&1.tenant_id == id)) +
        Enum.count(QPBX.Reach.due_tenants(now), &(&1 == id))
    end

    jobs = [
      {Telephony.FaxSend, %{"fax_id" => fax}},
      {QPBX.Integrations.Webhooks.Worker, %{"delivery_id" => hook}},
      {QPBX.Integrations.Crm.Worker, %{"call_id" => crm}}
    ]

    assert due.() == 3
    :ok = Core.hold_tenant(id)
    assert due.() == 0

    for {worker, args} <- jobs do
      job = %Oban.Job{args: args, attempt: 1, max_attempts: 3}
      assert worker.perform(job) == {:snooze, 60}
    end

    :ok = Core.resume_tenant_here(id)
    assert due.() == 3
    :ok = Telephony.take_up_faxes(id)
    :ok = QPBX.Integrations.take_up(id)

    for {worker, args} <- jobs,
        do: assert(Repo.get_by(Oban.Job, worker: inspect(worker), args: args, state: "available"))
  end

  describe "the new cell" do
    setup %{there: there} do
      tenant = FullCompany.make()
      copy = OldCell.copy(tenant.id)
      OldCell.leave(tenant, copy)
      {url, agent} = OldCell.start(copy)
      there |> Ecto.Changeset.change(address: url) |> Repo.update!()
      # Made here, its names are here.
      Repo.update_all(from(e in Entry, where: e.organization_id == ^tenant.id),
        set: [cell_id: there.id]
      )

      {:ok, %{id: id}} = Directory.start_move(tenant.id, "here", @actor)

      %{tenant: tenant, copy: copy, agent: agent, id: id}
    end

    # As `Follow` would, one after another.
    defp look do
      {:ok, moves} =
        Directory.ask_moves(
          for m <- Repo.all(Move),
              do: %{
                id: m.id,
                ready: m.ready_try,
                arrived: m.arrived_at != nil,
                prepared_at: m.prepared_at,
                trunks: [],
                stands: []
              }
        )

      :ok = Follow.take(moves)
      Repo.one!(Move)
    end

    # Not over HTTPS: the tests have one database connection, and the transaction waits for the answer.
    defp enter(move, c),
      do: Switch.enter(move, fn -> Directory.move_over(c.here, c.id, move.try) end)

    defp held(c) do
      assert :ok = Prepare.step(look())
      look()
      says(c.there, c.id, %{"trunks" => []})
      {:ok, _} = Directory.switch_move(c.id, %{}, @actor)
      assert %{state: "moving", hold: false} = move = look()
      assert :ok = Prepare.step(move)
      look()
      says(c.there, c.id, %{"trunks" => [], "ready" => 1})
      assert %{hold: true} = look()
    end

    test "has it, with its names, once the last changes came", c do
      move = held(c)
      # Changed until the pause.
      [%{"row" => row} = line] = c.copy.rows["tenants"]

      paused =
        row
        |> Jason.decode!()
        |> Map.merge(%{"moving_at" => "2026-12-31T10:00:00", "name" => "Last name"})

      [[text]] = Repo.query!("SELECT $1::text::jsonb::text", [Jason.encode!(paused)]).rows
      Agent.update(c.agent, &put_in(&1.rows["tenants"], [%{line | "row" => text}]))

      assert :ok = enter(move, c)

      assert %{name: "Last name", moving_at: nil, moved_to: nil} =
               here = Core.get_tenant!(c.tenant.id)

      refute Core.suspended?(%{here | suspended_at: nil})
      assert cell_of(c.tenant.id) == [c.here.id]
      assert %{state: "moved"} = row(c.id)

      # Its files are its own: no move removes them.
      assert %{arrived_at: %DateTime{}, state: "moved"} = look()
      assert %{arrived_at: %DateTime{}} = row(c.id)
      assert Repo.query!("SELECT count(*) FROM move_files").rows == [[0]]
      assert Prepare.step(look()) == :ok
      :ok = Follow.take([])
      :ok = QPBX.Moves.Arrival.drop(Repo.one!(Move))
      assert Repo.all(Move) == []
      for {key, plain} <- c.copy.files, do: assert(QPBX.Storage.get(key) == {:ok, plain})
    end

    test "does not have it when the directory says no, and then nothing changed", c do
      move = held(c)
      back(c.id, held_at: ago(11))
      assert {:error, "the try was over"} = enter(move, c)
      assert Core.get_tenant(c.tenant.id) == nil
      assert cell_of(c.tenant.id) == [c.there.id]
      assert %{state: "preparing"} = look()
      assert %{state: "preparing", problem: "the pause" <> _} = row(c.id)
    end

    test "has it later when it is switched but the answer was lost", c do
      move = held(c)
      assert {:error, "closed"} = Switch.enter(move, fn -> {:error, "closed"} end)
      assert Core.get_tenant(c.tenant.id) == nil
      # As the cell asks, over HTTPS; and once more.
      assert :ok = Directory.ask_switch(c.id, 1)
      assert :ok = Directory.ask_switch(c.id, 1)
      assert {:error, :refused} = Directory.ask_switch(c.id, 2)
      assert %{state: "moved"} = look()

      # Nothing more is asked of the old cell.
      Agent.update(c.agent, &%{&1 | left: %{"buckets" => 0}})
      moved = Repo.one!(Move)
      # But by a cell that was restored from a backup of before: what it has may be less.
      assert {:error, "the other cell" <> _} = Prepare.step(%{moved | copied_try: nil})
      assert :ok = Prepare.step(moved)
      assert Core.get_tenant(c.tenant.id)
    end

    test "gives up what its database does not take", c do
      move = held(c)
      # A company of that name that the directory does not know of.
      Core.Tenant
      |> struct(Map.take(c.tenant, [:name, :slug, :timezone, :plan_id]))
      |> Map.put(:sip_domain, "other.example.test")
      |> Repo.insert!()

      assert {:error, "the new cell's database does not take it" <> _} = Prepare.step(move)
      assert %{state: "preparing", problem: "the new cell's" <> _} = row(c.id)
    end

    test "gives up when it goes on changing", c do
      move = held(c)
      # A cell whose digests are never what it sends.
      Agent.update(c.agent, &Map.put(&1, :other, "locations"))
      assert {:error, "it goes on changing" <> _} = Prepare.step(move)
      assert %{state: "moving"} = row(c.id)
      assert Core.get_tenant(c.tenant.id) == nil
    end
  end

  defp wait_until(fun, left \\ 100) do
    cond do
      fun.() -> :ok
      left == 0 -> flunk("not in time")
      true -> Process.sleep(10) && wait_until(fun, left - 1)
    end
  end
end

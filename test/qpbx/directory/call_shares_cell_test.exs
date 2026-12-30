defmodule QPBX.Directory.CallSharesCellTest do
  @moduledoc "A cell's side of a reseller's calls at once (G-7): admission by its share, what it reports and takes."
  use QPBX.DataCase, async: false
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Directory.{CallShare, CallShares, Heartbeat, Membership}
  alias QPBX.Events.LimitReached
  alias QPBX.Telephony.{Admission, Cache}

  @moduletag :capture_log
  @actor {:system, "t"}

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    plan = plan_fixture()
    %{plan: plan, r: reseller(plan, 10)}
  end

  defp reseller(plan, limit),
    do: %{plan_ids: [plan.id], max_concurrent_calls: limit} |> reseller_admin_fixture() |> elem(0)

  defp copy(r, attrs),
    do: r |> Ecto.Changeset.change(Map.put(attrs, :from_directory, true)) |> Repo.update!()

  defp mine(r), do: r |> Repo.reload!() |> then(&{&1.calls_share, &1.calls_grant})

  describe "in a cell" do
    setup %{r: r, plan: plan} do
      t = tenant_fixture(%{plan_id: plan.id})
      {:ok, t} = Core.update_tenant(t, %{reseller_id: r.id}, @actor)
      copy(r, %{})
      Cache.clear()
      %{t: t}
    end

    # From here on a cell of a directory that answers so.
    defp cell_of(shares), do: DirectoryNginx.cell_at(%{shares: shares}, fn _ -> %{} end)

    defp says(r, share, grant),
      do: [%{id: r.id, share: share, grant: grant, proof: "p#{grant}"}]

    defp admit(t, emergency? \\ false),
      do: t.id |> Cache.tenant() |> Admission.admit_call(:internal, nil, emergency?)

    defp call(t) do
      test = self()

      pid =
        spawn_link(fn ->
          send(test, {:admitted, self(), admit(t)})
          receive do: (:end -> :ok)
        end)

      assert_receive {:admitted, ^pid, :ok}, 5_000
      pid
    end

    test "admission goes by the share, and says so; never told one, by the whole limit", %{
      r: r,
      t: t
    } do
      QPBX.Events.subscribe(LimitReached)
      copy(r, %{max_concurrent_calls: 3})
      Cache.clear()
      for _ <- 1..2, do: call(t)
      :ok = QPBX.Telephony.put_call_shares(%{r.id => 2})
      assert admit(t) == {:reject, "NORMAL_CIRCUIT_CONGESTION"}

      assert_receive {:event,
                      %LimitReached{limit: "reseller_max_concurrent_calls", detail: "cell_share"}}

      assert Enum.any?(Core.list_audit_logs(), fn e ->
               e.action == "call.refused" and e.changes["detail"] == "cell_share"
             end)

      assert admit(t, true) == :ok

      # The emergency call counts too: the whole limit is full.
      :ok = QPBX.Telephony.put_call_shares(%{r.id => nil})
      assert {:reject, _} = admit(t)
      assert_receive {:event, %LimitReached{limit: "reseller_max_concurrent_calls", detail: nil}}
    end

    test "a new leader starts with the share in the database", %{r: r, t: t} do
      copy(r, %{calls_share: 0, calls_grant: 1})
      assert {:reject, _} = admit(t)
      :ok = QPBX.Telephony.put_call_shares(%{r.id => 5})
      {:ok, _} = Heartbeat.init(nil)
      assert {:reject, _} = admit(t)
    end

    test "it reports its calls and takes the share, at once lower, its calls in progress still its own",
         %{
           r: r,
           t: t
         } do
      calls = for _ <- 1..3, do: call(t)
      cell_of(fn _ -> says(r, 5, 1) end)
      CallShares.beat()
      assert_received {:shares, [first]}

      assert first == %{
               "id" => r.id,
               "calls" => 3,
               "share" => 3,
               "grant" => 0,
               "asking" => true,
               "proof" => nil
             }

      assert mine(r) == {5, 1}

      # Given up: reported again at once, with the proof.
      assert_received {:shares, [%{"share" => 5, "grant" => 1, "proof" => "p1"}]}
      cell_of(fn _ -> says(r, 1, 1) end)
      CallShares.beat()
      assert mine(r) == {1, 1}
      assert_received {:shares, [%{"share" => 5}]}
      assert_received {:shares, [%{"share" => 3, "calls" => 3, "asking" => true}]}
      assert {:reject, _} = admit(t)

      # One ends: no new one in its place.
      send(hd(calls), :end)
      ref = Process.monitor(hd(calls))
      assert_receive {:DOWN, ^ref, _, _, _}
      assert {:reject, _} = admit(t)
      CallShares.beat()
      assert_received {:shares, [%{"share" => 2, "calls" => 2}]}

      # More only with a new number.
      cell_of(fn _ -> says(r, 9, 1) end)
      CallShares.beat()
      assert mine(r) == {1, 1}
      cell_of(fn _ -> says(r, 9, 2) end)
      CallShares.beat()
      assert mine(r) == {9, 2}
      assert admit(t) == :ok
    end

    test "restored from a backup it holds what it is told, not what it had", %{r: r} do
      copy(r, %{calls_share: 9, calls_grant: 2, calls_proof: "p2"})
      cell_of(fn _ -> says(r, 3, 5) end)
      CallShares.beat()
      assert mine(r) == {3, 5}
    end

    test "a reseller removed on the directory: its share goes with it", %{r: r, t: t} do
      copy(r, %{calls_share: 0, calls_grant: 3, calls_proof: "p3"})
      :ok = QPBX.Telephony.put_call_shares(%{r.id => 0})
      cell_of(fn _ -> says(r, 4, 4) end)
      had = hd(CallShares.held())
      assert :ok = Core.SharedResellers.write([], [])
      assert %{directory_removed_at: %DateTime{}, calls_proof: nil} = Repo.reload!(r)
      # Also when an answer was still on its way.
      refute Core.put_reseller_call_share(had, %{share: 4, grant: 4, proof: "p4"})
      assert mine(r) == {nil, 0}
      CallShares.ask()
      assert admit(t) == :ok
    end

    test "between heartbeats it asks only when the share is nearly full or refused a call", %{
      r: r,
      t: t
    } do
      copy(r, %{calls_share: 3, calls_grant: 1})
      cell_of(fn _ -> says(r, 3, 1) end)
      CallShares.ask()
      refute_received {:shares, _}
      for _ <- 1..2, do: call(t)
      CallShares.ask()
      assert_received {:shares, [%{"calls" => 2}]}

      copy(Repo.reload!(r), %{calls_share: 10})
      CallShares.ask()
      refute_received {:shares, _}
    end

    test "a refused call makes the heartbeat's process ask", %{r: r, t: t} do
      copy(r, %{calls_share: 0, calls_grant: 1})
      cell_of(fn _ -> says(r, 4, 2) end)
      pid = start_supervised!(Heartbeat)
      Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), pid)
      send(pid, :share)
      :sys.get_state(pid)
      refute_received {:shares, _}
      assert {:reject, _} = admit(t)
      send(pid, :share)
      :sys.get_state(pid)
      assert_received {:shares, [%{"calls" => 0, "share" => 0}]}
      assert mine(r) == {4, 2}
      assert admit(t) == :ok
    end

    test "a directory that is down, older, or answers anything else changes nothing", %{
      r: r,
      plan: plan
    } do
      own = reseller(plan, 5)
      copy(r, %{calls_share: 4, calls_grant: 2})
      good = %{id: r.id, share: 1, grant: 3}

      for bad <- [
            nil,
            "x",
            [%{id: r.id, share: 1}],
            [%{good | share: -1}],
            [%{good | grant: 1_000_000_001}],
            [good, %{good | id: own.id}],
            says(r, 9, 1),
            []
          ] do
        cell_of(fn _ -> bad end)
        CallShares.beat()
        assert mine(r) == {4, 2}
        assert mine(own) == {nil, 0}
      end

      DirectoryNginx.cell_at(nil, fn _ -> %{} end)
      CallShares.beat()
      Repo.update_all(Membership, set: [address: DirectoryNginx.closed()])
      CallShares.beat()
      assert mine(r) == {4, 2}
    end

    test "leaving the directory: the whole limit again, from the next look on", %{r: r, t: t} do
      copy(r, %{calls_share: 0, calls_grant: 3})
      :ok = QPBX.Telephony.put_call_shares(%{r.id => 0})
      DirectoryNginx.cell()
      Repo.update_all(Membership, set: [address: DirectoryNginx.closed()])
      {:ok, _} = Directory.leave(@actor)
      assert mine(r) == {nil, 0}
      CallShares.ask()
      assert admit(t) == :ok
    end
  end

  test "joined again, maybe as another cell, its numbers start again", %{r: r} do
    copy(r, %{calls_share: 4, calls_grant: 7, calls_proof: "p7"})

    {:ok, _, token} =
      Directory.invite_cell(%{name: "again", address: "https://again.test"}, @actor)

    {:ok, _} = Directory.join(DirectoryNginx.start(), token, @actor)
    assert mine(r) == {4, 0}
    assert Repo.reload!(r).calls_proof == nil
  end

  test "a whole round over HTTPS, the ledger beside the cell", %{r: r} do
    :ok = Directory.put_reseller_cells(r, ["here"], @actor)
    copy(r, %{})
    CallShares.beat()
    # No company here.
    assert mine(r) == {0, 0}
    here = Repo.get_by!(Directory.Cell, name: "here")
    counts = %{"id" => r.id, "tenants" => 1, "extensions" => 0, "numbers" => 0}
    {:ok, [_]} = Directory.reseller_counts(here, [counts])
    CallShares.beat()
    assert mine(r) == {10, 1}
    assert [%{share: 10, grant: 1, used: 0}] = Repo.all(CallShare)
    assert Repo.reload!(r).calls_proof =~ ~r/\A10\.[0-9a-f]{64}\z/
  end
end

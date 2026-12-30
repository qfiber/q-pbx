defmodule QPBX.Directory.CallSharesTest do
  @moduledoc "A reseller's calls at once as one limit over all cells (G-7), on the directory; a cell's side: `CallSharesCellTest`."
  use QPBX.Web.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Ecto.Query, only: [from: 2]
  import QPBX.Fixtures
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Directory.CallShare

  @moduletag :capture_log
  @actor {:system, "t"}

  setup do
    DirectoryNginx.setup_directory()
    DirectoryNginx.join()
    plan = plan_fixture()
    %{plan: plan, r: reseller(plan, 10)}
  end

  defp reseller(plan, limit) do
    n = System.unique_integer([:positive])
    attrs = %{name: "R #{n}", slug: "r#{n}", plan_ids: [plan.id], max_concurrent_calls: limit}
    {:ok, r} = Core.create_reseller(attrs, @actor)
    r
  end

  defp cell(name) do
    {:ok, cell, _} = Directory.invite_cell(%{name: name, address: "https://#{name}.test"}, @actor)

    cell
    |> Ecto.Changeset.change(fingerprint: name, joined_at: DateTime.utc_now(:second))
    |> Repo.update!()
  end

  # Each with a company of the reseller.
  defp cells(r, names) do
    cells = Enum.map(names, &cell/1)
    :ok = Directory.put_reseller_cells(r, names, @actor)
    for c <- cells, do: company(c, r)
    cells
  end

  defp company(cell, r) do
    counts = %{"id" => r.id, "tenants" => 1, "extensions" => 0, "numbers" => 0}
    {:ok, [_]} = Directory.reseller_counts(cell, [counts])
  end

  defp report(id, calls, share, grant, more \\ %{}) do
    %{"id" => id, "calls" => calls, "share" => share, "grant" => grant}
    |> Map.merge(%{"asking" => false, "proof" => nil})
    |> Map.merge(more)
  end

  # What the directory answers a cell about one reseller: {share, grant}, or nil. The cell sends the proof it got with
  # that number; it needs more when its share is full.
  defp told(cell, r, calls, {share, grant}, more \\ %{}) do
    more =
      Map.merge(
        %{"proof" => proof(cell, r, grant), "asking" => calls > 0 and calls >= share},
        more
      )

    {:ok, answer} = Directory.share_calls(cell, [report(r.id, calls, share, grant, more)])

    with [%{id: id} = t] <- answer, true <- id == r.id do
      Process.put({:proof, cell.id, id, t.grant}, t.proof)
      {t.share, t.grant}
    else
      [] -> nil
    end
  end

  defp proof(cell, r, grant), do: Process.get({:proof, cell.id, r.id, grant})

  defp shares(r), do: Map.new(Directory.reseller_calls(r.id), &{&1.cell, &1.share})
  defp limit(r, n), do: {:ok, _} = Core.update_reseller(r, %{max_concurrent_calls: n}, @actor)

  describe "on the directory" do
    # Two idle cells with half of the ten each.
    defp halves(r) do
      [a, b] = cells = cells(r, ["a", "b"])
      assert told(a, r, 0, {0, 0}) == {10, 1}
      assert told(b, r, 0, {0, 0}) == nil
      assert told(a, r, 0, {10, 1}) == {5, 1}
      told(a, r, 0, {5, 1})
      assert told(b, r, 0, {0, 0}) == {5, 1}
      cells
    end

    test "the first gets all; a cell heard later nothing until there is room, then the limit is shared evenly",
         %{r: r} do
      [a, _] = halves(r)
      assert shares(r) == %{"a" => 5, "b" => 5}
      # Nothing new: no new number.
      assert told(a, r, 0, {5, 1}) == {5, 1}
    end

    test "a cell without a company of the reseller gets nothing, until it needs some", %{r: r} do
      [a, b] = halves(r)
      counts = %{"id" => r.id, "tenants" => 0, "extensions" => 0, "numbers" => 0}
      {:ok, _} = Directory.reseller_counts(b, [counts])
      assert told(b, r, 0, {5, 1}) == {0, 1}
      told(b, r, 0, {0, 1})
      assert told(a, r, 0, {5, 1}) == {10, 2}
      # It refused a call.
      assert told(b, r, 0, {0, 1}, %{"asking" => true}) == {0, 1}
      assert told(a, r, 0, {10, 2}) == {1, 2}
      told(a, r, 0, {1, 2})
      assert told(b, r, 0, {0, 1}) == {9, 2}
    end

    test "a full cell gets all but one of the unused calls once the other has given them up", %{
      r: r
    } do
      [a, b] = halves(r)
      # Asked for more, none is free yet.
      assert told(a, r, 5, {5, 1}) == {5, 1}
      assert told(b, r, 0, {5, 1}) == {1, 1}
      assert shares(r)["b"] == 5
      assert told(a, r, 5, {5, 1}) == {5, 1}

      # Only its report frees them.
      told(b, r, 0, {1, 1})
      assert shares(r)["b"] == 1
      assert told(a, r, 5, {5, 1}) == {9, 2}
    end

    test "a raise whose answer was lost is told again, and counts until the cell confirms it", %{
      r: r
    } do
      [a, b] = cells(r, ["a", "b"])
      told(a, r, 0, {0, 0})
      assert told(a, r, 0, {0, 0}) == {10, 1}
      assert shares(r)["a"] == 10
      told(b, r, 9, {0, 0})
      # An old report frees nothing.
      told(a, r, 0, {0, 0})
      assert shares(r) == %{"a" => 10, "b" => 0}
    end

    test "a lower limit: nobody gets more until the sum fits, and it comes down as the cells give up",
         %{r: r} do
      [a, b] = halves(r)
      limit(r, 4)
      assert told(a, r, 5, {5, 1}) == {3, 1}
      assert told(b, r, 0, {5, 1}) == {1, 1}
      assert shares(r) == %{"a" => 5, "b" => 5}
      # Its five calls go on; the other gave up.
      told(b, r, 0, {1, 1})
      told(a, r, 5, {5, 1})
      assert shares(r) == %{"a" => 5, "b" => 1}
      told(a, r, 2, {3, 1})
      assert shares(r) == %{"a" => 3, "b" => 1}
    end

    test "no limit: no shares, but the calls are known; a limit set again goes on from the last ones",
         %{r: r} do
      [a] = cells(r, ["a"])
      assert told(a, r, 0, {0, 0}) == {10, 1}
      limit(r, nil)
      assert told(a, r, 40, {10, 1}) == nil
      assert Directory.reseller_calls(r.id) == [%{cell: "a", used: 40, share: 10}]
      limit(r, 20)
      assert told(a, r, 40, {10, 1}) == {20, 2}
    end

    test "a directory restored from a backup believes the cells, and gives nobody more until it fits",
         %{r: r} do
      [a, b] = halves(r)
      backup = Repo.all(CallShare)
      # The truth goes on: a has nine, b one.
      told(a, r, 5, {5, 1})
      told(b, r, 0, {1, 1})
      assert told(a, r, 5, {5, 1}) == {9, 2}
      Repo.delete_all(CallShare)
      for s <- backup, do: Repo.insert!(s)

      assert told(a, r, 9, {9, 2}) == {9, 2}
      assert shares(r) == %{"a" => 9, "b" => 5}
      assert told(b, r, 0, {1, 1}) == {1, 1}
      assert shares(r) == %{"a" => 9, "b" => 1}
    end

    @tag :capture_log
    test "a higher number counts only with the proof given with it, and only as far as that", %{
      r: r
    } do
      [a, b] = halves(r)
      told(a, r, 5, {5, 1})
      told(b, r, 0, {1, 1})
      assert told(a, r, 5, {5, 1}) == {9, 2}
      mine = proof(a, r, 2)
      theirs = proof(b, r, 1)
      older = [share: 5, grant: 1]
      Repo.update_all(from(s in CallShare, where: s.cell_id == ^a.id), set: older)

      false_ones = [nil, "", "x", "9", "9.", "x.y", "10" <> String.slice(mine, 1..-1//1), theirs]

      for proof <- false_ones do
        log =
          ExUnit.CaptureLog.capture_log(fn ->
            told(a, r, 0, {9, 2}, %{"proof" => proof})
          end)

        assert log =~ "cell a reports 1 share numbers it was not given"
        assert shares(r)["a"] == 5
      end

      # With another number than its own, or a larger share than given.
      told(a, r, 0, {9, 3}, %{"proof" => mine})
      assert shares(r)["a"] == 5
      told(a, r, 9, {1_000, 2}, %{"proof" => mine})
      assert shares(r)["a"] == 9
    end

    test "a cell the reseller was taken off keeps its share until another needs it, and gets no more",
         %{r: r} do
      [a, b] = halves(r)
      :ok = Directory.put_reseller_cells(r, ["b"], @actor)
      assert told(a, r, 5, {5, 1}) == {5, 1}
      limit(r, 20)
      assert told(a, r, 5, {5, 1}) == {5, 1}
      assert told(b, r, 5, {5, 1}) == {15, 2}
      # Busy there: this one gives up all but its calls, or one.
      told(b, r, 15, {15, 2})
      assert told(a, r, 3, {5, 1}) == {3, 1}
      assert told(a, r, 0, {3, 1}) == {1, 1}
    end

    test "a removed cell's share is free; invited and joined again, it starts from nothing", %{
      r: r
    } do
      [a, b] = halves(r)
      {:ok, _} = Directory.remove_cell("a", @actor)
      assert shares(r) == %{"b" => 5}
      assert told(b, r, 0, {5, 1}) == {10, 2}
      report = report(r.id, 0, 5, 1)
      assert Directory.share_calls(a, [report]) == {:error, :unknown_cell}
      again = [removed_at: nil, fingerprint: "a, joined again"]
      Repo.update!(Ecto.Changeset.change(Repo.reload!(a), again))
      # Not before a platform admin lets the reseller in again.
      assert told(a, r, 0, {5, 1}) == nil
      :ok = Directory.put_reseller_cells(r, ["a", "b"], @actor)
      company(a, r)
      # What it was given before counts no more.
      told(a, r, 0, {5, 1})
      assert shares(r) == %{"a" => 0, "b" => 10}
      assert told(a, r, 0, {0, 0}) == nil
      assert told(b, r, 0, {10, 2}) == {5, 2}
      told(b, r, 0, {5, 2})
      assert told(a, r, 0, {0, 0}) == {5, 1}
    end

    test "numbers it was not given are told once for a whole report", %{r: r, plan: plan} do
      [a] = cells(r, ["a"])
      others = for _ <- 1..3, do: reseller(plan, 10)
      for o <- others, do: :ok = Directory.put_reseller_cells(o, ["a"], @actor)
      list = [report(r.id, 0, 0, 0) | for(o <- others, do: report(o.id, 0, 9, 9))]
      log = ExUnit.CaptureLog.capture_log(fn -> {:ok, _} = Directory.share_calls(a, list) end)
      assert [_, _] = String.split(log, "[warning]")
      assert log =~ "cell a reports 3 share numbers it was not given"
    end

    test "with another cell holding the whole limit, one new here is told what it has after five minutes",
         %{r: r} do
      [a, b] = cells(r, ["a", "b"])
      assert told(a, r, 10, {0, 0}) == {10, 1}
      assert told(b, r, 2, {0, 0}) == nil
      long_ago = DateTime.add(DateTime.utc_now(), -301)
      mine = from s in CallShare, where: s.cell_id == ^b.id and not is_nil(s.waiting_at)
      assert {1, _} = Repo.update_all(mine, set: [waiting_at: long_ago])
      assert told(b, r, 2, {0, 0}) == {0, 0}
      assert shares(r) == %{"a" => 10, "b" => 0}
    end

    test "a broken cell keeps at most what the others leave, and touches no other cell's or reseller's",
         c do
      %{r: r, plan: plan} = c
      [a, b] = halves(r)
      other = reseller(plan, 10)
      :ok = Directory.put_reseller_cells(other, ["b"], @actor)
      company(b, other)
      told(b, other, 0, {0, 0})

      highest = 1_000_000_000
      told(a, r, highest, {highest, highest}, %{"asking" => true})
      assert shares(r) == %{"a" => 5, "b" => 5}
      # The other keeps its calls, and gets on as before.
      assert told(b, r, 3, {5, 1}) == {3, 1}
      assert told(b, r, 5, {5, 1}) == {5, 1}

      assert told(a, other, 5, {9, 9}) == nil
      assert told(a, %{id: Ecto.UUID.generate()}, 5, {9, 9}) == nil
      assert shares(other) == %{"b" => 10}
    end

    test "a report of many resellers takes as many queries as of one", %{r: r, plan: plan} do
      [a] = cells(r, ["a"])
      others = for _ <- 1..20, do: reseller(plan, 10)
      for o <- others, do: :ok = Directory.put_reseller_cells(o, ["a"], @actor)
      one = queries(fn -> {:ok, [_]} = Directory.share_calls(a, [report(r.id, 1, 0, 0)]) end)
      list = for o <- others, do: report(o.id, 1, 0, 0)
      many = queries(fn -> assert {:ok, [_ | _]} = Directory.share_calls(a, list) end)
      assert many == one
    end

    defp queries(fun) do
      {test, asked} = {self(), :counters.new(1, [])}
      count = fn _, _, _, _ -> if self() == test, do: :counters.add(asked, 1, 1) end
      :telemetry.attach("count", [:qpbx, :repo, :query], count, nil)
      fun.()
      :telemetry.detach("count")
      :counters.get(asked, 1)
    end

    test "a list of another shape is refused whole; only a cell may ask", %{r: r} do
      [a] = cells(r, ["a"])
      good = report(r.id, 1, 0, 0)

      for bad <- [
            nil,
            "x",
            %{},
            [good, "x"],
            [Map.delete(good, "grant")],
            [Map.delete(good, "asking")],
            [%{good | "proof" => 1}],
            [%{good | "proof" => String.duplicate("x", 101)}],
            [%{good | "id" => "x"}],
            [%{good | "calls" => -1}],
            [%{good | "share" => 1.0}],
            [%{good | "share" => nil}],
            [%{good | "grant" => 1_000_000_001}],
            List.duplicate(good, 501)
          ],
          do: assert(Directory.share_calls(a, bad) == {:error, :invalid_request})

      assert shares(r) == %{}
      mine = DirectoryNginx.escaped(Directory.membership().certificate)

      ask = fn certificate, body ->
        build_conn()
        |> Plug.Test.put_peer_data(%{address: {127, 0, 0, 1}, port: 1, ssl_cert: nil})
        |> put_req_header("x-cell-certificate", certificate)
        |> post("/directory/shares", body)
      end

      assert ask.("x", %{shares: [good]}).status == 401
      assert ask.(mine, %{shares: "x"}).status == 422
      assert ask.(mine, %{shares: [good]}) |> json_response(200) == %{"shares" => []}
    end
  end

  test "the reseller's page and the platform's show the calls of all cells, only the platform's the shares",
       c do
    {r, admin} = reseller_admin_fixture()
    {:ok, r} = Core.finish_reseller_onboarding(r, admin)
    limit(r, 20)
    [a, b] = cells(r, ["a", "b"])
    told(a, r, 3, {0, 0})
    told(b, r, 4, {0, 0})
    told(a, r, 3, {11, 1})
    told(b, r, 4, {0, 0})

    {:ok, _, html} = c.conn |> signed_in_conn(admin) |> live(~p"/reseller")
    assert html =~ "7 of 20"
    refute html =~ "Its share"

    {:ok, view, _} =
      build_conn()
      |> signed_in_conn(platform_admin_fixture())
      |> live(~p"/platform/resellers/#{r.id}")

    assert has_element?(view, "#call-shares", "7 of 20")
    row = view |> element("#call-shares-table tr", "b") |> render()
    assert row =~ ~r/>\s*4\s*</
    assert row =~ ~r/>\s*9\s*</

    limit(Repo.reload!(r), nil)

    {:ok, view, _} =
      live(
        build_conn() |> signed_in_conn(platform_admin_fixture()),
        ~p"/platform/resellers/#{r.id}"
      )

    refute has_element?(view, "#call-shares", "Its share")
  end

  test "the platform's page says when the reseller has fewer calls at once than cells", %{r: r} do
    cells(r, ["a", "b"])

    {:ok, view, _} =
      build_conn()
      |> signed_in_conn(platform_admin_fixture())
      |> live(~p"/platform/resellers/#{r.id}")

    typed = fn n ->
      view |> form("#reseller-form", reseller: %{max_concurrent_calls: n}) |> render_change()
      has_element?(view, "#calls-below-cells", "(2)")
    end

    refute has_element?(view, "#calls-below-cells")
    assert typed.("1")
    refute typed.("2")
    refute typed.("")
    # Only told: it can be saved.
    view |> form("#reseller-form", reseller: %{max_concurrent_calls: "1"}) |> render_submit()
    assert Repo.reload!(r).max_concurrent_calls == 1
  end
end

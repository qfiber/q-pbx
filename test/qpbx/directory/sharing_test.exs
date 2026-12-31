defmodule QPBX.Directory.SharingTest do
  @moduledoc """
  The rules of a reseller's calls at once over cells, played through: cells as honest ones are (`CallShares`), the directory's rows
  in a map. A step of the clock is a second.
  """
  use ExUnit.Case, async: true
  alias QPBX.Directory.Sharing

  @start ~U[2026-12-30 08:00:00.000000Z]

  # `ids`: the cells' ids by name.
  defp world(limit, ids) do
    row = %{share: 0, grant: 0, used: 0, asking: false}
    row = Map.merge(row, %{raised_at: nil, heard_at: nil, waiting_at: nil})

    %{
      limit: limit,
      now: 0,
      rows:
        Map.new(ids, fn {n, id} ->
          {n, Map.merge(row, %{cell_id: id, chosen: true, companies: true})}
        end),
      cells:
        Map.new(ids, fn {n, _} ->
          {n, %{share: nil, grant: 0, proof: nil, calls: 0, refused: false}}
        end),
      wire: []
    }
  end

  defp report(s, n) do
    c = s.cells[n]

    %{
      calls: c.calls,
      share: max(c.share || 0, c.calls),
      grant: c.grant,
      asking: Sharing.near?(Map.put(c, :limit, s.limit)),
      proof: c.proof
    }
  end

  # A proof is the cell, the number and the share it was given: one of another cell, or made up, proves nothing.
  defp answer(s, n, report) do
    now = DateTime.add(@start, s.now)

    given =
      case report.proof do
        {^n, grant, share} when grant == report.grant -> share
        _ -> nil
      end

    row = Sharing.heard(s.rows[n], Map.put(report, :given, given), now)
    others = s.rows |> Map.delete(n) |> Map.values()
    {row, share} = Sharing.grant(row, others, s.limit, now, report.grant == 0)
    told = share && %{share: share, grant: row.grant, proof: {n, row.grant, row.share}}
    {put_in(s.rows[n], row), told}
  end

  defp take(s, _n, nil), do: s
  defp take(s, n, told), do: update_in(s.cells[n], &Map.merge(&1, Sharing.hold(&1, told)))

  # What a cell does with nothing lost: again at once when it was told less.
  defp talk(s, n) do
    before = s.cells[n].share
    {s, told} = answer(s, n, report(s, n))
    s = s |> take(n, told) |> then(&put_in(&1.cells[n].refused, false))
    if s.cells[n].share < before, do: talk(s, n), else: s
  end

  defp call(s, n) do
    update_in(s.cells[n], fn c ->
      if c.calls < min(c.share, s.limit),
        do: %{c | calls: c.calls + 1},
        else: %{c | refused: true}
    end)
  end

  # As many calls as it is let; the first one refused is the last tried.
  defp fill(s, n) do
    Enum.reduce_while(1..s.limit, s, fn _, s ->
      before = s.cells[n].calls
      s = call(s, n)
      {if(s.cells[n].calls > before, do: :cont, else: :halt), s}
    end)
  end

  # Seconds of the clock: each cell's heartbeat once a minute, at its own second, and what it asks in between.
  defp run(s, seconds, each \\ & &1) do
    names = s.cells |> Map.keys() |> Enum.with_index()

    Enum.reduce(1..seconds, s, fn _, s ->
      Enum.reduce(
        names,
        each.(%{s | now: s.now + 1}),
        &if(due?(&2, &1), do: talk(&2, elem(&1, 0)), else: &2)
      )
    end)
  end

  defp due?(s, {n, i}) do
    near? = rem(s.now + i, 5) == 0 and Sharing.near?(Map.put(s.cells[n], :limit, s.limit))
    near? or rem(s.now + i * 7, 60) == 0
  end

  defp believed(s), do: Enum.sum_by(s.cells, fn {_, c} -> c.share || 0 end)
  defp ledger(s), do: Enum.sum_by(s.rows, fn {_, r} -> r.share end)

  # 5,500 cases: seconds here, many times that on a busy CI machine.
  @tag timeout: 300_000
  test "a full cell beside idle ones has the limit less one for each other with companies, within two minutes" do
    for cells <- 1..10,
        limit <- 1..100,
        # Idle first, so all have an even part.
        idle = limit |> world(Map.new(1..cells, &{&1, &1})) |> run(130),
        busy <- 1..cells do
      assert ledger(idle) == limit
      s = run(idle, 120, &fill(&1, busy))

      assert {limit, cells, busy, s.cells[busy].calls} ==
               {limit, cells, busy, max(limit - cells + 1, 1)}

      assert Enum.count(s.cells, fn {_, c} -> c.share > 0 end) == min(limit, cells)
      assert ledger(s) <= limit
    end
  end

  test "it has all of it when the others have no companies, and those that ask share evenly" do
    s = world(100, %{a: 1, b: 2, c: 3})
    alone = put_in(s.rows, Map.new(s.rows, fn {n, r} -> {n, %{r | companies: n == :b}} end))
    s1 = alone |> run(130) |> run(120, &fill(&1, :b))
    assert s1.cells.b.calls == 100

    s2 = s |> run(130) |> run(300, &(&1 |> fill(:a) |> fill(:c)))
    assert s2.cells.b.share == 1
    assert_in_delta s2.cells.a.calls, s2.cells.c.calls, 1
    assert s2.cells.a.calls + s2.cells.c.calls == 99
  end

  test "more cells need calls than there are: each has its turn" do
    for limit <- 1..4, cells <- (limit + 1)..6 do
      :rand.seed(:exsss, {limit, cells, 1})
      names = Enum.to_list(1..cells)

      # In each somebody always tries, and a call lasts about a minute and a half.
      busy = fn s ->
        for n <- names, reduce: s do
          s ->
            ended? = s.cells[n].calls > 0 and :rand.uniform(90) == 1
            s = if ended?, do: update_in(s.cells[n].calls, &(&1 - 1)), else: s
            if s.cells[n].share, do: call(s, n), else: s
        end
      end

      s = limit |> world(Map.new(names, &{&1, &1})) |> run(130)

      {_, had} =
        Enum.reduce(1..20, {s, MapSet.new()}, fn _, {s, had} ->
          s = run(s, 180, busy)
          assert ledger(s) <= limit
          {s, for({n, %{calls: c}} when c > 0 <- s.cells, into: had, do: n)}
        end)

      assert MapSet.size(had) == cells
    end
  end

  test "a silent cell keeps its share, and nothing more is kept for it" do
    # Cut off while it asked for more.
    s = world(100, %{a: 1, b: 2, c: 3}) |> run(130) |> run(6, &fill(&1, :c))
    assert s.rows.c.asking
    kept = s.rows.c.share
    s = %{s | cells: Map.delete(s.cells, :c)} |> run(400, &fill(&1, :a))
    assert s.rows.c.share == kept
    assert s.cells.a.calls == 100 - kept - 1
  end

  test "a cell let in late, or upgraded late, is told nothing until there is room for its calls" do
    for calls <- [0, 3, 40], ids <- [%{a: 1, b: 2}, %{a: 2, b: 1}] do
      s = world(50, ids)
      # The first is told all, though the other never reported.
      s = talk(%{s | now: 1}, :a)
      assert s.cells.a.share == 50
      s = put_in(s.cells.b.calls, calls)
      s = talk(%{s | now: 2}, :b)
      assert s.cells.b.share == nil
      s = run(s, 120)
      assert s.cells.b.share > calls
      assert believed(s) <= 50
    end
  end

  test "a new cell is told nothing for five minutes at most, though another holds the whole limit" do
    for calls <- [0, 3], cut_off? <- [false, true] do
      s = talk(world(10, %{a: 1, b: 2}), :a)
      s = put_in(s.cells.a.calls, 10)
      s = talk(s, :a)
      s = put_in(s.cells.b.calls, calls)
      a = s.cells.a
      s = if cut_off?, do: update_in(s.cells, &Map.delete(&1, :a)), else: s
      # One cut off is silent after 150 seconds: then nothing is left to wait for.
      s = run(s, if(cut_off?, do: 140, else: 290))
      assert s.cells.b.share == nil
      s = run(s, 90)
      assert s.cells.b.share == 0
      assert ledger(s) == 10

      # A call there ends, and it has one like any other.
      s = put_in(s.cells[:a], %{(s.cells[:a] || a) | calls: 9}) |> run(130)
      assert s.cells.b.share == 1
      assert ledger(s) <= 10
    end
  end

  test "a cell the reseller was taken out of keeps its share until others ask, then its calls and one" do
    s = world(20, %{a: 1, b: 2}) |> run(130)
    s = put_in(s.rows.a.chosen, false) |> run(130)
    assert s.cells.a.share == 10
    s = run(s, 130, &fill(&1, :a))
    assert s.cells.a.share == 10
    s = run(put_in(s.cells.a.calls, 4), 130, &fill(&1, :b))
    assert {s.cells.a.share, s.cells.b.calls} == {4, 16}
    s = run(put_in(s.cells.a.calls, 0), 130, &fill(&1, :b))
    assert {s.cells.a.share, s.cells.b.calls} == {1, 19}
  end

  # Any message lost, late, twice or in another order; calls, also emergency ones over the share; limits changed; cells
  # restarted, let in and out, one restored from a backup, the directory too; one cell saying anything.
  describe "whatever happens to the messages" do
    for lie? <- [false, true], restore? <- [false, true] do
      test "honest cells never have more than the limit together (lies: #{lie?}, restores: #{restore?})" do
        for seed <- 1..60, ids <- orders(Enum.take([:a, :b, :c], 2 + rem(seed, 2))) do
          :rand.seed(:exsss, {seed, 7, 2026})

          s =
            world(10, ids)
            |> Map.merge(%{highest: 10, lie?: unquote(lie?), restore?: unquote(restore?)})
            |> Map.merge(%{given: [], saved: nil, unsure: MapSet.new()})

          s =
            Enum.reduce(1..500, s, fn _, s ->
              step(%{s | now: s.now + 1}, :rand.uniform(100)) |> check(s)
            end)

          unless s.lie?, do: settled(s)
        end
      end
    end
  end

  # The calls end and the messages arrive again: all of the limit is given out, one at least to each.
  defp settled(s) do
    s = update_in(s.cells, &Map.new(&1, fn {n, c} -> {n, %{c | calls: 0, refused: false}} end))

    s =
      update_in(s.rows, &Map.new(&1, fn {n, r} -> {n, %{r | chosen: true, companies: true}} end))

    s = run(s, 600)
    assert believed(s) == s.limit
    assert Enum.count(s.cells, fn {_, c} -> c.share > 0 end) == min(s.limit, map_size(s.cells))
  end

  defp orders(names) do
    for ids <- permutations(Enum.to_list(1..length(names))), do: Map.new(Enum.zip(names, ids))
  end

  defp permutations([]), do: [[]]
  defp permutations(list), do: for(x <- list, rest <- permutations(list -- [x]), do: [x | rest])

  # The liar: a. After a restore, once every cell has been heard and answered.
  defp honest(s), do: if(s.lie?, do: Map.delete(s.cells, :a), else: s.cells)

  defp check(s, before) do
    # After a restore a liar can claim what it was given once, not what others have.
    rows = if s.lie? and s.restore?, do: Map.delete(s.rows, :a), else: s.rows
    sum = ledger(%{s | rows: rows})

    if MapSet.size(s.unsure) == 0 do
      for {n, c} <- honest(s), do: assert((c.share || 0) <= s.rows[n].share)
      # Over the limit only after it was lowered or the directory restored, and then never rising.
      was = if MapSet.size(before.unsure) == 0, do: before.highest, else: sum
      assert sum <= max(s.limit, was)
    end

    %{s | highest: sum}
  end

  defp step(s, n) when n <= 35 do
    n = any(s)
    %{s | wire: [{:report, n, if(s.lie? and n == :a, do: lie(s), else: report(s, n))} | s.wire]}
  end

  defp step(%{wire: []} = s, n) when n <= 75, do: s

  defp step(s, n) when n <= 75 do
    i = :rand.uniform(length(s.wire)) - 1
    message = Enum.at(s.wire, i)
    kept = if :rand.uniform(5) == 1, do: s.wire, else: List.delete_at(s.wire, i)
    s = %{s | wire: Enum.take(kept, 12)}
    if :rand.uniform(4) == 1, do: s, else: deliver(message, s)
  end

  defp step(s, n) when n <= 86 do
    n = any(s)
    c = s.cells[n]
    emergency? = :rand.uniform(8) == 1
    if emergency? or c.share == nil, do: update_in(s.cells[n].calls, &(&1 + 1)), else: call(s, n)
  end

  defp step(s, n) when n <= 93,
    do: update_in(s.cells[any(s)].calls, &max(&1 - :rand.uniform(4), 0))

  defp step(s, 94), do: put_in(s.cells[any(s)].calls, 0)
  defp step(s, 95), do: update_in(s.rows[any(s)].chosen, &not/1)
  defp step(s, 96), do: update_in(s.rows[any(s)].companies, &not/1)
  defp step(s, 97), do: %{s | limit: Enum.random([1, 3, 10, 40])}
  defp step(s, 98), do: %{s | saved: s}
  defp step(%{restore?: true, saved: %{} = saved} = s, 99), do: restored(s, any(s), saved)
  defp step(%{restore?: true, saved: %{} = saved} = s, 100), do: restored(s, :directory, saved)
  defp step(s, _), do: s

  # What was on its way is gone with the machine.
  defp restored(s, :directory, saved) do
    rows = Map.new(saved.rows, fn {n, r} -> {n, %{r | chosen: s.rows[n].chosen}} end)
    %{s | rows: rows, wire: [], unsure: s.cells |> Map.keys() |> MapSet.new()}
  end

  defp restored(s, n, saved) do
    wire = Enum.reject(s.wire, &(elem(&1, 1) == n))
    s = put_in(s.cells[n], %{saved.cells[n] | calls: 0})
    %{s | wire: wire, unsure: MapSet.put(s.unsure, n)}
  end

  # Any number, also one of its own earlier proofs, or another cell's.
  defp lie(s) do
    number = fn -> Enum.random([0, 1, 5, 1000, 1_000_000_000]) end
    {_, grant, _} = proof = Enum.random([{:a, number.(), number.()} | s.given])
    made_up = Enum.random([nil, {:b, grant, 1000}])
    near = max(s.rows.a.grant + Enum.random(-1..3), 0)

    # A proof of its own only as it was given.
    {grant, proof} =
      if proof in s.given, do: {grant, proof}, else: {Enum.random([near, number.()]), made_up}

    %{calls: number.(), share: number.(), grant: grant, asking: true, proof: proof}
  end

  defp any(s), do: s.cells |> Map.keys() |> Enum.random()

  defp deliver({:report, n, report}, s) do
    {s, told} = answer(s, n, report)
    # A cell knows its number again once it is answered.
    s = if told, do: %{s | given: Enum.take([told.proof | s.given], 30)}, else: s
    %{s | wire: [{:told, n, told} | s.wire]}
  end

  defp deliver({:told, n, told}, s) do
    s = take(s, n, told)
    s = put_in(s.cells[n].refused, false)
    if told || s.cells[n].share == nil, do: update_in(s.unsure, &MapSet.delete(&1, n)), else: s
  end
end

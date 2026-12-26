defmodule QPBX.Directory.TokenRaceTest do
  # Real connections, not the sandbox's one, or the uses would only take turns.
  use ExUnit.Case, async: false
  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias QPBX.Core.AuditLog
  alias QPBX.Directory
  alias QPBX.Directory.{Authority, Cell, Entry, X509}
  alias QPBX.Repo

  @moduletag :capture_log

  test "several at once make one authority" do
    on_exit(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.delete_all(Authority) end) end)

    certificates =
      1..4
      |> Enum.map(fn _ ->
        Task.async(fn -> Sandbox.unboxed_run(Repo, &Directory.authority_certificate/0) end)
      end)
      |> Task.await_many()

    assert [_] = Enum.uniq(certificates)
  end

  test "of several cells reserving a name at once one gets it" do
    cells = cells(4)

    # Not in the same order: they must not wait for each other in a circle.
    names = for n <- 1..200, do: %{"kind" => "slug", "value" => "race-#{n}"}

    results = at_once(cells, &Directory.reserve_names(&1, Enum.shuffle(names), 1))

    assert Enum.sort(for {:ok, %{taken: taken}} <- results, do: length(taken)) == [
             0,
             200,
             200,
             200
           ]

    winner = Enum.at(cells, Enum.find_index(results, &match?({:ok, %{taken: []}}, &1)))

    owners =
      Sandbox.unboxed_run(Repo, fn ->
        Repo.all(from e in Entry, distinct: true, select: e.cell_id)
      end)

    assert owners == [winner.id]
  end

  test "one email in its two kinds, asked for by two cells at once, goes to one of them" do
    cells = cells(2)

    for n <- 1..20 do
      results =
        at_once(Enum.zip(cells, ~w(user_email reseller_admin_email)), fn {cell, kind} ->
          Directory.reserve_names(cell, [%{"kind" => kind, "value" => "x#{n}@example.com"}], 1)
        end)

      assert Enum.sort(for {:ok, %{taken: taken}} <- results, do: length(taken)) == [0, 1]
    end
  end

  test "requests of one cell at once pass neither of its limits" do
    [cell, other] = cells(2)

    limits =
      Sandbox.unboxed_run(Repo, fn ->
        limits = QPBX.Core.platform_limits()
        attrs = %{directory_names_per_cell: 1000, directory_taken_per_hour: 100}
        {:ok, _} = QPBX.Core.update_platform_limits(attrs, {:system, "t"})
        limits
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        limits
        |> Map.take([:directory_names_per_cell, :directory_taken_per_hour])
        |> QPBX.Core.update_platform_limits({:system, "t"})

        Repo.delete_all(from a in AuditLog, where: a.action == "platform_limits.update")
      end)
    end)

    page = fn range -> for n <- range, do: %{"kind" => "slug", "value" => "p#{n}"} end
    pages = [1..300, 301..600, 601..900, 901..1200]
    results = at_once(pages, &Directory.reserve_names(cell, page.(&1), 1))
    assert Enum.count(results, &match?({:ok, _}, &1)) == 3
    assert Enum.count(results, &(&1 == {:error, :too_many_names})) == 1

    held = Sandbox.unboxed_run(Repo, fn -> Repo.all(from e in Entry, select: e.value) end)
    taken = held |> Enum.take(30) |> Enum.map(&%{"kind" => "slug", "value" => &1})
    results = at_once(1..5, fn _ -> Directory.reserve_names(other, taken, 1) end)
    assert Enum.count(results, &match?({:ok, %{taken: [_ | _]}}, &1)) == 3
    assert Enum.count(results, &(&1 == {:error, :too_many_taken})) == 2
  end

  defp at_once(list, fun) do
    list
    |> Enum.map(&Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> fun.(&1) end) end))
    |> Task.await_many()
  end

  # Cells of their own, gone with their names after the test.
  defp cells(count) do
    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(Cell)
        Repo.delete_all(from a in AuditLog, where: like(a.action, "directory.%"))
      end)
    end)

    Sandbox.unboxed_run(Repo, fn ->
      for n <- 1..count do
        attrs = %{name: "race-#{n}", address: "https://race-#{n}.test"}
        {:ok, cell, _} = Directory.invite_cell(attrs, {:system, "t"})
        cell
      end
    end)
  end

  test "of several uses of a token at once one gets a certificate" do
    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(Cell)
        Repo.delete_all(Authority)
        Repo.delete_all(from a in AuditLog, where: like(a.action, "directory.%"))
      end)
    end)

    {cell, token} =
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, cell, token} =
          Directory.invite_cell(%{name: "race", address: "https://race.test"}, {:system, "t"})

        {cell, token}
      end)

    results =
      1..4
      |> Enum.map(fn _ ->
        Task.async(fn ->
          request = X509.request(X509.new_key())
          Sandbox.unboxed_run(Repo, fn -> Directory.accept_cell(token, request) end)
        end)
      end)
      |> Task.await_many()

    assert [{:ok, certificate, _}] = Enum.filter(results, &match?({:ok, _, _}, &1))
    assert Enum.count(results, &(&1 == {:error, :invalid_token})) == 3

    kept = Sandbox.unboxed_run(Repo, fn -> Repo.get(Cell, cell.id) end)
    assert kept.fingerprint == X509.fingerprint(certificate)
  end
end

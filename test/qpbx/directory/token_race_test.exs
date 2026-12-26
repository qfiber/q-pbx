defmodule QPBX.Directory.TokenRaceTest do
  # Real connections, not the sandbox's one, or the uses would only take turns.
  use ExUnit.Case, async: false
  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias QPBX.Core.AuditLog
  alias QPBX.Directory
  alias QPBX.Directory.{Authority, Cell, Entry, X509}
  alias QPBX.Repo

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
    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(Cell)
        Repo.delete_all(from a in AuditLog, where: like(a.action, "directory.%"))
      end)
    end)

    cells =
      Sandbox.unboxed_run(Repo, fn ->
        for n <- 1..4 do
          attrs = %{name: "race-#{n}", address: "https://race-#{n}.test"}
          {:ok, cell, _} = Directory.invite_cell(attrs, {:system, "t"})
          cell
        end
      end)

    # Not in the same order: they must not wait for each other in a circle.
    names = for n <- 1..200, do: %{"kind" => "slug", "value" => "race-#{n}"}

    results =
      cells
      |> Enum.map(fn cell ->
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Directory.reserve_names(cell, Enum.shuffle(names), 1)
          end)
        end)
      end)
      |> Task.await_many()

    assert Enum.count(results, &(&1 == {:ok, []})) == 1
    assert for({:ok, [_ | _] = taken} <- results, do: length(taken)) == [200, 200, 200]

    winner = Enum.at(cells, Enum.find_index(results, &(&1 == {:ok, []})))

    owners =
      Sandbox.unboxed_run(Repo, fn ->
        Repo.all(from e in Entry, distinct: true, select: e.cell_id)
      end)

    assert owners == [winner.id]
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

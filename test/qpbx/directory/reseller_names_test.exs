defmodule QPBX.Directory.ResellerNamesTest do
  @moduledoc "The names of a directory's own resellers and their admins against those of its cells."
  use ExUnit.Case, async: false
  import QPBX.DataCase, only: [errors_on: 1]
  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias QPBX.{Core, Directory, DirectoryNginx, Repo}
  alias QPBX.Core.{AuditLog, Reseller}
  alias QPBX.Directory.Cell

  @moduletag :capture_log
  @actor {:system, "t"}

  # Real connections: requests at once wait for each other's transactions.
  setup do
    DirectoryNginx.setup_directory()
    Sandbox.mode(Repo, :auto)
    :persistent_term.erase({Directory.Reservations, :member})

    on_exit(fn ->
      for schema <- [Reseller, Cell], do: Repo.delete_all(schema)
      Repo.delete_all(from a in AuditLog, where: a.actor_type in ["system:t", "system:directory"])
      Sandbox.mode(Repo, :manual)
    end)

    {:ok, cell, _} =
      Directory.invite_cell(%{name: "cell-a", address: "https://a.example.test"}, @actor)

    %{cell: cell}
  end

  defp reserve(cell, kind, value) do
    {:ok, %{taken: taken}} =
      Directory.reserve_names(cell, [%{"kind" => kind, "value" => value}], 1)

    if taken == [], do: :reserved, else: :taken
  end

  defp create(slug), do: Core.create_reseller(%{name: slug, slug: slug}, @actor)

  test "a cell is told that the directory's are taken, in every page of its list too", %{
    cell: cell
  } do
    {:ok, r} = create("acme")
    {:ok, _} = Core.update_reseller_brand(r, %{portal_domain: "portal.acme.example"}, @actor)
    {:ok, admin} = Core.create_reseller_admin(r, %{name: "A", email: "Ann@acme.example"}, @actor)

    names = [
      {"slug", "acme"},
      {"domain", "portal.acme.example"},
      {"reseller_admin_email", "ann@acme.example"},
      {"user_email", "ANN@acme.example"}
    ]

    for {kind, value} <- names, do: assert({kind, reserve(cell, kind, value)} == {kind, :taken})
    entries = for {kind, value} <- names, do: %{"kind" => kind, "value" => value}
    assert {:ok, %{taken: [_, _, _, _]}} = Directory.replace_names(cell, entries, 1, true)
    # Another namespace.
    assert reserve(cell, "domain", "acme") == :reserved

    {:ok, _} = Core.delete_reseller_admin(admin, @actor)
    assert reserve(cell, "user_email", "ann@acme.example") == :reserved
    {:ok, _} = Core.delete_reseller(Core.get_reseller!(r.id), @actor)
    assert reserve(cell, "slug", "acme") == :reserved
  end

  test "the directory is told that a cell's are taken", %{cell: cell} do
    for {kind, value} <- [
          {"slug", "acme"},
          {"domain", "portal.acme.example"},
          {"user_email", "ann@acme.example"}
        ],
        do: :reserved = reserve(cell, kind, value)

    assert {:error, cs} = create("acme")
    assert errors_on(cs) == %{slug: ["has already been taken"]}
    assert Core.Reservations.refusal(cs) == :taken
    {:ok, r} = create("bell")
    {:error, cs} = Core.update_reseller_brand(r, %{portal_domain: "portal.acme.example"}, @actor)
    assert errors_on(cs) == %{portal_domain: ["is in use"]}
    {:error, cs} = Core.create_reseller_admin(r, %{name: "A", email: "ann@acme.example"}, @actor)
    assert errors_on(cs) == %{email: ["has already been taken"]}

    # Its other checks answer as ever.
    assert {:error, %Ecto.Changeset{}} = create("bell")
    assert {:error, %Ecto.Changeset{}} = create("Not a slug")

    # A removed cell keeps its names.
    {:ok, _} = Directory.remove_cell("cell-a", @actor)
    assert {:error, _} = create("acme")
  end

  test "a name asked for on the directory and by a cell at once goes to one of them", %{
    cell: cell
  } do
    for n <- 1..20 do
      [made, reserved] =
        [fn -> create("race-#{n}") end, fn -> reserve(cell, "slug", "race-#{n}") end]
        |> Enum.map(&Task.async/1)
        |> Task.await_many()

      assert {elem(made, 0), reserved} in [{:ok, :taken}, {:error, :reserved}]
    end
  end

  test "of two requests on the directory for one name at once one gets it" do
    for n <- 1..10 do
      results =
        1..2
        |> Enum.map(fn i ->
          Task.async(fn ->
            Core.create_reseller(%{name: "R#{n}-#{i}", slug: "twice-#{n}"}, @actor)
          end)
        end)
        |> Task.await_many()

      assert Enum.sort(Enum.map(results, &elem(&1, 0))) == [:error, :ok]
      assert [{:error, %Ecto.Changeset{}}] = Enum.filter(results, &match?({:error, _}, &1))
    end
  end
end

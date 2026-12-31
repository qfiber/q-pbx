defmodule QPBX.Moves.CompanyTest do
  use QPBX.DataCase, async: false

  alias QPBX.{Core, FullCompany, Moves, Storage}
  alias QPBX.Moves.Tables

  @actor {:system, "test"}

  defp read(id) do
    :ok = Moves.read(id, fn table, lines -> send(self(), {:part, table, lines}) end)
    parts()
  end

  defp parts do
    receive do
      {:part, table, lines} -> [{table, lines} | parts()]
    after
      0 -> []
    end
  end

  defp column(table, column, id),
    do: Repo.query!("SELECT #{column} FROM #{table} WHERE tenant_id = $1", [uuid(id)]).rows

  # Out of this cell, with its files. Deleting a company leaves its numbers to the platform and its
  # entries in the audit log, so they go by hand.
  defp leave(tenant) do
    files = for key <- Moves.file_keys(tenant.id), do: {key, elem(Storage.get(key), 1)}

    for t <- ~w(inbound_rules dids audit_logs),
        do: Repo.query!("DELETE FROM #{t} WHERE tenant_id = $1", [uuid(tenant.id)])

    {:ok, _} = Core.delete_tenant(tenant, @actor)
    for {key, _} <- files, do: :ok = Storage.delete(key)
    files
  end

  defp uuid(id), do: Ecto.UUID.dump!(id)

  test "a company comes back whole: every table, every column, secrets and files" do
    tenant = FullCompany.make()
    other = FullCompany.make()
    before = read(tenant.id)
    neighbour = read(other.id)
    assert Enum.map(before, &elem(&1, 0)) == Enum.map(Tables.copied(), & &1.name)

    empty =
      for {name, [%{"row" => row} | _]} <- before,
          name != "tenants",
          {column, nil} <- Jason.decode!(row),
          do: "#{name}.#{column}"

    assert Enum.sort(empty) ==
             ~w(api_keys.reseller_id dids.alias_of_id dids.reseller_id passkeys.platform_admin_id passkeys.reseller_admin_id)

    sealed = column("trunks", "password", tenant.id)

    files = leave(tenant)
    assert length(files) == 9
    assert Enum.map(read(tenant.id), &elem(&1, 0)) == []

    assert :ok = Moves.write(tenant.id, before)
    for {key, plain} <- files, do: assert({:ok, ^key} = Storage.put_as(key, plain))

    assert read(tenant.id) == before
    assert read(other.id) == neighbour
    assert Enum.sort(Moves.file_keys(tenant.id)) == files |> Enum.map(&elem(&1, 0)) |> Enum.sort()
    for {key, plain} <- files, do: assert(Storage.get(key) == {:ok, plain})

    # Encrypted again, and what the app reads is the secret.
    assert column("trunks", "password", tenant.id) != sealed

    assert [%{password: "secret of trunks.password"}] =
             Repo.all(from t in Core.Trunk, where: t.tenant_id == ^tenant.id)
  end

  test "another company's row, an unknown table and a row the database refuses: nothing is written" do
    tenant = FullCompany.make()
    other = FullCompany.make()
    parts = read(tenant.id)
    {_, theirs} = other.id |> read() |> List.keyfind("contacts", 0)
    leave(tenant)

    assert {:error, {:not_this_company, "contacts"}} =
             Moves.write(tenant.id, Enum.take(parts, 10) ++ [{"contacts", theirs}])

    assert {:error, {:unknown_table, "platform_admins"}} =
             Moves.write(tenant.id, Enum.take(parts, 10) ++ [{"platform_admins", []}])

    # Its user is missing.
    assert {:error, {:refused, "user_roles: foreign_key_violation"}} =
             Moves.write(tenant.id, List.keydelete(parts, "users", 0))

    assert read(tenant.id) == []
  end

  test "routes and numbers on the old cell's own trunk take the one chosen here" do
    [old, new] =
      for {name, host} <- [{"old", "192.0.2.1"}, {"new", "192.0.2.2"}] do
        {:ok, trunk} =
          Core.create_trunk(
            %Core.Scope{kind: :platform},
            %{name: name, auth_mode: "ip", addresses: [%{host: host}]},
            @actor
          )

        trunk.id
      end

    tenant =
      FullCompany.make(with: %{{"route_trunks", "trunk_id"} => old, {"dids", "trunk_id"} => old})

    parts = read(tenant.id)
    leave(tenant)

    assert {:error, {:no_trunk, ^old}} = Moves.write(tenant.id, parts)
    assert :ok = Moves.write(tenant.id, parts, %{old => new})
    assert column("route_trunks", "trunk_id", tenant.id) == [[uuid(new)]]
    assert column("dids", "trunk_id", tenant.id) == [[uuid(new)]]
  end
end

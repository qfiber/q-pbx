defmodule QPBX.Moves.TablesTest do
  @moduledoc "A new table, secret or file of a company must be decided on here, or a move would lose it."
  use QPBX.DataCase, async: true

  alias QPBX.Moves.Tables

  defp names, do: Enum.map(Tables.copied(), & &1.name)

  test "every table with a tenant_id is copied or left out with a reason" do
    %{rows: rows} =
      Repo.query!("""
      SELECT c.table_name::text FROM information_schema.columns c JOIN information_schema.tables t USING (table_schema, table_name)
      WHERE c.table_schema = 'public' AND c.column_name = 'tenant_id' AND t.table_type = 'BASE TABLE'
      """)

    known = names() ++ Map.keys(Tables.left_out())
    assert Enum.sort(["tenants" | List.flatten(rows)]) == Enum.sort(known)
  end

  test "a row's foreign keys lead to tables written before it" do
    %{rows: links} =
      Repo.query!("""
      SELECT conrelid::regclass::text, confrelid::regclass::text FROM pg_constraint
      WHERE contype = 'f' AND connamespace = 'public'::regnamespace AND conrelid <> confrelid
      """)

    at = names() |> Enum.with_index() |> Map.new()

    assert [] == for([from, to] <- links, at[from] && at[to] && at[from] < at[to], do: {from, to})
  end

  test "every encrypted column is named as a secret" do
    {:ok, modules} = :application.get_key(:qpbx, :modules)
    # Together: one by one, each waits for the tests beside it, over a minute in CI.
    :ok = Code.ensure_all_loaded(modules)

    encrypted =
      for module <- modules,
          function_exported?(module, :__schema__, 1),
          table = module.__schema__(:source),
          table in names(),
          field <- module.__schema__(:fields),
          module.__schema__(:type, field) == QPBX.Core.Encrypted.Binary,
          uniq: true,
          do: {table, to_string(module.__schema__(:field_source, field))}

    named = for t <- Tables.copied(), s <- t.secrets, do: {t.name, s}
    assert Enum.sort(encrypted) == Enum.sort(named)
  end

  test "every file removed with a company is named as a file" do
    tenant = QPBX.FullCompany.make()
    t = Repo.get!(QPBX.Core.Tenant, tenant.id)

    removed =
      [t.logo_light, t.logo_dark] ++
        QPBX.Telephony.TenantRemoval.file_keys(t.id) ++ QPBX.Fax.tenant_file_keys(t.id)

    assert Enum.sort(Enum.uniq(removed)) ==
             Enum.sort(QPBX.OldCell.files(QPBX.OldCell.copy(t.id).rows))
  end
end

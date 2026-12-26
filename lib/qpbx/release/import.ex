defmodule QPBX.Release.Import do
  @moduledoc """
  The import commands of `QPBX.Release` (FreePBX and 3CX backups, FusionPBX exports), run in the
  running app through `bin/qpbx rpc`: a dry run, or the import with `apply`.
  """

  @actor {:system, "cli"}

  @doc false
  def freepbx_import(slug, path, apply \\ false, only \\ nil) do
    run = fn
      scope when apply -> QPBX.Migration.freepbx_import(scope, path, @actor, only)
      scope -> QPBX.Migration.freepbx_dry_run(scope, path, only)
    end

    import_into(slug, run, apply)
  end

  @doc false
  def fusionpbx_import(slug, path, apply \\ false, only \\ nil) do
    run = fn
      scope when apply -> QPBX.Migration.fusionpbx_import(scope, path, @actor, only)
      scope -> QPBX.Migration.fusionpbx_dry_run(scope, path, only)
    end

    import_into(slug, run, apply)
  end

  @doc false
  def threecx_import(slug, path, apply \\ false, only \\ nil) do
    run = fn
      scope when apply -> QPBX.Migration.threecx_import(scope, path, @actor, only)
      scope -> QPBX.Migration.threecx_dry_run(scope, path, only)
    end

    import_into(slug, run, apply)
  end

  # Run through `qpbx rpc` inside the running app: an error is returned (rpc prints it), never
  # `fail/1`, whose halt would stop the app.
  defp import_into(slug, run, apply) do
    case Enum.find(QPBX.Core.list_tenants(), &(&1.slug == slug)) do
      nil ->
        IO.puts(:stderr, "error: no tenant #{slug}")
        {:error, :no_tenant}

      t ->
        print_import(slug, run.(%QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}), apply)
    end
  end

  defp print_import(_slug, {:error, reason}, _apply) do
    IO.puts(:stderr, "error: not a backup or export this importer can read: #{inspect(reason)}")
    {:error, reason}
  end

  defp print_import(slug, {:ok, %{items: items, stopped: stopped}}, apply) do
    IO.puts(
      if apply, do: "Imported into #{slug}:", else: "Dry run for #{slug} (nothing written):"
    )

    for i <- items do
      IO.puts("  #{i.status}  #{i.kind}  #{i.name}")
      Enum.each(i.notes, &IO.puts("      " <> &1))
    end

    if stopped do
      IO.puts(
        :stderr,
        "error: stopped, the central directory reserved no more: run it again later"
      )

      {:error, :stopped}
    else
      :ok
    end
  end
end

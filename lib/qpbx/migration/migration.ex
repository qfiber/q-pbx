defmodule QPBX.Migration do
  @moduledoc """
  Public API of the migration area: bringing a tenant over from another PBX. FreePBX 15
  to 17 (a backup of its Backup module), one FusionPBX domain (our export) and 3CX 20 (its
  backup): extensions with their devices
  (keeping their SIP secrets), voicemail boxes and greetings, ring groups, IVRs with their
  recordings, time conditions, and the destinations of the tenant's numbers. And from CSV files
  people fill in: extensions with their phones, call features and voicemail (a tenant's), and
  numbers (the platform adds them to trunks and companies; a tenant points its own). Only through
  Core's and Telephony's public functions.
  """
  use Boundary, deps: [QPBX.Core, QPBX.Telephony], exports: []

  alias QPBX.Migration.{Archive, Import, Only, Stop, ThreeCX}
  alias QPBX.Migration.CSV
  alias QPBX.Migration.FreePBX.{Backup, Parse}
  alias QPBX.Migration.FusionPBX

  @doc """
  What importing the backup at `path` into the tenant of `scope` would do, writing nothing:
  `{:ok, %{items: [%{kind, name, status, notes}]}}` or `{:error, reason}` (the backup could not
  be read: `:not_a_backup`, `:legacy_backup` (FreePBX 13 or 14), `{:too_large, name}`, an archive
  error). `only` takes one company's
  part of a backup that served several (`Only`); nil: all of it.
  """
  def freepbx_dry_run(scope, path, only \\ nil),
    do: with_backup(path, &Import.run(scope, Only.apply(&1, only), nil, false))

  @doc "Imports the backup at `path` into the tenant of `scope` (audited as `actor`); the same report."
  def freepbx_import(scope, path, actor, only \\ nil),
    do: with_backup(path, &Import.run(scope, Only.apply(&1, only), actor, true))

  @doc """
  A dry run of the file at `path`: a 3CX backup (the only zip), a FusionPBX export (it holds
  `qpbx-export.json`) or a FreePBX backup.
  """
  def backup_dry_run(scope, path) do
    case kind(path) do
      :threecx -> threecx_dry_run(scope, path)
      :fusionpbx -> fusionpbx_dry_run(scope, path)
      :freepbx -> freepbx_dry_run(scope, path)
    end
  end

  @doc "Imports the file at `path`, any kind (`backup_dry_run/2`), audited as `actor`."
  def backup_import(scope, path, actor) do
    case kind(path) do
      :threecx -> threecx_import(scope, path, actor)
      :fusionpbx -> fusionpbx_import(scope, path, actor)
      :freepbx -> freepbx_import(scope, path, actor)
    end
  end

  defp kind(path) do
    with false <- Archive.zip?(path),
         {:ok, entries} <- Archive.entries(path),
         true <- Enum.any?(entries, &(elem(&1, 0) == "qpbx-export.json")) do
      :fusionpbx
    else
      true -> :threecx
      _ -> :freepbx
    end
  end

  @doc """
  What importing the 3CX version 20 backup at `path` (a `.zip` made without a password) into the
  tenant of `scope` would do, writing nothing; the same report as `freepbx_dry_run/3`, or
  `{:error, reason}` (`:not_a_backup`, `:encrypted`, `{:threecx_version, version}`,
  `{:too_large, name}`). `only` as with FreePBX.
  """
  def threecx_dry_run(scope, path, only \\ nil),
    do: with_threecx(scope, path, &Import.run(scope, Only.apply(&1, only), nil, false))

  @doc "Imports the 3CX backup at `path` into the tenant of `scope` (audited as `actor`)."
  def threecx_import(scope, path, actor, only \\ nil),
    do: with_threecx(scope, path, &Import.run(scope, Only.apply(&1, only), actor, true))

  @doc """
  What importing the FusionPBX export at `path` (one domain, written by
  `priv/migration/fusionpbx-export.sh`) into the tenant of `scope` would do, writing nothing; the
  same report as `freepbx_dry_run/3`, or `{:error, reason}` (`:not_an_export`,
  `{:too_large, name}`, an archive error). `only` as with FreePBX.
  """
  def fusionpbx_dry_run(scope, path, only \\ nil),
    do: with_export(path, &Import.run(scope, Only.apply(&1, only), nil, false))

  @doc "Imports the FusionPBX export at `path` into the tenant of `scope` (audited as `actor`)."
  def fusionpbx_import(scope, path, actor, only \\ nil),
    do: with_export(path, &Import.run(scope, Only.apply(&1, only), actor, true))

  @doc """
  A CSV template to fill in for `kind` (`:extensions` and `:contacts`, a tenant's; `:numbers`,
  the platform's or a tenant's after `scope`): its header and example rows.
  """
  def csv_template(:extensions, _scope), do: CSV.Extensions.template()
  def csv_template(:contacts, _scope), do: CSV.Contacts.template()
  def csv_template(:numbers, scope), do: CSV.Numbers.template(scope)

  @doc "The columns a CSV of `kind` takes in `scope`."
  def csv_columns(:extensions, _scope), do: CSV.Extensions.columns()
  def csv_columns(:contacts, _scope), do: CSV.Contacts.columns()
  def csv_columns(:numbers, scope), do: CSV.Numbers.columns(scope)

  @doc """
  What importing the CSV `text` of `kind` would do, writing nothing: `{:ok, %{items: [item]}}`
  (as `freepbx_dry_run/2`; item kinds `extension`, `did`, `contact` and `file` for columns not
  used) or `{:error, reason}` (the file could not be read: `:empty`, `:too_large`,
  `:too_many_rows`, `:not_utf8`, `:unclosed_quote`, `:missing_number_column`, for contacts
  `:missing_name_column`).
  """
  def csv_dry_run(kind, scope, text), do: csv(kind, scope, text, nil, false)

  @doc "Imports the CSV `text` of `kind` (audited as `actor`); the same report."
  def csv_import(kind, scope, text, actor), do: csv(kind, scope, text, actor, true)

  defp csv(kind, scope, text, actor, apply?) do
    {mod, column} =
      case kind do
        :extensions -> {CSV.Extensions, "number"}
        :numbers -> {CSV.Numbers, "number"}
        :contacts -> {CSV.Contacts, "name"}
      end

    with {:ok, rows} <-
           CSV.parse(text, QPBX.Core.max_upload(:csv), QPBX.Core.platform_limits().csv_rows),
         :ok <- has_column(rows, column) do
      {:ok, Stop.run(fn -> mod.run(scope, rows, actor, apply?) end)}
    end
  end

  defp has_column(rows, column) do
    if Enum.all?(rows, &Map.has_key?(&1.values, column)),
      do: :ok,
      else: {:error, if(column == "name", do: :missing_name_column, else: :missing_number_column)}
  end

  defp with_export(path, fun) do
    with {:ok, e} <- FusionPBX.Export.read(path), do: {:ok, fun.(FusionPBX.Parse.parse(e))}
  rescue
    e in [ErlangError, ArgumentError, Jason.DecodeError] ->
      {:error, {:unreadable, Exception.message(e)}}
  end

  defp with_threecx(scope, path, fun) do
    with {:ok, b} <- ThreeCX.Backup.read(path),
         do: {:ok, fun.(ThreeCX.Parse.parse(b, QPBX.Core.number_rule(scope)))}
  rescue
    e in [ErlangError, ArgumentError] -> {:error, {:unreadable, Exception.message(e)}}
  end

  defp with_backup(path, fun) do
    with {:ok, b} <- Backup.read(path), do: {:ok, fun.(Parse.parse(b))}
  rescue
    e in [ErlangError, ArgumentError, Jason.DecodeError] ->
      {:error, {:unreadable, Exception.message(e)}}
  end
end

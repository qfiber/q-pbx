defmodule QPBX.Migration do
  @moduledoc """
  Public API of the migration area: bringing a tenant over from another PBX. Today FreePBX 15
  to 17, from a backup made by its Backup module (`.tar.gz`): extensions with their devices
  (keeping their SIP secrets), voicemail boxes and greetings, ring groups, IVRs with their
  recordings, time conditions, and the destinations of the tenant's numbers. Only through Core's
  and Telephony's public functions.
  """
  use Boundary, deps: [QPBX.Core, QPBX.Telephony], exports: []

  alias QPBX.Migration.FreePBX.{Backup, Import, Parse}

  @doc """
  What importing the backup at `path` into the tenant of `scope` would do, writing nothing:
  `{:ok, %{items: [%{kind, name, status, notes}]}}` or `{:error, reason}` (the backup could not
  be read: `:not_a_backup`, `{:too_large, name}`, an archive error).
  """
  def freepbx_dry_run(scope, path), do: with_backup(path, &Import.run(scope, &1, nil, false))

  @doc "Imports the backup at `path` into the tenant of `scope` (audited as `actor`); the same report."
  def freepbx_import(scope, path, actor),
    do: with_backup(path, &Import.run(scope, &1, actor, true))

  defp with_backup(path, fun) do
    with {:ok, b} <- Backup.read(path), do: {:ok, fun.(Parse.parse(b))}
  rescue
    e in [ErlangError, ArgumentError, Jason.DecodeError] ->
      {:error, {:unreadable, Exception.message(e)}}
  end
end

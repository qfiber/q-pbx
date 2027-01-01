defmodule QPBX.Telephony.TenantRemoval do
  @moduledoc """
  Deleting a tenant with its stored files: prompts, voicemail messages and greetings, call
  recordings (this area) and faxes (`QPBX.Fax`). The keys are read first, the tenant deleted
  (`QPBX.Core.delete_tenant/2`, its rows cascade), then the files go. A file that cannot be
  removed is logged and left; the tenant is gone either way.
  """
  import Ecto.Query
  require Logger
  alias QPBX.Core.Scope
  alias QPBX.Repo
  alias QPBX.Telephony.{Cdr, Prompt, Recording}
  alias QPBX.Telephony.Voicemail.{Greeting, Message}

  def delete(tenant, actor), do: take(tenant, &QPBX.Core.delete_tenant(&1, actor))

  @doc "A company that is in another cell now (#10)."
  def remove_moved(tenant), do: take(tenant, &QPBX.Core.remove_moved_tenant/1)

  @doc "The keys of all its stored files."
  def all_keys(tenant) do
    logos = Enum.reject([tenant.logo_light, tenant.logo_dark], &is_nil/1)
    Enum.uniq(logos ++ file_keys(tenant.id) ++ QPBX.Fax.tenant_file_keys(tenant.id))
  end

  defp take(tenant, delete) do
    keys = all_keys(tenant)

    with {:ok, t} <- delete.(tenant) do
      # shortcut: a plain hold-music copy in the temp folder (tmpfs) stays until a reboot.
      failed = Enum.reject(keys, &(QPBX.Storage.delete(&1) == :ok))
      if failed != [], do: Logger.error("tenant #{t.id}: #{length(failed)} files not removed")
      {:ok, t, %{files: length(keys) - length(failed)}}
    end
  end

  @doc false
  def file_keys(tid) do
    Scope.run(%Scope{kind: :tenant, tenant_id: tid}, fn ->
      for schema <- [Prompt, Message, Greeting, Recording],
          key <- Repo.all(from r in schema, where: r.tenant_id == ^tid, select: r.file_key),
          do: key
    end) ++
      Scope.run(%Scope{kind: :tenant, tenant_id: tid}, fn ->
        Repo.all(
          from c in Cdr,
            where: c.tenant_id == ^tid and not is_nil(c.recording_key),
            select: c.recording_key
        )
      end)
  end
end

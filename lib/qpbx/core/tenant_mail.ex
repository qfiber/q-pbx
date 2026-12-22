defmodule QPBX.Core.TenantMail do
  @moduledoc """
  A tenant's own email server (`QPBX.Core.MailSettings`): read and saved in its scope (saving
  needs the plan's `smtp` feature; audited without the password), and read without a scope by
  the notify area at each send (`in_use/1`).
  """
  alias QPBX.Core.{Changes, MailSettings, Reseller, Scope}
  alias QPBX.Repo

  def get(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do: Scope.run(scope, fn -> Repo.get(MailSettings, tid) end) || %MailSettings{tenant_id: tid}

  def change(%MailSettings{} = s, attrs \\ %{}), do: MailSettings.changeset(s, attrs)

  def put(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    if QPBX.Core.plan_feature?(QPBX.Core.get_tenant(tid), "smtp"),
      do: Scope.run(scope, fn -> save(change(get(scope), attrs), actor) end),
      else: {:error, :not_in_plan}
  end

  defp save(%{data: %{inserted_at: nil}} = cs, actor),
    do: Changes.insert(cs, actor, "mail_settings.update")

  defp save(cs, actor), do: Changes.update(cs, actor, "mail_settings.update")

  @doc """
  The tenant's server when its emails go through it (its plan has `smtp` and a server is
  saved), else nil (the platform's).
  """
  def in_use(nil), do: nil
  def in_use(%Reseller{}), do: nil

  def in_use(tid) do
    with true <- QPBX.Core.plan_feature?(QPBX.Core.get_tenant(tid), "smtp"),
         %MailSettings{smtp_host: h} = s when is_binary(h) <- Repo.get(MailSettings, tid),
         do: s,
         else: (_ -> nil)
  end
end

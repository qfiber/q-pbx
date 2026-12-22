defmodule QPBX.Core.Suspension do
  @moduledoc """
  Suspending a company or a whole reseller (`docs/RESELLERS.md`, R-1b), by the platform. A
  company is suspended when it is, or its reseller is: its users cannot sign in (their sessions
  end at once) nor its API keys work, its phones' calls are refused except emergency calls,
  and calls to its numbers are refused as not in service. Its data and its phones'
  registrations stay. Audited; call control learns it through `TenantsChanged`.
  """
  import Ecto.Query
  alias QPBX.Core.{Audit, Reseller, ResellerAdmin, Sessions, Tenant, User}
  alias QPBX.Repo

  @doc "Whether a company is suspended, by itself or with its reseller."
  def suspended?(%Tenant{suspended_at: %DateTime{}}), do: true
  def suspended?(%Tenant{reseller_id: nil}), do: false
  def suspended?(%Tenant{reseller: %Reseller{suspended_at: at}}), do: at != nil

  def suspended?(%Tenant{reseller_id: rid}),
    do: Repo.exists?(from r in Reseller, where: r.id == ^rid and not is_nil(r.suspended_at))

  @doc "Suspends a company, or a reseller with every company of it."
  def suspend(%Tenant{} = t, actor), do: set(t, now(), "tenant.suspend", actor, [t.id])

  def suspend(%Reseller{} = r, actor),
    do: set(r, now(), "reseller.suspend", actor, tenant_ids(r))

  @doc "Lifts it (a company under a suspended reseller stays suspended with it)."
  def resume(%Tenant{} = t, actor), do: set(t, nil, "tenant.resume", actor, [t.id])
  def resume(%Reseller{} = r, actor), do: set(r, nil, "reseller.resume", actor, tenant_ids(r))

  defp set(rec, at, action, actor, tids) do
    cs = Ecto.Changeset.change(rec, suspended_at: at)

    result =
      Ecto.Multi.new()
      |> Ecto.Multi.update(:record, cs)
      |> Audit.add(actor, action, :record, cs)
      |> Audit.commit(:record)

    with {:ok, _} <- result do
      if at, do: end_sessions(rec, tids)
      now = DateTime.utc_now()

      for tid <- tids,
          do: QPBX.Events.publish(%QPBX.Events.TenantsChanged{tenant_id: tid, at: now})
    end

    result
  end

  defp end_sessions(rec, tids) do
    Sessions.end_all(:user, from(u in User, where: u.tenant_id in ^tids, select: u.id))

    with %Reseller{id: rid} <- rec do
      admins = from(a in ResellerAdmin, where: a.reseller_id == ^rid, select: a.id)
      Sessions.end_all(:reseller_admin, admins)
    end
  end

  defp tenant_ids(%Reseller{id: id}),
    do: Repo.all(from t in Tenant, where: t.reseller_id == ^id, select: t.id)

  defp now, do: DateTime.utc_now(:second)
end

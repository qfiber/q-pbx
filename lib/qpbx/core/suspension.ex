defmodule QPBX.Core.Suspension do
  @moduledoc """
  Suspending a company or a whole reseller (`docs/RESELLERS.md`, R-1b), by the platform. A
  company is suspended when it is, or its reseller is: its users cannot sign in (their sessions
  end at once) nor its API keys work, its phones' calls are refused except emergency calls,
  and calls to its numbers are refused as not in service. Its data and its phones'
  registrations stay. Audited; call control learns it through `TenantsChanged`.
  """
  import Ecto.Query
  alias QPBX.Core.{Audit, Reseller, ResellerAdmin, Sessions, SharedSettings, Tenant, User}
  alias QPBX.Repo

  @doc "Whether a company is suspended, by itself or with its reseller, or paused or gone (`QPBX.Core.Moving`)."
  def suspended?(%Tenant{suspended_at: %DateTime{}}), do: true
  def suspended?(%Tenant{moving_at: %DateTime{}}), do: true
  def suspended?(%Tenant{reseller_id: nil}), do: false
  def suspended?(%Tenant{reseller: %Reseller{suspended_at: at}}), do: at != nil

  def suspended?(%Tenant{reseller_id: rid}),
    do: Repo.exists?(from r in Reseller, where: r.id == ^rid and not is_nil(r.suspended_at))

  @doc "Whether its people and keys are let in: `:ok`, `{:error, :suspended}` or `{:error, :moving}` (only for now, and not its provider's doing)."
  @spec let_in(Tenant.t()) :: :ok | {:error, :suspended | :moving}
  def let_in(%Tenant{} = t) do
    cond do
      t.moving_at && not suspended?(%{t | moving_at: nil}) -> {:error, :moving}
      suspended?(t) -> {:error, :suspended}
      true -> :ok
    end
  end

  @doc """
  Suspends a company, or a reseller with every company of it. What the platform suspended, a
  reseller (its admin or API key) cannot change: `{:error, :suspended_by_platform}`.
  """
  def suspend(tenant_or_reseller, actor)

  def suspend(%Tenant{suspended_by: "platform"}, %{reseller_id: rid}) when is_binary(rid),
    do: {:error, :suspended_by_platform}

  def suspend(%Tenant{} = t, actor), do: set(t, now(), "tenant.suspend", actor, [t.id])

  def suspend(%Reseller{} = r, actor) do
    with :ok <- SharedSettings.changeable(r),
         do: set(r, now(), "reseller.suspend", actor, tenant_ids(r))
  end

  @doc "Lifts it (a company under a suspended reseller stays suspended with it)."
  def resume(tenant_or_reseller, actor)

  def resume(%Tenant{suspended_by: "platform"}, %{reseller_id: rid}) when is_binary(rid),
    do: {:error, :suspended_by_platform}

  def resume(%Tenant{} = t, actor), do: set(t, nil, "tenant.resume", actor, [t.id])

  def resume(%Reseller{} = r, actor) do
    with :ok <- SharedSettings.changeable(r),
         do: set(r, nil, "reseller.resume", actor, tenant_ids(r))
  end

  defp set(rec, at, action, actor, tids) do
    cs = rec |> Ecto.Changeset.change(suspended_at: at) |> put_by(actor)

    result =
      Ecto.Multi.new()
      |> Ecto.Multi.update(:record, cs)
      |> Audit.add(actor, action, :record, cs)
      |> Audit.commit(:record)

    with {:ok, saved} <- result, do: follow(saved, tids)
    result
  end

  @doc """
  After a change of a reseller that call control or its sessions go by (its suspension, its calls
  limit), also one copied from a directory: ends the sessions if it is suspended, and tells call control.
  """
  @spec follow(Reseller.t()) :: :ok
  def follow(%Reseller{} = r), do: follow(r, tenant_ids(r))

  defp follow(rec, tids) do
    if rec.suspended_at, do: end_sessions(rec, tids)
    now = DateTime.utc_now()

    for tid <- tids,
        do: QPBX.Events.publish(%QPBX.Events.TenantsChanged{tenant_id: tid, at: now})

    :ok
  end

  defp put_by(%{data: %Tenant{}, changes: %{suspended_at: nil}} = cs, _),
    do: Ecto.Changeset.put_change(cs, :suspended_by, nil)

  defp put_by(%{data: %Tenant{}} = cs, actor),
    do:
      Ecto.Changeset.put_change(
        cs,
        :suspended_by,
        if(match?(%{reseller_id: r} when is_binary(r), actor), do: "reseller", else: "platform")
      )

  defp put_by(cs, _), do: cs

  @doc false
  def end_sessions(%Reseller{} = r), do: end_sessions(r, tenant_ids(r))
  def end_sessions(%Tenant{id: id} = t), do: end_sessions(t, [id])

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

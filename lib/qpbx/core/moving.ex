defmodule QPBX.Core.Moving do
  @moduledoc """
  A company that moves to another cell (`QPBX.Moves`, #10): paused here for the last copy, then gone. Either way it is as a
  suspended one (`QPBX.Core.Suspension`: no sign-in, no API, no calls but emergency ones), nobody changes anything of it
  (`QPBX.Core.Audit` refuses: `{:error, :moving}`), and nothing of it is placed or sent on its own. Gone, its names are the other
  cell's (`QPBX.Core.Reservations`), and it is not resumed.
  """
  import Ecto.Query
  alias QPBX.Core.{Audit, Did, SipCredentials, Suspension, Tenant}
  alias QPBX.Events
  alias QPBX.Repo

  @actor {:system, "directory"}

  @doc "Pauses it, unless it is."
  @spec hold(String.t()) :: :ok
  def hold(id),
    do: change(id, dynamic([t], is_nil(t.moving_at)), [moving_at: now()], "move.paused")

  @doc "It goes on here, unless it is gone."
  @spec resume(String.t()) :: :ok
  def resume(id) do
    paused = dynamic([t], not is_nil(t.moving_at) and is_nil(t.moved_to))
    change(id, paused, [moving_at: nil], "move.resumed")
  end

  @doc "It is in the cell of that name now, whose portal is at `address`: phones that still fetch their settings here are sent there."
  @spec gone(String.t(), String.t(), String.t() | nil) :: :ok
  def gone(id, cell, address) do
    fields = [moved_to: cell, moved_address: address]
    # A copy restored from a backup was not paused.
    Repo.update_all(from(t in Tenant, where: t.id == ^id and is_nil(t.moving_at)),
      set: [moving_at: now()]
    )

    change(id, dynamic([t], is_nil(t.moved_to)), fields, "move.gone")
    # The new cell registers its trunks at the carriers now.
    trunks_changed(id)
  end

  @doc "Its rows in the old cell go; its audit entries stay, without the company. Its names are the new cell's: none is released."
  @spec remove(Tenant.t()) :: {:ok, Tenant.t()} | {:error, term()}
  def remove(%Tenant{id: id}) do
    result =
      Repo.transaction(fn ->
        case Repo.one(from t in Tenant, where: t.id == ^id, lock: "FOR UPDATE") do
          %Tenant{moved_to: "" <> _} = t ->
            Repo.insert!(Audit.entry(@actor, "move.removed", t, %{cell: t.moved_to}))
            # Without its company a number would be the platform's here.
            Repo.delete_all(from d in Did, where: d.tenant_id == ^id)
            Repo.delete!(t)

          _ ->
            Repo.rollback(:not_gone)
        end
      end)

    with {:ok, _} <- result do
      Events.publish(%Events.TenantsChanged{tenant_id: id, at: DateTime.utc_now()})
      SipCredentials.announce(id)
    end

    result
  end

  @doc "In the new cell, in the transaction that wrote it: it is no longer paused. `announce/1` after the commit."
  @spec arrived(String.t()) :: :ok
  def arrived(id) do
    {1, [t]} =
      Repo.update_all(from(t in Tenant, where: t.id == ^id, select: t),
        set: [moving_at: nil, moved_to: nil, moved_address: nil]
      )

    Repo.insert!(Audit.entry(@actor, "move.arrived", t, %{}))
    :ok
  end

  @doc "Kamailio and call control learn of it: its domain, its logins, its trunks."
  @spec announce(String.t()) :: :ok
  def announce(id) do
    now = DateTime.utc_now()
    Events.publish(%Events.TenantsChanged{tenant_id: id, at: now})
    SipCredentials.announce(id)
    trunks_changed(id)
    # Its offices' addresses.
    Events.publish(%Events.FirewallChanged{at: now, reason: "a company came from another cell"})
    :ok
  end

  @doc "The companies that are paused or gone."
  @spec ids() :: [String.t()]
  def ids, do: Repo.all(from t in Tenant, where: not is_nil(t.moving_at), select: t.id)

  @doc "The paused ones."
  @spec paused() :: [String.t()]
  def paused,
    do:
      Repo.all(
        from t in Tenant, where: not is_nil(t.moving_at) and is_nil(t.moved_to), select: t.id
      )

  defp change(id, which, fields, action) do
    result =
      Repo.transaction(fn ->
        with {1, [t]} <-
               Repo.update_all(from(t in Tenant, where: t.id == ^id, where: ^which, select: t),
                 set: fields
               ),
             do:
               Repo.insert!(
                 Audit.entry(@actor, action, t, Map.new(Keyword.take(fields, [:moved_to])))
               )
      end)

    with {:ok, %{}} <- result do
      if fields[:moving_at] || fields[:moved_to], do: Suspension.end_sessions(%Tenant{id: id})
      Events.publish(%Events.TenantsChanged{tenant_id: id, at: DateTime.utc_now()})
    end

    :ok
  end

  defp trunks_changed(id),
    do:
      Events.publish(%Events.ConfigChanged{
        tenant_id: id,
        kind: "trunks",
        at: DateTime.utc_now()
      })

  defp now, do: DateTime.utc_now(:second)
end

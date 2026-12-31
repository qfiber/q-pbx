defmodule QPBX.Core.Moving do
  @moduledoc """
  A company that moves to another cell (`QPBX.Moves`, #10): paused here for the last copy, then gone. Either way it is as a
  suspended one (`QPBX.Core.Suspension`: no sign-in, no API, no calls but emergency ones), nobody changes anything of it
  (`QPBX.Core.Audit` refuses: `{:error, :moving}`), and nothing of it is placed or sent on its own. Gone, its names are the other
  cell's (`QPBX.Core.Reservations`), and it is not resumed.
  """
  import Ecto.Query
  alias QPBX.Core.{Audit, SipCredentials, Suspension, Tenant}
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

  @doc "It is in the cell of that name now."
  @spec gone(String.t(), String.t()) :: :ok
  def gone(id, cell),
    do:
      change(
        id,
        dynamic([t], is_nil(t.moved_to)),
        [moving_at: now(), moved_to: cell],
        "move.gone"
      )

  @doc "In the new cell, in the transaction that wrote it: it is no longer paused. `announce/1` after the commit."
  @spec arrived(String.t()) :: :ok
  def arrived(id) do
    {1, [t]} =
      Repo.update_all(from(t in Tenant, where: t.id == ^id, select: t),
        set: [moving_at: nil, moved_to: nil]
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
    Events.publish(%Events.ConfigChanged{tenant_id: id, kind: "trunks", at: now})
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
      if fields[:moving_at], do: Suspension.end_sessions(%Tenant{id: id})
      Events.publish(%Events.TenantsChanged{tenant_id: id, at: DateTime.utc_now()})
    end

    :ok
  end

  defp now, do: DateTime.utc_now(:second)
end

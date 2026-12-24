defmodule QPBX.Core.LogExport do
  @moduledoc """
  What leaves for an outside log server (`docs/LOGS.md`): the audit entries it has not taken yet, in
  order (`QPBX.Integrations.Syslog` sends them), and the request to root's `qpbx-log-export`, which
  sends the server's own logs. The place reached is kept in the database, also while the export is
  off: turned on again, the entries of the time between are sent too.
  """
  import Ecto.Query, only: [from: 2, where: 3, limit: 2, subquery: 1]
  alias QPBX.Core.AuditLog
  alias QPBX.Repo

  @doc "The next audit entries, oldest first, each as `{entry, place}`. The first call only sets the starting place."
  def next(limit) do
    case place() do
      nil ->
        start()
        []

      place ->
        Repo.all(
          from a in waiting(place),
            order_by: fragment("xid, inserted_at, id"),
            limit: ^limit,
            select: {a, type(fragment("xid"), :integer)}
        )
    end
  end

  @doc "The log server took this one and all before it."
  def sent({%AuditLog{id: id, inserted_at: at}, xid}) do
    place = [xid: xid, audit_at: at, audit_id: Ecto.UUID.dump!(id)]
    Repo.update_all("audit_export", set: [{:sent_at, DateTime.utc_now(:second)} | place])

    :ok
  end

  @doc "For the settings page: `%{sent_at, waiting, server}` (`waiting` counts to 1000)."
  def state do
    place = place()
    counted = if place, do: from(a in limit(waiting(place), 1000), select: a.id)

    %{
      sent_at: Repo.one(from e in "audit_export", select: type(e.sent_at, :utc_datetime)),
      waiting: if(counted, do: Repo.aggregate(subquery(counted), :count), else: 0),
      server: server()
    }
  end

  defp place,
    do:
      Repo.one(
        from e in "audit_export",
          select: {e.xid, type(e.audit_at, :utc_datetime_usec), type(e.audit_id, Ecto.UUID)}
      )

  defp start do
    %{rows: [[xmin]]} =
      Repo.query!("SELECT pg_snapshot_xmin(pg_current_snapshot())::text::bigint")

    Repo.insert_all(
      "audit_export",
      [%{xid: xmin, audit_at: ~U[2000-01-01 00:00:00.000000Z], audit_id: <<0::128>>}],
      on_conflict: :nothing,
      conflict_target: :id
    )
  end

  # Only transactions that are over with every one before them (or our own): one still open could
  # commit an entry behind the place reached.
  defp waiting({xid, at, id}) do
    AuditLog
    |> where(
      [a],
      fragment(
        "(xid, inserted_at, id) > (?::bigint, ?, ?)",
        ^xid,
        type(^at, :utc_datetime_usec),
        type(^id, Ecto.UUID)
      )
    )
    |> where(
      [a],
      fragment(
        "(xid < pg_snapshot_xmin(pg_current_snapshot())::text::bigint OR xid = pg_current_xact_id_if_assigned()::text::bigint)"
      )
    )
  end

  @doc "Asks this server's root job to read the settings again (servers without it: nothing)."
  # sobelow_skip ["Traversal.FileModule"]
  # The folder comes from the operator's configuration; the name is fixed.
  def request do
    if dir = dir(), do: File.write(Path.join(dir, "request"), "")
    :ok
  end

  # What that job left: %{"on" => boolean, "error" => text or nil}, or nil.
  # sobelow_skip ["Traversal.FileModule"]
  defp server do
    with dir when is_binary(dir) <- dir(),
         {:ok, text} <- File.read(Path.join(dir, "status.json")),
         {:ok, %{} = status} <- Jason.decode(text) do
      status
    else
      _ -> nil
    end
  end

  defp dir, do: Application.get_env(:qpbx, :log_export_dir)
end

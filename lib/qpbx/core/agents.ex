defmodule QPBX.Core.Agents do
  @moduledoc """
  The agents of a tenant's call queues: every extension that is a member of a queue, with one
  status for all its queues (`QPBX.Core.AgentSession`). An agent whose status was never set is
  available, so a queue works before anyone logs in. Only available agents are offered calls.

  A change closes the period before it, is audited (`agent.status`) and announces `ConfigChanged`
  (kind `agents`, call control's snapshot) and `AgentStatusChanged`. Setting the status an agent
  already has changes nothing.
  """
  import Ecto.Query

  alias QPBX.Core.{
    AgentSession,
    Audit,
    CallSettings,
    Changes,
    Extension,
    FeatureCodes,
    Queue,
    Scope,
    Tenant
  }

  alias QPBX.Events.AgentStatusChanged
  alias QPBX.Repo

  @type agent :: %{
          id: Ecto.UUID.t(),
          number: String.t(),
          name: String.t(),
          status: String.t(),
          reason: String.t() | nil,
          since: DateTime.t() | nil,
          queues: [%{id: Ecto.UUID.t(), name: String.t()}]
        }

  @doc "The tenant's agents by extension number; `id` is the extension's."
  @spec list(Scope.t()) :: [agent]
  def list(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do: Scope.run(scope, fn -> agents(tid) end)

  @doc "One agent by its extension id, or nil (not a member of any queue)."
  @spec get(Scope.t(), String.t() | nil) :: agent | nil
  def get(%Scope{} = scope, ext_id), do: scope |> list() |> Enum.find(&(&1.id == ext_id))

  @doc "Sets an agent's status (`attrs`: `status`, and with a pause `reason`, one of the company's)."
  @spec set_status(Scope.t(), String.t(), map, Audit.actor()) ::
          {:ok, agent} | {:error, :not_found | Ecto.Changeset.t()}
  def set_status(scope, ext_id, attrs, actor), do: change(scope, ext_id, fn _ -> attrs end, actor)

  @doc """
  A phone's key, pressed once for on and again for off: `:login` logs out or in; `{:pause,
  reason}` pauses (or changes the reason), and ends a pause with that reason or with none given.
  Pausing while logged out is refused.
  """
  @spec toggle(Scope.t(), String.t(), :login | {:pause, String.t() | nil}, Audit.actor()) ::
          {:ok, agent} | {:error, :not_found | :logged_out | Ecto.Changeset.t()}
  def toggle(scope, ext_id, what, actor), do: change(scope, ext_id, &toggled(what, &1), actor)

  defp toggled(:login, %{status: "logged_out"}), do: %{status: "available"}
  defp toggled(:login, _), do: %{status: "logged_out"}
  defp toggled({:pause, _}, %{status: "logged_out"}), do: {:error, :logged_out}

  defp toggled({:pause, reason}, %{status: "paused", reason: now}) when reason in [nil, now],
    do: %{status: "available"}

  defp toggled({:pause, reason}, _), do: %{status: "paused", reason: reason}

  defp change(%Scope{kind: :tenant, tenant_id: tid} = scope, ext_id, attrs_for, actor) do
    result =
      Scope.run(scope, fn ->
        with {:ok, id} <- Ecto.UUID.cast(ext_id),
             # Locked: two changes at once (a key and the portal) go one after the other.
             %Extension{} = ext <-
               Repo.one(
                 from e in Extension,
                   where: e.id == ^id and e.tenant_id == ^tid,
                   lock: "FOR UPDATE"
               ),
             %{} = agent <- Enum.find(agents(tid), &(&1.id == id)),
             %{} = attrs <- attrs_for.(agent),
             session = %AgentSession{tenant_id: tid, extension_id: id},
             cs = AgentSession.changeset(session, attrs, CallSettings.of(tid).pause_reasons),
             {:ok, new} <- Ecto.Changeset.apply_action(cs, :insert) do
          begin(agent, ext, new, actor)
        else
          {:error, _} = error -> error
          _ -> {:error, :not_found}
        end
      end)

    with {:ok, changed?, agent} <- result do
      if changed?, do: announce(tid, agent)
      {:ok, agent}
    end
  end

  defp begin(%{status: s, reason: r} = agent, _ext, %{status: s, reason: r}, _actor),
    do: {:ok, false, agent}

  defp begin(agent, ext, new, actor) do
    now = DateTime.utc_now()

    Repo.update_all(
      from(a in AgentSession, where: a.extension_id == ^ext.id and is_nil(a.ended_at)),
      set: [ended_at: now]
    )

    Repo.insert!(%{new | started_at: now})
    details = %{status: new.status, reason: new.reason}
    Repo.insert!(Audit.entry(actor, "agent.status", ext, details))
    {:ok, true, Map.merge(agent, Map.put(details, :since, now))}
  end

  defp announce(tid, agent) do
    Changes.announce({:ok, agent}, tid, "agents")

    QPBX.Events.publish(%AgentStatusChanged{
      tenant_id: tid,
      extension_id: agent.id,
      extension: agent.number,
      status: agent.status,
      reason: agent.reason,
      at: agent.since
    })
  end

  defp agents(tid) do
    queues = Repo.all(from q in Queue, where: q.tenant_id == ^tid, order_by: q.name)

    in_queues =
      for(q <- queues, m <- q.members, do: {m.extension_id, %{id: q.id, name: q.name}})
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    ids = Map.keys(in_queues)

    Repo.all(
      from e in Extension,
        left_join: a in AgentSession,
        on: a.extension_id == e.id and is_nil(a.ended_at),
        where: e.tenant_id == ^tid and e.id in ^ids,
        order_by: e.number,
        select: %{
          id: e.id,
          number: e.number,
          name: e.name,
          status: coalesce(a.status, "available"),
          reason: a.reason,
          since: a.started_at
        }
    )
    |> Enum.map(&Map.put(&1, :queues, in_queues[&1.id]))
  end

  @doc """
  The agents' pauses between two times (`{from, to}`, only the part inside), by reason (nil:
  none given): `[%{extension_id, reason, count, seconds}]`. One going on counts until now.
  """
  @spec pauses(Scope.t(), {DateTime.t(), DateTime.t()}) :: [map]
  def pauses(%Scope{kind: :tenant, tenant_id: tid} = scope, {from, to}) do
    now = DateTime.utc_now()

    inside =
      from a in AgentSession,
        where: a.tenant_id == ^tid and a.status == "paused",
        where: a.started_at < ^to and a.started_at < ^now,
        where: is_nil(a.ended_at) or a.ended_at > ^from,
        select: %{
          extension_id: a.extension_id,
          reason: a.reason,
          seconds:
            fragment(
              "extract(epoch from least(coalesce(?, ?), ?) - greatest(?, ?))",
              a.ended_at,
              type(^now, :utc_datetime_usec),
              type(^to, :utc_datetime_usec),
              a.started_at,
              type(^from, :utc_datetime_usec)
            )
        }

    Scope.run(scope, fn ->
      Repo.all(
        from p in subquery(inside),
          group_by: [p.extension_id, p.reason],
          order_by: [p.extension_id, p.reason],
          select: %{
            extension_id: p.extension_id,
            reason: p.reason,
            count: count(),
            seconds: fragment("round(sum(?))::int", p.seconds)
          }
      )
    end)
  end

  @doc false
  # For call control's snapshot, inside the tenant's scope: the extensions not to offer calls, with
  # why (`paused`, `logged_out`).
  def unavailable(tid) do
    Repo.all(
      from a in AgentSession,
        where: a.tenant_id == ^tid and is_nil(a.ended_at) and a.status != "available",
        select: {a.extension_id, a.status}
    )
    |> Map.new()
  end

  @doc """
  The lamps phones can watch for a tenant's agents, `{name, sip_domain, on?}`: the login code
  with the agent's own number (on: logged in) and the pause code with it (on: paused). Dialling
  the same name does the change, so one key shows and switches.
  """
  @spec lamps(Ecto.UUID.t()) :: [{String.t(), String.t(), boolean}]
  def lamps(tid) do
    Scope.run(%Scope{kind: :tenant, tenant_id: tid}, fn ->
      codes = FeatureCodes.codes_of(tid)
      domain = Repo.one(from t in Tenant, where: t.id == ^tid, select: t.sip_domain)

      for a <- agents(tid),
          {code, on?} <- [
            {codes["agent_login"], a.status != "logged_out"},
            {codes["agent_pause"], a.status == "paused"}
          ],
          do: {code <> a.number, domain, on?}
    end)
  end

  @doc "The tenants that have a queue, for the round of lamps after Kamailio restarts."
  @spec tenant_ids() :: [Ecto.UUID.t()]
  def tenant_ids, do: Repo.all(from q in Queue, distinct: true, select: q.tenant_id)
end

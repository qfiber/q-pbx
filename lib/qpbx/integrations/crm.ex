defmodule QPBX.Integrations.Crm do
  @moduledoc """
  CRM connections (tenant scope, plan feature `crm`) and the outside calls they log. Saving a
  new key checks it with the CRM first. Each outside call's record (`CallRecorded`, inbound or
  outbound) becomes a `crm_calls` row and a job (`Crm.Worker`) per working connection, in one
  transaction. A connection pauses when the CRM refuses its key or a call fails every try
  (`CrmStatusChanged` raises an alert); saving it again resumes it.
  """
  import Ecto.Query
  alias QPBX.Core
  alias QPBX.Core.Scope
  alias QPBX.Events
  alias QPBX.Events.{CallRecorded, CrmStatusChanged}
  alias QPBX.Integrations.Crm.{Call, Connection, HubSpot, Worker}
  alias QPBX.Repo

  @adapters %{"hubspot" => HubSpot}

  @doc "The providers Q-PBX has an adapter for."
  def providers, do: Map.keys(@adapters)

  @doc "A provider's adapter module."
  def adapter(provider), do: Map.fetch!(@adapters, provider)

  def get(%Scope{kind: :tenant, tenant_id: tid} = scope, provider),
    do:
      Scope.run(scope, fn ->
        Repo.one(from c in Connection, where: c.tenant_id == ^tid and c.provider == ^provider)
      end)

  def change(%Connection{} = c \\ %Connection{}, attrs \\ %{}), do: Connection.changeset(c, attrs)

  @doc """
  Saves the key and the switch (`token`, `enabled`); a new key is checked with the CRM first.
  Resumes a paused connection. `{:error, :not_in_plan}` without the plan's `crm` feature.
  """
  def put(%Scope{kind: :tenant, tenant_id: tid} = scope, provider, attrs, actor) do
    if Core.plan_feature?(Core.get_tenant(tid), "crm") do
      old = get(scope, provider) || %Connection{tenant_id: tid, provider: provider}
      cs = old |> Connection.changeset(attrs) |> check_token(provider)

      Scope.run(scope, fn -> save(cs, actor) end)
      |> tap(&resumed(&1, old))
    else
      {:error, :not_in_plan}
    end
  end

  defp check_token(%{valid?: true, changes: %{token: token}} = cs, provider) do
    case adapter(provider).check(token) do
      :ok ->
        cs

      {:error, reason} ->
        Ecto.Changeset.add_error(cs, :token, "was refused: %{reason}", reason: text(reason))
    end
  end

  defp check_token(cs, _), do: cs

  defp save(%{valid?: false} = cs, _), do: {:error, cs}

  defp save(cs, actor) do
    cs = Ecto.Changeset.change(cs, paused_at: nil, last_error: nil)
    action = if cs.data.inserted_at, do: "crm.update", else: "crm.create"

    with {:ok, c} <- Repo.insert_or_update(cs) do
      audited =
        cs.changes
        |> Map.take([:enabled])
        |> Map.put(:key_changed, Map.has_key?(cs.changes, :token))

      {:ok, _} = Core.audit(actor, action, c, Map.put(audited, :provider, c.provider))
      {:ok, c}
    end
  end

  defp resumed({:ok, c}, %Connection{paused_at: %DateTime{}}), do: announce(c, "working", nil)
  defp resumed(_, _), do: :ok

  def delete(
        %Scope{kind: :tenant, tenant_id: tid} = scope,
        %Connection{tenant_id: tid} = c,
        actor
      ) do
    Scope.run(scope, fn ->
      Repo.delete!(c)
      {:ok, _} = Core.audit(actor, "crm.delete", c, %{provider: c.provider})
      {:ok, c}
    end)
    |> tap(fn _ -> if c.paused_at, do: announce(c, "working", nil) end)
  end

  @doc "Whether the saved key still works: `:ok` or `{:error, text}`."
  def test(%Scope{} = scope, provider) do
    case get(scope, provider) do
      %Connection{token: token} ->
        with {:error, reason} <- adapter(provider).check(token), do: {:error, text(reason)}

      nil ->
        {:error, "not connected"}
    end
  end

  @doc "The connection's latest calls, newest first."
  def calls(%Scope{kind: :tenant, tenant_id: tid} = scope, %Connection{id: id}, limit \\ 50),
    do:
      Scope.run(scope, fn ->
        Repo.all(
          from c in Call,
            where: c.connection_id == ^id and c.tenant_id == ^tid,
            order_by: [desc: c.inserted_at, desc: c.id],
            limit: ^limit
        )
      end)

  ## From the event bus

  @doc "Queues an outside call's record for each working connection of its company."
  def dispatch(%CallRecorded{direction: d, tenant_id: tid} = e) when d in ~w(inbound outbound) do
    conns =
      Repo.all(
        from c in Connection,
          where: c.tenant_id == ^tid and c.enabled and is_nil(c.paused_at),
          select: c.id
      )

    if conns != [] and Core.plan_feature?(Core.get_tenant(tid), "crm"),
      do: enqueue(conns, e)

    :ok
  end

  def dispatch(_), do: :ok

  # A call already queued for a connection (the record announced twice) gets no second job.
  defp enqueue(conns, e) do
    call = call_info(e)
    now = DateTime.utc_now(:second)

    rows =
      for cid <- conns,
          do: %{
            id: Ecto.UUID.generate(),
            tenant_id: e.tenant_id,
            connection_id: cid,
            call_id: e.call_id,
            call: call,
            status: "pending",
            inserted_at: now,
            updated_at: now
          }

    Repo.transaction(fn ->
      {_, new} =
        Repo.insert_all(Call, rows,
          on_conflict: :nothing,
          conflict_target: [:connection_id, :call_id],
          returning: [:id]
        )

      Enum.each(new, &Oban.insert!(Worker.new(%{"call_id" => &1.id})))
    end)
  end

  @doc false
  def take_up(tid) do
    ids =
      Repo.all(from c in Call, where: c.tenant_id == ^tid and c.status == "pending", select: c.id)

    for id <- ids, do: Oban.insert!(Worker.new(%{"call_id" => id}))
    :ok
  end

  @doc "An outside call as adapters get it (`QPBX.Integrations.Crm.Adapter.call/0`), string keys."
  def call_info(%CallRecorded{direction: d} = e) do
    {number, ours} =
      if d == "inbound",
        do: {e.caller_number, e.destination},
        else: {e.destination, e.caller_number}

    %{
      "direction" => d,
      "number" => number,
      "our_number" => ours,
      "started_at" => DateTime.to_iso8601(e.started_at),
      "seconds" => e.billsec || 0,
      "result" => e.disposition,
      "link" => Core.portal_url(e.tenant_id) <> "/app/calls/" <> e.call_id
    }
  end

  @doc "Pauses a connection (its key refused, or a call failed every try) and says so."
  def pause(%Connection{} = c, reason) do
    now = DateTime.utc_now(:second)

    Repo.update_all(from(x in Connection, where: x.id == ^c.id),
      set: [paused_at: now, last_error: String.slice(reason, 0, 500), updated_at: now]
    )

    announce(c, "paused", reason)
  end

  defp announce(c, status, reason),
    do:
      Events.publish(%CrmStatusChanged{
        tenant_id: c.tenant_id,
        provider: c.provider,
        status: status,
        reason: reason,
        at: DateTime.utc_now()
      })

  @doc "An adapter's error as text."
  def text({kind, message}) when kind in [:unauthorized, :refused], do: message
  def text(message) when is_binary(message), do: message

  @doc "Deletes logged calls older than `days` (the daily prune)."
  def prune(days \\ 30) do
    cutoff = DateTime.add(DateTime.utc_now(), -days, :day)
    {n, _} = Repo.delete_all(from c in Call, where: c.inserted_at < ^cutoff)
    {:ok, n}
  end
end

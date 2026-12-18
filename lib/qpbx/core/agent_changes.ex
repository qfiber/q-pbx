defmodule QPBX.Core.AgentChanges do
  @moduledoc """
  Changes AI agents asked for through the MCP server that wait for a company admin (#66). The
  MCP server stores the `/v1` request it would make (`propose/3`); an admin approves it
  (`approve/4`, which runs the request through the function the web layer gives, as the key)
  or rejects it. A proposal not decided within a day expires. A company may make every agent
  change wait (`tenant.agent_changes_approval`).
  """
  import Ecto.Query
  alias QPBX.Core.{AgentChange, ApiKey, Audit, Scope, Tenant}
  alias QPBX.Events
  alias QPBX.Events.AgentChangeEvent
  alias QPBX.Repo

  @lifetime 24 * 3600
  @max_body 20_000

  @doc """
  Stores an agent's change for approval: `attrs` has `tool`, `method`, `path`, `body` and
  `summary`. `{:ok, change}`.
  """
  def propose(%Scope{kind: :tenant, tenant_id: tid} = scope, %ApiKey{tenant_id: tid} = key, attrs) do
    body = attrs[:body] || %{}

    if byte_size(Jason.encode!(body)) > @max_body,
      do: {:error, :too_large},
      else: insert(scope, change(tid, key, attrs, body))
  end

  defp change(tid, key, attrs, body) do
    at = DateTime.utc_now() |> DateTime.truncate(:second)

    %AgentChange{
      tenant_id: tid,
      api_key_id: key.id,
      api_key_name: key.name,
      tool: attrs.tool,
      method: attrs.method,
      path: attrs.path,
      body: body,
      # Never cut below the body's own limit: the admin approves what runs, all of it.
      summary: String.slice(attrs.summary, 0, @max_body + 2_000),
      expires_at: DateTime.add(at, @lifetime)
    }
  end

  defp insert(scope, change) do
    with {:ok, change} <- Scope.run(scope, fn -> Repo.insert(change) end) do
      announce(change, "proposed")
      {:ok, change}
    end
  end

  @doc """
  Hourly: the body of every change no longer waiting (expired) is cleared; it may hold a PIN or
  a password, and nothing runs it any more.
  """
  def prune do
    now = DateTime.utc_now()

    Repo.update_all(
      from(c in AgentChange,
        where: c.state == "pending" and c.expires_at < ^now and c.body != ^%{}
      ),
      set: [body: %{}]
    )

    :ok
  end

  @doc "Whether every agent change waits for approval in the company."
  def approval_always?(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do: Scope.run(scope, fn -> Repo.get!(Tenant, tid).agent_changes_approval end)

  @doc "Makes every agent change wait for approval (true) or only the risky ones (false)."
  def set_approval_always(%Scope{kind: :tenant, tenant_id: tid} = scope, on, actor)
      when is_boolean(on) do
    Scope.run(scope, fn ->
      with {:ok, t} <-
             Repo.get!(Tenant, tid)
             |> Ecto.Changeset.change(agent_changes_approval: on)
             |> Repo.update() do
        Repo.insert!(Audit.entry(actor, "tenant.agent_changes_approval", t, %{on: on}))
        {:ok, on}
      end
    end)
  end

  @doc "The company's agent changes, newest first (pending ones first)."
  def list(%Scope{kind: :tenant, tenant_id: tid} = scope, limit \\ 100) do
    Scope.run(scope, fn ->
      Repo.all(
        from c in AgentChange,
          where: c.tenant_id == ^tid,
          order_by: [desc: c.state == "pending", desc: c.inserted_at],
          limit: ^limit
      )
    end)
  end

  @doc "One of the company's agent changes, or nil."
  def get(%Scope{kind: :tenant, tenant_id: tid} = scope, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Scope.run(scope, fn -> Repo.get_by(AgentChange, id: id, tenant_id: tid) end)
      :error -> nil
    end
  end

  @doc "How many changes wait for a decision."
  def pending_count(%Scope{kind: :tenant, tenant_id: tid} = scope) do
    now = DateTime.utc_now()

    Scope.run(scope, fn ->
      Repo.aggregate(
        from(c in AgentChange,
          where: c.tenant_id == ^tid and c.state == "pending" and c.expires_at > ^now
        ),
        :count
      )
    end)
  end

  @doc """
  Approves a pending change and runs it: `run` gets the change and returns `{:ok, result}` or
  `{:error, result}` (the API's reply, a map). Only one approval runs a change. Returns
  `{:ok, change}` (applied or failed), or `{:error, :not_found | :decided | :expired}`.
  """
  def approve(%Scope{} = scope, id, admin, run) when is_function(run, 1) do
    with {:ok, change} <- claim(scope, id, admin, "applied") do
      {state, result} =
        case run.(change) do
          {:ok, result} -> {"applied", result}
          {:error, result} -> {"failed", result}
        end

      change = finish(scope, change, state, result)
      audit(scope, change, admin, "agent_change.approve")
      announce(change, state)
      {:ok, change}
    end
  end

  @doc "Rejects a pending change: `{:ok, change}` or `{:error, :not_found | :decided | :expired}`."
  def reject(%Scope{} = scope, id, admin) do
    with {:ok, change} <- claim(scope, id, admin, "rejected") do
      audit(scope, change, admin, "agent_change.reject")
      announce(change, "rejected")
      {:ok, change}
    end
  end

  # Moves a pending, unexpired change to `state` in one statement, so two admins cannot both.
  defp claim(%Scope{kind: :tenant, tenant_id: tid} = scope, id, admin, state) do
    case get(scope, id) do
      nil ->
        {:error, :not_found}

      %AgentChange{} = c ->
        now = DateTime.utc_now() |> DateTime.truncate(:second)
        body = kept_body(c, state)

        {n, rows} =
          Scope.run(scope, fn ->
            Repo.update_all(
              from(x in AgentChange,
                where:
                  x.id == ^c.id and x.tenant_id == ^tid and x.state == "pending" and
                    x.expires_at > ^now,
                select: x
              ),
              set: [
                body: body,
                state: state,
                decided_by_id: admin.id,
                decided_by_name: admin.name,
                decided_at: now
              ]
            )
          end)

        cond do
          n == 1 -> {:ok, hd(rows)}
          c.state != "pending" -> {:error, :decided}
          true -> {:error, :expired}
        end
    end
  end

  # The body (it may hold a PIN or a password) is kept only while the change waits.
  # A rejected change never runs: its body goes at once; an approved one keeps it to run.
  defp kept_body(_change, "rejected"), do: %{}
  defp kept_body(change, _state), do: change.body

  defp finish(scope, change, state, result) do
    {:ok, change} =
      Scope.run(scope, fn ->
        change |> Ecto.Changeset.change(state: state, result: result, body: %{}) |> Repo.update()
      end)

    change
  end

  defp audit(scope, change, admin, action) do
    details = %{
      tool: change.tool,
      summary: change.summary,
      key: change.api_key_name,
      state: change.state
    }

    Scope.run(scope, fn -> Repo.insert(Audit.entry(admin, action, change, details)) end)
  end

  defp announce(change, type) do
    Events.publish(%AgentChangeEvent{
      type: type,
      tenant_id: change.tenant_id,
      change_id: change.id,
      tool: change.tool,
      summary: change.summary,
      api_key_name: change.api_key_name,
      decided_by: change.decided_by_name,
      at: DateTime.utc_now()
    })
  end
end

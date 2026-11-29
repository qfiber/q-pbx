defmodule QPBX.Core.RecordingPolicies do
  @moduledoc """
  When calls are recorded: `always`, `never` or `on_demand` (a phone presses `*1` during the
  call, or the API starts it). A tenant has a default (`never` until set); an extension or an
  outbound route may have its own. For a call the most specific applies: the extension called,
  else the calling extension, else the route, else the tenant's. Recording happens only when
  the tenant's plan includes it (feature `recording`).
  """
  import Ecto.Query
  alias QPBX.Core.{Extension, OutboundRoute, RecordingPolicy, Scope}
  alias QPBX.Repo

  @modes ~w(always never on_demand)

  def modes, do: @modes

  @doc """
  The tenant's rules: `%{tenant: mode, extensions: %{id => mode}, routes: %{id => mode}}`.
  """
  def get(%Scope{kind: :tenant, tenant_id: tid} = scope), do: Scope.run(scope, fn -> of(tid) end)

  @doc false
  # For call control's snapshot, inside the tenant's scope.
  def of(tid) do
    rows = Repo.all(from p in RecordingPolicy, where: p.tenant_id == ^tid)

    pick = fn type ->
      for p <- rows, p.target_type == type, into: %{}, do: {p.target_id, p.mode}
    end

    %{
      tenant: Enum.find_value(rows, "never", &(&1.target_type == "tenant" && &1.mode)),
      extensions: pick.("extension"),
      routes: pick.("route")
    }
  end

  @doc """
  Sets the mode for the tenant (`target_id` nil), an extension or a route; for an extension or
  a route, nil goes back to following the tenant.
  """
  def set(%Scope{kind: :tenant, tenant_id: tid} = scope, type, target_id, mode, actor)
      when type in ~w(tenant extension route) and (mode in @modes or is_nil(mode)) do
    # The company always has a rule; an extension or a route may go back to following it.
    with :ok <- if(type == "tenant" and is_nil(mode), do: {:error, :mode}, else: :ok) do
      Scope.run(scope, fn -> own_then_replace(tid, type, target_id, mode, actor) end)
      |> QPBX.Core.Changes.announce(tid, "recording")
    end
  end

  def set(_scope, _type, _target_id, _mode, _actor), do: {:error, :mode}

  defp own_then_replace(tid, type, target_id, mode, actor) do
    with :ok <- own(tid, type, target_id),
         do: Repo.transaction(fn -> replace(tid, type, target_id, mode, actor) end)
  end

  defp replace(tid, type, target_id, mode, actor) do
    Repo.delete_all(
      target(
        from(p in RecordingPolicy, where: p.tenant_id == ^tid and p.target_type == ^type),
        target_id
      )
    )

    if mode do
      Repo.insert!(%RecordingPolicy{
        tenant_id: tid,
        target_type: type,
        target_id: target_id,
        mode: mode
      })
    end

    QPBX.Core.audit(actor, "recording_policy.update", %QPBX.Core.Tenant{id: tid}, %{
      target_type: type,
      target_id: target_id,
      mode: mode
    })

    of(tid)
  end

  defp target(query, nil), do: where(query, [p], is_nil(p.target_id))
  defp target(query, id), do: where(query, [p], p.target_id == ^id)

  defp own(_tid, "tenant", nil), do: :ok
  defp own(tid, "extension", id), do: exists(Extension, tid, id)
  defp own(tid, "route", id), do: exists(OutboundRoute, tid, id)
  defp own(_, _, _), do: {:error, :not_found}

  defp exists(schema, tid, id) when is_binary(id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         true <- Repo.exists?(from r in schema, where: r.id == ^id and r.tenant_id == ^tid) do
      :ok
    else
      _ -> {:error, :not_found}
    end
  end

  defp exists(_, _, _), do: {:error, :not_found}

  @doc "The mode for a call (pure): the called extension, the calling one, the route, the tenant."
  def mode_for(policies, called_ext, calling_ext, route_id) do
    policies.extensions[called_ext] || policies.extensions[calling_ext] ||
      policies.routes[route_id] || policies.tenant
  end
end

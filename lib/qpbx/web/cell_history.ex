defmodule QPBX.Web.CellHistory do
  @moduledoc """
  The alerts and audit entries of this installation as its directory asks for them (`QPBX.Directory.History` reads them):
  what the pages here show of each, and nothing else, each text cut as the directory cuts it: 100 of them always fit in its answer. A directory answers itself the same way for its own.
  """
  alias QPBX.{Core, Directory, Notify}
  alias QPBX.Core.Scope
  alias QPBX.Web.AuditTable

  @doc "`params` as they arrive: `limit`, `before`, the filters, and `reseller` for that one's only."
  @spec answer(String.t(), map()) :: {:ok, %{rows: [map()]}} | :error
  def answer(question, %{"limit" => limit} = params) when limit in 1..200 do
    with {:ok, before} <- Directory.history_place(params["before"]),
         true <-
           Enum.all?(
             ~w(state category severity tenant),
             &(params[&1] == nil or is_binary(params[&1]))
           ),
         do: {:ok, %{rows: rows(question, scope(params), params, before, limit)}},
         else: (_ -> :error)
  end

  def answer(_, _), do: :error

  defp scope(%{"reseller" => id}), do: %Scope{kind: :reseller, reseller_id: id}
  defp scope(_), do: %Scope{kind: :platform}

  defp rows("alerts", scope, params, before, limit) do
    companies = Map.new(companies(scope), &{&1.id, &1})

    for a <- Notify.alert_history(scope, params, before, limit) do
      company = companies[a.tenant_id]

      a
      |> Map.take(~w(id state category severity count)a)
      |> Map.merge(%{
        at: a.inserted_at,
        company: line(company && company.name),
        reseller_id: company && company.reseller_id,
        texts: a |> Notify.alert_texts() |> Directory.texts()
      })
    end
  end

  defp rows("audit", scope, params, before, limit) do
    entries = entries(scope, params["tenant"], before, limit)
    emails = emails(scope, Enum.map(entries, & &1.actor_id))
    names = Map.new(companies(scope), &{&1.id, &1.name})

    for e <- entries do
      %{
        id: e.id,
        at: e.inserted_at,
        actor_type: e.actor_type,
        actor: line(emails[e.actor_id] || e.actor_label),
        action: line(e.action),
        target: if(e.target_id == nil or e.target_id != e.actor_id, do: line(e.target_label)),
        tenant_id: e.tenant_id,
        reseller_id: e.reseller_id,
        company: line(names[e.tenant_id] || e.tenant_label),
        removed: e.tenant_id == nil,
        changes: for({field, value} <- AuditTable.shown_changes(e.changes), do: [field, value])
      }
    end
  end

  defp line(text), do: Directory.line(text)

  defp companies(%{kind: :platform}), do: Core.list_tenants()
  defp companies(scope), do: Core.list_reseller_tenants(scope)

  defp entries(%{kind: :platform}, nil, before, limit),
    do: Core.list_audit_logs(limit: limit, before: before(before))

  defp entries(%{kind: :platform}, tenant, before, limit),
    do: Core.list_audit_logs(limit: limit, before: before(before), tenant_id: tenant)

  defp entries(scope, _tenant, before, limit),
    do: Core.list_reseller_audit_logs(scope, limit, before(before))

  defp before(nil), do: nil
  defp before({_open?, at, id}), do: {at, id}

  defp emails(%{kind: :platform}, ids), do: Core.account_emails(ids)
  defp emails(scope, ids), do: Core.reseller_account_emails(scope, ids)
end

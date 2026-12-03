defmodule QPBX.Core.RecordingRetention do
  @moduledoc """
  How long a tenant's recordings are kept. The plan's `recording_retention_days` is the most
  (a limit: the platform may override it per tenant); the tenant may choose fewer days. Empty
  on both: no time limit (the plan's storage still applies). The daily prune is Telephony's.
  """
  alias QPBX.Core.{Audit, Scope, Tenant}
  alias QPBX.Repo

  @doc "`%{days: the tenant's choice or nil, max: the plan's or nil, in_force: days or nil}`."
  def get(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do: Scope.run(scope, fn -> of(Repo.get!(Tenant, tid)) end)

  @doc false
  def of(%Tenant{} = tenant) do
    max = QPBX.Core.effective_limits(tenant)[:recording_retention_days]
    days = tenant.recording_retention_days
    %{days: days, max: max, in_force: in_force(days, max)}
  end

  defp in_force(nil, max), do: max
  defp in_force(days, nil), do: days
  defp in_force(days, max), do: min(days, max)

  @doc "Sets the tenant's choice (nil: the plan's). 1 to 3650 days, no more than the plan's."
  def set(%Scope{kind: :tenant, tenant_id: tid} = scope, days, actor) do
    Scope.run(scope, fn ->
      tenant = Repo.get!(Tenant, tid)
      max = QPBX.Core.effective_limits(tenant)[:recording_retention_days]

      cs =
        tenant
        |> Ecto.Changeset.cast(%{recording_retention_days: days}, [:recording_retention_days])
        |> Ecto.Changeset.validate_number(:recording_retention_days,
          greater_than_or_equal_to: 1,
          less_than_or_equal_to: max || 3650,
          message: "1 to %{number} days"
        )

      with {:ok, t} <- Repo.update(cs) do
        Repo.insert!(
          Audit.entry(actor, "tenant.recording_retention", t, %{days: t.recording_retention_days})
        )

        {:ok, of(t)}
      end
    end)
  end
end

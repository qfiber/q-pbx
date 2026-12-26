defmodule QPBX.Core.RecordingRetention do
  @moduledoc """
  How long a tenant's recordings are kept. The plan's `recording_retention_days` is the most
  (a limit: the platform may override it per tenant); the tenant may choose fewer days. Empty
  on both: no time limit (the plan's storage still applies). The tenant may also set the days
  they are kept at least (`min_days`): nothing younger is removed, by hand, for lack of space
  or because the plan's most was lowered since. The removing is Telephony's.
  """
  alias QPBX.Core.{Audit, Scope, Tenant}
  alias QPBX.Repo

  @doc """
  `%{days: the tenant's choice or nil, max: the plan's or nil, min_days: at least, or nil,
  in_force: days or nil}`.
  """
  def get(%Scope{kind: :tenant, tenant_id: tid} = scope),
    do: Scope.run(scope, fn -> of(Repo.get!(Tenant, tid)) end)

  @doc false
  def of(%Tenant{} = tenant) do
    max = plan_most(tenant)
    days = tenant.recording_retention_days
    min_days = tenant.recording_min_days
    %{days: days, max: max, min_days: min_days, in_force: in_force(days, max, min_days)}
  end

  defp plan_most(tenant), do: QPBX.Core.effective_limits(tenant)[:recording_retention_days]

  # nil sorts after every number: the least of the two is the one that is set.
  defp in_force(nil, nil, _min_days), do: nil
  defp in_force(days, max, min_days), do: max(Enum.min([days, max]), min_days || 0)

  @fields %{"days" => :recording_retention_days, "min_days" => :recording_min_days}

  @doc """
  Sets the tenant's choice: `"days"` (nil: the plan's) and `"min_days"` (nil: no minimum), each
  1 to 3650 days and no more than the plan's; one not given stays as it is.
  """
  def set(%Scope{kind: :tenant, tenant_id: tid} = scope, attrs, actor) do
    Scope.run(scope, fn ->
      tenant = Repo.get!(Tenant, tid)
      max = plan_most(tenant)

      attrs =
        for {name, field} <- @fields, is_map_key(attrs, name), into: %{}, do: {field, attrs[name]}

      cs =
        tenant
        |> Ecto.Changeset.cast(attrs, Map.values(@fields))
        |> validate_days(:recording_retention_days, max || 3650)
        |> validate_days(:recording_min_days, max || 3650)
        |> validate_order(max)

      with {:ok, t} <- Repo.update(cs) do
        Repo.insert!(
          Audit.entry(actor, "tenant.recording_retention", t, %{
            days: t.recording_retention_days,
            min_days: t.recording_min_days
          })
        )

        {:ok, of(t)}
      end
    end)
  end

  defp validate_days(cs, field, most),
    do:
      Ecto.Changeset.validate_number(cs, field,
        greater_than_or_equal_to: 1,
        less_than_or_equal_to: most,
        message: "1 to %{number} days"
      )

  defp validate_order(cs, max) do
    days = Ecto.Changeset.get_field(cs, :recording_retention_days) || max
    min_days = Ecto.Changeset.get_field(cs, :recording_min_days)

    if (cs.valid? and days) && min_days && min_days > days,
      do:
        Ecto.Changeset.add_error(
          cs,
          :recording_min_days,
          "is more than the days recordings are kept (%{days})",
          days: days
        ),
      else: cs
  end
end

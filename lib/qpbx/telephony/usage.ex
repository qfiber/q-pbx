defmodule QPBX.Telephony.Usage do
  @moduledoc """
  Outbound talk time per tenant, destination class and hour (`call_usage`). Call admission
  compares it with the plan's minute caps; days and months are sums of hours, counted in the
  tenant's time zone (hour buckets are UTC hours).
  """
  use Ecto.Schema
  import Ecto.Query
  alias QPBX.Core.LocalDay
  alias QPBX.Repo

  @primary_key false
  schema "call_usage" do
    field :tenant_id, :binary_id, primary_key: true
    field :class, :string, primary_key: true
    field :hour, :utc_datetime, primary_key: true
    field :seconds, :integer, default: 0
  end

  @doc "Adds the seconds of a finished call to its hour."
  def add(_tenant_id, _class, seconds, _at) when seconds <= 0, do: :ok

  def add(tenant_id, class, seconds, %DateTime{} = at) do
    hour = %{DateTime.truncate(at, :second) | minute: 0, second: 0}

    Repo.insert!(%__MODULE__{tenant_id: tenant_id, class: class, hour: hour, seconds: seconds},
      on_conflict: [inc: [seconds: seconds]],
      conflict_target: [:tenant_id, :class, :hour]
    )

    :ok
  end

  @doc """
  Seconds used this hour, today and this month (in `timezone`), per class:
  `%{"international" => %{hour: s, day: s, month: s}, ...}`.
  """
  def used(tenant_id, timezone, now \\ DateTime.utc_now()) do
    {hour, day, month} = starts(now, timezone)

    Repo.all(
      from u in __MODULE__,
        where: u.tenant_id == ^tenant_id and u.hour >= ^month,
        group_by: u.class,
        select:
          {u.class,
           %{
             hour: sum(fragment("CASE WHEN ? >= ? THEN ? ELSE 0 END", u.hour, ^hour, u.seconds)),
             day: sum(fragment("CASE WHEN ? >= ? THEN ? ELSE 0 END", u.hour, ^day, u.seconds)),
             month: sum(u.seconds)
           }}
    )
    |> Map.new()
  end

  @doc """
  The companies' seconds from `from` up to `to`, per class: `%{tenant_id => %{class => seconds}}`
  (billing). Whole UTC hours, as they are counted.
  """
  def between(tenant_ids, %DateTime{} = from, %DateTime{} = to) do
    Repo.all(
      from u in __MODULE__,
        where: u.tenant_id in ^tenant_ids and u.hour >= ^from and u.hour < ^to,
        group_by: [u.tenant_id, u.class],
        select: {u.tenant_id, u.class, sum(u.seconds)}
    )
    |> Enum.group_by(&elem(&1, 0), fn {_, class, seconds} -> {class, seconds} end)
    |> Map.new(fn {id, classes} -> {id, Map.new(classes)} end)
  end

  defp starts(now, timezone) do
    hour = %{DateTime.truncate(now, :second) | minute: 0, second: 0}

    local = LocalDay.local(now, timezone)

    day = local |> DateTime.to_date() |> LocalDay.start(timezone)
    month = local |> DateTime.to_date() |> Date.beginning_of_month() |> LocalDay.start(timezone)
    {hour, day, month}
  end
end

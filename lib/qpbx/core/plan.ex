defmodule QPBX.Core.Plan do
  @moduledoc """
  A named set of limits. A nil limit means unlimited. Outbound minutes per destination class
  and period are in `class_minutes`, by name (`minutes_premium_per_day`): the classes are a list
  the platform edits (`QPBX.Core.DestinationClasses`).
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.DestinationClasses

  @periods ~w(hour day month)
  @limits ~w(max_extensions max_users max_api_keys max_concurrent_calls_inbound max_concurrent_calls_outbound
             max_concurrent_calls_total max_concurrent_calls_per_extension max_queues max_ivrs
             max_conferences recording_storage_gb fax_storage_gb outbound_minutes_per_day
             outbound_minutes_per_month api_rate_limit_per_minute sip_trace_days fax_pages_per_month
             recording_retention_days reach_calls_per_month)a
  @defaults %{max_users: 1000, max_api_keys: 100}
  @features ~w(fax crm flow_builder recording smtp reach branding)

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "plans" do
    field :name, :string

    # Users and keys have a limit unless the platform takes it away: any admin of a company makes them.
    for limit <- @limits, do: field(limit, :integer, default: @defaults[limit])
    field :class_minutes, :map, default: %{}
    field :allowed_destination_classes, {:array, :string}, default: []
    field :features, :map, default: %{}
    # Usage alerts at these percentages of a limit (outbound minutes per month).
    field :usage_thresholds, {:array, :integer}, default: [50, 80, 90, 100]
    # In a cell, a copy of its directory's (QPBX.Core.SharedSettings).
    field :from_directory, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  @doc "Integer limit fields. Tenants may override these and the minutes per class."
  def limits, do: @limits
  def periods, do: @periods

  @doc "The limit holding outbound minutes for a destination class and period."
  def class_minutes_limit(class, period), do: "minutes_#{class}_per_#{period}"

  @doc "Every minutes limit of the platform's destination classes."
  def class_limits,
    do: for(c <- DestinationClasses.keys(), p <- @periods, do: class_minutes_limit(c, p))

  def features, do: @features

  def changeset(plan, attrs) do
    plan
    |> cast(class_minutes_in(attrs, plan), [
      :name,
      :class_minutes,
      :allowed_destination_classes,
      :features,
      :usage_thresholds | @limits
    ])
    |> validate_thresholds(:usage_thresholds)
    |> validate_required([:name])
    |> validate_length(:name, max: 100)
    |> then(fn cs ->
      Enum.reduce(@limits, cs, &validate_number(&2, &1, greater_than_or_equal_to: 0))
    end)
    |> validate_change(:allowed_destination_classes, fn f, list ->
      if list -- DestinationClasses.keys() == [], do: [], else: [{f, "has an invalid entry"}]
    end)
    |> update_change(:class_minutes, &Map.reject(&1, fn {_, v} -> is_nil(v) end))
    |> validate_change(:class_minutes, &minutes/2)
    |> validate_change(:features, &validate_features/2)
    |> unique_constraint(:name)
  end

  # The API took these limits beside the others when the classes were fixed: still accepted, so
  # none is dropped without a word.
  defp class_minutes_in(attrs, plan) do
    {minutes, rest} =
      Map.split_with(attrs, fn {k, _} -> to_string(k) =~ ~r/\Aminutes_.+_per_/ end)

    if minutes == %{},
      do: attrs,
      else:
        rest
        |> Map.new(fn {k, v} -> {to_string(k), v} end)
        |> Map.put(
          "class_minutes",
          Map.merge(
            rest["class_minutes"] || rest[:class_minutes] || plan.class_minutes,
            Map.new(minutes, fn {k, v} -> {to_string(k), v} end)
          )
        )
  end

  defp minutes(field, minutes) do
    known = class_limits()

    Enum.flat_map(minutes, fn {k, v} ->
      cond do
        k not in known -> [{field, {"unknown limit %{name}", name: k}}]
        is_integer(v) and v >= 0 -> []
        true -> [{field, {"%{name} must be a non-negative integer or null", name: k}}]
      end
    end)
  end

  @doc "Percentages from 1 to 100, sorted, without repeats."
  def validate_thresholds(cs, field) do
    cs
    |> update_change(field, fn t -> t && t |> Enum.uniq() |> Enum.sort() end)
    |> validate_change(field, fn ^field, list ->
      if Enum.all?(list, &(is_integer(&1) and &1 in 1..100)),
        do: [],
        else: [{field, "must be percentages from 1 to 100"}]
    end)
  end

  defp validate_features(:features, features) do
    Enum.flat_map(features, fn {k, v} ->
      cond do
        to_string(k) not in @features -> [features: {"unknown feature %{name}", name: k}]
        not is_boolean(v) -> [features: {"%{name} must be true or false", name: k}]
        true -> []
      end
    end)
  end
end

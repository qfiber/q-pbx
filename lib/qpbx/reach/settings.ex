defmodule QPBX.Reach.Settings do
  @moduledoc """
  A company's rules for its Reach calls (#44); without a row, these defaults.

  - `rules` (`QPBX.Core.TimeCondition.Rule`; none: any time), `use_holidays` (none on the company's
    holidays), both in the called number's time zone: the call's own `time_zone`, else this one's,
    else the company's.
  - `outside_hours`: `wait` until they open, or `refuse`. `max_wait_hours`: how long any call may
    wait to be placed.
  - `calls_per_number` (nil: no limit) within `per_number_hours`.
  - `at_once` and `per_minute`: pacing.
  - `retries` more tries after one of `retry_outcomes`, `retry_minutes` apart.
  - `ring_seconds` and `from_number` (nil: the company's first) for calls that do not say.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.TimeCondition.Rule

  @retry_outcomes ~w(no_answer busy failed)
  @ranges [
    max_wait_hours: {1, 168},
    calls_per_number: {1, 100},
    per_number_hours: {1, 720},
    at_once: {1, 100},
    per_minute: {1, 600},
    retries: {0, 10},
    retry_minutes: {1, 1440},
    ring_seconds: {10, 120}
  ]

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "reach_settings" do
    field :tenant_id, :binary_id
    embeds_many :rules, Rule, on_replace: :delete
    field :use_holidays, :boolean, default: true
    field :time_zone, :string
    field :outside_hours, :string, default: "wait"
    field :max_wait_hours, :integer, default: 24
    # No default here: an emptied field would get it back instead of "no limit".
    field :calls_per_number, :integer
    field :per_number_hours, :integer, default: 24
    field :at_once, :integer, default: 5
    field :per_minute, :integer, default: 30
    field :retries, :integer, default: 0
    field :retry_outcomes, {:array, :string}, default: ["no_answer", "busy"]
    field :retry_minutes, :integer, default: 30
    field :ring_seconds, :integer, default: 45
    field :from_number, :string
    timestamps(type: :utc_datetime)
  end

  @doc "What a company starts with: every day from 9 to 20, a number called 3 times a day at most."
  def new(tid),
    do: %__MODULE__{
      tenant_id: tid,
      calls_per_number: 3,
      rules: [%Rule{days: Enum.to_list(1..7), from: "09:00", to: "20:00"}]
    }

  def retry_outcomes, do: @retry_outcomes

  @doc "The least and most a number may be."
  def range(field), do: @ranges[field]

  @doc "`QPBX.Reach.put_settings/3` checks that the number is the company's."
  def changeset(settings, attrs) do
    settings
    |> cast(
      attrs,
      [:use_holidays, :time_zone, :outside_hours, :retry_outcomes, :from_number] ++
        Keyword.keys(@ranges),
      empty_values: [""]
    )
    |> validate_required(
      [:use_holidays, :outside_hours] ++ (Keyword.keys(@ranges) -- [:calls_per_number])
    )
    |> validate_inclusion(:outside_hours, ~w(wait refuse))
    |> validate_subset(:retry_outcomes, @retry_outcomes)
    |> validate_change(:time_zone, &QPBX.Reach.Call.zone/2)
    |> then(
      &Enum.reduce(@ranges, &1, fn {field, {min, max}}, cs -> within(cs, field, min, max) end)
    )
    |> QPBX.Core.WholeList.cast(:rules,
      with: &Rule.changeset/2,
      sort_param: :rules_sort,
      drop_param: :rules_drop
    )
    |> unique_constraint(:tenant_id)
  end

  defp within(cs, field, min, max),
    do: validate_number(cs, field, greater_than_or_equal_to: min, less_than_or_equal_to: max)
end

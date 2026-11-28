defmodule QPBX.Core.TimeCondition do
  @moduledoc """
  A time condition (`QPBX.Core.TimeConditions`): open hours as weekly `rules` in the tenant's
  time zone, the tenant's holidays (closed all day, when `use_holidays`), and an `override`
  ("closed" or "open", forced until switched back; nil: the schedule decides). The call goes
  to the `open_*` or `closed_*` destination (`QPBX.Core.Destination`). `code` (1 to 99):
  phones dial `*28<code>` to switch "closed now" on and off.

  A rule's `to` at or before its `from` runs past midnight: 22:00 to 02:00 on Friday is open
  Friday 22:00 to Saturday 02:00.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.Destination

  defmodule Rule do
    @moduledoc "Open hours on some weekdays (1 Monday to 7 Sunday), `from` and `to` as HH:MM."
    use Ecto.Schema
    import Ecto.Changeset

    @primary_key false
    embedded_schema do
      field :days, {:array, :integer}, default: []
      field :from, :string
      field :to, :string
    end

    @hhmm ~r/\A([01]\d|2[0-3]):[0-5]\d\z/

    def changeset(rule, attrs) do
      rule
      |> cast(attrs, [:days, :from, :to])
      |> validate_required([:from, :to])
      |> then(
        &if(get_field(&1, :days) in [nil, []],
          do: add_error(&1, :days, "pick at least one day"),
          else: &1
        )
      )
      |> validate_subset(:days, Enum.to_list(1..7))
      |> validate_format(:from, @hhmm, message: "must be HH:MM")
      |> validate_format(:to, @hhmm, message: "must be HH:MM")
    end
  end

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "time_conditions" do
    field :tenant_id, :binary_id
    field :name, :string
    field :code, :integer
    embeds_many :rules, Rule, on_replace: :delete
    field :use_holidays, :boolean, default: true
    field :override, :string
    field :open_type, :string
    field :open_id, :binary_id
    field :open_number, :string
    field :closed_type, :string
    field :closed_id, :binary_id
    field :closed_number, :string
    timestamps(type: :utc_datetime)
  end

  def changeset(tc, attrs) do
    # Rules given are the whole list (not merged with the saved ones).
    tc =
      if Enum.any?([:rules | ~w(rules rules_sort rules_drop)], &Map.has_key?(attrs, &1)),
        do: %{tc | rules: []},
        else: tc

    tc
    |> cast(
      attrs,
      ~w(name code use_holidays override open_type open_id open_number closed_type closed_id
         closed_number)a,
      empty_values: [""]
    )
    |> cast_embed(:rules,
      with: &Rule.changeset/2,
      sort_param: :rules_sort,
      drop_param: :rules_drop
    )
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
    |> validate_number(:code, greater_than_or_equal_to: 1, less_than_or_equal_to: 99)
    |> validate_inclusion(:override, ~w(closed open))
    |> Destination.validate(tc.tenant_id, type: :open_type, id: :open_id, number: :open_number)
    |> Destination.validate(tc.tenant_id,
      type: :closed_type,
      id: :closed_id,
      number: :closed_number
    )
    |> unique_constraint(:name, name: :time_conditions_tenant_id_name_index)
    |> unique_constraint(:code, name: :time_conditions_tenant_id_code_index)
  end

  @doc """
  Whether the condition is open at `now` (UTC) in time zone `tz`, given the tenant's
  `holidays` (`starts_on`..`ends_on`, local dates). Pure.
  """
  def open?(%{override: "closed"}, _holidays, _now, _tz), do: false
  def open?(%{override: "open"}, _holidays, _now, _tz), do: true

  def open?(tc, holidays, %DateTime{} = now, tz) do
    local = DateTime.shift_zone!(now, tz)
    date = DateTime.to_date(local)
    time = local |> DateTime.to_time() |> Time.to_string() |> binary_part(0, 5)

    not (tc.use_holidays and holiday?(holidays, date)) and
      Enum.any?(tc.rules, &in_rule?(&1, Date.day_of_week(date), time))
  end

  defp holiday?(holidays, date),
    do:
      Enum.any?(
        holidays,
        &(Date.compare(date, &1.starts_on) != :lt and Date.compare(date, &1.ends_on) != :gt)
      )

  # HH:MM strings compare in time order.
  defp in_rule?(%{days: days, from: from, to: to}, day, time) when to > from,
    do: day in days and time >= from and time < to

  defp in_rule?(%{days: days, from: from, to: to}, day, time),
    do: (day in days and time >= from) or (prev(day) in days and time < to)

  defp prev(1), do: 7
  defp prev(day), do: day - 1
end

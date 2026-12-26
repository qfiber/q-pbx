defmodule QPBX.Core.DestinationClass do
  @moduledoc """
  A kind of number the platform tells apart (local, mobile, international, premium to begin
  with): plans allow or refuse it and cap its minutes, prefixes are put in it.

  `position` orders them from cheap to costly (several numbers rung at once count as the
  costliest). `risky`: its calls feed the fraud rules and are blocked by them. `in_new_plans`: a new
  plan allows it. `home` and `abroad` (one class each): what a number matching no prefix is.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "destination_classes" do
    field :key, :string
    field :name, :string
    field :position, :integer, default: 0
    field :risky, :boolean, default: false
    field :in_new_plans, :boolean, default: false
    field :home, :boolean, default: false
    field :abroad, :boolean, default: false
    # In a cell, a copy of its directory's (QPBX.Core.SharedSettings).
    field :from_directory, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  def changeset(class, attrs) do
    class
    |> cast(attrs, [:key, :name, :position, :risky, :in_new_plans, :home, :abroad])
    |> validate_required([:key, :name])
    |> validate_format(:key, ~r/\A[a-z][a-z0-9]{0,29}\z/,
      message: "a lowercase letter, then up to 29 letters and digits"
    )
    |> validate_length(:name, max: 60)
    |> validate_number(:position, greater_than_or_equal_to: 0, less_than_or_equal_to: 1000)
    |> key_fixed_after_creation()
    |> still_one(:home)
    |> still_one(:abroad)
    |> unique_constraint(:key)
  end

  # Prefixes, plans, limits and call usage name a class by its key.
  defp key_fixed_after_creation(%{data: %{id: id}} = cs) when not is_nil(id) do
    if get_change(cs, :key),
      do: add_error(cs, :key, "cannot change after it is created"),
      else: cs
  end

  defp key_fixed_after_creation(cs), do: cs

  # Moved by choosing another class, never just switched off.
  defp still_one(cs, field) do
    if Map.get(cs.data, field) and get_change(cs, field) == false,
      do: add_error(cs, field, "choose another class for these numbers instead"),
      else: cs
  end
end

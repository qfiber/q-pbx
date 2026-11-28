defmodule QPBX.Core.Holiday do
  @moduledoc "A tenant's holiday: closed all day from `starts_on` to `ends_on` (local dates)."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "holidays" do
    field :tenant_id, :binary_id
    field :name, :string
    field :starts_on, :date
    field :ends_on, :date
    timestamps(type: :utc_datetime)
  end

  def changeset(h, attrs) do
    h
    |> cast(attrs, [:name, :starts_on, :ends_on], empty_values: [""])
    |> then(fn cs ->
      if get_field(cs, :ends_on),
        do: cs,
        else: put_change(cs, :ends_on, get_field(cs, :starts_on))
    end)
    |> validate_required([:name, :starts_on, :ends_on])
    |> validate_length(:name, max: 80)
    |> then(fn cs ->
      s = get_field(cs, :starts_on)
      e = get_field(cs, :ends_on)

      if s && e && Date.compare(e, s) == :lt,
        do: add_error(cs, :ends_on, "must be on or after the first day"),
        else: cs
    end)
  end
end

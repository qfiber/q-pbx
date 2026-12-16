defmodule QPBX.Core.Contact do
  @moduledoc """
  A contact of the company phonebook (`QPBX.Core.Contacts`, #50): a name, a company, up to five
  numbers in E.164 (the first is the main number) and a speed dial, a short number in the
  tenant's dialling space (`QPBX.Core.Dialable`) that calls the main number.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{Dialable, Formats}

  @max_numbers 5

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "contacts" do
    field :tenant_id, :binary_id
    field :name, :string
    field :company, :string
    field :numbers, {:array, :string}, default: []
    field :speed_dial, :string
    timestamps(type: :utc_datetime)
  end

  def changeset(c, attrs) do
    c
    |> cast(attrs, ~w(name company numbers speed_dial)a, empty_values: [""])
    |> update_change(:numbers, &Enum.uniq(Enum.reject(&1, fn n -> n in [nil, ""] end)))
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
    |> validate_length(:company, max: 80)
    |> validate_length(:numbers, max: @max_numbers)
    |> validate_change(:numbers, fn _, list ->
      if Enum.all?(list, &Regex.match?(~r/\A\+[1-9]\d{1,14}\z/, &1)),
        do: [],
        else: [numbers: "must be E.164, e.g. +442079460123"]
    end)
    |> speed_dial()
    |> unique_constraint(:speed_dial, name: :contacts_tenant_id_speed_dial_index)
  end

  defp speed_dial(cs) do
    cs = Formats.validate_short_number(cs, :speed_dial)

    if get_change(cs, :speed_dial) && cs.valid?,
      do: Dialable.free(cs, cs.data.tenant_id, :speed_dial, :contact),
      else: cs
  end
end

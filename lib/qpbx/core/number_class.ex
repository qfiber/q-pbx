defmodule QPBX.Core.NumberClass do
  @moduledoc """
  Platform list: E.164 prefixes and their destination class (`QPBX.Core.DestinationClass`).
  The longest matching prefix wins; a number matching none has the class chosen for numbers at
  home or abroad.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.E164

  @primary_key {:id, :binary_id, autogenerate: true}
  schema "number_classes" do
    field :prefix, :string
    field :class, :string
    field :note, :string
    # In a cell, a copy of its directory's (QPBX.Core.SharedSettings).
    field :from_directory, :boolean, default: false
    timestamps(type: :utc_datetime)
  end

  def changeset(nc, attrs) do
    nc
    |> cast(attrs, [:prefix, :class, :note])
    |> validate_required([:prefix, :class])
    |> E164.validate_prefixes(:prefix)
    |> foreign_key_constraint(:class, message: "is not one of the platform's classes")
    |> validate_length(:note, max: 200)
    |> unique_constraint(:prefix)
  end
end

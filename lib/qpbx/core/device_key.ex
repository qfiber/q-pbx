defmodule QPBX.Core.DeviceKey do
  @moduledoc """
  One programmable key of a provisioned phone: its position (1 to 16, a GRP26xx's
  virtual keys),
  what it watches and dials (a busy lamp, BLF: an extension, or a feature code with its own lamp, as a
  queue agent's `*45101`) and an optional label for the portal.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @max_position 16

  @primary_key false
  embedded_schema do
    field :position, :integer
    field :extension, :string
    field :label, :string
  end

  @doc "The highest key position Q-PBX sets (checked against a GRP2612G's configuration)."
  def max_position, do: @max_position

  def changeset(key, attrs) do
    key
    |> cast(attrs, [:position, :extension, :label])
    |> validate_required([:position, :extension])
    |> validate_number(:position,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: @max_position
    )
    |> validate_format(:extension, ~r/\A([1-9]\d{1,5}|\*[\d*]{3,11})\z/,
      message: "must be an extension, or a * feature code with one after it"
    )
    |> validate_length(:label, max: 20)
  end
end

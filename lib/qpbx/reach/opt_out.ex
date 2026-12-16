defmodule QPBX.Reach.OptOut do
  @moduledoc """
  A number a company's Reach never calls (again). `source`: `menu` (a key pressed), `portal` or
  `api`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "reach_opt_outs" do
    field :tenant_id, :binary_id
    field :number, :string
    field :source, :string
    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(opt_out, attrs),
    do: opt_out |> cast(attrs, [:number]) |> validate_required([:number])
end

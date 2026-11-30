defmodule QPBX.Core.DialGroup do
  @moduledoc """
  A permission group (`QPBX.Core.DialRules`): a name, the extensions in it and, through
  `QPBX.Core.DialRule` (target "group"), what they may call.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "dial_groups" do
    field :tenant_id, :binary_id
    field :name, :string
    field :extension_ids, {:array, :binary_id}, default: []
    timestamps(type: :utc_datetime)
  end

  def changeset(group, attrs) do
    group
    |> cast(attrs, [:name, :extension_ids])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
    |> update_change(:extension_ids, &Enum.uniq/1)
    |> unique_constraint(:name,
      name: :dial_groups_tenant_id_name_index,
      message: "is already in use"
    )
  end
end

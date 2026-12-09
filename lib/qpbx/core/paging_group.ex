defmodule QPBX.Core.PagingGroup do
  @moduledoc """
  A paging group (`QPBX.Core.PagingGroups`): calling its `number` speaks through the desk phones
  of its extensions at once, one way (`QPBX.Telephony.Paging`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  # Every phone is a channel of its own, mixed for as long as the page lasts.
  @max_extensions 100

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "paging_groups" do
    field :tenant_id, :binary_id
    field :name, :string
    field :number, :string
    field :extension_ids, {:array, :binary_id}, default: []
    timestamps(type: :utc_datetime)
  end

  def changeset(group, attrs) do
    group
    |> cast(attrs, [:name, :number, :extension_ids])
    |> validate_required([:name, :number])
    |> validate_length(:name, max: 80)
    |> update_change(:extension_ids, &Enum.uniq/1)
    |> validate_length(:extension_ids, max: @max_extensions)
    |> QPBX.Core.Formats.validate_short_number(:number)
    |> unique_constraint(:name, name: :paging_groups_tenant_id_name_index)
    |> unique_constraint(:number, name: :paging_groups_tenant_id_number_index)
  end
end

defmodule QPBX.Core.Announcement do
  @moduledoc """
  An announcement (`QPBX.Core.Announcements`, #48): one of the tenant's recordings (`prompt_id`,
  `QPBX.Telephony` plays only the tenant's own) played to the caller, then the call goes on to
  the `next_*` destination (`QPBX.Core.Destination`; none: the call ends). `skippable`: any key
  ends the recording early.
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.Destination

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "announcements" do
    field :tenant_id, :binary_id
    field :name, :string
    field :prompt_id, :binary_id
    field :skippable, :boolean, default: false
    field :next_type, :string
    field :next_id, :binary_id
    field :next_number, :string
    timestamps(type: :utc_datetime)
  end

  def changeset(a, attrs) do
    a
    |> cast(attrs, ~w(name prompt_id skippable next_type next_id next_number)a,
      empty_values: [""]
    )
    |> validate_required([:name, :prompt_id])
    |> validate_length(:name, max: 80)
    |> Destination.validate(a.tenant_id, type: :next_type, id: :next_id, number: :next_number)
    |> unique_constraint(:name, name: :announcements_tenant_id_name_index)
  end
end

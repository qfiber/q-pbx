defmodule QPBX.Core.ResellerAdmin do
  @moduledoc "An admin of one reseller (`docs/RESELLERS.md`, R-2): signs in at `/reseller`; two-factor is mandatory. `Core.act_in_tenant/2` gives one working inside a company: its `tenant` set."
  use Ecto.Schema
  import Ecto.Changeset
  require QPBX.Core.Credentials
  alias QPBX.Core.Credentials

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "reseller_admins" do
    belongs_to :reseller, QPBX.Core.Reseller
    Credentials.fields()
    # Signs in at the directory and came here with its pass: no password or second factor here.
    field :from_directory, :boolean, default: false

    # Had its account in the cell when that was handed up to the directory (`QPBX.Core.HandedUp`): the same id in both.
    field :handed_up, :boolean, default: false
    # The company it works in, as its admin (R-3); an extension it never has there.
    field :tenant_id, :binary_id, virtual: true
    field :tenant, :any, virtual: true
    field :extension_id, :binary_id, virtual: true
    timestamps(type: :utc_datetime)
  end

  def changeset(admin, attrs) do
    admin
    |> cast(attrs, [:email, :name, :locale])
    |> Credentials.profile_changeset()
  end
end

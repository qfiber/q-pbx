defmodule QPBX.Core.ResellerAdmin do
  @moduledoc "An admin of one reseller (`docs/RESELLERS.md`, R-2): signs in at `/reseller`; two-factor is mandatory."
  use Ecto.Schema
  import Ecto.Changeset
  require QPBX.Core.Credentials
  alias QPBX.Core.Credentials

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "reseller_admins" do
    belongs_to :reseller, QPBX.Core.Reseller
    Credentials.fields()
    timestamps(type: :utc_datetime)
  end

  def changeset(admin, attrs) do
    admin
    |> cast(attrs, [:email, :name, :locale])
    |> Credentials.profile_changeset()
  end
end

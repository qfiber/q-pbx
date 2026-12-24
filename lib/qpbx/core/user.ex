defmodule QPBX.Core.User do
  @moduledoc "A tenant user (tenant admin or tenant user). Belongs to exactly one tenant."
  use Ecto.Schema
  import Ecto.Changeset
  require QPBX.Core.Credentials
  alias QPBX.Core.{Credentials, ResellerAdmin, Tenant, UserRole}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "users" do
    Credentials.fields()
    belongs_to :tenant, Tenant
    # The user's own extension (nil: none yet); set by a tenant admin.
    field :extension_id, :binary_id
    # Who this is at the company's single sign-on provider (QPBX.Core.Sso), once signed in there.
    field :sso_subject, :string, redact: true
    # Set: may not sign in, by the company's directory or an admin.
    field :disabled_at, :utc_datetime
    # What the company's directory calls this person (QPBX.Core.Scim); nil: not kept by it.
    field :scim_username, :string
    field :scim_external_id, :string
    has_one :user_role, UserRole
    timestamps(type: :utc_datetime)
  end

  def changeset(user, attrs) do
    user
    |> cast(attrs, [:email, :name, :locale])
    |> Credentials.profile_changeset()
  end

  def role(%__MODULE__{user_role: %UserRole{role: role}}), do: role
  # Inside one of its companies (R-3).
  def role(%ResellerAdmin{tenant_id: id}) when is_binary(id), do: "tenant_admin"
end

defmodule QPBX.Core.Reseller do
  @moduledoc """
  A company that sells Q-PBX to its own customers (`docs/RESELLERS.md`): its name, its slug (its
  default address `<slug>.<base domain>`, fixed once made), the platform's plans it may give its
  companies, and its limits over all of them (nil: none).
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.Tenant

  @limits ~w(max_tenants max_extensions max_numbers max_concurrent_calls)a

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "resellers" do
    field :name, :string
    field :slug, :string
    field :plan_ids, {:array, :binary_id}, default: []
    for limit <- @limits, do: field(limit, :integer)
    # Suspends every company of it too (QPBX.Core.Suspension).
    field :suspended_at, :utc_datetime
    # Its brand, portal address and mail server (QPBX.Core.Brand); empty: the platform's.
    field :product_name, :string
    field :support_email, :string
    field :support_url, :string
    field :logo_light, :string
    field :logo_dark, :string
    field :portal_domain, :string
    field :smtp_host, :string
    field :smtp_port, :integer
    field :smtp_username, :string
    field :smtp_password, QPBX.Core.Encrypted.Binary, redact: true
    field :mail_from, :string
    field :onboarded_at, :utc_datetime
    # A copy of the directory's, in a cell of it.
    field :from_directory, :boolean, default: false
    # Of its password and logos there, and the one of those here (QPBX.Core.SharedResellers).
    field :directory_mark, :string
    field :directory_mark_taken, :string
    # The directory has it no more; it stays while something here hangs on it.
    field :directory_removed_at, :utc_datetime

    # This cell's own before it handed it up to a new directory (QPBX.Core.HandedUp); kept after leaving.
    field :moved, :boolean, default: false

    # What it has in the directory's other cells, which its limits count too (QPBX.Core.ResellerUse).
    field :elsewhere_tenants, :integer, default: 0
    field :elsewhere_extensions, :integer, default: 0
    field :elsewhere_numbers, :integer, default: 0

    # Its calls at once in this cell of a directory, nil: never told; the last raise and the directory's hash of it
    # (QPBX.Directory.Sharing).
    field :calls_share, :integer
    field :calls_grant, :integer, default: 0
    field :calls_proof, :string
    has_many :tenants, Tenant
    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}

  @doc "Its limit fields."
  def limits, do: @limits

  def changeset(reseller, attrs) do
    reseller
    |> cast(attrs, [:name, :slug, :plan_ids | @limits])
    |> update_change(:plan_ids, &Enum.uniq(Enum.reject(&1, fn id -> id in ["", nil] end)))
    |> validate_required([:name, :slug])
    |> validate_length(:name, max: 200)
    |> Tenant.validate_slug(Tenant)
    |> then(fn cs ->
      Enum.reduce(@limits, cs, &validate_number(&2, &1, greater_than_or_equal_to: 0))
    end)
    |> slug_fixed()
    |> unique_constraint(:slug)
    |> unique_constraint(:name)
  end

  # Its default address, and the names of its companies' portals later, hang on it.
  defp slug_fixed(cs) do
    if Ecto.get_meta(cs.data, :state) == :loaded and get_change(cs, :slug) != nil,
      do: add_error(cs, :slug, "cannot change after it is created"),
      else: cs
  end
end

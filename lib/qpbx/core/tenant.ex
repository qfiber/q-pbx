defmodule QPBX.Core.Tenant do
  @moduledoc "A company with its own SIP domain under the platform's base domain."
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]
  alias QPBX.Core.{DateStyle, Plan}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "tenants" do
    field :name, :string
    field :slug, :string
    field :sip_domain, :string
    # Its own domain, next to the default `sip_domain` (`QPBX.Core.Addresses`).
    field :custom_domain, :string
    field :timezone, :string
    field :locale, :string, default: "en"
    # What callers hear; nil: the `locale`.
    field :voice_language, :string
    # How dates and times read (`QPBX.Core.DateStyle`); nil: the platform's.
    field :date_format, :string
    field :clock, :string
    field :limit_overrides, :map, default: %{}
    # nil: the plan's usage thresholds.
    field :usage_thresholds, {:array, :integer}
    # nil: the plan's recording retention (`QPBX.Core.RecordingRetention`).
    field :recording_retention_days, :integer
    # Nothing younger is removed, by hand or for lack of space; nil: no minimum.
    field :recording_min_days, :integer
    # Every change an AI agent asks for waits for an admin's approval, not only the risky ones.
    field :agent_changes_approval, :boolean, default: false
    belongs_to :plan, Plan
    # Its own brand (`QPBX.Core.Brands`).
    field :product_name, :string
    field :support_email, :string
    field :support_url, :string
    field :logo_light, :string
    field :logo_dark, :string
    # Set by the platform (QPBX.Core.Suspension): no sign-in, no calls but emergency ones.
    field :suspended_at, :utc_datetime
    # "platform" or "reseller".
    field :suspended_by, :string
    # Paused to move to another cell, and the cell it went to (QPBX.Core.Moving).
    field :moving_at, :utc_datetime
    field :moved_to, :string
    field :moved_address, :string
    # nil: one of the platform's own companies (docs/RESELLERS.md).
    belongs_to :reseller, QPBX.Core.Reseller
    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}

  # Names the platform uses under its base domain, or that people expect to be the domain
  # owner's (the base domain may also be a website's): never a tenant's.
  @reserved ~w(www portal sip provisioning pbx api admin mail smtp imap pop webmail mx ns ns1 ns2
               ftp vpn autodiscover autoconfig status docs help support billing)

  def changeset(tenant, attrs, base_domain) do
    tenant
    |> cast(attrs, [
      :name,
      :slug,
      :timezone,
      :locale,
      :voice_language,
      :date_format,
      :clock,
      :plan_id,
      :limit_overrides,
      :usage_thresholds,
      :custom_domain,
      :reseller_id
    ])
    |> QPBX.Core.Addresses.validate(:custom_domain)
    |> Plan.validate_thresholds(:usage_thresholds)
    |> validate_required([:name, :slug, :timezone, :locale, :plan_id])
    |> validate_length(:name, max: 200)
    |> validate_slug(QPBX.Core.Reseller)
    |> validate_inclusion(:locale, QPBX.Core.locales())
    |> validate_inclusion(:voice_language, QPBX.Core.voice_languages())
    |> validate_inclusion(:date_format, DateStyle.dates())
    |> validate_inclusion(:clock, DateStyle.clocks())
    |> validate_change(:timezone, &validate_timezone/2)
    |> validate_change(:limit_overrides, &validate_overrides/2)
    |> slug_fixed_after_creation()
    |> put_sip_domain(base_domain)
    |> foreign_key_constraint(:plan_id)
    |> foreign_key_constraint(:reseller_id)
    |> unique_constraint(:slug)
    |> unique_constraint(:sip_domain)
  end

  @doc """
  A slug: a single DNS label (it becomes `<slug>.<base domain>`), not one the platform uses, and
  not one of `other`'s (companies and resellers share the names under the base domain).
  """
  def validate_slug(cs, other) do
    cs
    |> validate_format(:slug, ~r/^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/,
      message: "lowercase letters, digits and dashes, not starting or ending with a dash"
    )
    |> validate_exclusion(:slug, @reserved, message: "is used by the platform; choose another")
    |> validate_change(:slug, fn :slug, slug ->
      if QPBX.Repo.exists?(from x in other, where: x.slug == ^slug),
        do: [slug: "is in use"],
        else: []
    end)
  end

  # The SIP domain is part of every stored digest hash (HA1); changing it would lock every phone out.
  defp slug_fixed_after_creation(%Ecto.Changeset{data: %{id: id}} = cs) when not is_nil(id) do
    if Ecto.Changeset.get_change(cs, :slug),
      do: add_error(cs, :slug, "cannot change after the organization is created"),
      else: cs
  end

  defp slug_fixed_after_creation(cs), do: cs

  defp put_sip_domain(cs, base_domain) do
    case get_change(cs, :slug) do
      nil -> cs
      slug -> put_change(cs, :sip_domain, "#{slug}.#{base_domain}")
    end
  end

  @doc "For `validate_change/3`: a time zone the server knows."
  def validate_timezone(field, tz) do
    case DateTime.now(tz) do
      {:ok, _} -> []
      {:error, _} -> [{field, "is not a known time zone"}]
    end
  end

  defp validate_overrides(:limit_overrides, overrides) do
    known = Enum.map(Plan.limits(), &Atom.to_string/1) ++ Plan.class_limits()

    Enum.flat_map(overrides, fn {k, v} ->
      cond do
        to_string(k) not in known ->
          [limit_overrides: {"unknown limit %{name}", name: k}]

        not (is_nil(v) or (is_integer(v) and v >= 0)) ->
          [limit_overrides: {"%{name} must be a non-negative integer or null", name: k}]

        true ->
          []
      end
    end)
  end
end

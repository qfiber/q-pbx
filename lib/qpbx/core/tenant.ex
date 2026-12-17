defmodule QPBX.Core.Tenant do
  @moduledoc "A company with its own SIP domain under the platform's base domain."
  use Ecto.Schema
  import Ecto.Changeset
  alias QPBX.Core.{DateStyle, Plan}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "tenants" do
    field :name, :string
    field :slug, :string
    field :sip_domain, :string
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
    # Rings, listening in, when one of its phones calls an emergency number (#59): an extension
    # or a ring group; nil: nobody.
    field :emergency_notify_type, :string
    field :emergency_notify_id, :binary_id
    # Every change an AI agent asks for waits for an admin's approval, not only the risky ones.
    field :agent_changes_approval, :boolean, default: false
    belongs_to :plan, Plan
    timestamps(type: :utc_datetime)
  end

  @type t :: %__MODULE__{}

  # Names the platform uses under its base domain, or that people expect to be the domain
  # owner's (the base domain may also be a website's): never a tenant's.
  @reserved ~w(www portal sip provisioning pbx api admin mail smtp imap pop webmail mx ns ns1 ns2
               ftp vpn autodiscover autoconfig status docs help support billing)

  def reserved_slugs, do: @reserved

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
      :usage_thresholds
    ])
    |> Plan.validate_thresholds(:usage_thresholds)
    |> validate_required([:name, :slug, :timezone, :locale, :plan_id])
    |> validate_length(:name, max: 200)
    # A single DNS label: it becomes <slug>.<base_domain>.
    |> validate_format(:slug, ~r/^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/,
      message: "lowercase letters, digits and dashes, not starting or ending with a dash"
    )
    |> validate_exclusion(:slug, @reserved, message: "is used by the platform; choose another")
    |> validate_inclusion(:locale, QPBX.Core.locales())
    |> validate_inclusion(:voice_language, QPBX.Core.voice_languages())
    |> validate_inclusion(:date_format, DateStyle.dates())
    |> validate_inclusion(:clock, DateStyle.clocks())
    |> validate_change(:timezone, &validate_timezone/2)
    |> validate_change(:limit_overrides, &validate_overrides/2)
    |> slug_fixed_after_creation()
    |> put_sip_domain(base_domain)
    |> foreign_key_constraint(:plan_id)
    |> unique_constraint(:slug)
    |> unique_constraint(:sip_domain)
  end

  @doc "The company's choice of who rings on an emergency call (its own admins set it)."
  def emergency_notify_changeset(tenant, attrs) do
    tenant
    |> cast(attrs, [:emergency_notify_type, :emergency_notify_id], empty_values: [""])
    |> validate_inclusion(:emergency_notify_type, ~w(extension ring_group))
    |> then(fn cs ->
      case {get_field(cs, :emergency_notify_type), get_field(cs, :emergency_notify_id)} do
        {nil, _} -> put_change(cs, :emergency_notify_id, nil)
        {_, nil} -> add_error(cs, :emergency_notify_id, "can't be blank")
        _ -> cs
      end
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

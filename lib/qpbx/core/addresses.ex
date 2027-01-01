defmodule QPBX.Core.Addresses do
  @moduledoc """
  The addresses of companies and resellers (`docs/RESELLERS.md`, Addresses): the default
  `<slug>.<base domain>`, which always works, and one domain of their own
  (`tenants.custom_domain`, `resellers.portal_domain`). Whose address a host is, the domains to
  get certificates for, and the address to put in links. In a cell a copied reseller has none: its
  addresses lead to the directory; but one that was the cell's own before (`moved`) keeps those it had here, never in a
  link, since its DNS may change any day.
  """
  import Ecto.Changeset, except: [change: 1, change: 2]
  import Ecto.Query

  alias QPBX.Core.{
    Brand,
    Changes,
    Reseller,
    ResellerAdmin,
    Reservations,
    Tenant,
    TenantCertificate,
    User
  }

  alias QPBX.Repo

  @domain ~r/\A(?=.{4,240}\z)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]\z/

  @doc "Checks a typed own domain: a name outside the platform's, not used by anyone else."
  def validate(cs, field) do
    cs
    |> update_change(
      field,
      &(&1 && &1 |> String.trim() |> String.downcase() |> String.trim_trailing("."))
    )
    |> validate_format(field, @domain, message: "is not a domain name")
    |> validate_change(field, &free/2)
    |> unique_constraint(field, message: "is in use")
  end

  defp free(field, domain) do
    base = QPBX.Core.sip_base_domain()

    cond do
      domain == base or String.ends_with?(domain, "." <> base) ->
        [{field, "is under the platform's own domain; it is already your default address"}]

      # The platform's portal may be under another domain; the unique indexes cover each table.
      domain == portal_host() or taken?(field, domain) ->
        [{field, "is in use"}]

      true ->
        []
    end
  end

  defp taken?(:portal_domain, d), do: Repo.exists?(from t in Tenant, where: t.custom_domain == ^d)

  defp taken?(:custom_domain, d),
    do: Repo.exists?(from r in Reseller, where: r.portal_domain == ^d)

  def change(%Tenant{} = t, attrs \\ %{}),
    do: t |> cast(attrs, [:custom_domain], empty_values: [""]) |> validate(:custom_domain)

  @doc "Sets or removes (nil) a company's own domain, audited; Kamailio learns it at once."
  def update(%Tenant{} = t, attrs, actor) do
    cs = change(t, attrs)
    write = fn -> Repo.transact(fn -> Changes.update(cs, actor, "tenant.domain") end) end

    with {:ok, saved} <- Reservations.write(cs, actor, write) do
      QPBX.Events.publish(%QPBX.Events.TenantsChanged{tenant_id: t.id, at: DateTime.utc_now()})
      {:ok, saved}
    end
  end

  @doc "The reseller or company whose address `host` is, or nil (the platform's, or unknown)."
  def owner(host) do
    host = String.downcase(host)
    slug = String.replace_suffix(host, "." <> QPBX.Core.sip_base_domain(), "")

    Repo.one(from r in here(), where: r.portal_domain == ^host or r.slug == ^slug, limit: 1) ||
      Repo.one(from t in Tenant, where: t.sip_domain == ^host or t.custom_domain == ^host)
  end

  @doc "Whether a name that another cell gives for this company may be its address here: a domain name, and nobody else's."
  @spec free_for?(term(), String.t()) :: boolean()
  def free_for?(host, tenant_id) do
    base = QPBX.Core.sip_base_domain()

    is_binary(host) and host =~ @domain and host not in [base, portal_host()] and
      not Repo.exists?(
        from r in here(),
          where: r.portal_domain == ^host or fragment("? || ?", r.slug, ^("." <> base)) == ^host
      ) and
      not Repo.exists?(
        from t in Tenant,
          where: t.id != ^tenant_id and (t.sip_domain == ^host or t.custom_domain == ^host)
      )
  end

  defp here, do: from(r in Reseller, where: not r.from_directory or r.moved)

  @doc "Whether `host` is a company's or reseller's own domain, not one under the base domain."
  def custom?(host),
    do:
      Repo.exists?(from r in here(), where: r.portal_domain == ^host) or
        Repo.exists?(from t in Tenant, where: t.custom_domain == ^host)

  @doc "The default address of the account's company or reseller; the portal's for anyone else."
  def default_host(%User{} = u), do: Repo.preload(u, :tenant).tenant.sip_domain

  def default_host(%ResellerAdmin{} = a),
    do: Brand.default_address(Repo.preload(a, :reseller).reseller)

  def default_host(_), do: portal_host()

  @doc "Every default address and own domain, for their certificates."
  def all do
    tenants = Repo.all(from t in Tenant, select: {t.sip_domain, t.custom_domain})

    resellers =
      for {slug, own} <- Repo.all(from r in here(), select: {r.slug, r.portal_domain}),
          do: {Brand.default_address(%{slug: slug}), own}

    for {default, own} <- tenants ++ resellers, d <- [default, own], d, do: d
  end

  @doc """
  The portal's address for links sent to an account or company (or its id): its own domain, else
  its reseller's, each only once its certificate is issued; else the platform's portal.
  """
  def portal_url(subject) do
    case Enum.find(own_domains(subject), &issued?/1) do
      nil -> Application.get_env(:qpbx, :portal_url, "http://localhost:4000")
      domain -> "https://" <> domain
    end
  end

  defp own_domains(%User{tenant_id: id}), do: own_domains(id)
  defp own_domains(%Tenant{id: id}), do: own_domains(id)
  defp own_domains(%Reseller{from_directory: true}), do: []
  defp own_domains(%Reseller{portal_domain: d}), do: [d]
  defp own_domains(%ResellerAdmin{} = a), do: own_domains(Repo.preload(a, :reseller).reseller)

  defp own_domains(id) when is_binary(id) do
    Repo.one(
      from t in Tenant,
        left_join: r in Reseller,
        on: r.id == t.reseller_id and not r.from_directory,
        where: t.id == ^id,
        select: [t.custom_domain, r.portal_domain]
    ) || []
  end

  defp own_domains(_), do: []

  @doc "Whether this server has the certificate of an own domain."
  @spec issued?(String.t() | nil) :: boolean()
  def issued?(nil), do: false

  def issued?(domain), do: TenantCertificate.state(domain) == :issued

  @doc """
  The domain that a company's default address is under: this installation's, or for one that came from another cell
  still that cell's (its phones' passwords and people's passkeys are bound to it).
  """
  @spec base_of(Tenant.t()) :: String.t()
  def base_of(%Tenant{} = t), do: String.replace_prefix(t.sip_domain, t.slug <> ".", "")

  defp portal_host, do: URI.parse(Application.get_env(:qpbx, :portal_url, "")).host
end

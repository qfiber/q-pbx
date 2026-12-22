defmodule QPBX.Core.ResellerBrands do
  @moduledoc """
  A reseller's brand, address and mail server as its admins set them in the onboarding wizard
  (or the platform through `/v1`), audited; what its companies' emails leave through; the
  addresses the certificate timer issues certificates for. Rules in `QPBX.Core.Brand`.
  """
  import Ecto.Query
  alias Ecto.Multi
  alias QPBX.Core.{Audit, Brand, Reseller, Tenant}
  alias QPBX.Repo

  def change(%Reseller{} = r, attrs \\ %{}), do: Brand.changeset(r, attrs)

  @doc "Saves brand fields (`Brand.fields/0`); an empty one goes back to the platform's."
  def update(%Reseller{} = r, attrs, actor),
    do: r |> Brand.changeset(attrs) |> save("reseller.brand", actor)

  @doc """
  Sets a logo's storage key (`theme` "light" or "dark"; nil: the platform's) and returns
  `{:ok, reseller, old_key}`: the caller removes the old file.
  """
  def put_logo(%Reseller{} = r, theme, key, actor) when theme in ~w(light dark) do
    field = String.to_existing_atom("logo_" <> theme)
    old = Map.get(r, field)

    with {:ok, r} <- r |> Ecto.Changeset.change([{field, key}]) |> save("reseller.logo", actor),
         do: {:ok, r, old}
  end

  @doc "The wizard is done: the reseller's home opens instead of it."
  def finish(%Reseller{} = r, actor),
    do:
      r
      |> Ecto.Changeset.change(onboarded_at: r.onboarded_at || DateTime.utc_now(:second))
      |> save("reseller.onboarded", actor)

  @doc "The mail server of a company's reseller, when it set one (else nil)."
  def mail(nil), do: nil

  def mail(tenant_id) do
    Repo.one(
      from r in Reseller,
        join: t in Tenant,
        on: t.reseller_id == r.id,
        where: t.id == ^tenant_id and not is_nil(r.smtp_host)
    )
  end

  @doc "A company's reseller (for its brand), or nil."
  def of_tenant(nil), do: nil

  def of_tenant(tenant_id),
    do:
      Repo.one(
        from r in Reseller,
          join: t in Tenant,
          on: t.reseller_id == r.id,
          where: t.id == ^tenant_id
      )

  @doc "Whether a host is one reseller's own portal domain."
  def domain?(host), do: Repo.exists?(from r in Reseller, where: r.portal_domain == ^host)

  @doc "Every reseller's default address and its own portal domain, for their certificates."
  def addresses do
    from(r in Reseller, select: {r.slug, r.portal_domain})
    |> Repo.all()
    |> Enum.flat_map(fn {slug, domain} -> [Brand.default_address(%{slug: slug}), domain] end)
    |> Enum.reject(&is_nil/1)
  end

  defp save(cs, action, actor) do
    Multi.new()
    |> Multi.update(:record, cs)
    |> Audit.add(actor, action, :record, Map.drop(cs.changes, [:smtp_password]))
    |> Audit.commit(:record)
  end
end

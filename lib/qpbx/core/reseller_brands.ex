defmodule QPBX.Core.ResellerBrands do
  @moduledoc """
  A reseller's brand, address and mail server as its admins set them in the onboarding wizard
  (or the platform through `/v1`), audited; what its companies' emails leave through. Rules in `QPBX.Core.Brand`.
  """
  import Ecto.Query
  alias QPBX.Core.{Brand, Brands, Reseller, Reservations, SharedSettings, Tenant}
  alias QPBX.Repo

  def change(%Reseller{} = r, attrs \\ %{}), do: Brand.changeset(r, attrs)

  @doc "Saves brand fields (`Brand.fields/0`); an empty one goes back to the platform's."
  def update(%Reseller{} = r, attrs, actor) do
    cs = Brand.changeset(r, attrs)

    with :ok <- SharedSettings.changeable(r),
         do: Reservations.write(cs, actor, fn -> Brands.save(cs, "reseller.brand", actor) end)
  end

  @doc "The wizard is done: the reseller's home opens instead of it."
  def finish(%Reseller{} = r, actor) do
    with :ok <- SharedSettings.changeable(r) do
      r
      |> Ecto.Changeset.change(onboarded_at: r.onboarded_at || DateTime.utc_now(:second))
      |> Brands.save("reseller.onboarded", actor)
    end
  end

  @doc "The mail server of a company's reseller (or of a reseller itself), when it set one (else nil)."
  def mail(nil), do: nil
  def mail(%Reseller{} = r), do: if(r.smtp_host, do: r)

  def mail(tenant_id) do
    Repo.one(
      from r in Reseller,
        join: t in Tenant,
        on: t.reseller_id == r.id,
        where: t.id == ^tenant_id and not is_nil(r.smtp_host)
    )
  end
end

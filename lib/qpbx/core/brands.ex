defmodule QPBX.Core.Brands do
  @moduledoc """
  The brand people see (`docs/RESELLERS.md`, Brand): field by field the company's (its plan needs
  `branding`), else its reseller's, else the platform's; and a company's own brand, audited.
  """
  import Ecto.Query
  alias Ecto.Multi
  alias QPBX.Core.{Audit, Brand, Reseller, ResellerAdmin, Tenant, User}
  alias QPBX.Repo

  @platform %{
    name: "Q-PBX",
    own?: false,
    support_email: nil,
    support_url: nil,
    light: nil,
    dark: nil
  }

  @doc """
  The brand for an account, a company (or its id) or a reseller; anything else: the platform's.
  `%{name, own?, support_email, support_url, light, dark}`, a logo as `%{owner, theme, key}`;
  one logo alone serves both themes.
  """
  def of(%User{tenant_id: id}), do: of(id)
  def of(%ResellerAdmin{} = a), do: of(Repo.preload(a, :reseller).reseller)
  def of(%Reseller{} = r), do: merge([r])

  def of(%Tenant{} = t) do
    t = Repo.preload(t, [:plan, :reseller])
    merge(Enum.filter([allowed?(t) && t, t.reseller], & &1))
  end

  def of(id) when is_binary(id), do: id |> QPBX.Core.get_tenant() |> of()
  def of(_), do: @platform

  @doc "The brand of the reseller or company whose portal address `host` is."
  def of_host(host) do
    host = String.downcase(host)
    slug = String.replace_suffix(host, "." <> QPBX.Core.sip_base_domain(), "")

    of(
      Repo.one(from r in Reseller, where: r.portal_domain == ^host or r.slug == ^slug, limit: 1) ||
        Repo.get_by(Tenant, sip_domain: host)
    )
  end

  @doc "The reseller or company whose logo is served under this id, or nil."
  def owner(id) do
    with nil <- Repo.get(Reseller, id),
         %Tenant{} = t <- QPBX.Core.get_tenant(id),
         do: if(allowed?(t), do: t)
  end

  def allowed?(%Tenant{} = t), do: QPBX.Core.plan_feature?(Repo.preload(t, :plan), "branding")
  def allowed?(%Reseller{}), do: true

  def change(%Tenant{} = t, attrs \\ %{}), do: Brand.look(t, attrs)

  @doc "Saves a company's name and support contacts; `{:error, :not_in_plan}` without `branding`."
  def update(%Tenant{} = t, attrs, actor) do
    if allowed?(t),
      do: t |> change(attrs) |> save("tenant.brand", actor),
      else: {:error, :not_in_plan}
  end

  @doc """
  Sets a reseller's or company's logo key (`theme` "light" or "dark"; nil removes it):
  `{:ok, owner, old_key}`; the caller removes the old file.
  """
  def put_logo(owner, theme, key, actor) when theme in ~w(light dark) do
    field = String.to_existing_atom("logo_" <> theme)
    action = if is_struct(owner, Reseller), do: "reseller.logo", else: "tenant.logo"

    if key == nil or allowed?(owner) do
      with {:ok, saved} <- owner |> Ecto.Changeset.change([{field, key}]) |> save(action, actor),
           do: {:ok, saved, Map.get(owner, field)}
    else
      {:error, :not_in_plan}
    end
  end

  @doc false
  def save(cs, action, actor) do
    Multi.new()
    |> Multi.update(:record, cs)
    |> Audit.add(actor, action, :record, Map.drop(cs.changes, [:smtp_password]))
    |> Audit.commit(:record)
  end

  defp merge(layers) do
    first = fn field -> Enum.find_value(layers, &Map.get(&1, field)) end
    {light, dark} = Enum.find_value(layers, {nil, nil}, &logos/1)
    name = first.(:product_name)

    %{
      name: name || @platform.name,
      own?: (name || light) != nil,
      support_email: first.(:support_email),
      support_url: first.(:support_url),
      light: light,
      dark: dark
    }
  end

  defp logos(o) do
    light = o.logo_light && %{owner: o.id, theme: "light", key: o.logo_light}
    dark = o.logo_dark && %{owner: o.id, theme: "dark", key: o.logo_dark}
    if light || dark, do: {light || dark, dark || light}
  end
end

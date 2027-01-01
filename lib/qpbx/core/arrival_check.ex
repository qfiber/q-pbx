defmodule QPBX.Core.ArrivalCheck do
  @moduledoc """
  A company that another cell handed over (`QPBX.Moves`), its rows just written here: its addresses and its own trunks reach beyond it, so
  they must be as the forms here would take them. In the transaction that wrote it.
  """
  import Ecto.Query
  alias QPBX.Core.{Addresses, Reseller, Tenant, Trunk, Trunks}
  alias QPBX.Repo

  @trunk ~w(name auth_mode username auth_username domain password codecs fax_mode ecm max_channels
            caller_id_mode default_caller_id enabled emergency_location from_account srtp)a
  @address ~w(host port transport priority weight)a

  @doc "`{:error, text}`: what of it is not."
  @spec run(String.t()) :: :ok | {:error, String.t()}
  def run(id) do
    tenant = Repo.get!(Tenant, id)
    trunks = Repo.all(from t in Trunk, where: t.tenant_id == ^id, preload: :addresses)

    cond do
      not address?(tenant) -> {:error, "tenants.sip_domain"}
      not own_domain?(tenant) -> {:error, "tenants.custom_domain"}
      not Enum.all?(trunks, &trunk?/1) -> {:error, "trunks"}
      Enum.any?(trunks, &taken?/1) -> {:error, "trunk_addresses.host"}
      true -> :ok
    end
  end

  defp address?(%{slug: slug, sip_domain: domain} = tenant) do
    %Tenant{} |> Ecto.Changeset.change(slug: slug) |> Tenant.validate_slug(Reseller) |> ok?() and
      String.starts_with?(domain, slug <> ".") and Addresses.free_for?(domain, tenant.id)
  end

  defp own_domain?(%{custom_domain: nil}), do: true

  defp own_domain?(%{custom_domain: domain, id: id}),
    do:
      Addresses.free_for?(domain, id) and
        not String.ends_with?(domain, "." <> QPBX.Core.sip_base_domain())

  defp trunk?(%{addresses: addresses} = trunk) do
    attrs =
      trunk
      |> Map.take(@trunk)
      |> Map.put(:addresses, Enum.map(addresses, &Map.take(&1, @address)))

    %Trunk{tenant_id: trunk.tenant_id, addresses: []} |> Trunk.changeset(attrs) |> ok?()
  end

  defp taken?(%{auth_mode: "ip", id: id, addresses: addresses}),
    do: Trunks.address_taken?(Enum.map(addresses, & &1.host), id)

  defp taken?(_), do: false

  defp ok?(changeset), do: changeset.valid?
end

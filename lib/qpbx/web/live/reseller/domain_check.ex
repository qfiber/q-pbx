defmodule QPBX.Web.Reseller.DomainCheck do
  @moduledoc """
  Where a reseller's portal domain points, for the wizard: at the portal's addresses (and its
  certificate issued, by the per-host certificate timer), elsewhere, or nowhere yet.
  """
  alias QPBX.Web.Health.TenantCertificate

  @timeout 3_000

  @spec state(String.t()) :: :issued | :here | :none | {:elsewhere, [String.t()]}
  def state(domain) do
    portal = URI.parse(Application.fetch_env!(:qpbx, :portal_url)).host

    case addresses(domain) do
      [] -> :none
      found -> if found -- addresses(portal) == [], do: here(domain), else: {:elsewhere, found}
    end
  end

  defp here(domain), do: if(TenantCertificate.state(domain) == :issued, do: :issued, else: :here)

  defp addresses(name) do
    name
    |> String.to_charlist()
    |> :inet_res.lookup(:in, :a, timeout: @timeout)
    |> Enum.map(&(&1 |> :inet.ntoa() |> to_string()))
    |> Enum.sort()
  end
end

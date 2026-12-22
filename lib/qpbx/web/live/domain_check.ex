defmodule QPBX.Web.DomainCheck do
  @moduledoc """
  Where a company's or reseller's own domain points, for its page: at the portal's or this server's
  addresses, as the certificate timer takes them (and whether its certificate is issued), elsewhere,
  or nowhere yet.
  """
  alias QPBX.Web.Health.TenantCertificate

  @timeout 3_000

  @spec state(String.t()) :: :issued | :here | :none | {:elsewhere, [String.t()]}
  def state(domain) do
    portal = URI.parse(Application.fetch_env!(:qpbx, :portal_url)).host

    case addresses(domain) do
      [] ->
        :none

      found ->
        if found -- (addresses(portal) ++ QPBX.Edge.service_ips()) == [],
          do: here(domain),
          else: {:elsewhere, found}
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

defmodule QPBX.Web.DomainCheck do
  @moduledoc """
  Where a company's or reseller's own domain points, for its page: at the portal's or this server's
  addresses, as the certificate timer takes them (and whether its certificate is issued), elsewhere,
  or nowhere yet.
  """
  alias QPBX.Core.TenantCertificate

  @spec state(String.t()) :: :issued | :here | :none | {:elsewhere, [String.t()]}
  def state(domain) do
    case QPBX.Edge.leads_here(domain) do
      {_, []} -> :none
      {true, _} -> here(domain)
      {false, found} -> {:elsewhere, found}
    end
  end

  defp here(domain), do: if(TenantCertificate.state(domain) == :issued, do: :issued, else: :here)
end

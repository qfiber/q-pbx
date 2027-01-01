defmodule QPBX.Web.Origin do
  @moduledoc """
  The portal's live socket accepts pages from the portal, from every address under the
  platform's base domain (companies' and resellers' default addresses), from their own
  domains and from that of a company which came from another cell (`config/runtime.exs`, `check_origin`). Other sites stay refused.
  """

  @spec allowed?(URI.t()) :: boolean()
  def allowed?(%URI{host: host}) when is_binary(host) do
    base = QPBX.Core.sip_base_domain()
    portal = URI.parse(Application.fetch_env!(:qpbx, :portal_url)).host

    host == portal or String.ends_with?(host, "." <> base) or QPBX.Core.address_owner(host) != nil
  end

  def allowed?(_uri), do: false
end

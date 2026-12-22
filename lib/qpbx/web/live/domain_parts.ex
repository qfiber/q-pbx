defmodule QPBX.Web.DomainParts do
  @moduledoc "What an own domain needs in DNS and where it points now (a company's page, a reseller's wizard)."
  use QPBX.Web, :html

  attr :domain, :string, required: true
  attr :target, :string, required: true, doc: "the default address the CNAME names"
  attr :dns, :any, default: nil, doc: "`QPBX.Web.DomainCheck.state/1`, once asked for"

  def dns_help(assigns) do
    ~H"""
    <div class="text-sm space-y-2" id="dns-help">
      <p>
        {gettext("At your DNS provider, add a CNAME record for %{domain} pointing to %{target}.",
          domain: @domain,
          target: @target
        )}
      </p>
      <p>{gettext("Once it points here, the certificate follows within minutes.")}</p>
      <.button type="button" phx-click="check_dns" id="check-dns" class="btn btn-sm">
        {gettext("Check now")}
      </.button>
      <p :if={@dns} id="dns-state">{dns_text(@dns)}</p>
    </div>
    """
  end

  defp dns_text(:here), do: gettext("It points here.")
  defp dns_text(:issued), do: gettext("It points here and its certificate is issued.")
  defp dns_text(:none), do: gettext("No DNS record yet.")

  defp dns_text({:elsewhere, ips}),
    do: gettext("It points elsewhere: %{ips}.", ips: Enum.join(ips, ", "))
end

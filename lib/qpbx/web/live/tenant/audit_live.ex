defmodule QPBX.Web.Tenant.AuditLive do
  @moduledoc "Tenant admin: the company's own audit log (latest 200)."
  use QPBX.Web, :live_view
  import QPBX.Web.AuditTable
  alias QPBX.Core

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    entries = Core.list_my_audit_logs(scope)

    {:ok,
     assign(socket,
       page_title: gettext("Audit log"),
       entries: entries,
       # Only the company's own users are named; platform admins show as such.
       emails:
         entries
         |> Enum.map(& &1.actor_id)
         |> Core.account_emails(scope.tenant_id)
         |> Map.merge(providers(entries))
     )}
  end

  # A reseller's admins show as the reseller.
  defp providers(entries) do
    by_reseller = Enum.filter(entries, &(&1.actor_type == "reseller_admin"))
    names = Core.reseller_names(Enum.uniq(for e <- by_reseller, e.reseller_id, do: e.reseller_id))

    for e <- by_reseller,
        do:
          {e.actor_id,
           gettext("%{name} (your provider)", name: names[e.reseller_id] || gettext("Reseller"))},
        into: %{}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Audit log")}
        <:subtitle>
          {gettext("Every change to your organization's settings, newest first.")}
        </:subtitle>
      </.header>
      <.audit_table
        id="audit"
        entries={@entries}
        emails={@emails}
        timezone={@current_account.tenant.timezone}
      />
    </Layouts.app>
    """
  end
end

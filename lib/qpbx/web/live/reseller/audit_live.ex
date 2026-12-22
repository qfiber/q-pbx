defmodule QPBX.Web.Reseller.AuditLive do
  @moduledoc "Reseller admin: the audit log of the reseller and its organizations (latest 300)."
  use QPBX.Web, :live_view
  import QPBX.Web.AuditTable
  alias QPBX.Core

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    entries = Core.list_reseller_audit_logs(scope)

    {:ok,
     assign(socket,
       page_title: gettext("Audit log"),
       entries: entries,
       emails: Core.reseller_account_emails(scope, Enum.map(entries, & &1.actor_id)),
       tenants: Map.new(Core.list_reseller_tenants(scope), &{&1.id, &1.name})
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Audit log")}
        <:subtitle>
          {gettext("Every change to your brand and your organizations, newest first.")}
        </:subtitle>
      </.header>
      <.audit_table id="audit" entries={@entries} emails={@emails} tenants={@tenants} />
    </Layouts.app>
    """
  end
end

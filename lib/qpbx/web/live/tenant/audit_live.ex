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
       # Only the company's own users are named.
       emails:
         entries
         |> Enum.map(& &1.actor_id)
         |> Core.account_emails(scope.tenant_id)
         |> Map.merge(providers(entries))
     )}
  end

  # The platform's and the reseller's admins show as that, not by name.
  defp providers(entries) do
    for %{actor_type: type} = e <- entries,
        type in ~w(platform_admin reseller_admin),
        into: %{} do
      name = e.actor_label || gettext("Reseller")

      {e.actor_id,
       if(type == "platform_admin",
         do: gettext("Platform admin"),
         else: gettext("%{name} (your provider)", name: name)
       )}
    end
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

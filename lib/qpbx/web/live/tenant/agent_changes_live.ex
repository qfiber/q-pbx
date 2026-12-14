defmodule QPBX.Web.Tenant.AgentChangesLive do
  @moduledoc """
  Tenant admin: changes AI agents asked for through the MCP server that wait for a person
  (`/app/agent-changes`, #66): approve (the change runs as the agent's key, naming the admin)
  or reject; kept up to date from agent change events. The switch that makes every agent
  change wait. Deliberately not in the API: a key never approves an agent's change.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.AgentChange
  alias QPBX.Events.AgentChangeEvent
  alias QPBX.Web.Mcp.Writes

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: QPBX.Events.subscribe(AgentChangeEvent)
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(
       page_title: gettext("Agent changes"),
       always: Core.agent_changes_approval?(scope),
       from: from(socket)
     )
     |> load()}
  end

  # Where an approved change's request comes from: this page's address.
  defp from(socket) do
    uri = socket.host_uri

    %{
      remote_ip: {127, 0, 0, 1},
      host: uri.host,
      scheme: String.to_existing_atom(uri.scheme || "https"),
      port: uri.port
    }
  end

  defp load(socket),
    do: assign(socket, changes: Core.list_agent_changes(socket.assigns.current_scope))

  @impl true
  def handle_info({:event, %AgentChangeEvent{tenant_id: tid}}, socket) do
    if tid == socket.assigns.current_scope.tenant_id,
      do: {:noreply, load(socket)},
      else: {:noreply, socket}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  @impl true
  def handle_event("approve", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: admin, from: from} = socket.assigns
    run = &Writes.apply_change(&1, from, admin.name)

    case Core.approve_agent_change(scope, id, admin, run) do
      {:ok, %{state: "applied"}} ->
        {:noreply, socket |> put_flash(:info, gettext("Approved and applied.")) |> load()}

      {:ok, %{result: result}} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           gettext("Approved, but the change was refused: %{why}", why: result["message"])
         )
         |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, gone(reason)) |> load()}
    end
  end

  def handle_event("reject", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: admin} = socket.assigns

    case Core.reject_agent_change(scope, id, admin) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, gettext("Rejected.")) |> load()}
      {:error, reason} -> {:noreply, socket |> put_flash(:error, gone(reason)) |> load()}
    end
  end

  def handle_event("set_always", params, socket) do
    %{current_scope: scope, current_account: admin} = socket.assigns
    on = params["always"] == "true"
    {:ok, on} = Core.set_agent_changes_approval(scope, on, admin)
    {:noreply, socket |> assign(always: on) |> put_flash(:info, gettext("Saved."))}
  end

  defp gone(:decided), do: gettext("Someone already decided this change.")
  defp gone(:expired), do: gettext("This change expired.")
  defp gone(_), do: gettext("No such change.")

  defp state_label(%AgentChange{} = c) do
    case AgentChange.state(c) do
      "pending" -> {:warm, gettext("Waiting")}
      "applied" -> {:ok, gettext("Applied")}
      "failed" -> {:danger, gettext("Refused")}
      "rejected" -> {:plain, gettext("Rejected")}
      "expired" -> {:plain, gettext("Expired")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Agent changes")}
        <:subtitle>
          {gettext(
            "AI agents connected with an API key that may write change everyday settings at once. Changes to who may call where, how incoming calls are screened and what is recorded wait here for an admin. Approved, a change runs as the agent's key and the audit log names you."
          )}
        </:subtitle>
      </.header>

      <.form for={%{}} id="always-form" phx-change="set_always">
        <.section title={gettext("Approval")} icon="hero-shield-check">
          <input type="hidden" name="always" value="false" />
          <label class="flex items-center gap-2">
            <input
              type="checkbox"
              id="always"
              name="always"
              value="true"
              checked={@always}
              class="checkbox checkbox-sm"
            />
            {gettext("Every change an agent asks for waits for approval")}
          </label>
        </.section>
      </.form>

      <.live_component
        module={PagedTable}
        id="agent-changes"
        rows={@changes}
        empty={gettext("No changes from agents yet.")}
      >
        <:col :let={c} label={gettext("Asked")}>
          <span dir="ltr">
            {local_time(c.inserted_at, @current_account.tenant.timezone, "%d/%m %H:%M")}
          </span>
        </:col>
        <:col :let={c} label={gettext("Key")}>{c.api_key_name}</:col>
        <:col :let={c} label={gettext("Change")}>
          <pre class="text-xs whitespace-pre-wrap break-all" dir="ltr">{c.summary}</pre>
        </:col>
        <:col :let={c} label={gettext("State")}>
          <.chip tone={elem(state_label(c), 0)}>{elem(state_label(c), 1)}</.chip>
          <span :if={c.decided_by_name} class="block text-sm text-muted">{c.decided_by_name}</span>
        </:col>
        <:action :let={c}>
          <div :if={AgentChange.state(c) == "pending"} class="flex gap-2">
            <.button
              id={"approve-#{c.id}"}
              phx-click="approve"
              phx-value-id={c.id}
              data-confirm={gettext("Apply this change now?")}
              class="btn btn-sm btn-primary"
            >
              {gettext("Approve")}
            </.button>
            <.button
              id={"reject-#{c.id}"}
              phx-click="reject"
              phx-value-id={c.id}
              class="btn btn-sm btn-ghost"
            >
              {gettext("Reject")}
            </.button>
          </div>
        </:action>
      </.live_component>
    </Layouts.app>
    """
  end
end

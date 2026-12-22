defmodule QPBX.Web.Tenant.CrmLive do
  @moduledoc """
  Tenant admin: the company's HubSpot connection (`/app/crm`): the service key (write-only,
  checked with HubSpot when saved), on or off, a test, removing it, and the latest calls logged
  with their result. Needs the plan's `crm` feature; without it the page says so and the form
  is off.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Integrations

  @provider "hubspot"

  @impl true
  def mount(_params, _session, socket) do
    tid = socket.assigns.current_scope.tenant_id

    {:ok,
     socket
     |> assign(
       page_title: gettext("HubSpot"),
       in_plan: Core.plan_feature?(Core.get_tenant(tid), "crm"),
       test: nil
     )
     |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope
    conn = Integrations.get_crm(scope, @provider)

    assign(socket,
      conn: conn,
      calls: if(conn, do: Integrations.crm_calls(scope, conn, 20), else: []),
      form: to_form(Integrations.change_crm(conn || %Integrations.Crm.Connection{}), as: :crm)
    )
  end

  @impl true
  def handle_event("save", %{"crm" => p}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Integrations.put_crm(scope, @provider, p, actor) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> assign(test: nil) |> load()}

      {:error, :not_in_plan} ->
        {:noreply, put_flash(socket, :error, gettext("Your plan does not include this."))}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :update), as: :crm))}
    end
  end

  def handle_event("test", _, socket),
    do:
      {:noreply,
       assign(socket, test: Integrations.test_crm(socket.assigns.current_scope, @provider))}

  def handle_event("remove", _, socket) do
    %{current_scope: scope, current_account: actor, conn: conn} = socket.assigns
    {:ok, _} = Integrations.delete_crm(scope, conn, actor)
    {:noreply, socket |> put_flash(:info, gettext("Removed.")) |> assign(test: nil) |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("HubSpot")}
        <:subtitle>
          {gettext(
            "Every outside call is logged in HubSpot on the caller's contact, with a link to the call's page here. A number HubSpot does not know is logged without a contact."
          )}
        </:subtitle>
      </.header>

      <p
        :if={!@in_plan}
        id="crm-not-in-plan"
        class="rounded-[10px] bg-warm-pale text-warm-ink p-3 text-sm mb-4"
      >
        {gettext("Your plan does not include CRM links: ask your provider.")}
      </p>

      <.form for={@form} id="crm-form" phx-submit="save">
        <.section
          title={gettext("Connection")}
          icon="hero-link"
          hint={
            gettext(
              "In HubSpot: Settings, Integrations, Service Keys. Make a key that may read and write contacts and calls, and paste it here."
            )
          }
        >
          <p class="text-sm mb-2" id="crm-state">
            <%= cond do %>
              <% is_nil(@conn) -> %>
                {gettext("Not connected.")}
              <% @conn.paused_at -> %>
                <span class="text-error">
                  <.icon name="hero-pause-circle" class="size-4" />
                  {gettext("Paused: %{reason}. Save the key again to resume.",
                    reason: @conn.last_error
                  )}
                </span>
              <% !@conn.enabled -> %>
                {gettext("Off: calls are not logged.")}
              <% true -> %>
                <.icon name="hero-check-circle" class="size-4 text-success" />
                {gettext("Connected: outside calls are logged.")}
            <% end %>
          </p>
          <fieldset disabled={!@in_plan}>
            <.input
              field={@form[:token]}
              type="password"
              value=""
              label={
                if @conn,
                  do: gettext("Service key (saved; type to replace)"),
                  else: gettext("Service key")
              }
              autocomplete="off"
              dir="ltr"
            />
            <.input field={@form[:enabled]} type="checkbox" label={gettext("Log calls")} />
          </fieldset>
        </.section>
        <.form_actions :if={@in_plan}>
          <.button variant="primary" id="save-crm" phx-disable-with={gettext("Checking...")}>
            {gettext("Save")}
          </.button>
          <.button
            :if={@conn}
            type="button"
            phx-click="test"
            id="test-crm"
            class="btn btn-ghost"
            phx-disable-with={gettext("Checking...")}
          >
            {gettext("Test the key")}
          </.button>
          <.button
            :if={@conn}
            type="button"
            phx-click="remove"
            id="remove-crm"
            class="btn btn-ghost text-error"
            data-confirm={gettext("Remove it? Calls are no longer logged in HubSpot.")}
          >
            {gettext("Remove")}
          </.button>
        </.form_actions>
        <p :if={@test == :ok} id="test-ok" class="mt-4 text-sm text-success">
          <.icon name="hero-check-circle" class="size-4" />
          {gettext("HubSpot accepted the key.")}
        </p>
        <p :if={match?({:error, _}, @test)} id="test-error" class="mt-4 text-sm text-error">
          <.icon name="hero-exclamation-triangle" class="size-4" />
          {gettext("Refused: %{reason}", reason: elem(@test, 1))}
        </p>
      </.form>

      <.section :if={@conn} title={gettext("Latest calls")} icon="hero-phone">
        <.table id="crm-calls" rows={@calls}>
          <:col :let={c} label={gettext("Time")}>{local_time(c.inserted_at, nil)}</:col>
          <:col :let={c} label={gettext("Number")}><span dir="ltr">{c.call["number"]}</span></:col>
          <:col :let={c} label={gettext("Logged")}>
            <.chip tone={status_tone(c.status)}>{status_label(c.status)}</.chip>
          </:col>
          <:col :let={c} label={gettext("Contact")}>
            {if c.contact_id,
              do: gettext("Found"),
              else: if(c.status == "logged", do: gettext("None"))}
          </:col>
          <:col :let={c} label={gettext("Error")}><span class="text-sm">{c.error}</span></:col>
        </.table>
      </.section>
    </Layouts.app>
    """
  end

  defp status_tone("logged"), do: :ok
  defp status_tone("failed"), do: :danger
  defp status_tone(_), do: :plain

  defp status_label("logged"), do: gettext("Logged")
  defp status_label("failed"), do: gettext("Failed")
  defp status_label("skipped"), do: gettext("Skipped")
  defp status_label(_), do: gettext("Waiting")
end

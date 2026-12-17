defmodule QPBX.Web.Platform.FraudLive do
  @moduledoc """
  Platform admin: velocity rules (spikes of risky calls, quiet hours) and the tenants whose
  risky calls they blocked, which can be lifted. Limits per plan (classes,
  concurrent calls, minutes) are on the plans page.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, socket |> assign(page_title: gettext("Fraud protection")) |> load()}

  defp load(socket) do
    s = Telephony.fraud_settings()
    names = Map.new(Core.list_tenants(), &{&1.id, &1.name})

    assign(socket,
      settings: s,
      form: to_form(Telephony.change_fraud_settings(s)),
      blocks: Telephony.list_fraud_blocks(),
      names: names
    )
  end

  @impl true
  def handle_event("save", %{"settings" => params}, socket) do
    case Telephony.update_fraud_settings(params, socket.assigns.current_account) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> load()}
      {:error, cs} -> {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :update)))}
    end
  end

  def handle_event("lift", %{"id" => id}, socket) do
    :ok = Telephony.lift_fraud_block(id, socket.assigns.current_account)
    {:noreply, socket |> put_flash(:info, gettext("Block lifted.")) |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Fraud protection")}
        <:subtitle>
          {gettext(
            "Rules for calls to the kinds of numbers marked for fraud protection (on the Numbering page). A rule raises an alert, and can block the organization's calls to them. Emergency calls are never blocked."
          )}
        </:subtitle>
      </.header>

      <.form for={@form} id="fraud-form" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section title={gettext("Spikes")} icon="hero-arrow-trending-up">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                field={@form[:international_spike_calls]}
                type="number"
                min="1"
                label={gettext("Calls to marked kinds that count as a spike")}
              />
              <.input
                field={@form[:spike_minutes]}
                type="number"
                min="1"
                max="120"
                label={gettext("Within (minutes)")}
              />
              <.input
                field={@form[:block_hours]}
                type="number"
                min="1"
                label={gettext("Block length (hours)")}
              />
            </div>
            <.input
              field={@form[:block_on_spike]}
              type="checkbox"
              label={gettext("Block on a spike")}
            />
          </.section>
          <.section title={gettext("Quiet hours")} icon="hero-moon">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                field={@form[:quiet_start_hour]}
                type="number"
                min="0"
                max="23"
                label={gettext("Quiet hours start (organization's time zone, 0-23)")}
              />
              <.input
                field={@form[:quiet_end_hour]}
                type="number"
                min="0"
                max="23"
                label={gettext("Quiet hours end (0-23)")}
              />
            </div>
            <.input
              field={@form[:block_in_quiet_hours]}
              type="checkbox"
              label={gettext("Block calls to marked kinds in quiet hours")}
            />
          </.section>
        </div>
        <.form_actions><.button variant="primary">{gettext("Save")}</.button></.form_actions>
      </.form>

      <.section title={gettext("Blocked organizations")} icon="hero-shield-exclamation">
        <.live_component
          module={PagedTable}
          id="fraud-blocks"
          rows={@blocks}
          empty={gettext("No organization is blocked.")}
        >
          <:col :let={b} label={gettext("Organization")}>
            <span class="font-medium">{@names[b.tenant_id] || b.tenant_id}</span>
          </:col>
          <:col :let={b} label={gettext("Reason")}>
            <.chip tone={:danger}>{rule_label(b.reason)}</.chip>
          </:col>
          <:col :let={b} label={gettext("Until")}>
            <span class="text-muted">{local_time(b.until, nil, :seconds)}</span>
          </:col>
          <:action :let={b}>
            <.link
              phx-click="lift"
              phx-value-id={b.id}
              id={"lift-#{b.id}"}
              class="btn btn-ghost btn-xs"
              data-confirm={
                gettext("Lift the block of %{tenant}?", tenant: @names[b.tenant_id] || "")
              }
            >
              <.icon name="hero-lock-open" class="size-4" /> {gettext("Lift")}
            </.link>
          </:action>
        </.live_component>
      </.section>
    </Layouts.app>
    """
  end

  defp rule_label("international_spike"), do: gettext("Spike of costly calls")
  defp rule_label("quiet_hours"), do: gettext("Quiet hours")
  defp rule_label(other), do: other
end

defmodule QPBX.Web.Tenant.NumberFormatLive do
  @moduledoc "Tenant admin: how the tenant's people dial and see numbers."
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.NumberRuleFields

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, socket |> assign(page_title: gettext("Number format")) |> load()}

  defp load(socket) do
    rule = Core.number_rule(socket.assigns.current_scope)

    assign(socket,
      rule: rule,
      own?: rule.tenant_id != nil,
      form: NumberRuleFields.to_form(Core.change_number_rule(rule))
    )
  end

  @impl true
  def handle_event("pick_country", params, socket) do
    rule = Core.number_rule(socket.assigns.current_scope)
    {:noreply, assign(socket, form: NumberRuleFields.picked(rule, params))}
  end

  def handle_event("save", %{"rule" => params}, socket) do
    case Core.put_number_rule(
           socket.assigns.current_scope,
           NumberRuleFields.params(params),
           socket.assigns.current_account
         ) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, form: NumberRuleFields.to_form(Map.put(cs, :action, :update)))}
    end
  end

  def handle_event("reset", _, socket) do
    {:ok, _} =
      Core.reset_number_rule(socket.assigns.current_scope, socket.assigns.current_account)

    {:noreply, socket |> put_flash(:info, gettext("Back to the platform's default.")) |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Number format")}
        <:subtitle>
          {if @own?,
            do: gettext("Your own settings."),
            else: gettext("The platform's default. Saving makes your own copy.")}
        </:subtitle>
      </.header>
      <.form for={@form} id="number-format-form" phx-submit="save">
        <.section
          title={gettext("How your numbers are written")}
          icon="hero-hashtag"
          hint={gettext("Used to read numbers typed the local way, like 020 7946 0123.")}
        >
          <NumberRuleFields.fields form={@form} special={false} />
        </.section>
        <.form_actions>
          <.button variant="primary">{gettext("Save")}</.button>
          <.button
            :if={@own?}
            type="button"
            phx-click="reset"
            id="reset-format"
            class="btn btn-ghost"
            data-confirm={gettext("Go back to the platform's default?")}
          >
            {gettext("Use the platform default")}
          </.button>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end
end

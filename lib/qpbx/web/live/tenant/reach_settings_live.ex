defmodule QPBX.Web.Tenant.ReachSettingsLive do
  @moduledoc """
  Tenant admin: the rules the company's Reach calls obey (`/app/reach/settings`, #44): calling
  hours, how often one number is called, how fast, retries and the defaults. Saving needs the
  plan's `reach` feature; without it the page says so and the form is off.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Reach}
  alias QPBX.Reach.Settings
  alias QPBX.Web.{HoursFields, ReachParts}

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(
       page_title: gettext("Calling rules"),
       in_plan: Reach.plan?(scope.tenant_id),
       numbers: scope |> Core.list_dids() |> Enum.map(& &1.number) |> Enum.sort(),
       time_zone: Core.my_tenant(scope).timezone
     )
     |> load()}
  end

  defp load(socket) do
    settings = Reach.settings(socket.assigns.current_scope)
    assign(socket, settings: settings, form: to_reach_form(Reach.change_settings(settings)))
  end

  defp to_reach_form(cs), do: to_form(cs, as: :reach)

  @impl true
  def handle_event("validate", %{"reach" => params}, socket) do
    cs = Reach.change_settings(socket.assigns.settings, clean(params))
    {:noreply, assign(socket, form: to_reach_form(Map.put(cs, :action, :validate)))}
  end

  def handle_event("save", %{"reach" => params}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Reach.put_settings(scope, clean(params), actor) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> load()}

      {:error, :no_reach} ->
        {:noreply, put_flash(socket, :error, gettext("Your plan does not include this."))}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_reach_form(Map.put(cs, :action, :validate)))}
    end
  end

  # Checkboxes send an empty value for none.
  defp clean(params) do
    params
    |> HoursFields.params()
    |> Map.update("retry_outcomes", [], &Enum.reject(&1, fn o -> o == "" end))
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, outcomes: Settings.retry_outcomes())

    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Calling rules")}
        <:subtitle>{gettext("Every Reach call follows these rules.")}</:subtitle>
        <:actions>
          <.link navigate={~p"/app/reach"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("Reach")}
          </.link>
        </:actions>
      </.header>

      <p
        :if={!@in_plan}
        id="reach-not-in-plan"
        class="rounded-[10px] bg-warm-pale text-warm-ink p-3 text-sm mb-4"
      >
        {gettext("Your plan does not include Reach: ask your provider.")}
      </p>

      <.form for={@form} id="reach-form" phx-change="validate" phx-submit="save">
        <fieldset disabled={!@in_plan} class="divide-y divide-base-300">
          <.section
            title={gettext("Calling hours")}
            icon="hero-calendar"
            hint={
              gettext(
                "On the clock of the person called. No hours: calls go at any time. A time past midnight ends the next day."
              )
            }
          >
            <HoursFields.fields form={@form} />
            <div class="grid sm:grid-cols-2 gap-x-4 mt-4">
              <.input
                field={@form[:time_zone]}
                label={gettext("Time zone of the people you call")}
                placeholder={@time_zone}
                dir="ltr"
              />
              <.input
                field={@form[:use_holidays]}
                type="checkbox"
                label={gettext("No calls on your holidays")}
              />
              <.input
                field={@form[:outside_hours]}
                type="select"
                label={gettext("A call asked for outside these hours")}
                options={[
                  {gettext("Waits until they open"), "wait"},
                  {gettext("Is refused"), "refuse"}
                ]}
              />
              <.range_input
                field={@form[:max_wait_hours]}
                range={Settings.range(:max_wait_hours)}
                label={gettext("Longest a call may wait to be placed (hours)")}
              />
            </div>
          </.section>

          <.section
            title={gettext("How often and how fast")}
            icon="hero-adjustments-horizontal"
            hint={gettext("Calls over the pace wait their turn; your plan's lines are never passed.")}
          >
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.range_input
                field={@form[:calls_per_number]}
                range={Settings.range(:calls_per_number)}
                label={gettext("Most calls to one number (empty: no limit)")}
              />
              <.range_input
                field={@form[:per_number_hours]}
                range={Settings.range(:per_number_hours)}
                label={gettext("Within (hours)")}
              />
              <.range_input
                field={@form[:at_once]}
                range={Settings.range(:at_once)}
                label={gettext("Calls at the same time")}
              />
              <.range_input
                field={@form[:per_minute]}
                range={Settings.range(:per_minute)}
                label={gettext("Calls started per minute")}
              />
            </div>
          </.section>

          <.section title={gettext("Trying again")} icon="hero-arrow-path">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.range_input
                field={@form[:retries]}
                range={Settings.range(:retries)}
                label={gettext("More tries (0: none)")}
              />
              <.range_input
                field={@form[:retry_minutes]}
                range={Settings.range(:retry_minutes)}
                label={gettext("Minutes between tries")}
              />
            </div>
            <fieldset class="fieldset">
              <legend class="fieldset-legend">{gettext("After")}</legend>
              <input type="hidden" name="reach[retry_outcomes][]" value="" />
              <div class="flex flex-wrap gap-4">
                <label :for={o <- @outcomes} class="label cursor-pointer gap-2">
                  <input
                    type="checkbox"
                    name="reach[retry_outcomes][]"
                    value={o}
                    checked={o in (@form[:retry_outcomes].value || [])}
                    class="checkbox checkbox-sm"
                  />
                  {ReachParts.outcome_label(o)}
                </label>
              </div>
            </fieldset>
          </.section>

          <.section
            title={gettext("When a call does not say")}
            icon="hero-phone-arrow-up-right"
            hint={gettext("Your software can choose both for each call.")}
          >
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.range_input
                field={@form[:ring_seconds]}
                range={Settings.range(:ring_seconds)}
                label={gettext("Ring for (seconds)")}
              />
              <.input
                field={@form[:from_number]}
                type="select"
                label={gettext("Number shown")}
                prompt={gettext("Your first number")}
                options={@numbers}
              />
            </div>
          </.section>

          <.section
            title={gettext("Test calls")}
            icon="hero-beaker"
            hint={
              gettext(
                "A test call skips the calling hours, so it rings only your extensions and this number."
              )
            }
          >
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                field={@form[:test_number]}
                type="tel"
                label={gettext("Outside number for test calls (empty: none)")}
                dir="ltr"
              />
            </div>
          </.section>
        </fieldset>
        <.form_actions :if={@in_plan}>
          <.button variant="primary">{gettext("Save")}</.button>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end
end

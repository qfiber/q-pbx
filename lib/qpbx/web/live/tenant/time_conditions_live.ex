defmodule QPBX.Web.Tenant.TimeConditionsLive do
  @moduledoc """
  Tenant admin: time conditions. The list (`/app/time-conditions`) shows each one open or
  closed now with its "closed now" switch; a new one and one to edit on their own pages: open
  hours, holidays on or off, the code phones dial, where calls go when open and when closed.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.DestinationFields

  @days [{1, "Mon"}, {2, "Tue"}, {3, "Wed"}, {4, "Thu"}, {5, "Fri"}, {6, "Sat"}, {7, "Sun"}]

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope

    {:ok,
     socket
     |> assign(
       extensions: Core.list_extensions(scope),
       ring_groups: Core.list_ring_groups(scope),
       ivrs: Core.list_ivrs(scope),
       fax_boxes: Core.list_fax_boxes(scope),
       timezone: Core.my_tenant(scope).timezone,
       saved_id: nil
     )
     |> load()}
  end

  defp load(socket) do
    scope = socket.assigns.current_scope

    assign(socket,
      conditions: Core.list_time_conditions(scope),
      holidays: Core.list_holidays(scope)
    )
  end

  @impl true
  def handle_params(params, _uri, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, _),
    do: assign(socket, page_title: gettext("Time conditions"), tc: nil)

  defp apply_action(socket, :new, _) do
    tc = %Core.TimeCondition{
      tenant_id: socket.assigns.current_scope.tenant_id,
      rules: [%Core.TimeCondition.Rule{days: [7, 1, 2, 3, 4], from: "09:00", to: "17:00"}]
    }

    editing(socket, tc, gettext("New time condition"))
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        tc = Core.get_time_condition!(socket.assigns.current_scope, id)
        editing(socket, tc, tc.name)

      :error ->
        push_navigate(socket, to: ~p"/app/time-conditions")
    end
  end

  defp editing(socket, tc, title),
    do:
      assign(socket,
        page_title: title,
        tc: tc,
        form: to_form(Core.change_time_condition(tc))
      )

  @impl true
  def handle_event("validate", %{"time_condition" => params}, socket) do
    cs =
      socket.assigns.tc
      |> Core.change_time_condition(clean(params, socket))
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, form: to_form(cs))}
  end

  def handle_event("save", %{"time_condition" => params}, socket) do
    %{current_scope: scope, current_account: actor, tc: tc} = socket.assigns
    params = clean(params, socket)

    result =
      if tc.id,
        do: Core.update_time_condition(scope, tc, params, actor),
        else: Core.create_time_condition(scope, params, actor)

    case result do
      {:ok, saved} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{name} saved.", name: saved.name))
         |> load()
         |> assign(saved_id: saved.id)
         |> push_patch(to: ~p"/app/time-conditions")}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
    end
  end

  def handle_event("override", %{"id" => id, "to" => to}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    tc = Core.get_time_condition!(scope, id)
    {:ok, _} = Core.set_time_condition_override(scope, tc, if(to == "", do: nil, else: to), actor)
    {:noreply, load(socket)}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    tc = Core.get_time_condition!(scope, id)
    {:ok, _} = Core.delete_time_condition(scope, tc, actor)

    {:noreply,
     socket
     |> put_flash(:info, gettext("%{name} removed.", name: tc.name))
     |> load()
     |> push_patch(to: ~p"/app/time-conditions")}
  end

  # Day checkboxes send "" for none; outside numbers may be typed the local way.
  defp clean(params, socket) do
    rules =
      Map.new(params["rules"] || %{}, fn {k, r} ->
        {k, Map.update(r, "days", [], &Enum.reject(&1, fn d -> d == "" end))}
      end)

    params
    |> Map.put("rules", rules)
    |> QPBX.Web.NumberInput.normalize(socket.assigns.current_scope, [
      "open_number",
      "closed_number"
    ])
  end

  defp open_now?(tc, assigns),
    do: Core.time_condition_open?(tc, assigns.holidays, DateTime.utc_now(), assigns.timezone)

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      locale={@locale}
      current_account={@current_account}
      unread={assigns[:unread]}
      idle_timeout={@idle_timeout}
    >
      <.header>
        {gettext("Time conditions")}
        <:subtitle>
          {gettext("Open hours in %{zone}; holidays are on the holidays page.", zone: @timezone)}
        </:subtitle>
        <:actions>
          <.link navigate={~p"/app/holidays"} class="btn btn-ghost">
            <.icon name="hero-calendar-days" class="size-4" /> {gettext("Holidays")}
          </.link>
          <.link patch={~p"/app/time-conditions/new"} class="btn btn-primary" id="new-time-condition">
            <.icon name="hero-plus" class="size-4" /> {gettext("New time condition")}
          </.link>
        </:actions>
      </.header>
      <.live_component
        module={PagedTable}
        id="time-conditions"
        rows={@conditions}
        search={& &1.name}
        placeholder={gettext("Search time conditions")}
        empty={gettext("No time conditions yet.")}
        focus={@saved_id}
        row_click={&JS.patch(~p"/app/time-conditions/#{&1.id}")}
      >
        <:col :let={tc} label={gettext("Time condition")}>
          <span class="font-semibold">{tc.name}</span>
          <span :if={tc.code} class="text-base-content/60 text-sm ms-2" dir="ltr">*28{tc.code}</span>
        </:col>
        <:col :let={tc} label={gettext("Now")}>
          <.chip :if={open_now?(tc, assigns)} tone={:ok}>{gettext("Open")}</.chip>
          <.chip :if={!open_now?(tc, assigns)} tone={:warm}>{gettext("Closed")}</.chip>
          <span :if={tc.override} class="text-sm text-base-content/60 ms-1">
            {gettext("(set by hand)")}
          </span>
        </:col>
        <:action :let={tc}>
          <.link
            :if={is_nil(tc.override)}
            phx-click="override"
            phx-value-id={tc.id}
            phx-value-to="closed"
            id={"close-#{tc.id}"}
            class="btn btn-ghost btn-xs"
          >
            <.icon name="hero-lock-closed" class="size-4" /> {gettext("Close now")}
          </.link>
          <.link
            :if={tc.override}
            phx-click="override"
            phx-value-id={tc.id}
            phx-value-to=""
            id={"schedule-#{tc.id}"}
            class="btn btn-ghost btn-xs"
          >
            <.icon name="hero-clock" class="size-4" /> {gettext("Back to the schedule")}
          </.link>
          <.link
            phx-click="delete"
            phx-value-id={tc.id}
            id={"delete-#{tc.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove %{name}?", name: tc.name)}
          >
            <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
          </.link>
        </:action>
      </.live_component>
    </Layouts.app>
    """
  end

  def render(assigns) do
    assigns = assign(assigns, days: @days)

    ~H"""
    <Layouts.app
      flash={@flash}
      locale={@locale}
      current_account={@current_account}
      unread={assigns[:unread]}
      idle_timeout={@idle_timeout}
    >
      <.header>
        {@page_title}
        <:actions>
          <.link patch={~p"/app/time-conditions"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" />
            {gettext("All time conditions")}
          </.link>
        </:actions>
      </.header>

      <.form for={@form} id="time-condition-form" phx-change="validate" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section title={gettext("Time condition")} icon="hero-clock">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:name]} label={gettext("Name")} required />
              <.input
                field={@form[:code]}
                type="number"
                min="1"
                max="99"
                label={gettext("Code (phones dial *28 and the code to close now)")}
              />
              <.input
                field={@form[:override]}
                type="select"
                label={gettext("Right now")}
                options={[
                  {gettext("Follow the schedule"), ""},
                  {gettext("Closed (set by hand)"), "closed"},
                  {gettext("Open (set by hand)"), "open"}
                ]}
              />
              <.input
                field={@form[:use_holidays]}
                type="checkbox"
                label={gettext("Closed on holidays")}
              />
            </div>
          </.section>

          <.section
            title={gettext("Open hours")}
            icon="hero-calendar"
            hint={
              gettext("Outside these hours it is closed. A time past midnight ends the next day.")
            }
          >
            <p
              :for={msg <- Enum.map(@form[:rules].errors, &translate_error/1)}
              class="text-error text-sm"
            >
              {msg}
            </p>
            <.inputs_for :let={r} field={@form[:rules]}>
              <input type="hidden" name="time_condition[rules_sort][]" value={r.index} />
              <div class="flex flex-wrap gap-x-4 gap-y-2 items-end border-b border-base-200 pb-3 mb-3">
                <fieldset class="fieldset">
                  <legend class="fieldset-legend">{gettext("Days")}</legend>
                  <div class="flex flex-wrap gap-2">
                    <input type="hidden" name={r[:days].name <> "[]"} value="" />
                    <label :for={{n, label} <- @days} class="label cursor-pointer gap-1">
                      <input
                        type="checkbox"
                        name={r[:days].name <> "[]"}
                        value={n}
                        checked={n in day_values(r[:days].value)}
                        class="checkbox checkbox-sm"
                      />
                      {day_label(label)}
                    </label>
                  </div>
                  <p
                    :for={msg <- Enum.map(r[:days].errors, &translate_error/1)}
                    class="text-error text-sm"
                  >
                    {msg}
                  </p>
                </fieldset>
                <div class="w-28">
                  <.input field={r[:from]} type="time" label={gettext("From")} />
                </div>
                <div class="w-28"><.input field={r[:to]} type="time" label={gettext("To")} /></div>
                <label class="label cursor-pointer gap-2 mb-2">
                  <input
                    type="checkbox"
                    name="time_condition[rules_drop][]"
                    value={r.index}
                    class="checkbox checkbox-sm"
                  />
                  {gettext("Remove")}
                </label>
              </div>
            </.inputs_for>
            <input type="hidden" name="time_condition[rules_drop][]" />
            <button
              type="button"
              name="time_condition[rules_sort][]"
              value="new"
              phx-click={JS.dispatch("change")}
              class="btn btn-sm"
              id="add-rule"
            >
              <.icon name="hero-plus" class="size-4" /> {gettext("Add hours")}
            </button>
          </.section>

          <.section title={gettext("Where calls go")} icon="hero-arrow-uturn-right">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <div>
                <DestinationFields.fields
                  form={@form}
                  prefix="open"
                  label={gettext("When open")}
                  extensions={@extensions}
                  ring_groups={@ring_groups}
                  ivrs={@ivrs}
                  fax_boxes={@fax_boxes}
                />
              </div>
              <div>
                <DestinationFields.fields
                  form={@form}
                  prefix="closed"
                  label={gettext("When closed")}
                  extensions={@extensions}
                  ring_groups={@ring_groups}
                  ivrs={@ivrs}
                  fax_boxes={@fax_boxes}
                />
              </div>
            </div>
          </.section>
        </div>
        <.form_actions>
          <.button variant="primary">{gettext("Save")}</.button>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end

  defp day_values(v), do: Enum.map(v || [], &to_int/1)
  defp to_int(n) when is_integer(n), do: n
  defp to_int(""), do: nil
  defp to_int(s), do: String.to_integer(s)

  defp day_label("Mon"), do: gettext("Mon")
  defp day_label("Tue"), do: gettext("Tue")
  defp day_label("Wed"), do: gettext("Wed")
  defp day_label("Thu"), do: gettext("Thu")
  defp day_label("Fri"), do: gettext("Fri")
  defp day_label("Sat"), do: gettext("Sat")
  defp day_label("Sun"), do: gettext("Sun")
end

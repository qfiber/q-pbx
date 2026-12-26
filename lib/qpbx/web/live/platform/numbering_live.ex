defmodule QPBX.Web.Platform.NumberingLive do
  @moduledoc """
  Platform admin: the default number format, destination class prefixes (premium entries are
  the high-cost list) and emergency routes.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.NumberRuleFields

  # Emergency routes are not among them: they go out through this cell's own trunks.
  @directorys ~w(save_rule add_class delete_class save_kind delete_kind save_special delete_special)

  @impl true
  def mount(_params, _session, socket) do
    trunks = Core.list_trunks(socket.assigns.current_scope)

    {:ok,
     socket
     |> managed(@directorys)
     |> assign(page_title: gettext("Numbering"), trunks: trunks)
     |> reset_forms()
     |> load()}
  end

  defp load(socket) do
    rule = Core.number_rule(socket.assigns.current_scope)

    assign(socket,
      classes: Core.list_number_classes(),
      kinds: Core.list_destination_classes(),
      special: Core.list_special_numbers(),
      emergency: Core.list_emergency_routes(),
      warnings: QPBX.Web.EmergencyWarnings.list(),
      rule_form: NumberRuleFields.to_form(Core.change_number_rule(rule))
    )
  end

  defp reset_forms(socket),
    do:
      assign(socket,
        kind_form: kind_form(Core.change_destination_class()),
        special_form: to_form(Core.change_special_numbers(), as: :special),
        class_form: to_form(Core.change_number_class()),
        emergency_form: to_form(Core.change_emergency_route())
      )

  @impl true
  def handle_event("pick_country", params, socket) do
    rule = Core.number_rule(socket.assigns.current_scope)
    {:noreply, assign(socket, rule_form: NumberRuleFields.picked(rule, params))}
  end

  def handle_event("save_rule", %{"rule" => params}, socket) do
    case Core.put_number_rule(
           socket.assigns.current_scope,
           NumberRuleFields.params(params),
           socket.assigns.current_account
         ) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> load()}

      {:error, cs} ->
        {:noreply,
         assign(socket, rule_form: NumberRuleFields.to_form(Map.put(cs, :action, :update)))}
    end
  end

  def handle_event("add_class", %{"number_class" => params}, socket) do
    case Core.create_number_class(
           socket.assigns.current_scope,
           params,
           socket.assigns.current_account
         ) do
      {:ok, c} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{prefix} added.", prefix: c.prefix))
         |> reset_forms()
         |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, class_form: to_form(Map.put(cs, :action, :insert)))}
    end
  end

  # Tracking typed values on the server is what lets the forms clear after an add.
  def handle_event("validate_class", %{"number_class" => params}, socket),
    do: {:noreply, assign(socket, class_form: to_form(Core.change_number_class(params)))}

  def handle_event("validate_emergency", %{"emergency_route" => params}, socket),
    do: {:noreply, assign(socket, emergency_form: to_form(Core.change_emergency_route(params)))}

  def handle_event("delete_class", %{"id" => id}, socket) do
    {:ok, _} =
      Core.delete_number_class(socket.assigns.current_scope, id, socket.assigns.current_account)

    {:noreply, load(socket)}
  end

  def handle_event("edit_kind", %{"id" => id}, socket) do
    class = Core.get_destination_class!(id)
    {:noreply, assign(socket, kind_form: kind_form(Core.change_destination_class(class)))}
  end

  def handle_event("new_kind", _, socket), do: {:noreply, reset_forms(socket)}

  def handle_event("validate_kind", %{"kind" => params}, socket) do
    cs = Core.change_destination_class(socket.assigns.kind_form.data, params)
    {:noreply, assign(socket, kind_form: kind_form(cs))}
  end

  def handle_event("save_kind", %{"kind" => params}, socket) do
    %{current_scope: scope, current_account: actor, kind_form: %{data: class}} = socket.assigns

    result =
      if class.id,
        do: Core.update_destination_class(scope, class, params, actor),
        else: Core.create_destination_class(scope, params, actor)

    case result do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> reset_forms() |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, kind_form: kind_form(Map.put(cs, :action, :update)))}
    end
  end

  def handle_event("delete_kind", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Core.delete_destination_class(scope, Core.get_destination_class!(id), actor) do
      {:ok, _} ->
        {:noreply, socket |> reset_forms() |> load()}

      {:error, _} ->
        msg = gettext("In use: by prefixes, a route, a plan, or for numbers matching no prefix.")
        {:noreply, put_flash(socket, :error, msg)}
    end
  end

  def handle_event("validate_special", %{"special" => params}, socket),
    do: {:noreply, assign(socket, special_form: special_form(params))}

  def handle_event("save_special", %{"special" => params}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Core.put_special_numbers(scope, special(params), actor) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> reset_forms() |> load()}

      {:error, cs} ->
        form = to_form(%{cs | action: :update, params: params}, as: :special)
        {:noreply, assign(socket, special_form: form)}
    end
  end

  def handle_event("delete_special", %{"id" => id}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    {:ok, _} = Core.delete_special_numbers(scope, id, actor)
    {:noreply, load(socket)}
  end

  def handle_event("add_emergency", %{"emergency_route" => params}, socket) do
    case Core.create_emergency_route(
           socket.assigns.current_scope,
           params,
           socket.assigns.current_account
         ) do
      {:ok, e} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("%{number} added.", number: e.number))
         |> reset_forms()
         |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, emergency_form: to_form(Map.put(cs, :action, :insert)))}
    end
  end

  def handle_event("delete_emergency", %{"id" => id}, socket) do
    {:ok, _} =
      Core.delete_emergency_route(
        socket.assigns.current_scope,
        id,
        socket.assigns.current_account
      )

    {:noreply, load(socket)}
  end

  defp special(params),
    do: Map.put(params, "numbers", QPBX.Web.NumberInput.split(params["numbers_text"]))

  defp special_form(params),
    do: to_form(Core.change_special_numbers(special(params)), as: :special)

  defp kind_form(cs), do: to_form(cs, as: :kind)

  defp trunk_name(trunks, id), do: Enum.find_value(trunks, "—", &(&1.id == id && &1.name))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Numbering")}
        <:subtitle>
          {gettext("How numbers are written, what kind of destination each is, and emergency calls.")}
        </:subtitle>
      </.header>

      <.directory_note address={@managed_by} refusal={@directory_refusal} />

      <.form for={@rule_form} id="rule-form" phx-submit="save_rule">
        <.section
          title={gettext("Default number format")}
          icon="hero-hashtag"
          hint={gettext("Organizations use this unless they set their own.")}
        >
          <fieldset disabled={@managed_by != nil}>
            <NumberRuleFields.fields form={@rule_form} />
          </fieldset>
        </.section>
        <.form_actions :if={!@managed_by}>
          <.button variant="primary">{gettext("Save")}</.button>
        </.form_actions>
      </.form>

      <.section
        title={gettext("Prefixes")}
        icon="hero-globe-alt"
        hint={
          gettext(
            "Which prefixes are of which kind: the longest matching one decides. A number matching none is of the kinds chosen below for numbers at home and abroad."
          )
        }
      >
        <div class="space-y-4">
          <p :if={@classes == []} id="no-prefixes" class="alert alert-warning text-sm">
            {gettext(
              "No prefixes yet: every number at home counts as %{kind}, costly ones too, and what plans say about the other kinds does not apply to them.",
              kind: class_label(Enum.find(@kinds, & &1.home))
            )}
          </p>
          <.live_component
            module={PagedTable}
            id="classes"
            rows={@classes}
            search={&"#{&1.prefix} #{&1.note}"}
            placeholder={gettext("Search prefixes")}
            empty={gettext("No prefixes yet.")}
          >
            <:col :let={c} label={gettext("Prefix")}>
              <span class="font-semibold tabular-nums" dir="ltr">{c.prefix}</span>
              <.cell_own row={c} managed_by={@managed_by} />
            </:col>
            <:col :let={c} label={gettext("Class")}>
              <.chip tone={
                if Enum.any?(@kinds, &(&1.key == c.class and &1.risky)), do: :warm, else: :accent
              }>
                {class_label(c.class, @kinds)}
              </.chip>
            </:col>
            <:col :let={c} label={gettext("Note")}><span class="text-muted">{c.note}</span></:col>
            <:action :let={c} :if={!@managed_by}>
              <.link
                phx-click="delete_class"
                phx-value-id={c.id}
                id={"delete-class-#{c.id}"}
                class="btn btn-ghost btn-xs text-error"
              >
                <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
              </.link>
            </:action>
          </.live_component>
          <.form
            :if={!@managed_by}
            for={@class_form}
            id="class-form"
            phx-change="validate_class"
            phx-submit="add_class"
          >
            <div class="grid sm:grid-cols-[1fr_1fr_1fr_auto] gap-x-4 items-end">
              <.input
                field={@class_form[:prefix]}
                label={gettext("Prefix (e.g. +447)")}
                dir="ltr"
                required
              />
              <.input
                field={@class_form[:class]}
                type="select"
                label={gettext("Class")}
                options={Enum.map(@kinds, &{class_label(&1), &1.key})}
              />
              <.input field={@class_form[:note]} label={gettext("Note")} />
              <.button variant="primary" class="mb-2">
                <.icon name="hero-plus" class="size-4" /> {gettext("Add")}
              </.button>
            </div>
          </.form>
        </div>
      </.section>

      <QPBX.Web.Platform.DestinationClassParts.kinds
        kinds={@kinds}
        form={@kind_form}
        managed_by={@managed_by}
      />

      <QPBX.Web.Platform.SpecialNumberParts.special
        rows={@special}
        form={@special_form}
        managed_by={@managed_by}
      />

      <.section
        title={gettext("Emergency routes")}
        icon="hero-lifebuoy"
        hint={
          gettext(
            "Emergency numbers always go out through their trunk and skip spend and minute limits. Each is for one country: the companies whose number format has that country code."
          )
        }
      >
        <div class="space-y-4">
          <QPBX.Web.Platform.EmergencyParts.warnings warnings={@warnings} />
          <p id="emergency-carrier-note" class="text-sm rounded-box bg-base-200 p-3">
            <.icon name="hero-information-circle" class="size-4 align-text-bottom" />
            {gettext(
              "Check with each carrier how it takes emergency calls and the caller's location, and that it accepts the emergency numbers exactly as dialled: no prefix, no conversion to E.164."
            )}
          </p>
          <.live_component
            module={PagedTable}
            id="emergency"
            rows={@emergency}
            empty={gettext("No emergency numbers yet.")}
          >
            <:col :let={e} label={gettext("Country code")}>
              <span class="tabular-nums" dir="ltr">+{e.country_code}</span>
            </:col>
            <:col :let={e} label={gettext("Number")}>
              <span class="font-semibold tabular-nums" dir="ltr">{e.number}</span>
            </:col>
            <:col :let={e} label={gettext("Trunk")}>
              <.chip>{trunk_name(@trunks, e.trunk_id)}</.chip>
            </:col>
            <:action :let={e}>
              <.link
                phx-click="delete_emergency"
                phx-value-id={e.id}
                id={"delete-emergency-#{e.id}"}
                class="btn btn-ghost btn-xs text-error"
              >
                <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
              </.link>
            </:action>
          </.live_component>
          <.form
            for={@emergency_form}
            id="emergency-form"
            phx-change="validate_emergency"
            phx-submit="add_emergency"
          >
            <div class="grid sm:grid-cols-[8rem_1fr_1fr_auto] gap-x-4 items-end">
              <.input
                field={@emergency_form[:country_code]}
                label={gettext("Country code")}
                dir="ltr"
                inputmode="numeric"
                required
              />
              <.input
                field={@emergency_form[:number]}
                label={gettext("Number (e.g. 100)")}
                dir="ltr"
                required
              />
              <.input
                field={@emergency_form[:trunk_id]}
                type="select"
                label={gettext("Trunk")}
                prompt={gettext("Choose")}
                options={Enum.map(@trunks, &{&1.name, &1.id})}
              />
              <.button variant="primary" class="mb-2">
                <.icon name="hero-plus" class="size-4" /> {gettext("Add")}
              </.button>
            </div>
          </.form>
        </div>
      </.section>
    </Layouts.app>
    """
  end
end

defmodule QPBX.Web.Platform.PlansLive do
  @moduledoc """
  Platform admin: the plans (`/platform/plans`), a new one (`/platform/plans/new`) or one to edit
  (`/platform/plans/:id`), each on its own page. An edit applies to every tenant on the plan at
  once (their own overrides still win).
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Core.Plan
  alias QPBX.Web.PlanFields

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       socket
       |> managed(["save"])
       |> assign(
         page_title: gettext("Plans"),
         plans: Core.list_plans(),
         on_plan: Enum.frequencies_by(Core.list_tenants(), & &1.plan_id),
         classes: Core.list_destination_classes(),
         saved_id: nil
       )}

  @impl true
  def handle_params(params, uri, socket), do: plan_params_for(socket, params, uri)

  defp plan_params_for(socket, %{"id" => id}, _uri) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:noreply, editing(socket, Core.get_plan!(id))}
      :error -> {:noreply, push_navigate(socket, to: ~p"/platform/plans")}
    end
  end

  defp plan_params_for(socket, _params, _uri), do: {:noreply, editing(socket, Core.new_plan())}

  defp editing(socket, plan),
    do: assign(socket, plan: plan, form: to_form(Core.change_plan(plan)))

  @impl true
  def handle_event("validate", %{"plan" => params}, socket) do
    cs = Core.change_plan(socket.assigns.plan, plan_params(params)) |> Map.put(:action, :validate)
    {:noreply, assign(socket, form: to_form(cs))}
  end

  def handle_event("save", %{"plan" => params}, socket) do
    %{plan: plan, current_account: actor} = socket.assigns
    params = plan_params(params)

    result =
      if plan.id, do: Core.update_plan(plan, params, actor), else: Core.create_plan(params, actor)

    case result do
      {:ok, saved} ->
        msg =
          if plan.id,
            do: gettext("Plan %{name} saved.", name: saved.name),
            else: gettext("Plan %{name} created.", name: saved.name)

        plans = Core.list_plans()

        {:noreply,
         socket
         |> put_flash(:info, msg)
         |> assign(plans: plans, saved_id: saved.id)
         |> push_patch(to: ~p"/platform/plans")}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(Map.put(cs, :action, :validate)))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {cond do
          @live_action == :index -> gettext("Plans")
          @managed_by && @plan.id -> gettext("Plan %{name}", name: @plan.name)
          @plan.id -> gettext("Edit plan %{name}", name: @plan.name)
          true -> gettext("New plan")
        end}
        <:subtitle>
          {if @live_action == :index,
            do:
              gettext(
                "What an organization may use. An organization's own overrides win over its plan."
              ),
            else: nil}
        </:subtitle>
        <:actions>
          <.link
            :if={@live_action == :index and !@managed_by}
            patch={~p"/platform/plans/new"}
            class="btn btn-primary"
            id="new-plan"
          >
            <.icon name="hero-plus" class="size-4" /> {gettext("New plan")}
          </.link>
          <.link :if={@live_action != :index} patch={~p"/platform/plans"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("All plans")}
          </.link>
        </:actions>
      </.header>

      <.directory_note address={@managed_by} refusal={@directory_refusal} />

      <.live_component
        :if={@live_action == :index}
        module={PagedTable}
        id="plans"
        rows={@plans}
        search={& &1.name}
        placeholder={gettext("Search plans")}
        focus={@saved_id}
        row_click={&JS.patch(~p"/platform/plans/#{&1.id}")}
      >
        <:col :let={p} label={gettext("Plan")}>
          <span class="font-semibold">{p.name}</span>
          <.cell_own row={p} managed_by={@managed_by} />
          <span class="block text-xs text-muted">
            {ngettext("1 organization", "%{count} organizations", Map.get(@on_plan, p.id, 0))}
          </span>
        </:col>
        <:col :let={p} label={gettext("Extensions")}>{limit_value(p.max_extensions)}</:col>
        <:col :let={p} label={gettext("Calls at once")}>
          {limit_value(p.max_concurrent_calls_total)}
        </:col>
        <:col :let={p} label={gettext("Minutes a month")}>
          {limit_value(p.outbound_minutes_per_month)}
        </:col>
        <:col :let={p} label={gettext("Destinations")}>
          <div class="flex flex-wrap gap-1">
            <.chip :for={c <- p.allowed_destination_classes}>{class_label(c, @classes)}</.chip>
          </div>
        </:col>
        <:col :let={p} label={gettext("Features")}>
          <div class="flex flex-wrap gap-1">
            <.chip :for={{f, true} <- Enum.sort(p.features || %{})} tone={:warm}>
              {feature_label(to_string(f))}
            </.chip>
          </div>
        </:col>
        <:action :let={p}>
          <.link
            patch={~p"/platform/plans/#{p.id}"}
            id={"edit-plan-#{p.id}"}
            class="btn btn-ghost btn-sm"
          >
            <.icon name={if @managed_by, do: "hero-eye", else: "hero-pencil-square"} class="size-4" />
            {if @managed_by, do: gettext("View"), else: gettext("Edit")}
          </.link>
        </:action>
      </.live_component>

      <.form
        :if={@live_action != :index}
        for={@form}
        id="plan-form"
        phx-change="validate"
        phx-submit="save"
      >
        <fieldset disabled={@managed_by != nil} class="divide-y divide-base-300">
          <.section
            title={gettext("Plan")}
            icon="hero-rectangle-stack"
            hint={
              if @plan.id,
                do:
                  gettext(
                    "Changes apply at once to every organization on this plan; an organization's own overrides still win."
                  ),
                else: gettext("Leave a limit empty for unlimited.")
            }
          >
            <div class="max-w-md">
              <.input field={@form[:name]} label={gettext("Name")} required />
            </div>
          </.section>

          <PlanFields.limits
            hint={gettext("Leave a limit empty for unlimited.")}
            classes={@classes}
            input={&limit_input(@form, &1)}
          />

          <.section
            title={gettext("Destinations and features")}
            icon="hero-sparkles"
            hint={gettext("Where organizations on this plan may call, and what they get.")}
          >
            <div class="grid sm:grid-cols-2 gap-6">
              <fieldset>
                <legend class="text-sm font-medium mb-2">
                  {gettext("Allowed destination classes")}
                </legend>
                <input type="hidden" name="plan[allowed_destination_classes][]" value="" />
                <label
                  :for={c <- @classes}
                  class="flex items-center gap-2 py-1 text-sm cursor-pointer"
                >
                  <input
                    type="checkbox"
                    name="plan[allowed_destination_classes][]"
                    value={c.key}
                    checked={
                      c.key in (Ecto.Changeset.get_field(@form.source, :allowed_destination_classes) ||
                                  [])
                    }
                    class="checkbox checkbox-sm checkbox-primary"
                  />
                  {class_label(c)}
                </label>
              </fieldset>
              <fieldset>
                <legend class="text-sm font-medium mb-2">{gettext("Features")}</legend>
                <.input
                  :for={f <- Plan.features()}
                  name={"plan[feature_#{f}]"}
                  type="checkbox"
                  label={feature_label(f)}
                  value={feature_on?(@form, f)}
                />
              </fieldset>
            </div>
            <div class="max-w-md mt-2">
              <.input
                name="plan[usage_thresholds]"
                id="plan_usage_thresholds"
                value={percents_text(Ecto.Changeset.get_field(@form.source, :usage_thresholds))}
                label={gettext("Usage alerts at (% of the monthly outbound minutes)")}
                placeholder="50, 80, 90, 100"
                dir="ltr"
                errors={Enum.map(@form[:usage_thresholds].errors, &translate_error/1)}
              />
            </div>
          </.section>
        </fieldset>
        <.form_actions :if={!@managed_by}>
          <.button variant="primary">
            {if @plan.id, do: gettext("Save plan"), else: gettext("Create plan")}
          </.button>
          <.link :if={@plan.id} patch={~p"/platform/plans"} class="btn btn-ghost">
            {gettext("Cancel")}
          </.link>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end

  defp limit_value(nil), do: gettext("Unlimited")
  defp limit_value(n), do: n

  # The minutes per destination class are one map on the plan.
  defp limit_input(form, limit) when is_atom(limit), do: %{field: form[limit]}

  defp limit_input(form, limit) do
    %{
      name: "plan[class_minutes][#{limit}]",
      id: "plan_#{limit}",
      value: (Ecto.Changeset.get_field(form.source, :class_minutes) || %{})[limit],
      errors:
        for(
          {msg, opts} = e <- Keyword.get_values(form.errors, :class_minutes),
          opts[:name] == limit,
          msg != "",
          do: translate_error(e)
        )
    }
  end

  defp feature_on?(form, f) do
    features = Ecto.Changeset.get_field(form.source, :features) || %{}
    Enum.any?(features, fn {k, v} -> to_string(k) == f and v == true end)
  end

  @doc "\"50, 80\" to [50, 80]; anything not a whole number is kept, for the changeset to refuse."
  def parse_percents(nil), do: nil
  def parse_percents(""), do: nil

  def parse_percents(text) when is_binary(text) do
    for part <- String.split(text, [",", " ", ";"], trim: true) do
      case Integer.parse(part) do
        {n, ""} -> n
        _ -> part
      end
    end
  end

  def parse_percents(list), do: list

  def percents_text(nil), do: ""
  def percents_text(list) when is_list(list), do: Enum.map_join(list, ", ", &to_string/1)
  def percents_text(other), do: to_string(other)

  defp plan_params(params) do
    params
    |> Map.update("usage_thresholds", nil, &(parse_percents(&1) || []))
    |> Map.update("allowed_destination_classes", [], &Enum.reject(&1, fn v -> v == "" end))
    |> Map.update("class_minutes", %{}, &PlanFields.typed/1)
    |> Map.put("features", Map.new(Plan.features(), &{&1, params["feature_" <> &1] == "true"}))
  end

  @doc false
  def limit_label(:max_extensions), do: gettext("Max extensions")
  def limit_label(:max_concurrent_calls_inbound), do: gettext("Max concurrent inbound calls")
  def limit_label(:max_concurrent_calls_outbound), do: gettext("Max concurrent outbound calls")
  def limit_label(:max_concurrent_calls_total), do: gettext("Max concurrent calls")
  def limit_label(:max_users), do: gettext("Max users")
  def limit_label(:max_api_keys), do: gettext("Max API keys")
  def limit_label(:max_queues), do: gettext("Max queues")
  def limit_label(:max_ivrs), do: gettext("Max IVRs")
  def limit_label(:max_conferences), do: gettext("Max conferences")
  def limit_label(:recording_storage_gb), do: gettext("Recording storage (GB)")
  def limit_label(:fax_pages_per_month), do: gettext("Fax pages sent per month")
  def limit_label(:sip_trace_days), do: gettext("SIP traces kept (days; empty: 7)")

  def limit_label(:recording_retention_days),
    do: gettext("Recordings kept at most (days; empty: no limit)")

  def limit_label(:fax_storage_gb), do: gettext("Fax storage (GB)")
  def limit_label(:outbound_minutes_per_day), do: gettext("Outbound minutes per day")
  def limit_label(:outbound_minutes_per_month), do: gettext("Outbound minutes per month")
  def limit_label(:reach_calls_per_month), do: gettext("Reach calls per month")
  def limit_label(:api_rate_limit_per_minute), do: gettext("API requests per minute")

  def limit_label(:max_concurrent_calls_per_extension),
    do: gettext("Max concurrent calls per extension")

  @doc false
  def minutes_label(class, period) do
    gettext("%{class} minutes per %{period}",
      class: class_label(class),
      period: period_label(period)
    )
  end

  @doc false
  def period_title("hour"), do: gettext("Per hour")
  def period_title("day"), do: gettext("Per day")
  def period_title("month"), do: gettext("Per month")

  defp period_label("hour"), do: gettext("hour")
  defp period_label("day"), do: gettext("day")
  defp period_label("month"), do: gettext("month")

  defp feature_label("fax"), do: gettext("Fax")
  defp feature_label("crm"), do: gettext("CRM")
  defp feature_label("flow_builder"), do: gettext("Flow builder")
  defp feature_label("recording"), do: gettext("Recording")
  defp feature_label("smtp"), do: gettext("Own email server")
  defp feature_label("branding"), do: gettext("Own brand")
  defp feature_label("reach"), do: gettext("Reach (calls placed through the API)")
end

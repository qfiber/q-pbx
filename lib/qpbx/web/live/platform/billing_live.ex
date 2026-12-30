defmodule QPBX.Web.Platform.BillingLive do
  @moduledoc """
  Platform admin: billing (`/platform/billing`): the currency, the plans' prices (each on
  `/platform/billing/plans/:id`) and the discounts of resellers and companies without one.
  """
  use QPBX.Web, :live_view
  alias QPBX.{Billing, Core, Directory}
  alias QPBX.Web.Platform.LeftOverParts

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       socket
       |> managed(~w(save_currency save_prices remove_prices))
       |> assign(page_title: gettext("Billing"))
       |> load()}

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %{} = plan <- Enum.find(socket.assigns.plans, &(&1.id == id)) do
      price = Billing.prices(plan)

      {:noreply,
       assign(socket,
         plan: plan,
         price: price,
         classes: Core.list_destination_classes(),
         form: to_form(Billing.change_prices(price), as: :price)
       )}
    else
      _ -> {:noreply, push_navigate(socket, to: ~p"/platform/billing")}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    settings = Core.platform_settings()
    resellers = Enum.map(Core.list_resellers(), &elem(&1, 0))
    direct = Enum.filter(Core.list_tenants(), &is_nil(&1.reseller_id))

    assign(socket,
      currency: settings.billing_currency,
      currency_form: currency_form(Core.change_platform_settings(settings)),
      plans: Core.list_plans(),
      prices: Map.new(Billing.list_prices(), &{&1.plan_id, &1}),
      customers:
        Map.new(resellers, &{"reseller:" <> &1.id, &1})
        |> Map.merge(Map.new(direct, &{"tenant:" <> &1.id, &1})),
      discounts: Map.new(Billing.list_discounts(), &{owner_key(&1), &1.percent}),
      discount_form: to_form(%{}, as: :discount),
      left_over: Directory.cells_left_over()
    )
  end

  defp currency_form(cs), do: to_form(cs, as: :currency)

  defp owner_key(%{reseller_id: nil, tenant_id: id}), do: "tenant:" <> id
  defp owner_key(%{reseller_id: id}), do: "reseller:" <> id

  @impl true
  def handle_event("save_currency", %{"currency" => params}, socket) do
    attrs = Map.take(params, ["billing_currency"])

    case Core.update_platform_settings(attrs, socket.assigns.current_account) do
      {:ok, _} -> {:noreply, saved(socket)}
      {:error, cs} -> {:noreply, assign(socket, currency_form: currency_form(shown(cs)))}
    end
  end

  def handle_event("validate", %{"price" => params}, socket) do
    cs = Billing.change_prices(socket.assigns.price, params)
    {:noreply, assign(socket, form: to_form(shown(cs), as: :price))}
  end

  def handle_event("save_prices", %{"price" => params}, socket) do
    %{plan: plan, current_account: actor} = socket.assigns

    case Billing.put_prices(plan, params, actor) do
      {:ok, _} -> {:noreply, socket |> saved() |> push_patch(to: ~p"/platform/billing")}
      {:error, cs} -> {:noreply, assign(socket, form: to_form(shown(cs), as: :price))}
    end
  end

  def handle_event("remove_prices", _, socket) do
    Billing.delete_prices(socket.assigns.plan, socket.assigns.current_account)
    {:noreply, socket |> saved() |> push_patch(to: ~p"/platform/billing")}
  end

  def handle_event("save_discount", %{"discount" => %{"owner" => key} = p}, socket) do
    with %{} = owner <- socket.assigns.customers[key],
         {:ok, _} <- Billing.put_discount(owner, p["percent"], socket.assigns.current_account) do
      {:noreply, saved(socket)}
    else
      nil ->
        {:noreply, socket}

      {:error, %Ecto.Changeset{} = cs} ->
        form = to_form(p, as: :discount, errors: cs.errors, action: :validate)
        {:noreply, assign(socket, discount_form: form)}

      # Put under a reseller since the page was opened.
      {:error, _} ->
        {:noreply, load(socket)}
    end
  end

  def handle_event("drop_days", %{"id" => id}, socket) do
    case Directory.drop_days(id, socket.assigns.current_account) do
      {:ok, dropped} ->
        {:noreply, socket |> put_flash(:info, LeftOverParts.dropped(dropped)) |> load()}

      {:error, :not_found} ->
        {:noreply, load(socket)}
    end
  end

  defp saved(socket), do: socket |> put_flash(:info, gettext("Saved.")) |> load()

  defp shown(cs), do: Map.put(cs, :action, :validate)

  defp options(customers) do
    customers
    |> Enum.sort_by(fn {_, c} -> c.name end)
    |> Enum.group_by(
      fn
        {"reseller:" <> _, _} -> gettext("Resellers")
        _ -> gettext("Organizations")
      end,
      fn {key, c} -> {c.name, key} end
    )
  end

  defp amount(%Decimal{} = d), do: d |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp minute_errors(form, class) do
    for {msg, opts} = e <- Keyword.get_values(form.errors, :minute_prices),
        opts[:name] == class,
        msg != "",
        do: translate_error(e)
  end

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Billing")}
        <:subtitle>
          {gettext("What each plan costs a month, before tax. A plan without prices is not billed.")}
        </:subtitle>
        <:actions>
          <.link
            navigate={~p"/platform/billing/statements"}
            class="btn btn-primary btn-sm"
            id="statements"
          >
            <.icon name="hero-document-currency-dollar" class="size-4" /> {gettext("Statements")}
          </.link>
        </:actions>
      </.header>

      <.directory_note address={@managed_by} refusal={@directory_refusal} />

      <div class="divide-y divide-base-300">
        <.section
          title={gettext("Currency")}
          icon="hero-banknotes"
          hint={gettext("One for the whole platform. Changing it does not convert the prices.")}
        >
          <.form
            for={@currency_form}
            id="currency-form"
            phx-submit="save_currency"
            class="flex flex-wrap items-end gap-3"
          >
            <.input
              field={@currency_form[:billing_currency]}
              label={gettext("Currency code")}
              placeholder="EUR"
              maxlength="3"
              dir="ltr"
              disabled={@managed_by != nil}
            />
            <.button :if={!@managed_by} class="btn btn-primary mb-2">{gettext("Save")}</.button>
          </.form>
        </.section>

        <.section title={gettext("Prices")} icon="hero-rectangle-stack">
          <.table id="prices" rows={@plans} row_id={&"price-#{&1.id}"}>
            <:col :let={p} label={gettext("Plan")}>
              {p.name} <.cell_own row={p} managed_by={@managed_by} />
            </:col>
            <:col :let={p} label={gettext("A month")}>
              <span :if={@prices[p.id]} dir="ltr">
                {amount(@prices[p.id].monthly)} {@currency}
              </span>
              <span :if={!@prices[p.id]} class="text-muted">{gettext("Not billed")}</span>
            </:col>
            <:action :let={p}>
              <.link
                patch={~p"/platform/billing/plans/#{p.id}"}
                id={"edit-price-#{p.id}"}
                class="btn btn-ghost btn-sm"
              >
                <.icon
                  name={if @managed_by, do: "hero-eye", else: "hero-pencil-square"}
                  class="size-4"
                />
                {if @managed_by, do: gettext("View"), else: gettext("Edit")}
              </.link>
            </:action>
          </.table>
        </.section>

        <.section
          title={gettext("Discounts")}
          icon="hero-receipt-percent"
          hint={
            gettext(
              "Taken off the whole statement. A reseller's organizations are on the reseller's statement."
            )
          }
        >
          <p
            :if={@managed_by || Directory.enabled?()}
            id="discounts-elsewhere"
            class="text-sm text-muted mb-3"
          >
            {gettext(
              "The statements of the directory take a reseller's discount from the directory, and that of an organization without a reseller from its cell. A reseller's discount here is off what is billed here."
            )}
          </p>
          <.table
            :if={@discounts != %{}}
            id="discounts"
            rows={for {key, percent} <- @discounts, c = @customers[key], do: {key, c.name, percent}}
            row_id={fn {key, _, _} -> "discount-" <> String.replace(key, ":", "-") end}
          >
            <:col :let={{_, name, _}} label={gettext("Customer")}>{name}</:col>
            <:col :let={{_, _, percent}} label={gettext("Discount")}>
              <span dir="ltr">{amount(percent)}%</span>
            </:col>
          </.table>
          <.form
            for={@discount_form}
            id="discount-form"
            phx-submit="save_discount"
            class="grid sm:grid-cols-3 gap-x-4 items-end mt-3"
          >
            <.input
              field={@discount_form[:owner]}
              type="select"
              label={gettext("Customer")}
              prompt={gettext("Choose")}
              options={options(@customers)}
              required
            />
            <.input
              field={@discount_form[:percent]}
              type="number"
              min="0"
              max="100"
              step="0.01"
              label={gettext("Discount (%); empty: none")}
            />
            <.button class="btn btn-primary mb-2">{gettext("Save")}</.button>
          </.form>
        </.section>

        <LeftOverParts.removed :if={@left_over != []} left_over={@left_over} />
      </div>
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Prices of %{name}", name: @plan.name)}
        <:subtitle>
          {if @currency,
            do: gettext("In %{currency}, before tax.", currency: @currency),
            else: gettext("Choose the currency on the Billing page first.")}
        </:subtitle>
        <:actions>
          <.link patch={~p"/platform/billing"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("Billing")}
          </.link>
        </:actions>
      </.header>

      <.directory_note address={@managed_by} refusal={@directory_refusal} />

      <.form for={@form} id="price-form" phx-change="validate" phx-submit="save_prices">
        <fieldset disabled={@managed_by != nil} class="divide-y divide-base-300">
          <.section title={gettext("Plan")} icon="hero-rectangle-stack">
            <div class="grid sm:grid-cols-3 gap-x-4">
              <.input
                field={@form[:monthly]}
                type="number"
                min="0"
                step="any"
                label={gettext("Price a month")}
                required
              />
              <.input
                field={@form[:included_extensions]}
                type="number"
                min="0"
                label={gettext("Extensions included")}
                required
              />
              <.input
                field={@form[:extension_price]}
                type="number"
                min="0"
                step="any"
                label={gettext("Each extension more, a month")}
                required
              />
            </div>
          </.section>

          <.section
            title={gettext("Outside calls")}
            icon="hero-clock"
            hint={
              gettext(
                "Ticked kinds use the included minutes first; the others are charged from the first minute. Incoming, internal and emergency calls are free."
              )
            }
          >
            <div class="max-w-xs">
              <.input
                field={@form[:included_minutes]}
                type="number"
                min="0"
                label={gettext("Minutes included")}
                required
              />
            </div>
            <input type="hidden" name="price[included_classes][]" value="" />
            <div :for={c <- @classes} class="grid grid-cols-2 gap-x-4 items-center max-w-xl">
              <.input
                name={"price[minute_prices][#{c.key}]"}
                id={"price_minute_#{c.key}"}
                type="number"
                min="0"
                step="any"
                label={gettext("%{kind}: price a minute", kind: class_label(c))}
                value={(Ecto.Changeset.get_field(@form.source, :minute_prices) || %{})[c.key]}
                errors={minute_errors(@form, c.key)}
              />
              <label class="flex items-center gap-2 text-sm cursor-pointer mt-4">
                <input
                  type="checkbox"
                  name="price[included_classes][]"
                  value={c.key}
                  id={"price_included_#{c.key}"}
                  checked={c.key in Ecto.Changeset.get_field(@form.source, :included_classes)}
                  class="checkbox checkbox-sm checkbox-primary"
                />
                {gettext("Uses the included minutes")}
              </label>
            </div>
          </.section>
        </fieldset>
        <.form_actions :if={!@managed_by}>
          <.button variant="primary">{gettext("Save")}</.button>
          <button
            :if={@prices[@plan.id]}
            type="button"
            id="remove-prices"
            phx-click="remove_prices"
            data-confirm={gettext("Stop billing this plan?")}
            class="btn btn-ghost text-error"
          >
            {gettext("Remove the prices")}
          </button>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end
end

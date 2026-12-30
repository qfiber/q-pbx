defmodule QPBX.Web.Account.StatementsLive do
  @moduledoc """
  Billing statements (`docs/BILLING.md`): the platform's month by month, to work out, read and
  approve (`/platform/billing/statements`); a reseller's own approved ones, to read
  (`/reseller/statements`). Each with its page; the approved ones as CSV (`StatementsController`).
  """
  use QPBX.Web, :live_view
  alias QPBX.{Billing, Core}
  alias QPBX.Web.Account.StatementParts
  alias QPBX.Web.{ReportParts, ResellerController}

  @impl true
  def mount(_params, _session, socket) do
    platform? = socket.assigns.current_scope.kind == :platform

    {:ok,
     assign(socket,
       page_title: gettext("Statements"),
       platform?: platform?,
       base: if(platform?, do: ~p"/platform/billing/statements", else: ~p"/reseller/statements")
     )}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    case Billing.get_statement(socket.assigns.current_scope, id) do
      nil -> {:noreply, push_navigate(socket, to: socket.assigns.base)}
      s -> {:noreply, assign(socket, s: s, classes: Core.list_destination_classes())}
    end
  end

  # The platform opens on last month: this one is not over.
  def handle_params(params, _uri, socket) do
    last = Date.utc_today() |> Date.beginning_of_month() |> Date.add(-1)

    month = if socket.assigns.platform?, do: ResellerController.month(params["month"], last)
    {:noreply, socket |> assign(month: month) |> load()}
  end

  defp load(socket) do
    %{current_scope: scope, month: month} = socket.assigns
    all = Billing.list_statements(scope, month: month)

    sorted =
      if month,
        do: Enum.sort_by(all, & &1.customer_name),
        else: Enum.sort_by(all, & &1.month, {:desc, Date})

    assign(socket, statements: sorted, cells: StatementParts.of_month(month))
  end

  @impl true
  def handle_event("draft", params, %{assigns: %{platform?: true}} = socket) do
    # Only for what the page said was missing when it was confirmed.
    socket =
      case Billing.draft_statements(
             socket.assigns.month,
             if(params["anyway"] == "true", do: socket.assigns.current_account)
           ) do
        {:ok, _} -> put_flash(socket, :info, gettext("The month's drafts are worked out."))
        {:error, reason} -> put_flash(socket, :error, error_text(reason))
      end

    {:noreply, load(socket)}
  end

  def handle_event(event, %{"id" => id, "from" => from}, %{assigns: %{platform?: true}} = socket)
      when event in ~w(accept_months refuse_months) do
    decide =
      if event == "accept_months",
        do: &Billing.accept_months/3,
        else: &Billing.refuse_months/3

    socket =
      case decide.(id, from, socket.assigns.current_account) do
        {:ok, _} ->
          put_flash(socket, :info, gettext("Saved."))

        {:error, :changed} ->
          put_flash(socket, :error, gettext("The months have changed. Read them again."))
      end

    {:noreply, load(socket)}
  end

  def handle_event("approve", _, %{assigns: %{platform?: true, s: s}} = socket) do
    case Billing.approve_statement(s, socket.assigns.current_account) do
      {:ok, s} ->
        {:noreply, socket |> assign(s: s) |> put_flash(:info, gettext("Approved."))}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, error_text(reason))
         |> push_patch(to: "#{socket.assigns.base}/#{s.id}")}
    end
  end

  defp error_text(:no_currency), do: gettext("Choose the currency on the Billing page first.")

  defp error_text(:month_not_over),
    do: gettext("A month can be worked out from the 2nd of the next one.")

  defp error_text(:directory), do: gettext("The directory of this cell bills this month.")

  defp error_text({:cells_missing, names}),
    do:
      gettext("Not worked out: %{cells} did not give all of the month.",
        cells: Enum.join(names, ", ")
      )

  defp error_text(:was_in_directory),
    do: gettext("Not worked out: the directory this cell has left billed this month.")

  defp error_text(_),
    do: gettext("The statement has changed since you opened it. Read it again, then approve it.")

  defp money(d, currency), do: "#{Decimal.to_string(d, :normal)} #{currency}"
  defp plain(d), do: d |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp charge(%{kind: "plan"} = l, _), do: gettext("Plan %{name}", name: l.plan)

  defp charge(%{kind: "extensions"} = l, _),
    do: gettext("Extensions over the included (%{used} in all)", used: l.used)

  defp charge(l, classes),
    do:
      gettext("%{kind}: minutes over the included (%{used} in all)",
        kind: class_label(l.class, classes),
        used: l.used
      )

  attr :s, :map, required: true

  defp status(assigns) do
    ~H"""
    <.chip :if={@s.status == "draft"} tone={:warm}>{gettext("Draft")}</.chip>
    <.chip :if={@s.status == "approved"} tone={:ok}>
      {gettext("Approved, no. %{number}", number: @s.number)}
    </.chip>
    <.chip :if={@s.further}>{gettext("Further statement")}</.chip>
    """
  end

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Statements")}
        <:subtitle>
          {if @platform?,
            do:
              gettext(
                "What each customer owes for a month, before tax. Only approved statements are in the CSV and shown to resellers."
              ),
            else: gettext("What you owe for each month, before tax.")}
        </:subtitle>
        <:actions>
          <.link :if={@platform?} navigate={~p"/platform/billing"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("Billing")}
          </.link>
          <.link
            href={@base <> "/export" <> if(@month, do: "?month=" <> ResellerController.name(@month), else: "")}
            class="btn btn-ghost btn-sm"
            id="statements-csv"
          >
            <.icon name="hero-arrow-down-tray" class="size-4" /> CSV
          </.link>
          <button
            :if={@platform? and @cells.here?}
            id="draft"
            phx-click="draft"
            phx-value-anyway={StatementParts.confirm(@cells) && "true"}
            data-confirm={StatementParts.confirm(@cells)}
            class="btn btn-primary btn-sm"
          >
            {gettext("Work out the drafts")}
          </button>
        </:actions>
      </.header>
      <ReportParts.month_nav :if={@month} month={@month} path={&"#{@base}?month=#{&1}"} />
      <StatementParts.note state={@cells} platform?={@platform?} />
      <p :if={@statements == []} class="text-muted py-6" id="no-statements">
        {gettext("No statements.")}
      </p>
      <.table
        :if={@statements != []}
        id="statements"
        rows={@statements}
        row_id={&"statement-#{&1.id}"}
      >
        <:col :let={s} :if={@platform?} label={gettext("Customer")}>{s.customer_name}</:col>
        <:col :let={s} :if={!@platform?} label={gettext("Month")}>
          {local_time(s.month, nil, :month)}
        </:col>
        <:col :let={s} label={gettext("Total")}>
          <span dir="ltr" class="tabular-nums">{money(s.total, s.currency)}</span>
        </:col>
        <:col :let={s} label={gettext("Status")}><.status s={s} /></:col>
        <:action :let={s}>
          <.link navigate={"#{@base}/#{s.id}"} id={"open-#{s.id}"} class="btn btn-ghost btn-sm">
            {pgettext("button", "Open")}
          </.link>
        </:action>
      </.table>
    </Layouts.app>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@s.customer_name}, {local_time(@s.month, nil, :month)}
        <:subtitle>
          <.status s={@s} />
          <span :if={@s.further} id="further" class="block mt-1">
            {gettext(
              "For organizations that came after another statement of this customer for the month was approved."
            )}
          </span>
        </:subtitle>
        <:actions>
          <.link
            navigate={
              if @platform?,
                do: "#{@base}?month=#{ResellerController.name(@s.month)}",
                else: @base
            }
            class="btn btn-ghost btn-sm"
          >
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("Statements")}
          </.link>
          <button
            :if={@platform? and @s.status == "draft"}
            id="approve"
            phx-click="approve"
            data-confirm={gettext("Approve this statement? It cannot be changed afterwards.")}
            class="btn btn-primary btn-sm"
          >
            {gettext("Approve")}
          </button>
        </:actions>
      </.header>

      <section :for={c <- @s.sections} class="mb-6" id={"section-#{c.tenant_id}"}>
        <h2 class="font-semibold mb-1">{c.name}</h2>
        <.table id={"lines-#{c.tenant_id}"} rows={c.lines}>
          <:col :let={l} label={gettext("Charge")}>
            {charge(l, @classes)}
            <span :if={l.days && l.days < l.month_days} class="block text-xs text-muted">
              {gettext("%{days} of the month's %{all} days", days: l.days, all: l.month_days)}
            </span>
          </:col>
          <:col :let={l} label={gettext("Quantity")}><ReportParts.n v={l.quantity} /></:col>
          <:col :let={l} label={gettext("Price")}><ReportParts.n v={plain(l.price)} /></:col>
          <:col :let={l} label={gettext("Amount")}>
            <ReportParts.n v={money(l.amount, @s.currency)} />
          </:col>
        </.table>
        <p class="text-sm text-end mt-1">
          {gettext("Total of %{name}", name: c.name)}:
          <span dir="ltr" class="tabular-nums">{money(c.total, @s.currency)}</span>
        </p>
      </section>

      <div class="text-end border-t border-base-300 pt-3" id="totals">
        <p :if={Decimal.positive?(@s.discount)}>
          {gettext("Discount")} <span dir="ltr">{plain(@s.discount_percent)}%</span>:
          <span dir="ltr" class="tabular-nums">-{money(@s.discount, @s.currency)}</span>
        </p>
        <p class="font-semibold text-lg">
          {gettext("Total")}:
          <span dir="ltr" class="tabular-nums">{money(@s.total, @s.currency)}</span>
        </p>
      </div>
    </Layouts.app>
    """
  end
end

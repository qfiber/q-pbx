defmodule QPBX.Web.Account.UsageLive do
  @moduledoc """
  Each organization's extensions, numbers, and calls and minutes in a month, also as CSV: every
  one's for a platform admin (`/platform/usage`), their own for a reseller's (`/reseller/usage`).
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}
  alias QPBX.Web.ReportParts
  alias QPBX.Web.ResellerController, as: Months

  @impl true
  def mount(_params, _session, socket) do
    {base, tenants} =
      if socket.assigns.current_scope.kind == :platform,
        do: {~p"/platform/usage", ~p"/platform/tenants"},
        else: {~p"/reseller/usage", ~p"/reseller/tenants"}

    {:ok, assign(socket, page_title: gettext("Usage"), base: base, tenants: tenants)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    month = Months.month(params["month"])

    {:noreply,
     assign(socket,
       day: month,
       month: Months.name(month),
       counts: Core.count_by_tenant(),
       rows: Telephony.usage_by_tenant(socket.assigns.current_scope, month)
     )}
  end

  defp cell(usage, direction) do
    %{calls: calls, seconds: seconds} = usage[direction] || %{calls: 0, seconds: 0}

    ngettext("1 call, %{minutes} min", "%{count} calls, %{minutes} min", calls,
      minutes: div(seconds, 60)
    )
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Usage")}
        <:subtitle>
          {gettext(
            "Each organization's calls and minutes in a month; its extensions and numbers now."
          )}
        </:subtitle>
        <:actions>
          <.link
            href={"#{@base}/export?month=#{@month}"}
            class="btn btn-ghost btn-sm"
            id="usage-csv"
          >
            <.icon name="hero-arrow-down-tray" class="size-4" /> CSV
          </.link>
        </:actions>
      </.header>
      <ReportParts.month_nav month={@day} path={&"#{@base}?month=#{&1}"} />
      <.table id="usage" rows={@rows} row_id={&"usage-#{&1.tenant.id}"}>
        <:col :let={r} label={gettext("Organization")}>
          <.link navigate={"#{@tenants}/#{r.tenant.id}"} class="link">{r.tenant.name}</.link>
        </:col>
        <:col :let={r} label={gettext("Extensions")}>{@counts[r.tenant.id][:extensions] || 0}</:col>
        <:col :let={r} label={gettext("Numbers")}>{@counts[r.tenant.id][:numbers] || 0}</:col>
        <:col :let={r} label={gettext("Inbound")}>{cell(r.usage, "inbound")}</:col>
        <:col :let={r} label={gettext("Outbound")}>{cell(r.usage, "outbound")}</:col>
        <:col :let={r} label={gettext("Internal")}>{cell(r.usage, "internal")}</:col>
      </.table>
    </Layouts.app>
    """
  end
end

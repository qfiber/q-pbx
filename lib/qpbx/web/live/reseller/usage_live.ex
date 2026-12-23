defmodule QPBX.Web.Reseller.UsageLive do
  @moduledoc "Reseller admin: each organization's calls and minutes in a month (`/reseller/usage`), also as CSV."
  use QPBX.Web, :live_view
  alias QPBX.Telephony
  alias QPBX.Web.ReportParts
  alias QPBX.Web.ResellerController, as: Months

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, page_title: gettext("Usage"))}

  @impl true
  def handle_params(params, _uri, socket) do
    month = Months.month(params["month"])

    {:noreply,
     assign(socket,
       day: month,
       month: Months.name(month),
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
        <:subtitle>{gettext("Each organization's calls and minutes in a month.")}</:subtitle>
        <:actions>
          <.link
            href={~p"/reseller/usage/export?month=#{@month}"}
            class="btn btn-ghost btn-sm"
            id="usage-csv"
          >
            <.icon name="hero-arrow-down-tray" class="size-4" /> CSV
          </.link>
        </:actions>
      </.header>
      <ReportParts.month_nav month={@day} path={&~p"/reseller/usage?month=#{&1}"} />
      <.table id="usage" rows={@rows} row_id={&"usage-#{&1.tenant.id}"}>
        <:col :let={r} label={gettext("Organization")}>{r.tenant.name}</:col>
        <:col :let={r} label={gettext("Inbound")}>{cell(r.usage, "inbound")}</:col>
        <:col :let={r} label={gettext("Outbound")}>{cell(r.usage, "outbound")}</:col>
        <:col :let={r} label={gettext("Internal")}>{cell(r.usage, "internal")}</:col>
      </.table>
    </Layouts.app>
    """
  end
end

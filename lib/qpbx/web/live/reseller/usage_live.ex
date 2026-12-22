defmodule QPBX.Web.Reseller.UsageLive do
  @moduledoc "Reseller admin: each organization's calls and minutes in a month (`/reseller/usage`), also as CSV."
  use QPBX.Web, :live_view
  alias QPBX.Telephony
  alias QPBX.Web.ResellerController, as: Months

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, page_title: gettext("Usage"))}

  @impl true
  def handle_params(params, _uri, socket) do
    month = Months.month(params["month"])

    {:noreply,
     assign(socket,
       month: Months.name(month),
       previous: month |> Date.add(-1) |> Months.name(),
       next: month |> Date.end_of_month() |> Date.add(1) |> Months.name(),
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
      <nav class="flex items-center gap-2" aria-label={gettext("Month")}>
        <.link
          patch={~p"/reseller/usage?month=#{@previous}"}
          class="btn btn-ghost btn-sm btn-square"
          id="month-before"
          aria-label={gettext("Month before")}
        >
          <.icon name="hero-chevron-left" class="size-4 rtl:rotate-180" />
        </.link>
        <span class="font-semibold tabular-nums" dir="ltr" id="month">{@month}</span>
        <.link
          patch={~p"/reseller/usage?month=#{@next}"}
          class="btn btn-ghost btn-sm btn-square"
          id="month-after"
          aria-label={gettext("Month after")}
        >
          <.icon name="hero-chevron-right" class="size-4 rtl:rotate-180" />
        </.link>
      </nav>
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

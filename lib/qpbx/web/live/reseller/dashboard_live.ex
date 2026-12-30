defmodule QPBX.Web.Reseller.DashboardLive do
  @moduledoc "A reseller admin's home (`/reseller`): its organizations against its limits."
  use QPBX.Web, :live_view
  alias QPBX.{Core, Directory}

  @impl true
  def mount(_params, _session, socket) do
    reseller = Core.get_reseller!(socket.assigns.current_scope.reseller_id)

    # A directory's is set up there.
    if is_nil(reseller.onboarded_at) and not reseller.from_directory,
      do: {:ok, push_navigate(socket, to: ~p"/reseller/welcome")},
      else: mounted(socket, reseller)
  end

  defp mounted(socket, reseller) do
    {:ok,
     assign(socket,
       page_title: gettext("Dashboard"),
       reseller: reseller,
       directory?: Directory.enabled?(),
       cells: if(Directory.enabled?(), do: Directory.reseller_cells(reseller.id), else: []),
       used: Directory.reseller_use([reseller])[reseller.id],
       live: live(socket.assigns.current_scope)
     )}
  end

  # On a directory as the cells said last, within about a minute.
  defp live(scope) do
    if Directory.enabled?(),
      do: Enum.sum_by(Directory.reseller_calls(scope.reseller_id), & &1.used),
      else: length(QPBX.Telephony.list_live_calls(scope))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {@reseller.name}
        <:subtitle>
          {if @directory? or @reseller.from_directory,
            do: gettext("What is left of your limits, over all cells together."),
            else: gettext("Your organizations and what is left of your limits.")}
        </:subtitle>
      </.header>
      <div class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <QPBX.Web.Dashboard.stat
          id="stat-tenants"
          icon="hero-building-office-2"
          label={gettext("Organizations")}
          value={limit_text(@used.tenants, @reseller.max_tenants)}
        />
        <QPBX.Web.Dashboard.stat
          id="stat-extensions"
          icon="hero-phone"
          label={gettext("Extensions")}
          value={limit_text(@used.extensions, @reseller.max_extensions)}
        />
        <QPBX.Web.Dashboard.stat
          id="stat-numbers"
          icon="hero-hashtag"
          navigate={if !@directory?, do: ~p"/reseller/numbers"}
          label={gettext("Numbers")}
          value={limit_text(@used.numbers, @reseller.max_numbers)}
        />
        <QPBX.Web.Dashboard.stat
          id="stat-live"
          icon="hero-signal"
          navigate={if @directory?, do: ~p"/reseller/cells/calls", else: ~p"/reseller/calls"}
          label={if @directory?, do: gettext("Calls at once"), else: gettext("Live calls")}
          value={limit_text(@live, @reseller.max_concurrent_calls)}
        />
      </div>
      <section :if={@cells != []} id="cells" class="pt-6 space-y-3">
        <h2 class="font-semibold">{gettext("Cells")}</h2>
        <p class="text-sm text-muted">
          {gettext("Your organizations live in these. Open one to manage those in it.")}
        </p>
        <div class="flex flex-wrap gap-2">
          <.link
            :for={c <- @cells}
            href={~p"/reseller/cells/#{c.name}/open"}
            method="post"
            id={"open-#{c.name}"}
            class="btn btn-sm"
          >
            {gettext("Open cell")} <span dir="ltr">{c.name}</span>
          </.link>
        </div>
      </section>
    </Layouts.app>
    """
  end

  defp limit_text(n, nil), do: to_string(n)
  defp limit_text(n, max), do: gettext("%{n} of %{max}", n: n, max: max)
end

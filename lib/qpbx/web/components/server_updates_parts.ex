defmodule QPBX.Web.ServerUpdatesParts do
  @moduledoc """
  Operating system updates waiting on the servers (#72, `QPBX.Core.ServerUpdates`): the message
  on every platform page, and the details on the Server health page. A component of the layout:
  it uses the basic components only.
  """
  use QPBX.Web, :html
  alias QPBX.Core.ServerUpdate

  attr :servers, :list, required: true, doc: "those with something waiting"

  def banner(assigns) do
    security? = Enum.any?(assigns.servers, &(ServerUpdate.security(&1) != []))
    assigns = assign(assigns, security?: security?)

    ~H"""
    <div
      id="server-updates-banner"
      role="status"
      class={["alert items-start", if(@security?, do: "alert-error", else: "alert-warning")]}
    >
      <.icon name="hero-server-stack" class="size-5 shrink-0" />
      <div class="space-y-1 text-sm">
        <p :for={s <- @servers}><bdi class="font-semibold">{s.name}</bdi>: {summary(s)}</p>
        <.link navigate={~p"/platform/health" <> "#server-updates"} class="link font-medium">
          {gettext("Details")}
        </.link>
      </div>
    </div>
    """
  end

  defp summary(s) do
    [updates(length(s.packages), length(ServerUpdate.security(s))), s.restart && needs_restart(s)]
    |> Enum.filter(& &1)
    |> Enum.join(" ")
  end

  defp updates(0, _), do: nil
  defp updates(n, 0), do: gettext("operating system updates waiting: %{n}.", n: n)

  defp updates(n, security),
    do:
      gettext("operating system updates waiting: %{n}, of them for security: %{security}.",
        n: n,
        security: security
      )

  defp needs_restart(s),
    do:
      gettext("A restart is needed since %{time}.",
        time: local_time(DateTime.from_unix!(s.restart["since"]), nil)
      )

  attr :servers, :list, required: true, doc: "every server's last check"

  def details(assigns) do
    ~H"""
    <div id="server-updates" class="card bg-base-100 p-5">
      <.section
        title={gettext("Operating system updates")}
        icon="hero-server-stack"
        hint={
          gettext(
            "Debian installs its updates by itself within a day. One that stays here needs a look on the server (sudo apt upgrade). A restart is yours to do, when there are no calls."
          )
        }
      >
        <p :if={@servers == []} id="no-server-updates" class="mb-4 text-sm text-muted">
          {gettext("Not checked yet.")}
        </p>
        <div :for={s <- @servers} class="mb-4 space-y-2 text-sm" data-server={s.name}>
          <p>
            <bdi class="font-semibold">{s.name}</bdi>
            <span class="text-muted">
              {gettext("checked %{time}", time: local_time(s.checked_at, nil))}
            </span>
          </p>
          <p :if={s.error} class="text-error">
            {gettext("The last check failed:")} <span dir="ltr">{s.error}</span>
          </p>
          <p :if={!ServerUpdate.waiting?(s) && !s.error} class="text-success">
            <.icon name="hero-check-circle" class="size-4" /> {gettext("Up to date.")}
          </p>
          <p :if={s.restart} class="font-medium">
            {needs_restart(s)} {gettext("Installed but not in use until then:")}
            <bdi dir="ltr">{s.restart["what"]}</bdi>
          </p>
          <ul :if={s.packages != []} class="max-h-72 overflow-y-auto space-y-1">
            <li :for={p <- s.packages} class="flex flex-wrap items-center gap-2">
              <span dir="ltr" class="font-mono">{p["name"]} {p["old"]} → {p["new"]}</span>
              <span :if={p["security"]} class="badge badge-error badge-sm">
                {gettext("Security")}
              </span>
            </li>
          </ul>
        </div>
        <.button
          phx-click="check_updates"
          id="check-updates"
          phx-disable-with={gettext("Checking...")}
        >
          <.icon name="hero-arrow-path" class="size-4" /> {gettext("Check for updates")}
        </.button>
      </.section>
    </div>
    """
  end
end

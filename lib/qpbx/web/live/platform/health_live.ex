defmodule QPBX.Web.Platform.HealthLive do
  @moduledoc """
  The server's health checks, one row each: what it checks, its result, and when it last ran
  (every 10 seconds; "Check now" runs them at once). The same results feed `/health`, the
  dashboard and the health alerts. Under them the server itself (`QPBX.Web.ServerInfo`): the
  system, the cell's media servers with drain and put back (#31), the components' versions, the operating system updates waiting on every server, and the address and token an outside monitor uses for
  `/health/details` (the token sent to the browser only when shown).
  """
  use QPBX.Web, :live_view
  import QPBX.Web.Dashboard, only: [dot: 1]
  alias QPBX.Core
  alias QPBX.Telephony
  alias QPBX.Web.{Health, ServerInfo, ServerUpdatesParts}
  alias QPBX.Web.Platform.MediaServersParts

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: :timer.send_interval(10_000, :refresh)

    {:ok,
     socket
     |> assign(
       page_title: gettext("Server health"),
       system: ServerInfo.system(),
       rtp_ports: ServerInfo.rtp_ports(),
       versions: if(connected?(socket), do: ServerInfo.components(), else: %{}),
       token: nil,
       updates: Core.list_server_updates(),
       media: Telephony.media_servers()
     )
     |> load(Health.current())}
  end

  @impl true
  def handle_info(:refresh, socket),
    do:
      {:noreply,
       socket
       |> assign(updates: Core.list_server_updates(), media: Telephony.media_servers())
       |> load(Health.current())}

  @impl true
  def handle_event("show_token", _params, socket),
    do: {:noreply, assign(socket, token: Application.get_env(:qpbx, :health_token) || "")}

  def handle_event("check", _params, socket) do
    result = Health.run()
    :ok = Health.put(result)
    {:noreply, socket |> load(result) |> put_flash(:info, gettext("Checked just now."))}
  end

  def handle_event("drain", %{"host" => host, "on" => on}, socket) do
    on = on == "true"
    result = Telephony.drain_media(host, on, socket.assigns.current_account)
    {kind, text} = MediaServersParts.result(result, host, on)
    {:noreply, socket |> assign(media: Telephony.media_servers()) |> put_flash(kind, text)}
  end

  def handle_event("check_updates", _params, socket) do
    :ok = Core.check_server_updates(socket.assigns.current_account)

    {:noreply,
     put_flash(socket, :info, gettext("Checking. The result shows here in about a minute."))}
  end

  defp load(socket, health),
    do: assign(socket, health: health, components: Enum.sort_by(health.components, &elem(&1, 0)))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Server health")}
        <:subtitle>
          {gettext("Checked every 10 seconds; a change that holds for two checks raises an alert.")}
        </:subtitle>
        <:actions>
          <.button phx-click="check" id="check-now">
            <.icon name="hero-arrow-path" class="size-4" /> {gettext("Check now")}
          </.button>
        </:actions>
      </.header>

      <div class="flex flex-wrap items-center gap-3 text-sm" id="overall">
        <span class={["badge", overall_class(@health.status)]}>{health_label(@health.status)}</span>
        <span :if={@health.checked_at} class="text-muted">
          {gettext("Last check: %{time}",
            time: local_time(@health.checked_at, nil, :seconds)
          )}
        </span>
      </div>

      <.table id="components" rows={@components} row_id={fn {name, _} -> "component-#{name}" end}>
        <:col :let={{name, c}} label={gettext("Component")}>
          <div class="flex items-center gap-2 font-medium">
            <.dot status={to_string(c.status)} />{component(name)}
          </div>
          <.link
            :if={name == :backups}
            navigate={~p"/platform/health/backups"}
            id="backup-details"
            class="text-xs link link-primary"
          >
            {gettext("Details and logs")}
          </.link>
        </:col>
        <:col :let={{name, _}} label={gettext("What it checks")}>
          <span class="text-sm text-muted">{checks(name)}</span>
        </:col>
        <:col :let={{_, c}} label={gettext("Result")}>
          <span class="font-medium">{status(c.status)}</span>
          <span class="block text-xs text-muted" dir="ltr">{c.detail}</span>
        </:col>
      </.table>

      <div id="server" class="card bg-base-100 p-5">
        <.section title={gettext("Server")} icon="hero-server">
          <dl class="grid gap-x-6 gap-y-2 text-sm sm:grid-cols-[11rem_1fr]">
            <dt class="text-muted">{gettext("System")}</dt>
            <dd dir="ltr">{@system.os} · Linux {@system.kernel}</dd>
            <dt class="text-muted">{gettext("Up for")}</dt>
            <dd id="uptime">{uptime(@system.uptime)}</dd>
            <dt class="text-muted">{gettext("Load (1, 5, 15 min)")}</dt>
            <dd id="load" dir="ltr">
              {if @system.load, do: Enum.join(@system.load, " · ")}
              <span class="text-muted">{gettext("on %{n} CPUs", n: @system.cpus)}</span>
            </dd>
            <dt class="text-muted">{gettext("Memory")}</dt>
            <dd id="memory">{memory(@system.memory)}</dd>
            <dt :if={@rtp_ports} class="text-muted">{gettext("Audio ports (UDP)")}</dt>
            <dd :if={@rtp_ports} id="rtp-ports" dir="ltr">{@rtp_ports}</dd>
          </dl>
          <dl class="mt-2 grid gap-x-6 gap-y-2 text-sm sm:grid-cols-[11rem_1fr]" id="versions">
            <%= for {name, label} <- [freeswitch: "FreeSWITCH", kamailio: "Kamailio", postgresql: "PostgreSQL"] do %>
              <dt class="text-muted">{label}</dt>
              <dd dir="ltr" id={"version-#{name}"}>{@versions[name] || "—"}</dd>
            <% end %>
          </dl>
        </.section>

        <.section
          title={gettext("Outside monitoring")}
          icon="hero-signal"
          hint={
            gettext(
              "An uptime monitor can read every check as JSON from this address, with the token as a bearer token (Authorization: Bearer <token>). /health alone answers 200 or 503 with no token."
            )
          }
        >
          <p class="text-sm font-mono break-all" dir="ltr" id="monitor-url">
            {url(~p"/health/details")}
          </p>
          <div class="mt-2 flex items-center gap-2">
            <code :if={@token} id="monitor-token" class="text-sm break-all" dir="ltr">
              {if @token == "", do: gettext("No token set: /health/details is off."), else: @token}
            </code>
            <.button :if={!@token} id="show-token" phx-click="show_token">
              <.icon name="hero-eye" class="size-4" /> {gettext("Show the token")}
            </.button>
          </div>
        </.section>
      </div>

      <MediaServersParts.media_servers servers={@media} />

      <ServerUpdatesParts.details servers={@updates} />
    </Layouts.app>
    """
  end

  defp uptime(nil), do: "—"

  defp uptime(seconds) do
    days = div(seconds, 86_400)
    hours = div(rem(seconds, 86_400), 3600)
    gettext("%{days} d %{hours} h", days: days, hours: hours)
  end

  defp memory(%{total: total, available: free}) when is_integer(total) and is_integer(free),
    do: gettext("%{free} GB free of %{total} GB", free: gb(free), total: gb(total))

  defp memory(_), do: "—"

  defp gb(bytes), do: :erlang.float_to_binary(bytes / 1_073_741_824, decimals: 1)

  defp overall_class("ok"), do: "badge-success"
  defp overall_class("degraded"), do: "badge-warning"
  defp overall_class(_), do: "badge-error"

  defp status(:ok), do: gettext("OK")
  defp status(:warning), do: gettext("Warning")
  defp status(:error), do: gettext("Error")
  defp status(:not_configured), do: gettext("Not set up")
  defp status(other), do: to_string(other)

  @doc false
  def component(:postgres), do: "PostgreSQL"
  def component(:freeswitch), do: "FreeSWITCH"
  def component(:kamailio), do: "Kamailio"
  def component(:nginx), do: "nginx"
  def component(:firewall), do: gettext("Firewall")
  def component(:disk), do: gettext("Disk space")
  def component(:certificate), do: gettext("Certificates")
  def component(:backups), do: gettext("Backups")
  def component(:oban_backlog), do: gettext("Background jobs")
  def component(:trunk_registrations), do: gettext("Trunks")
  def component(:sip_dns), do: gettext("SIP DNS")
  def component(:emergency), do: gettext("Emergency calls")
  def component(other), do: to_string(other)

  defp checks(:postgres), do: gettext("The database answers a query.")

  defp checks(:freeswitch),
    do: gettext("FreeSWITCH (calls, voicemail, fax) accepts a connection on its event socket.")

  defp checks(:kamailio),
    do: gettext("Kamailio (the SIP edge every phone and carrier talks to) answers.")

  defp checks(:nginx),
    do:
      gettext(
        "nginx (the portal, the API and phone provisioning over HTTPS) accepts connections."
      )

  defp checks(:firewall),
    do:
      gettext(
        "The firewall helper took the allow and block lists in its last update (every minute and on each change)."
      )

  defp checks(:disk),
    do:
      gettext("Free space on the system and data disks: a warning under 15%, an error under 5%.")

  defp checks(:certificate),
    do:
      gettext(
        "The TLS certificates (the portal's and each organization's) are valid for 14 more days."
      )

  defp checks(:backups),
    do: gettext("Last night's database and file backups succeeded (a warning after 26 hours).")

  defp checks(:oban_backlog),
    do: gettext("Background jobs (emails, webhooks) waiting to run: a warning over 1,000.")

  defp checks(:trunk_registrations),
    do: gettext("Every carrier trunk has an address answering, or is registered.")

  defp checks(:sip_dns),
    do:
      gettext(
        "A cell's SIP name lists every edge in DNS (SRV for TLS, TCP and UDP), site A's preferred."
      )

  defp checks(:emergency),
    do:
      gettext(
        "Every country companies are in has an emergency route, and each route's trunk is switched on and up."
      )

  defp checks(_), do: ""
end

defmodule QPBX.Web.Tenant.RecordingsLive do
  @moduledoc """
  Call recordings (`/app/recordings`): listen, download; tenant admins also remove them and set
  when calls are recorded (the tenant's default, and an extension's or a route's own). A user
  sees the recordings of their own extension's calls. `?id=` opens on one recording (from the
  call history).
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.User

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    admin? = User.role(socket.assigns.current_account) == "tenant_admin"
    tenant = Core.my_tenant(scope) |> QPBX.Repo.preload(:plan)

    socket =
      assign(socket,
        page_title: gettext("Recordings"),
        admin?: admin?,
        planned?: Core.plan_feature?(tenant, "recording"),
        timezone: tenant.timezone,
        focus: nil
      )

    socket =
      if admin?,
        do:
          assign(socket,
            extensions: Core.list_extensions(scope),
            routes: Core.list_routes(scope),
            policies: Core.recording_policies(scope)
          ),
        else: socket

    {:ok, load(socket)}
  end

  defp load(socket),
    do: assign(socket, recordings: Telephony.list_recordings(socket.assigns.current_scope))

  @impl true
  def handle_params(params, _uri, socket), do: {:noreply, assign(socket, focus: params["id"])}

  @impl true
  def handle_event("delete", %{"id" => id}, %{assigns: %{admin?: true}} = socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Telephony.delete_recording(scope, id, actor) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, gettext("Recording removed.")) |> load()}
      _ -> {:noreply, socket}
    end
  end

  # One rule changed: the tenant's default, or an extension's or a route's ("" follows the default).
  def handle_event(
        "rule",
        %{"type" => type, "target" => target, "mode" => mode},
        %{assigns: %{admin?: true}} = socket
      ) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    target = if target == "", do: nil, else: target
    mode = if mode == "", do: nil, else: mode

    case Core.set_recording_policy(scope, type, target, mode, actor) do
      {:ok, policies} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Recording rule saved."))
         |> assign(policies: policies)}

      _ ->
        {:noreply, put_flash(socket, :error, gettext("That rule could not be saved."))}
    end
  end

  defp local(at, tz) do
    case DateTime.shift_zone(at, tz) do
      {:ok, l} -> Calendar.strftime(l, "%d/%m %H:%M")
      _ -> Calendar.strftime(at, "%d/%m %H:%M")
    end
  end

  defp duration(s),
    do: "#{div(s, 60)}:#{s |> rem(60) |> Integer.to_string() |> String.pad_leading(2, "0")}"

  defp mode_label("always"), do: gettext("Always")
  defp mode_label("never"), do: gettext("Never")
  defp mode_label("on_demand"), do: gettext("On demand (*1 during the call)")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      locale={@locale}
      current_account={@current_account}
      unread={assigns[:unread]}
      idle_timeout={@idle_timeout}
    >
      <.header>
        {gettext("Recordings")}
        <:subtitle>
          {if @admin?,
            do: gettext("Recorded calls of the company. When calls are recorded is set below."),
            else: gettext("Recorded calls of your extension.")}
        </:subtitle>
      </.header>

      <p
        :if={!@planned?}
        class="rounded-[10px] border border-hairline bg-base-100 p-4 text-sm"
        id="not-in-plan"
      >
        <.icon name="hero-information-circle" class="size-4 align-[-2px]" />
        {gettext("Call recording is not part of your plan; calls are not recorded.")}
      </p>

      <.live_component
        module={PagedTable}
        id="recordings"
        rows={@recordings}
        search={&"#{&1.from} #{&1.to}"}
        placeholder={gettext("Search by number")}
        empty={gettext("No recordings yet.")}
        focus={@focus}
      >
        <:col :let={r} label={gettext("Call")}>
          <span class="text-sm font-medium" dir="ltr">{r.from} → {r.to}</span>
          <span class="block text-xs text-muted" dir="ltr">
            {local(r.started_at, @timezone)} · {duration(r.duration)}
          </span>
        </:col>
        <:col :let={r} label={gettext("Listen")}>
          <audio controls preload="none" class="h-8 max-w-64" src={~p"/app/recordings/#{r.id}/audio"}>
          </audio>
        </:col>
        <:action :let={r}>
          <a
            href={~p"/app/recordings/#{r.id}/audio?download=1"}
            class="btn btn-ghost btn-xs"
            id={"download-#{r.id}"}
          >
            <.icon name="hero-arrow-down-tray" class="size-4" /> {gettext("Download")}
          </a>
        </:action>
        <:action :let={r}>
          <.link
            :if={@admin?}
            phx-click="delete"
            phx-value-id={r.id}
            id={"delete-#{r.id}"}
            class="btn btn-ghost btn-xs text-error"
            data-confirm={gettext("Remove this recording?")}
          >
            <.icon name="hero-trash" class="size-4" /> {gettext("Remove")}
          </.link>
        </:action>
      </.live_component>

      <section
        :if={@admin?}
        id="recording-rules"
        class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 sm:p-6"
      >
        <.section
          title={gettext("When calls are recorded")}
          icon="hero-microphone"
          hint={
            gettext(
              "The most specific rule wins: the extension called, then the calling extension, then the route, then the company's."
            )
          }
        >
          <div class="divide-y divide-base-200">
            <.rule
              label={gettext("The company (all calls)")}
              type="tenant"
              target=""
              value={@policies.tenant}
              follow={false}
            />
            <.rule
              :for={e <- @extensions}
              label={"#{e.number} #{e.name}"}
              type="extension"
              target={e.id}
              value={@policies.extensions[e.id]}
              follow={true}
            />
            <.rule
              :for={r <- @routes}
              label={gettext("Route: %{name}", name: r.name)}
              type="route"
              target={r.id}
              value={@policies.routes[r.id]}
              follow={true}
            />
          </div>
        </.section>
      </section>
    </Layouts.app>
    """
  end

  attr :label, :string, required: true
  attr :type, :string, required: true
  attr :target, :string, required: true
  attr :value, :string, default: nil
  attr :follow, :boolean, default: true

  defp rule(assigns) do
    ~H"""
    <form
      phx-change="rule"
      id={"rule-#{@type}-#{@target}"}
      class="flex flex-wrap items-center justify-between gap-3 py-2"
    >
      <input type="hidden" name="type" value={@type} />
      <input type="hidden" name="target" value={@target} />
      <span class="text-sm" dir="auto">{@label}</span>
      <select name="mode" class="select select-sm w-64">
        <option :if={@follow} value="" selected={is_nil(@value)}>
          {gettext("Like the company")}
        </option>
        <option :for={m <- Core.recording_modes()} value={m} selected={@value == m}>
          {mode_label(m)}
        </option>
      </select>
    </form>
    """
  end
end

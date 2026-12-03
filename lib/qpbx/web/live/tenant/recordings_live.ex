defmodule QPBX.Web.Tenant.RecordingsLive do
  @moduledoc """
  Call recordings (`/app/recordings`): search (dates, number, extension, direction), listen,
  download; tenant admins also remove them, set when calls are recorded (the tenant's default,
  and an extension's or a route's own) and how long they are kept. A user sees the recordings
  of their own extension's calls. `?id=` opens on one recording (from the call history).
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
        focus: nil,
        filters: %{},
        filter_error: nil
      )

    socket =
      if admin?,
        do:
          assign(socket,
            extensions: Core.list_extensions(scope),
            routes: Core.list_routes(scope),
            policies: Core.recording_policies(scope),
            retention: Core.recording_retention(scope)
          ),
        else: socket

    {:ok, load(socket)}
  end

  defp load(socket) do
    case Telephony.list_recordings(socket.assigns.current_scope, socket.assigns.filters) do
      {:error, message} -> assign(socket, recordings: [], filter_error: message)
      list -> assign(socket, recordings: list, filter_error: nil)
    end
  end

  @impl true
  def handle_params(params, _uri, socket), do: {:noreply, assign(socket, focus: params["id"])}

  @filters ~w(after before number extension direction)

  @impl true
  def handle_event("filter", %{"f" => f}, socket),
    do: {:noreply, socket |> assign(filters: Map.take(f, @filters)) |> load()}

  def handle_event("retention", %{"days" => days}, %{assigns: %{admin?: true}} = socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns
    days = if days == "", do: nil, else: days

    case Core.set_recording_retention(scope, days, actor) do
      {:ok, r} ->
        {:noreply,
         socket |> put_flash(:info, gettext("Retention saved.")) |> assign(retention: r)}

      {:error, cs} ->
        {:noreply, put_flash(socket, :error, retention_error(cs, socket.assigns.retention))}
    end
  end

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

  defp retention_error(_cs, %{max: nil}), do: gettext("Days: 1 to 3650.")

  defp retention_error(_cs, %{max: max}),
    do: gettext("Days: 1 to %{max} (your plan's most).", max: max)

  defp direction_label("inbound"), do: gettext("Incoming")
  defp direction_label("outbound"), do: gettext("Outgoing")
  defp direction_label("internal"), do: gettext("Internal")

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

      <.form
        for={%{}}
        as={:f}
        id="recording-filter"
        phx-change="filter"
        class="flex flex-wrap items-end gap-3 mb-4"
      >
        <label class="text-xs text-muted">
          {gettext("From")}
          <input type="date" name="f[after]" value={@filters["after"]} class="input input-sm block" />
        </label>
        <label class="text-xs text-muted">
          {gettext("To")}
          <input type="date" name="f[before]" value={@filters["before"]} class="input input-sm block" />
        </label>
        <label class="text-xs text-muted">
          {gettext("Number")}
          <input
            type="search"
            name="f[number]"
            value={@filters["number"]}
            phx-debounce="400"
            dir="ltr"
            class="input input-sm block w-40"
          />
        </label>
        <label :if={@admin?} class="text-xs text-muted">
          {gettext("Extension")}
          <select name="f[extension]" class="select select-sm block">
            <option value="">{gettext("Any")}</option>
            <option
              :for={e <- @extensions}
              value={e.number}
              selected={@filters["extension"] == e.number}
            >
              {e.number} {e.name}
            </option>
          </select>
        </label>
        <label class="text-xs text-muted">
          {gettext("Direction")}
          <select name="f[direction]" class="select select-sm block">
            <option value="">{gettext("Any")}</option>
            <option
              :for={d <- Telephony.recording_directions()}
              value={d}
              selected={@filters["direction"] == d}
            >
              {direction_label(d)}
            </option>
          </select>
        </label>
        <p :if={@filter_error} id="filter-error" class="text-sm text-error w-full">{@filter_error}</p>
      </.form>

      <.live_component
        module={PagedTable}
        id="recordings"
        rows={@recordings}
        empty={
          if @filters |> Map.values() |> Enum.any?(&(&1 not in [nil, ""])),
            do: gettext("No recordings match."),
            else: gettext("No recordings yet.")
        }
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

      <section
        :if={@admin?}
        id="recording-retention"
        class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-5 sm:p-6 mt-6"
      >
        <.section
          title={gettext("How long recordings are kept")}
          icon="hero-clock"
          hint={retention_hint(@retention)}
        >
          <form phx-submit="retention" id="retention-form" class="flex flex-wrap items-center gap-3">
            <input
              type="number"
              name="days"
              min="1"
              max={@retention.max || 3650}
              value={@retention.days}
              placeholder={@retention.max && to_string(@retention.max)}
              class="input input-sm w-32"
            />
            <span class="text-sm">{gettext("days")}</span>
            <.button>{gettext("Save")}</.button>
          </form>
        </.section>
      </section>
    </Layouts.app>
    """
  end

  defp retention_hint(%{max: nil, days: nil}),
    do:
      gettext(
        "Kept with no time limit (only your plan's storage applies). Set days to remove older recordings every night."
      )

  defp retention_hint(%{max: max, days: nil}),
    do:
      gettext(
        "Kept %{days} days, your plan's most. You can choose fewer; older ones are removed every night.",
        days: max
      )

  defp retention_hint(%{in_force: days}),
    do:
      gettext("Kept %{days} days; older ones are removed every night. Empty: your plan's.",
        days: days
      )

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

defmodule QPBX.Web.Tenant.ExtensionDevices do
  @moduledoc """
  An extension's devices (on `QPBX.Web.Tenant.ExtensionLive`): the list with each device's
  provisioning status, adding one, a new password, removing, "Provision now" (SIP NOTIFY
  check-sync through `QPBX.Edge`), a mobile app's UnifiedPush address (`DevicePushParts`), and how
  to point a phone at this server. A new device's SIP
  password is shown once, right after it is created or reset, and never again. Changes are
  sent to the page (`{:devices_changed, ext}`) so its header follows, and so are flash messages
  (`{:flash, kind, message}`).
  """
  use QPBX.Web, :live_component
  alias QPBX.Core
  alias QPBX.Web.LiveHelpers
  alias QPBX.Web.Tenant.DeviceProvisioningParts, as: Prov
  alias QPBX.Web.Tenant.{DevicePushParts, LocationParts}

  @impl true
  def mount(socket),
    do:
      {:ok,
       assign(socket,
         secret: nil,
         device_form: new_form(),
         editing: nil,
         extensions: [],
         push_device: nil,
         push_error: nil
       )}

  @impl true
  # A registration may also move a device to an office network's location.
  def update(%{registration: e}, socket),
    do:
      {:ok,
       assign(socket,
         online: LiveHelpers.online_after(socket.assigns.online, e),
         now: LocationParts.now_of(socket.assigns.ext.devices)
       )}

  def update(assigns, socket) do
    socket = assign(socket, assigns)
    domain = socket.assigns.account.tenant.sip_domain

    {:ok,
     assign(socket,
       fetches: fetches(socket.assigns.scope, socket.assigns.ext),
       locations: Core.list_locations(socket.assigns.scope),
       now: LocationParts.now_of(socket.assigns.ext.devices),
       # SIP user names registered now (Kamailio's memory), as on the extensions list.
       online: for({u, ^domain} <- QPBX.Edge.registered_devices(), do: u)
     )}
  end

  defp new_form, do: to_form(Core.change_device(%{"kind" => "desk_phone"}))

  defp reload(socket) do
    ext = Core.get_extension!(socket.assigns.scope, socket.assigns.ext.id)
    send(self(), {:devices_changed, ext})

    assign(socket,
      ext: ext,
      fetches: fetches(socket.assigns.scope, ext),
      now: LocationParts.now_of(ext.devices)
    )
  end

  # The page shows flash messages: a component's own would not appear.
  defp flash(socket, kind, message) do
    send(self(), {:flash, kind, message})
    socket
  end

  defp fetches(scope, ext),
    do: QPBX.Provisioning.last_fetches(scope, Enum.map(ext.devices, & &1.id))

  @impl true
  def handle_event("add_device", %{"device" => params}, socket) do
    %{scope: scope, account: actor, ext: ext} = socket.assigns

    case Core.add_device(scope, ext, params, actor) do
      {:ok, device, password} ->
        {:noreply,
         socket
         |> assign(secret: %{username: device.sip_credential.username, password: password})
         |> assign(device_form: new_form())
         |> reload()}

      {:error, cs} ->
        {:noreply, assign(socket, device_form: to_form(Map.put(cs, :action, :insert)))}
    end
  end

  def handle_event("reset_device", %{"id" => id}, socket) do
    %{scope: scope, account: actor} = socket.assigns
    {:ok, _device, password} = Core.reset_device_password(scope, id, actor)
    device = Enum.find(socket.assigns.ext.devices, &(&1.id == id))

    {:noreply,
     socket
     |> assign(secret: %{username: device.sip_credential.username, password: password})
     |> reload()}
  end

  # A provisioned phone's keys (QPBX.Core.save_device_keys/4): its next fetch brings them.
  def handle_event("edit", %{"id" => id}, socket) do
    {:noreply,
     assign(socket,
       editing: Enum.find(socket.assigns.ext.devices, &(&1.id == id)),
       extensions: Core.list_extensions(socket.assigns.scope)
     )}
  end

  def handle_event("cancel", _, socket),
    do: {:noreply, assign(socket, editing: nil, push_device: nil, push_error: nil)}

  def handle_event("set_kind", %{"device" => id, "kind" => kind}, socket) do
    %{scope: scope, account: actor} = socket.assigns

    case Core.set_device_kind(scope, id, kind, actor) do
      {:ok, _} -> {:noreply, socket |> flash(:info, gettext("Kind changed.")) |> reload()}
      {:error, _} -> {:noreply, flash(socket, :error, gettext("That kind cannot be set here."))}
    end
  end

  def handle_event("set_location", %{"device" => id, "location_id" => loc}, socket) do
    %{scope: scope, account: actor} = socket.assigns

    {kind, message} =
      LocationParts.result(
        Core.set_device_location(scope, id, LiveHelpers.blank_to_nil(loc), actor)
      )

    {:noreply, socket |> flash(kind, message) |> reload()}
  end

  def handle_event("edit_push", %{"id" => id}, socket),
    do:
      {:noreply,
       assign(socket, push_device: Enum.find(socket.assigns.ext.devices, &(&1.id == id)))}

  def handle_event("save_push", %{"push" => text}, socket) when text != "",
    do: put_push(socket, text, gettext("Push address saved."))

  def handle_event("save_push", _, socket),
    do: {:noreply, assign(socket, push_error: gettext("Paste the address first."))}

  def handle_event("remove_push", _, socket),
    do: put_push(socket, nil, gettext("Push address removed."))

  def handle_event("save_keys", %{"keys" => rows}, socket) do
    keys =
      for {n, %{"extension" => ext} = row} <- rows,
          ext != "",
          do: %{position: String.to_integer(n), extension: ext, label: row["label"]}

    %{scope: scope, account: actor, editing: device} = socket.assigns

    case Core.save_device_keys(scope, device.id, keys, actor) do
      {:ok, _} ->
        {:noreply,
         socket
         |> flash(
           :info,
           gettext(
             "Keys saved. The phone gets them at its next fetch, or now with Provision now."
           )
         )
         |> assign(editing: nil)
         |> reload()}

      {:error, _} ->
        {:noreply, flash(socket, :error, gettext("Those keys could not be saved."))}
    end
  end

  # A provisioned phone fetches its settings again now (QPBX.Provisioning.provision_now/2).
  def handle_event("provision_now", %{"id" => id}, socket) do
    socket =
      case QPBX.Provisioning.provision_now(socket.assigns.scope, id) do
        :ok ->
          flash(
            socket,
            :info,
            gettext("Sent. The phone fetches its settings now; it may restart.")
          )

        {:error, {:refused, codes}} ->
          flash(
            socket,
            :error,
            gettext("The phone refused the request (%{codes}).", codes: Enum.join(codes, ", "))
          )

        {:error, _} ->
          flash(
            socket,
            :error,
            gettext("The phone is not registered, so it cannot be told. Reboot it instead.")
          )
      end

    {:noreply, socket}
  end

  def handle_event("delete_device", %{"id" => id}, socket) do
    {:ok, _} =
      Core.delete_device(socket.assigns.scope, id, socket.assigns.account)

    {:noreply,
     socket
     |> flash(:info, gettext("Device removed. Its SIP login no longer works."))
     |> assign(secret: nil)
     |> reload()}
  end

  # Tracking typed values on the server is what lets the form clear after an add.
  def handle_event("validate_device", %{"device" => params}, socket),
    do: {:noreply, assign(socket, device_form: to_form(Core.change_device(params)))}

  def handle_event("hide_secret", _, socket), do: {:noreply, assign(socket, secret: nil)}

  defp kind_label("desk_phone"), do: gettext("Desk phone")
  defp kind_label("softphone"), do: gettext("Softphone")
  defp kind_label("ata"), do: gettext("Analog adapter (ATA)")
  defp kind_label("mobile"), do: gettext("Mobile app")

  defp put_push(socket, text, done) do
    %{scope: scope, account: actor, push_device: device} = socket.assigns

    case Core.put_device_push(scope, device.id, text, actor) do
      {:ok, _} ->
        {:noreply,
         socket |> flash(:info, done) |> assign(push_device: nil, push_error: nil) |> reload()}

      {:error, _} ->
        {:noreply,
         assign(socket,
           push_error:
             gettext(
               "That is not a push address. Copy it again from the app (it starts with {\"endpoint\")."
             )
         )}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <div
        :if={@secret}
        class="rounded-[12px] border border-warning/50 bg-warm-pale p-4 space-y-2"
        id="device-secret"
        role="alert"
      >
        <p class="font-semibold text-warm-ink">
          {gettext("Copy this password now. It is shown only once.")}
        </p>
        <dl class="grid grid-cols-[auto_1fr] gap-x-4 gap-y-1 text-sm">
          <dt class="text-muted">{gettext("SIP user")}</dt>
          <dd><code dir="ltr" id="secret-username" class="select-all">{@secret.username}</code></dd>
          <dt class="text-muted">{gettext("Password")}</dt>
          <dd><code dir="ltr" id="secret-password" class="select-all">{@secret.password}</code></dd>
          <dt class="text-muted">{gettext("SIP domain")}</dt>
          <dd><code dir="ltr" class="select-all">{@account.tenant.sip_domain}</code></dd>
          <%= if proxy = QPBX.Provisioning.sip_proxy() do %>
            <dt class="text-muted">{gettext("Outbound proxy")}</dt>
            <dd><code dir="ltr" class="select-all" id="secret-proxy">{proxy}</code></dd>
          <% end %>
        </dl>
        <button class="btn btn-sm" phx-click="hide_secret" phx-target={@myself}>
          {gettext("Done")}
        </button>
      </div>

      <.section
        title={gettext("Devices")}
        icon="hero-device-phone-mobile"
        hint={gettext("Each device has its own SIP login; all of them ring together.")}
      >
        <div class="space-y-4">
          <.link
            :if={@ext.devices != []}
            navigate={~p"/app/extensions/#{@ext.id}/registrations"}
            class="btn btn-ghost btn-sm"
            id="registrations-link"
          >
            <.icon name="hero-signal" class="size-4" /> {gettext("Registration history")}
          </.link>
          <.live_component
            module={PagedTable}
            id="devices"
            rows={@ext.devices}
            empty={gettext("No devices yet. Add one below.")}
          >
            <:col :let={d} label={gettext("Device")}>
              <span class="font-medium">{if d.label == "", do: "—", else: d.label}</span>
              <span class="block text-xs text-muted" dir="ltr">{d.sip_credential.username}</span>
            </:col>
            <:col :let={d} label={gettext("Status")}>
              <span class="flex items-center gap-2 whitespace-nowrap" id={"online-#{d.id}"}>
                <span class={[
                  "size-2 shrink-0 rounded-full",
                  if(d.sip_credential.username in @online, do: "bg-success", else: "bg-base-300")
                ]}>
                </span>
                {if d.sip_credential.username in @online,
                  do: gettext("Online"),
                  else: gettext("Offline")}
              </span>
            </:col>
            <:col :let={d} label={gettext("Kind")}>
              <form
                :if={d.kind != "ata"}
                phx-change="set_kind"
                phx-target={@myself}
                id={"kind-#{d.id}"}
              >
                <input type="hidden" name="device" value={d.id} />
                <select name="kind" class="select select-sm" aria-label={gettext("Kind")}>
                  <option
                    :for={k <- ~w(desk_phone softphone mobile)}
                    value={k}
                    selected={k == d.kind}
                  >
                    {kind_label(k)}
                  </option>
                </select>
              </form>
              <.chip :if={d.kind == "ata"} tone={:plain}>{kind_label(d.kind)}</.chip>
              <span :if={d.port} class="text-xs text-muted">
                {if d.kind == "ata",
                  do: gettext("port %{n}", n: d.port),
                  else: gettext("handset %{n}", n: d.port)}
              </span>
            </:col>
            <:col :let={d} label={gettext("Location")}>
              <LocationParts.device_location
                device={d}
                now={@now[d.id]}
                locations={@locations}
                target={@myself}
              />
            </:col>
            <:col :let={d} label={gettext("MAC")}>
              <span class="text-sm font-mono" dir="ltr">{QPBX.Web.UI.mac(d.mac)}</span>
            </:col>
            <:col :let={d} label={gettext("Provisioning")}>
              <Prov.status device={d} fetch={@fetches[d.id]} tz={@tz} />
            </:col>
            <:action :let={d}>
              <.link
                :if={d.mac}
                phx-click="edit"
                phx-target={@myself}
                phx-value-id={d.id}
                id={"keys-#{d.id}"}
                class="btn btn-ghost btn-xs btn-square tooltip"
                data-tip={gettext("Keys")}
                aria-label={gettext("Keys")}
              >
                <.icon name="hero-squares-2x2" class="size-4" />
              </.link>
            </:action>
            <:action :let={d}>
              <.link
                :if={d.mac}
                phx-click="provision_now"
                phx-target={@myself}
                phx-value-id={d.id}
                id={"provision-#{d.id}"}
                class="btn btn-ghost btn-xs btn-square tooltip"
                data-tip={gettext("Provision now")}
                aria-label={gettext("Provision now")}
              >
                <.icon name="hero-arrow-path" class="size-4" />
              </.link>
            </:action>
            <:action :let={d}>
              <.link
                :if={d.kind in ~w(mobile softphone)}
                phx-click="edit_push"
                phx-target={@myself}
                phx-value-id={d.id}
                id={"push-#{d.id}"}
                class={[
                  "btn btn-ghost btn-xs btn-square tooltip",
                  Core.device_push?(d) && "text-success"
                ]}
                data-tip={gettext("UnifiedPush")}
                aria-label={gettext("UnifiedPush")}
              >
                <.icon name="hero-bell-alert" class="size-4" />
              </.link>
            </:action>
            <:action :let={d}>
              <.link
                phx-click="reset_device"
                phx-target={@myself}
                phx-value-id={d.id}
                id={"reset-#{d.id}"}
                class="btn btn-ghost btn-xs btn-square tooltip"
                data-tip={gettext("New password")}
                aria-label={gettext("New password")}
                data-confirm={
                  gettext("Make a new password? The device stops working until it gets the new one.")
                }
              >
                <.icon name="hero-key" class="size-4" />
              </.link>
            </:action>
            <:action :let={d}>
              <.link
                phx-click="delete_device"
                phx-target={@myself}
                phx-value-id={d.id}
                id={"delete-device-#{d.id}"}
                class="btn btn-ghost btn-xs text-error btn-square tooltip"
                data-tip={gettext("Remove")}
                aria-label={gettext("Remove")}
                data-confirm={gettext("Remove device %{label}?", label: d.label)}
              >
                <.icon name="hero-trash" class="size-4" />
              </.link>
            </:action>
          </.live_component>

          <Prov.keys_editor
            :if={@editing}
            device={@editing}
            extensions={@extensions}
            number={@ext.number}
            codes={Core.feature_codes(@scope)}
            target={@myself}
          />
          <DevicePushParts.editor
            :if={@push_device}
            device={@push_device}
            error={@push_error}
            target={@myself}
          />

          <.form
            for={@device_form}
            id="device-form"
            phx-change="validate_device"
            phx-target={@myself}
            phx-submit="add_device"
          >
            <div class="grid sm:grid-cols-2 lg:grid-cols-[2fr_1fr_1fr_1fr_auto_auto] gap-x-4 items-end">
              <.input
                field={@device_form[:label]}
                label={gettext("Label (e.g. desk; empty: login is the extension number)")}
                dir="ltr"
              />
              <.input
                field={@device_form[:kind]}
                type="select"
                label={gettext("Kind")}
                options={Enum.map(Core.Device.kinds(), &{kind_label(&1), &1})}
              />
              <.input
                field={@device_form[:mac]}
                label={gettext("MAC (optional)")}
                dir="ltr"
                placeholder="00:0B:82:12:34:56"
                phx-hook=".MacInput"
              />
              <.input field={@device_form[:model]} label={gettext("Model (optional)")} />
              <.input
                :if={@device_form[:kind].value == "ata"}
                field={@device_form[:port]}
                type="select"
                label={gettext("Port")}
                options={[{"1", 1}, {"2", 2}]}
              />
              <.input
                :if={@device_form[:kind].value in [nil, "", "desk_phone"]}
                field={@device_form[:port]}
                type="select"
                label={gettext("DECT handset (optional)")}
                options={[{gettext("Not a DECT base"), ""} | Enum.map(1..10, &{"#{&1}", &1})]}
              />
              <.button variant="primary" class="mb-2">
                <.icon name="hero-plus" class="size-4" /> {gettext("Add device")}
              </.button>
            </div>
          </.form>
          <Prov.guide prov_url={@prov_url} />
        </div>
      </.section>
    </div>
    """
  end
end

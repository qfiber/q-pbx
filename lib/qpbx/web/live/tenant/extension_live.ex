defmodule QPBX.Web.Tenant.ExtensionLive do
  @moduledoc """
  Tenant admin: one extension's call features; its devices are `QPBX.Web.Tenant.ExtensionDevices`.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.NumberInput
  alias QPBX.Web.Tenant.ExtensionDevices

  @number_fields ~w(external_caller_id forward_always forward_busy forward_no_answer follow_me_numbers)

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    ext = Core.get_extension!(socket.assigns.current_scope, id)
    if connected?(socket), do: QPBX.Events.subscribe(QPBX.Events.ExtensionRegistration)

    {:ok,
     socket
     |> assign(
       page_title: gettext("Extension %{number}", number: ext.number),
       ext: ext,
       # Call types (audio, fax, mixed) are offered when the plan includes fax.
       fax?: Core.plan_feature?(Core.get_tenant(ext.tenant_id), "fax"),
       fax_boxes: Core.list_fax_boxes(socket.assigns.current_scope),
       prompts: QPBX.Telephony.list_prompts(socket.assigns.current_scope),
       locations: Core.list_locations(socket.assigns.current_scope),
       push?: QPBX.Notify.push_enabled?() or Enum.any?(ext.devices, &Core.device_push?/1),
       prov_url: String.replace(QPBX.Web.Endpoint.url(), ~r{\Ahttps?://}, "") <> "/prov",
       tz: socket.assigns.current_account.tenant.timezone
     )
     |> assign(form: ext_form(Core.change_extension(ext)))}
  end

  defp ext_form(cs) do
    follow = cs |> Ecto.Changeset.get_field(:follow_me_numbers) |> Enum.join(", ")

    to_form(cs, as: :extension)
    |> Map.update!(:params, &Map.put_new(&1, "follow_me_text", follow))
  end

  @impl true
  def handle_event("save", %{"extension" => params}, socket) do
    %{current_scope: scope, current_account: actor, ext: ext} = socket.assigns

    params =
      params
      |> Map.put("follow_me_numbers", NumberInput.split(params["follow_me_text"]))
      |> NumberInput.normalize(scope, @number_fields)

    case Core.update_extension(scope, ext, params, actor) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, gettext("Saved.")) |> reload()}
      {:error, cs} -> {:noreply, assign(socket, form: ext_form(Map.put(cs, :action, :update)))}
    end
  end

  def handle_event("delete", _, socket) do
    # Its voicemail first: messages and greetings are files the database cascade cannot remove.
    :ok =
      QPBX.Telephony.delete_mailbox(
        socket.assigns.current_scope,
        socket.assigns.ext.id,
        socket.assigns.current_account
      )

    {:ok, ext} =
      Core.delete_extension(
        socket.assigns.current_scope,
        socket.assigns.ext,
        socket.assigns.current_account
      )

    {:noreply,
     socket
     |> put_flash(:info, gettext("Extension %{number} deleted.", number: ext.number))
     |> push_navigate(to: ~p"/app/extensions")}
  end

  @impl true
  # QPBX.Web.Tenant.ExtensionDevices changed the devices: the header's count follows.
  def handle_info({:devices_changed, ext}, socket), do: {:noreply, assign(socket, ext: ext)}

  def handle_info({:flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  # One of its devices registered or dropped: the devices table follows without a reload.
  def handle_info({:event, %QPBX.Events.ExtensionRegistration{} = e}, socket) do
    if e.extension_id == socket.assigns.ext.id,
      do: send_update(ExtensionDevices, id: "devices-section", registration: e)

    {:noreply, socket}
  end

  defp reload(socket) do
    ext = Core.get_extension!(socket.assigns.current_scope, socket.assigns.ext.id)

    assign(socket, ext: ext, form: ext_form(Core.change_extension(ext)))
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <header class="flex flex-wrap items-center justify-between gap-3 pb-2">
        <div class="flex items-center gap-3 min-w-0">
          <span class="h-12 min-w-12 px-2.5 shrink-0 rounded-[12px] bg-accent-pale text-secondary grid place-items-center text-lg font-semibold tabular-nums">
            {@ext.number}
          </span>
          <div class="min-w-0">
            <h1 class="text-2xl font-semibold leading-tight tracking-tight truncate">{@ext.name}</h1>
            <p class="mt-1 text-sm text-muted">
              {gettext("Extension %{number}", number: @ext.number)} · {ngettext(
                "1 device",
                "%{count} devices",
                length(@ext.devices)
              )}
            </p>
          </div>
        </div>
        <div class="flex gap-2">
          <.link
            navigate={~p"/app/extensions/#{@ext.id}/voicemail"}
            class="btn btn-ghost btn-sm"
            id="ext-voicemail"
          >
            <.icon name="hero-inbox" class="size-4" /> {gettext("Voicemail")}
          </.link>
          <.link navigate={~p"/app/extensions"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" />
            {gettext("All extensions")}
          </.link>
        </div>
      </header>

      <.live_component
        module={ExtensionDevices}
        id="devices-section"
        ext={@ext}
        scope={@current_scope}
        account={@current_account}
        tz={@tz}
        prov_url={@prov_url}
      />

      <.form for={@form} id="extension-form" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section title={gettext("Call features")} icon="hero-phone">
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input field={@form[:name]} label={gettext("Name")} required />
              <.input
                field={@form[:external_caller_id]}
                label={gettext("Outside caller ID (one of your numbers)")}
                dir="ltr"
              />
              <div>
                <.input
                  field={@form[:announce_prompt_id]}
                  type="select"
                  label={gettext("Recording the called party hears first (outside calls)")}
                  prompt={gettext("None")}
                  options={Enum.map(@prompts, &{&1.name, &1.id})}
                />
                <p class="text-xs text-base-content/70 -mt-1 mb-2">
                  {gettext(
                    "Keep it short: the caller hears ringing until it ends. Only its first %{n} seconds are played.",
                    n: Core.call_settings(@current_scope).announce_max_seconds
                  )}
                </p>
              </div>
              <.input
                field={@form[:location_id]}
                type="select"
                label={gettext("Location (for emergency calls)")}
                prompt={gettext("The company's default")}
                options={Enum.map(@locations, &{&1.name, &1.id})}
              />
            </div>
            <div class="flex flex-wrap gap-x-8">
              <.input field={@form[:dnd]} type="checkbox" label={gettext("Do not disturb")} />
              <.input field={@form[:call_waiting]} type="checkbox" label={gettext("Call waiting")} />
              <.input
                field={@form[:may_listen]}
                type="checkbox"
                label={gettext("May listen to, whisper on and join the company's calls")}
              />
              <.input
                :if={@push?}
                field={@form[:push_wake]}
                type="checkbox"
                label={gettext("Wake the mobile app (Meow) before ringing")}
              />
            </div>
          </.section>
          <.section
            :if={@fax?}
            title={gettext("Calls it takes")}
            icon="hero-printer"
            hint={
              gettext(
                "Fax only: every call is received as a fax into the fax box, and no phone rings. Voice and fax: the call is answered with ringing, and a fax machine heard in the first seconds makes it a fax; otherwise the phones ring."
              )
            }
          >
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                field={@form[:call_type]}
                type="select"
                label={gettext("Calls")}
                options={[
                  {gettext("Voice only"), "audio"},
                  {gettext("Fax only"), "fax"},
                  {gettext("Voice and fax"), "mixed"}
                ]}
              />
              <.input
                field={@form[:fax_box_id]}
                type="select"
                label={gettext("Faxes go to the fax box")}
                prompt={gettext("None")}
                options={Enum.map(@fax_boxes, &{&1.name, &1.id})}
              />
            </div>
          </.section>
          <.section
            title={gettext("Forwarding")}
            icon="hero-arrow-uturn-right"
            hint={gettext("Numbers can be typed the local way, for example 020 7946 0123.")}
          >
            <div class="grid sm:grid-cols-2 gap-x-4">
              <.input
                field={@form[:forward_always]}
                label={gettext("Forward all calls to")}
                dir="ltr"
              />
              <.input
                field={@form[:forward_busy]}
                label={gettext("Forward when busy to")}
                dir="ltr"
              />
              <.input
                field={@form[:forward_no_answer]}
                label={gettext("Forward when not answered to")}
                dir="ltr"
              />
              <.input
                field={@form[:no_answer_seconds]}
                type="number"
                label={gettext("Ring for (seconds)")}
                min="5"
                max="120"
              />
            </div>
          </.section>
          <.section
            title={gettext("Follow me")}
            icon="hero-arrows-pointing-out"
            hint={gettext("When the extension is not answered, these numbers ring together.")}
          >
            <.input
              field={@form[:follow_me_enabled]}
              type="checkbox"
              label={gettext("Follow me")}
            />
            <.input
              name="extension[follow_me_text]"
              value={@form.params["follow_me_text"]}
              id="extension_follow_me_text"
              label={gettext("Follow-me numbers (comma-separated, up to 5)")}
              dir="ltr"
              errors={translate_list_errors(@form[:follow_me_numbers])}
            />
          </.section>
        </div>
        <.form_actions>
          <.button variant="primary">{gettext("Save")}</.button>
          <.button
            type="button"
            phx-click="delete"
            id="delete-extension"
            class="btn btn-ghost text-error ms-auto"
            data-confirm={
              gettext("Delete extension %{number} and all its devices?", number: @ext.number)
            }
          >
            <.icon name="hero-trash" class="size-4" /> {gettext("Delete extension")}
          </.button>
        </.form_actions>
      </.form>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".MacInput">
        // As people type: hex digits only, upper case, a colon every two (00:0B:82:12:34:56).
        // The server accepts any separators anyway.
        export default {
          mounted() {
            this.el.addEventListener("input", () => {
              const hex = this.el.value.replace(/[^0-9a-fA-F]/g, "").toUpperCase().slice(0, 12)
              this.el.value = hex.match(/.{1,2}/g)?.join(":") ?? ""
            })
          }
        }
      </script>
    </Layouts.app>
    """
  end

  defp translate_list_errors(field), do: Enum.map(field.errors, &translate_error/1)
end

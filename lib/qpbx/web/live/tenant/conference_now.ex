defmodule QPBX.Web.Tenant.ConferenceNow do
  @moduledoc """
  Who is in a conference room now (on `QPBX.Web.Tenant.ConferencesLive`): each caller with
  moderator and muted marks, mute or unmute, remove; lock or unlock the room; record it (with the
  plan's recording; it appears among the recordings when stopped or when the room ends). The
  page follows `ConferenceEvent` and asks for a refresh (`refresh: true`); messages go to the
  page (`{:flash, kind, message}`).
  """
  use QPBX.Web, :live_component
  alias QPBX.Telephony

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, Map.delete(assigns, :refresh))

    {:ok,
     assign(socket, now: Telephony.conference_live(socket.assigns.scope, socket.assigns.room.id))}
  end

  @impl true
  def handle_event("act", %{"action" => action} = params, socket) do
    %{scope: scope, account: actor, room: room} = socket.assigns

    case Telephony.conference_action(scope, room.id, action, params["member"], actor) do
      :ok -> :ok
      {:error, why} -> send(self(), {:flash, :error, message(why)})
    end

    {:noreply, assign(socket, now: Telephony.conference_live(scope, room.id))}
  end

  defp message(:not_in_plan), do: gettext("Recording is not part of the plan.")
  defp message(:not_live), do: gettext("Nobody is in the room now.")
  defp message(:no_member), do: gettext("That caller has left the room.")
  defp message(_), do: gettext("That did not work. Try again.")

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <.section title={gettext("In the room now")} icon="hero-signal">
        <p :if={!@now.live} class="text-muted" id="room-empty">
          {gettext("Nobody is in the room.")}
        </p>
        <div :if={@now.live} class="space-y-3">
          <div class="flex flex-wrap items-center gap-2">
            <.chip :if={@now.locked} tone={:warm}>{gettext("Locked")}</.chip>
            <.chip :if={@now.recording} tone={:danger}>{gettext("Recording")}</.chip>
            <span class="grow"></span>
            <.room_button action={if @now.locked, do: "unlock", else: "lock"} target={@myself}>
              {if @now.locked, do: gettext("Unlock the room"), else: gettext("Lock the room")}
            </.room_button>
            <.room_button
              action={if @now.recording, do: "stop_recording", else: "record"}
              target={@myself}
            >
              {if @now.recording, do: gettext("Stop recording"), else: gettext("Record")}
            </.room_button>
          </div>
          <ul class="divide-y divide-base-300" id="room-members">
            <li
              :for={m <- @now.members}
              id={"member-#{m.id}"}
              class="py-2 flex flex-wrap items-center gap-2"
            >
              <span class="font-semibold" dir="ltr">{m.number}</span>
              <span :if={m.name not in [nil, "", m.number]} class="text-muted">{m.name}</span>
              <.chip :if={m.moderator} tone={:plain}>{gettext("Moderator")}</.chip>
              <.chip :if={m.muted} tone={:warm}>{gettext("Muted")}</.chip>
              <span class="grow"></span>
              <.room_button
                action={if m.muted, do: "unmute", else: "mute"}
                member={m.id}
                target={@myself}
              >
                {if m.muted, do: gettext("Unmute"), else: gettext("Mute")}
              </.room_button>
              <.room_button action="kick" member={m.id} target={@myself} danger>
                {gettext("Remove")}
              </.room_button>
            </li>
          </ul>
        </div>
      </.section>
    </div>
    """
  end

  attr :action, :string, required: true
  attr :member, :integer, default: nil
  attr :target, :any, required: true
  attr :danger, :boolean, default: false
  slot :inner_block, required: true

  defp room_button(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="act"
      phx-value-action={@action}
      phx-value-member={@member}
      phx-target={@target}
      id={"room-#{@action}" <> if(@member, do: "-#{@member}", else: "")}
      class={["btn btn-xs", if(@danger, do: "btn-ghost text-error", else: "btn-outline")]}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end
end

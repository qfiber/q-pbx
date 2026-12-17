defmodule QPBX.Web.Tenant.FeatureCodesLive do
  @moduledoc """
  Tenant admin: feature codes (`/app/feature-codes`), what phones dial for voicemail, do not
  disturb, forwarding, pickup and the office-closed switch. Each can be changed; an empty field
  goes back to the default.
  """
  use QPBX.Web, :live_view
  alias QPBX.Core
  alias QPBX.Web.Tenant.AgentStatus

  @impl true
  def mount(_params, _session, socket) do
    codes = Core.feature_codes(socket.assigns.current_scope)
    reasons = Core.call_settings(socket.assigns.current_scope).pause_reasons

    {:ok,
     assign(socket,
       page_title: gettext("Feature codes"),
       codes: codes,
       reasons: reasons,
       errors: %{}
     )}
  end

  @impl true
  def handle_event("save", %{"codes" => codes}, socket) do
    %{current_scope: scope, current_account: actor} = socket.assigns

    case Core.save_feature_codes(scope, codes, actor) do
      {:ok, codes} ->
        {:noreply,
         socket
         |> put_flash(:info, gettext("Feature codes saved. Phones use them on the next call."))
         |> assign(codes: codes, errors: %{})}

      {:error, errors} ->
        {:noreply, assign(socket, codes: Map.merge(socket.assigns.codes, codes), errors: errors)}
    end
  end

  defp groups do
    [
      {gettext("Voicemail and tests"), ~w(voicemail echo)},
      {gettext("Wake-up calls"), ~w(wakeup)},
      {gettext("Do not disturb"), ~w(dnd_on dnd_off dnd_toggle)},
      {gettext("Forwarding"),
       ~w(forward_all_on forward_all_off forward_busy_on forward_busy_off forward_no_answer_on
          forward_no_answer_off)},
      {gettext("Pickup"), ~w(pickup_any pickup)},
      {gettext("Time conditions"), ~w(office_closed)},
      {gettext("Queues"), ~w(agent_login agent_pause)},
      {gettext("Speaking through a phone"), ~w(intercom page)},
      {gettext("Supervising calls"), ~w(listen whisper barge)}
    ]
  end

  def label("voicemail"), do: gettext("Your voicemail")
  def label("echo"), do: gettext("Echo test (hear yourself)")
  def label("dnd_on"), do: gettext("Do not disturb on")
  def label("dnd_off"), do: gettext("Do not disturb off")
  def label("dnd_toggle"), do: gettext("Do not disturb on or off")
  def label("forward_all_on"), do: gettext("Forward all calls, then the number")
  def label("forward_all_off"), do: gettext("Stop forwarding all calls")
  def label("forward_busy_on"), do: gettext("Forward when busy, then the number")
  def label("forward_busy_off"), do: gettext("Stop forwarding when busy")
  def label("forward_no_answer_on"), do: gettext("Forward when not answered, then the number")
  def label("forward_no_answer_off"), do: gettext("Stop forwarding when not answered")
  def label("pickup_any"), do: gettext("Pick up a call ringing any extension")
  def label("pickup"), do: gettext("Pick up the call ringing an extension, then its number")
  def label("office_closed"), do: gettext("Close or reopen now, then the time condition's code")
  def label("agent_login"), do: gettext("Queue agent: log in or out")

  def label("agent_pause"),
    do: gettext("Queue agent: pause or go on; a digit after it gives the reason")

  def label("intercom"),
    do: gettext("Intercom, then an extension: its phone answers by itself, both ways")

  def label("page"),
    do: gettext("Announce, then an extension: its desk phone speaks, one way")

  def label("listen"),
    do:
      gettext(
        "Listen to an extension's call, then its number; unheard (keys: 0 listen, 2 whisper, 3 join)"
      )

  def label("whisper"),
    do: gettext("Whisper, then an extension: only that extension hears you")

  def label("barge"),
    do: gettext("Join an extension's call, then its number: both sides hear you")

  def label("wakeup"),
    do:
      gettext(
        "Set your wake-up call: the time is asked (or dial it after the code as HHMM); 0 cancels"
      )

  def label(other), do: other

  @impl true
  def render(assigns) do
    assigns = assign(assigns, defaults: Core.feature_code_defaults(), groups: groups())

    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Feature codes")}
        <:subtitle>
          {gettext("What phones dial to use a feature. Leave a code empty to use the default.")}
        </:subtitle>
      </.header>

      <.form for={%{}} as={:codes} id="feature-codes-form" phx-submit="save">
        <div class="divide-y divide-base-300">
          <.section :for={{title, names} <- @groups} title={title} icon="hero-hashtag">
            <div class="divide-y divide-base-200">
              <div :for={n <- names} class="flex flex-wrap items-center justify-between gap-3 py-2">
                <div class="min-w-0">
                  <p class="text-sm">{label(n)}</p>
                  <p :if={n == "agent_pause" and @reasons != []} class="text-xs text-muted">
                    <span :for={{r, i} <- Enum.with_index(@reasons, 1)} class="inline-block me-3">
                      {i} <bdi>{AgentStatus.reason_name(r)}</bdi>
                    </span>
                  </p>
                  <p :if={@errors[n]} class="text-error text-sm">
                    {translate_error(@errors[n])}
                  </p>
                </div>
                <div class="flex items-center gap-2">
                  <span :if={@codes[n] != @defaults[n]} class="text-xs text-muted" dir="ltr">
                    {gettext("default %{code}", code: @defaults[n])}
                  </span>
                  <input
                    type="text"
                    name={"codes[#{n}]"}
                    id={"code-#{n}"}
                    value={@codes[n]}
                    placeholder={@defaults[n]}
                    dir="ltr"
                    inputmode="tel"
                    class={["input input-sm w-28 font-mono", @errors[n] && "input-error"]}
                  />
                </div>
              </div>
            </div>
          </.section>
        </div>
        <.form_actions>
          <.button variant="primary">{gettext("Save")}</.button>
        </.form_actions>
      </.form>
    </Layouts.app>
    """
  end
end

defmodule QPBX.Web.Platform.CallsLive do
  @moduledoc """
  Platform admin: every company's calls in progress (`/platform/calls`), each with its
  diagnosis and a hang-up (audited), and a call opened by its id
  (`QPBX.Web.CallTraceLive`, `/platform/calls/:id`).
  """
  use QPBX.Web, :live_view
  alias QPBX.{Core, Telephony}
  alias QPBX.Web.LiveCallsParts

  @impl true
  def mount(_params, _session, socket) do
    LiveCallsParts.tick(socket)

    {:ok,
     socket
     |> assign(
       page_title: gettext("Calls"),
       tenants: Map.new(Core.list_tenants(), &{&1.id, &1.name})
     )
     |> load()}
  end

  defp load(socket),
    do: assign(socket, calls: Telephony.list_live_calls(socket.assigns.current_scope))

  @impl true
  def handle_info(:tick, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("hangup", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    result = Telephony.hangup_call(scope, id, socket.assigns.current_account)
    {:noreply, socket |> LiveCallsParts.result(result, gettext("Hung up.")) |> load()}
  end

  def handle_event("open", %{"call" => %{"id" => id}}, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/platform/calls/#{String.trim(id)}")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Calls")}
        <:subtitle>
          {gettext(
            "Every company's calls in progress, updated every 2 seconds. A call's diagnosis: every SIP message and what its audio did."
          )}
        </:subtitle>
      </.header>

      <.form for={%{}} as={:call} id="open-call" phx-submit="open" class="flex gap-2 mb-6 max-w-xl">
        <input
          type="text"
          name="call[id]"
          placeholder={gettext("Call id")}
          aria-label={gettext("Call id")}
          class="input w-full font-mono"
          dir="ltr"
        />
        <.button>{pgettext("button", "Open")}</.button>
      </.form>

      <LiveCallsParts.calls calls={@calls} tenants={@tenants} diagnosis="/platform/calls/" />
    </Layouts.app>
    """
  end
end

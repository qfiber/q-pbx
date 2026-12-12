defmodule QPBX.Web.Tenant.LiveCallsLive do
  @moduledoc """
  Tenant admin: the company's calls in progress (`/app/live-calls`): hang up, blind transfer,
  and listen, whisper or join from the admin's own extension (#51). The same as `GET
  /v1/calls/live`, `POST /v1/calls/:id/hangup|transfer` and `POST /v1/calls/listen`; audited.
  """
  use QPBX.Web, :live_view
  alias QPBX.Telephony
  alias QPBX.Web.LiveCallsParts

  @impl true
  def mount(_params, _session, socket) do
    LiveCallsParts.tick(socket)
    %{current_account: me, current_scope: scope} = socket.assigns

    {:ok,
     socket
     |> assign(page_title: gettext("Live calls"), numbers: numbers(me, scope))
     |> load()}
  end

  defp load(socket),
    do: assign(socket, calls: Telephony.list_live_calls(socket.assigns.current_scope))

  # Listening rings the admin's own extension: offered when they have one.
  defp numbers(%{extension_id: nil}, _scope), do: nil
  defp numbers(_me, scope), do: Map.new(QPBX.Core.list_extensions(scope), &{&1.id, &1.number})

  @impl true
  def handle_info(:tick, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("hangup", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope
    result = Telephony.hangup_call(scope, id, socket.assigns.current_account)
    {:noreply, socket |> LiveCallsParts.result(result, gettext("Hung up.")) |> load()}
  end

  def handle_event("listen", params, socket) do
    %{current_scope: scope, current_account: me} = socket.assigns
    {:noreply, LiveCallsParts.listen(socket, scope, me, params)}
  end

  def handle_event("transfer", %{"transfer" => %{"id" => id, "to" => to}}, socket) do
    scope = socket.assigns.current_scope
    result = Telephony.transfer_call(scope, id, to, socket.assigns.current_account)
    {:noreply, socket |> LiveCallsParts.result(result, gettext("Transferred.")) |> load()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} {@shell}>
      <.header>
        {gettext("Live calls")}
        <:subtitle>{gettext("Calls in progress now, updated every 2 seconds.")}</:subtitle>
      </.header>
      <LiveCallsParts.calls
        calls={@calls}
        tz={@current_account.tenant.timezone}
        transfer
        listen={@numbers}
        diagnosis="/app/calls/"
      />
    </Layouts.app>
    """
  end
end

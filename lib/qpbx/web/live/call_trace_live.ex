defmodule QPBX.Web.CallTraceLive do
  @moduledoc """
  A call's diagnosis: what happened, its SIP ladder and each leg's audio
  (`QPBX.Telephony.call_trace/2`). Tenant admins at `/app/calls/:id` (their side of Q-PBX);
  platform admins at `/platform/calls/:id` (everything, FreeSWITCH included) and
  `/platform/calls` to open one by its id. Downloads as text and pcap
  (`QPBX.Web.TraceController`).
  """
  use QPBX.Web, :live_view
  alias QPBX.Web.CallTraceParts

  @impl true
  def mount(params, _session, socket) do
    scope = socket.assigns.current_scope
    trace = params["id"] && QPBX.Telephony.call_trace(scope, params["id"])

    {:ok,
     assign(socket,
       page_title: gettext("Call diagnosis"),
       id: params["id"],
       trace: trace,
       platform: scope.kind == :platform,
       tz: timezone(socket)
     )}
  end

  defp timezone(socket) do
    case socket.assigns.current_account do
      %{tenant: %{timezone: tz}} -> tz
      _ -> "Etc/UTC"
    end
  end

  @impl true
  def handle_event("open", %{"call" => %{"id" => id}}, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/platform/calls/#{String.trim(id)}")}

  defp base(true), do: "/platform/calls"
  defp base(false), do: "/app/calls"

  defp when_local(dt, tz) do
    case DateTime.shift_zone(dt, tz) do
      {:ok, local} -> Calendar.strftime(local, "%Y-%m-%d %H:%M:%S")
      _ -> Calendar.strftime(dt, "%Y-%m-%d %H:%M:%S UTC")
    end
  end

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
        {gettext("Call diagnosis")}
        <:subtitle>
          {gettext(
            "Every SIP message of the call and what its audio did, to find out why a call failed, dropped or had no sound."
          )}
        </:subtitle>
        <:actions :if={!@platform}>
          <.link navigate={~p"/app/calls"} class="btn btn-ghost btn-sm">
            <.icon name="hero-arrow-left" class="size-4 rtl:rotate-180" /> {gettext("All calls")}
          </.link>
        </:actions>
      </.header>

      <.form
        :if={@platform}
        for={%{}}
        as={:call}
        id="open-call"
        phx-submit="open"
        class="flex gap-2 mb-6 max-w-xl"
      >
        <input
          type="text"
          name="call[id]"
          value={@id}
          placeholder={gettext("Call id")}
          class="input w-full font-mono"
          dir="ltr"
        />
        <.button>{gettext("Open")}</.button>
      </.form>

      <p :if={@id && is_nil(@trace)} class="text-sm text-muted" id="no-trace">
        {gettext("No record of this call yet. A call's record appears a few seconds after it ends.")}
      </p>

      <div :if={@trace} class="space-y-6">
        <section
          :for={leg <- Enum.take(@trace.legs, 1)}
          class="flex flex-wrap items-center gap-3 text-sm"
        >
          <span class="text-lg font-semibold" dir="auto">
            {leg.caller_number} → {leg.destination}
          </span>
          <span class="text-muted">{when_local(leg.started_at, @tz)}</span>
          <.chip tone={if leg.disposition == "answered", do: :ok, else: :warm}>
            {leg.disposition}
          </.chip>
          <span :if={leg.note} class="text-muted" dir="auto">{leg.note}</span>
          <span class="ms-auto flex gap-2">
            <a
              href={"#{base(@platform)}/#{@trace.call_id}/trace?format=text"}
              class="btn btn-ghost btn-sm"
              id="download-text"
            >
              <.icon name="hero-document-text" class="size-4" /> {gettext("Text")}
            </a>
            <a
              href={"#{base(@platform)}/#{@trace.call_id}/trace?format=pcap"}
              class="btn btn-ghost btn-sm"
              id="download-pcap"
            >
              <.icon name="hero-arrow-down-tray" class="size-4" /> pcap
            </a>
          </span>
        </section>

        <QPBX.Web.DiagnosisText.hints hints={QPBX.Telephony.call_hints(@trace)} />

        <div class="grid lg:grid-cols-2 gap-4">
          <CallTraceParts.leg_card
            :for={leg <- @trace.legs}
            leg={leg}
            audio={QPBX.Telephony.leg_audio(leg)}
            tz={@tz}
          />
        </div>

        <section class="rounded-[12px] border border-hairline bg-base-100 shadow-card p-4">
          <h2 class="font-semibold mb-3">{gettext("SIP messages")}</h2>
          <p :if={@trace.rows == []} class="text-sm text-muted">
            {gettext(
              "No SIP messages were kept for this call: they are kept for a number of days set by the plan, from when tracing started."
            )}
          </p>
          <p :if={@trace.rows != []} class="text-xs text-muted mb-2">
            {gettext("Click a message to see it in full. Passwords and secrets are never kept.")}
          </p>
          <CallTraceParts.ladder :if={@trace.rows != []} trace={@trace} />
        </section>
      </div>
    </Layouts.app>
    """
  end
end

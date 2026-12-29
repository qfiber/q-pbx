defmodule QPBX.Web.LiveCallsParts do
  @moduledoc """
  Calls in progress as a table (`Tenant.LiveCallsLive`, `Platform.CallsLive`), refreshed every
  2 seconds by the page (`tick/0`). Hang up on every row; transfer only where `transfer` is set
  (a company's own calls: the target is read with its number rules); neither on an emergency call.

  Calls in progress among a page's call records (`Tenant.HomeLive`, `Tenant.CallsLive`):
  `follow/1`, `on_event/2`, `still_live/3`, `live_row/1`. A call shows as ringing, then with its
  talk time counting, and stays, frozen, after it ends until its record is imported (a few
  seconds; at most 30).
  """
  use QPBX.Web, :html
  alias QPBX.Events.CallEvent
  alias QPBX.Telephony

  @every 2_000
  @record_wait 3_000
  @keep_ended 30

  @doc "Starts the page's refresh (connected sockets only)."
  def tick(socket) do
    if Phoenix.LiveView.connected?(socket), do: :timer.send_interval(@every, :tick)
    :ok
  end

  attr :calls, :list, required: true
  attr :tz, :string, default: nil
  attr :tenants, :map, default: nil, doc: "tenant id to name: shows a Company column"
  attr :transfer, :boolean, default: false
  attr :hangup, :boolean, default: true
  attr :diagnosis, :string, default: nil, doc: "path the call id is appended to"

  attr :listen, :map,
    default: nil,
    doc: "extension id to number: Listen, Whisper and Join on answered calls (#51)"

  def calls(assigns) do
    ~H"""
    <p :if={@calls == []} id="no-live-calls" class="text-sm text-muted">
      {gettext("No calls right now.")}
    </p>
    <.table :if={@calls != []} id="live-calls" rows={@calls} row_id={&"live-#{&1.call_id}"}>
      <:col :let={c} :if={@tenants} label={gettext("Organization")}>
        {@tenants[c.tenant_id] || "—"}
      </:col>
      <:col :let={c} label={gettext("Call")}><.parties call={c} /></:col>
      <:col :let={c} label={gettext("Direction")}>{direction(c.direction)}</:col>
      <:col :let={c} label={gettext("State")}><.state call={c} /></:col>
      <:col :let={c} label={gettext("Since")}><.since call={c} tz={@tz} /></:col>
      <:action :let={c}>
        <div class="flex flex-wrap items-center justify-end gap-2">
          <.listen_buttons
            :if={@listen && c.answered && !c[:emergency] && listened(c, @listen)}
            number={listened(c, @listen)}
            id={c.call_id}
          />
          <.form
            :if={@transfer && !c[:emergency]}
            for={%{}}
            as={:transfer}
            id={"transfer-#{c.call_id}"}
            phx-submit="transfer"
            class="flex gap-1"
          >
            <input type="hidden" name="transfer[id]" value={c.call_id} />
            <input
              type="text"
              name="transfer[to]"
              placeholder={gettext("Transfer to")}
              aria-label={gettext("Transfer to")}
              class="input input-sm w-32"
              dir="ltr"
              required
            />
            <.button class="btn btn-sm">{gettext("Transfer")}</.button>
          </.form>
          <.link
            :if={@diagnosis}
            navigate={@diagnosis <> c.call_id}
            class="btn btn-ghost btn-sm"
          >
            {gettext("Diagnose")}
          </.link>
          <.button
            :if={@hangup && !c[:emergency]}
            id={"hangup-#{c.call_id}"}
            phx-click="hangup"
            phx-value-id={c.call_id}
            data-confirm={gettext("Hang up this call?")}
            class="btn btn-sm btn-error"
          >
            {gettext("Hang up")}
          </.button>
        </div>
      </:action>
    </.table>
    """
  end

  attr :call, :map, required: true

  @doc "Who calls whom."
  def parties(assigns) do
    ~H"""
    <span dir="ltr">{@call.from || "—"} → {@call.to || "—"}</span>
    """
  end

  attr :call, :map, required: true

  @doc "Whether it is answered, an emergency call, recorded."
  def state(assigns) do
    ~H"""
    <.chip tone={if @call.answered, do: :ok, else: :warm}>
      {if @call.answered, do: gettext("Talking"), else: gettext("Ringing")}
    </.chip>
    <.chip :if={@call[:emergency]} tone={:danger}>{gettext("Emergency call")}</.chip>
    <.chip :if={@call[:recording]} tone={:accent}>{gettext("Recording")}</.chip>
    """
  end

  attr :call, :map, required: true
  attr :tz, :string, default: nil

  @doc "Since when, and for how long."
  def since(assigns) do
    ~H"""
    {local_time(@call.started_at, @tz, :clock_seconds)}
    <span class="text-muted ms-1">
      ({duration(max(DateTime.diff(DateTime.utc_now(), @call.started_at), 0))})
    </span>
    """
  end

  @doc """
  Follows the company's calls on a connected page: call events (`{:event, %CallEvent{}}`) and a
  clock every second (`:clock`) for the running talk time.
  """
  def follow(socket) do
    if Phoenix.LiveView.connected?(socket) do
      QPBX.Events.subscribe(CallEvent)
      :timer.send_interval(1_000, :clock)
    end

    :ok
  end

  @doc """
  The page's live rows after one of its company's call events: `{:ended, rows}` with that call
  frozen at its end (the page gets `:records` once its record may be in), or `:reload`.
  """
  def on_event(rows, %CallEvent{type: "ended", call_id: id, at: at}) do
    Process.send_after(self(), :records, @record_wait)
    {:ended, Enum.map(rows, &if(&1.call_id == id, do: Map.put(&1, :ended_at, at), else: &1))}
  end

  def on_event(_rows, %CallEvent{}), do: :reload

  @doc """
  The live rows, newest first: `live` (Telephony's calls in progress for the page) and the
  previous rows' ended calls not yet among `recorded` (call ids with a record) and ended less
  than 30 seconds ago. While any wait, `:records` comes again.
  """
  def still_live(live, previous, recorded) do
    now = DateTime.utc_now()

    ended =
      for c <- previous,
          c[:ended_at],
          c.call_id not in recorded,
          DateTime.diff(now, c.ended_at) < @keep_ended,
          do: c

    if ended != [], do: Process.send_after(self(), :records, @record_wait)
    ids = Enum.map(ended, & &1.call_id)

    (ended ++ Enum.reject(live, &(&1.call_id in ids)))
    |> Enum.sort_by(& &1.started_at, {:desc, DateTime})
  end

  attr :call, :map, required: true
  attr :now, DateTime, required: true

  @doc "One call in progress as a row among call records."
  def live_row(assigns) do
    ~H"""
    <div id={"live-#{@call.call_id}"} class="flex items-center gap-3 px-5 py-3 text-sm">
      <.icon name={direction_icon(@call.direction)} class="size-4 text-secondary shrink-0" />
      <span class="flex-1 min-w-0 truncate" dir="ltr">{@call.from || "—"} → {@call.to || "—"}</span>
      <.chip :if={@call[:ended_at]} tone={:plain}>{gettext("Ended")}</.chip>
      <.chip :if={!@call[:ended_at] and !@call.answered} tone={:warm}>{gettext("Ringing")}</.chip>
      <.chip :if={!@call[:ended_at] and @call.answered} tone={:ok}>
        {gettext("Call in progress")}
      </.chip>
      <span :if={@call[:answered_at]} class="text-muted tabular-nums shrink-0">
        {duration(max(DateTime.diff(@call[:ended_at] || @now, @call.answered_at), 0))}
      </span>
    </div>
    """
  end

  @doc "A call's direction in words."
  def direction("inbound"), do: gettext("Inbound")
  def direction("outbound"), do: gettext("Outbound")
  def direction("internal"), do: gettext("Internal")
  def direction(_), do: "—"

  attr :number, :string, required: true, doc: "the extension to listen to"
  attr :id, :string, required: true
  attr :target, :any, default: nil

  @doc "Listen, Whisper and Join for an extension's call (#51): the `listen` event."
  def listen_buttons(assigns) do
    ~H"""
    <div
      class="join"
      role="group"
      aria-label={gettext("Supervise the call of %{number}", number: @number)}
    >
      <button
        :for={
          {mode, label} <- [
            {"listen", gettext("Listen")},
            {"whisper", gettext("Whisper")},
            {"barge", gettext("Join")}
          ]
        }
        type="button"
        id={"#{mode}-#{@id}"}
        phx-click="listen"
        phx-value-number={@number}
        phx-value-mode={mode}
        phx-target={@target}
        class="btn btn-sm join-item"
      >
        {label}
      </button>
    </div>
    """
  end

  # The extension on the call: the one it rang, else the one that placed it.
  defp listened(c, numbers) do
    case c.rung do
      [id] -> numbers[id] || numbers[c.extension_id]
      _ -> numbers[c.extension_id]
    end
  end

  @doc """
  The `listen` event: rings the signed-in admin's (`me`) own extension to listen to `number` in
  `mode` (`QPBX.Telephony.listen/5`), and says so in a flash.
  """
  def listen(socket, scope, me, %{"number" => number, "mode" => mode}) do
    case Telephony.listen(scope, me.extension_id, number, mode, me) do
      {:ok, _} ->
        Phoenix.LiveView.put_flash(socket, :info, gettext("Your phone rings: answer to join."))

      {:error, :not_found} ->
        Phoenix.LiveView.put_flash(socket, :error, gettext("Your extension was not found."))

      {:error, :no_devices} ->
        Phoenix.LiveView.put_flash(socket, :error, gettext("Your extension has no phone."))

      other ->
        result(socket, other, nil)
    end
  end

  @doc "The flash for a hang-up or transfer result."
  def result(socket, :ok, done), do: Phoenix.LiveView.put_flash(socket, :info, done)

  def result(socket, {:error, :not_found}, _),
    do: Phoenix.LiveView.put_flash(socket, :error, gettext("That call has ended."))

  def result(socket, {:error, :bad_target}, _),
    do:
      Phoenix.LiveView.put_flash(
        socket,
        :error,
        gettext("Transfer to an extension, a phone number or a feature code.")
      )

  def result(socket, {:error, :emergency_call}, _),
    do:
      Phoenix.LiveView.put_flash(
        socket,
        :error,
        gettext(
          "This extension is on an emergency call: nobody else can end or move its calls until it ends."
        )
      )

  def result(socket, _, _),
    do:
      Phoenix.LiveView.put_flash(
        socket,
        :error,
        gettext("The phone system did not take it. Try again.")
      )
end

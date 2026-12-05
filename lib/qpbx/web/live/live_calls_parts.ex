defmodule QPBX.Web.LiveCallsParts do
  @moduledoc """
  Calls in progress as a table (`Tenant.LiveCallsLive`, `Platform.CallsLive`), refreshed every
  2 seconds by the page (`tick/0`). Hang up on every row; transfer only where `transfer` is set
  (a company's own calls: the target is read with its number rules).
  """
  use QPBX.Web, :html

  @every 2_000

  @doc "Starts the page's refresh (connected sockets only)."
  def tick(socket) do
    if Phoenix.LiveView.connected?(socket), do: :timer.send_interval(@every, :tick)
    :ok
  end

  attr :calls, :list, required: true
  attr :tz, :string, default: "Etc/UTC"
  attr :tenants, :map, default: nil, doc: "tenant id to name: shows a Company column"
  attr :transfer, :boolean, default: false
  attr :diagnosis, :string, default: nil, doc: "path the call id is appended to"

  def calls(assigns) do
    ~H"""
    <p :if={@calls == []} id="no-live-calls" class="text-sm text-muted">
      {gettext("No calls right now.")}
    </p>
    <.table :if={@calls != []} id="live-calls" rows={@calls} row_id={&"live-#{&1.call_id}"}>
      <:col :let={c} :if={@tenants} label={gettext("Company")}>
        {@tenants[c.tenant_id] || "—"}
      </:col>
      <:col :let={c} label={gettext("Call")}>
        <span dir="ltr">{c.from || "—"} → {c.to || "—"}</span>
      </:col>
      <:col :let={c} label={gettext("Direction")}>{direction(c.direction)}</:col>
      <:col :let={c} label={gettext("State")}>
        <.chip tone={if c.answered, do: :ok, else: :warm}>
          {if c.answered, do: gettext("Talking"), else: gettext("Ringing")}
        </.chip>
        <.chip :if={c[:recording]} tone={:accent}>{gettext("Recording")}</.chip>
      </:col>
      <:col :let={c} label={gettext("Since")}>
        {local_time(c.started_at, @tz, "%H:%M:%S")}
        <span class="text-muted ms-1">
          ({duration(max(DateTime.diff(DateTime.utc_now(), c.started_at), 0))})
        </span>
      </:col>
      <:action :let={c}>
        <div class="flex flex-wrap items-center justify-end gap-2">
          <.form
            :if={@transfer}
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

  defp direction("inbound"), do: gettext("Inbound")
  defp direction("outbound"), do: gettext("Outbound")
  defp direction("internal"), do: gettext("Internal")
  defp direction(_), do: "—"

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

  def result(socket, _, _),
    do:
      Phoenix.LiveView.put_flash(
        socket,
        :error,
        gettext("The phone system did not take it. Try again.")
      )
end

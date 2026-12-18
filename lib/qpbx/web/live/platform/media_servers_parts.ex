defmodule QPBX.Web.Platform.MediaServersParts do
  @moduledoc """
  The cell's media servers on the Server health page (#31): each one's state and channels in
  use, and with more than one a button to drain it before maintenance (its calls go on, new
  ones go to the others) and to put it back (`QPBX.Telephony.drain_media/3`).
  """
  use QPBX.Web, :html

  attr :servers, :list, required: true, doc: "`QPBX.Telephony.media_servers/0`"

  def media_servers(assigns) do
    ~H"""
    <div id="media-servers" class="card bg-base-100 p-5">
      <.section
        title={gettext("Media servers")}
        icon="hero-server-stack"
        hint={
          gettext(
            "Drain one before maintenance: its calls go on, new calls go to the others. Restart it once it has no channels left, then put it back."
          )
        }
      >
        <.table id="media-server-list" rows={@servers} row_id={&"media-#{&1.host}"}>
          <:col :let={m} label={gettext("Server")}>
            <span class="font-medium" dir="ltr">{m.host}</span>
          </:col>
          <:col :let={m} label={gettext("State")}>
            <span class={["badge", state_class(m)]}>{state(m)}</span>
          </:col>
          <:col :let={m} label={gettext("Channels in use")}>
            <span dir="ltr">{m.channels || "—"}</span>
          </:col>
          <:action :let={m} :if={length(@servers) > 1}>
            <.button
              :if={!m.draining}
              id={"drain-#{m.host}"}
              phx-click="drain"
              phx-value-host={m.host}
              phx-value-on="true"
              data-confirm={
                gettext("Drain %{host}? New calls go to the other media servers.", host: m.host)
              }
            >
              {gettext("Drain")}
            </.button>
            <.button
              :if={m.draining}
              id={"back-#{m.host}"}
              phx-click="drain"
              phx-value-host={m.host}
              phx-value-on="false"
            >
              {gettext("Put back")}
            </.button>
          </:action>
        </.table>
      </.section>
    </div>
    """
  end

  defp state(%{connected: false}), do: gettext("Not connected")
  defp state(%{draining: true}), do: gettext("Drained")
  defp state(_), do: gettext("Taking calls")

  defp state_class(%{connected: false}), do: "badge-error"
  defp state_class(%{draining: true}), do: "badge-warning"
  defp state_class(_), do: "badge-success"

  @doc "The flash after a drain or putting back."
  def result(:ok, host, true), do: {:info, gettext("%{host} is drained.", host: host)}
  def result(:ok, host, false), do: {:info, gettext("%{host} takes calls again.", host: host)}

  def result({:error, :last_active}, _host, _),
    do: {:error, gettext("This is the last media server taking calls: new calls would fail.")}

  def result({:error, _}, host, _), do: {:error, gettext("No media server %{host}.", host: host)}
end

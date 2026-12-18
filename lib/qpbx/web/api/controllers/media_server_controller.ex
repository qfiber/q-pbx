defmodule QPBX.Web.Api.MediaServerController do
  @moduledoc "A cell's media servers (platform keys, #31): their state; drain one and put it back."
  use QPBX.Web, :api_controller
  alias QPBX.Telephony

  @server %{
    type: "object",
    properties: %{
      host: %{type: "string"},
      draining: %{
        type: "boolean",
        description: "true: its calls go on, new ones go to the others"
      },
      connected: %{type: "boolean"},
      channels: %{
        type: ["integer", "null"],
        description: "channels in use (a call between two phones is two); null when not connected"
      }
    }
  }

  def operation(:index),
    do:
      op("Media servers", "The cell's media servers", "read", :platform,
        response: %{type: "array", items: @server}
      )

  def operation(:update),
    do:
      op(
        "Media servers",
        "Drain a media server before maintenance (draining true) or put it back (false); " <>
          "the last one taking calls is refused (422 last_active)",
        "admin",
        :platform,
        body: %{
          type: "object",
          required: ["draining"],
          properties: %{draining: %{type: "boolean"}}
        },
        response: @server
      )

  def index(conn, _), do: whole_list(conn, Telephony.media_servers())

  def update(conn, %{"host" => host, "draining" => draining}) when is_boolean(draining) do
    with :ok <- Telephony.drain_media(host, draining, actor(conn)) do
      data(conn, Enum.find(Telephony.media_servers(), &(&1.host == host)))
    end
  end

  def update(_conn, _), do: {:error, {:bad_request, "draining (true or false) is required"}}
end

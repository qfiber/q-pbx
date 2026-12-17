defmodule QPBX.Web.Api.ServerUpdateController do
  @moduledoc "Operating system updates waiting on the platform's servers (platform keys, #72)."
  use QPBX.Web, :api_controller
  alias QPBX.Core

  def operation(:index),
    do:
      op(
        "Server updates",
        "Each server's last check: packages with updates, the security ones, whether a restart is needed",
        "read",
        :platform,
        response: objects(Schemas.of(Core.ServerUpdate, "ServerUpdate"))
      )

  def operation(:check),
    do:
      op(
        "Server updates",
        "Check every server now (204); the results are in the list within about a minute",
        "admin",
        :platform,
        response: nil
      )

  def index(conn, _), do: whole_list(conn, Core.list_server_updates())

  def check(conn, _) do
    :ok = Core.check_server_updates(conn.assigns.api_key)
    send_resp(conn, 204, "")
  end
end

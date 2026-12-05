defmodule QPBX.Web.Api.BackupController do
  @moduledoc """
  Backups (platform keys): start one now (`db` or `files`); the result is on the Backups page
  and in `/health/details` once it ran.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Web.Health.Backups

  def operation(:run),
    do:
      op(
        "Backups",
        "Start a backup now: kind db (the database) or files (settings and the data folder); 204, 422 running or not set up",
        "admin",
        :platform,
        response: nil
      )

  def run(conn, %{"kind" => kind}) do
    case Backups.status_dir() do
      nil -> reply(conn, {:error, :not_configured})
      dir -> reply(conn, Backups.request(dir, kind, conn.assigns.api_key))
    end
  end
end

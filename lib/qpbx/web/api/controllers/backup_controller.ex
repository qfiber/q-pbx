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

  @setup_body %{
    type: "object",
    required: ["type", "password"],
    properties: %{
      type: %{type: "string", enum: ["s3", "sftp"]},
      password: %{
        type: "string",
        description: "restic's, 16 to 200 characters; keep it off the server: a restore needs it"
      },
      s3_endpoint: %{type: "string", description: "host name"},
      s3_port: %{type: "integer"},
      s3_bucket: %{type: "string", description: "it must exist"},
      s3_region: %{type: "string"},
      s3_access_key: %{type: "string"},
      s3_secret_key: %{type: "string"},
      s3_uri_style: %{type: "string", enum: ["path", "host"]},
      s3_ca_pem: %{type: "string"},
      lock_days: %{type: "integer", description: "the bucket's object lock, 0 to 21"},
      sftp_host: %{type: "string"},
      sftp_port: %{type: "integer"},
      sftp_user: %{type: "string"}
    }
  }

  @state %{
    type: "object",
    properties: %{
      state: %{type: "string", enum: ["off", "applying", "on", "failed", "unavailable"]},
      detail: %{type: ["string", "null"], description: "why turning them on failed"},
      ssh_key: %{type: ["string", "null"], description: "for an SFTP target's authorized keys"}
    }
  }

  def operation(:setup_state),
    do:
      op("Backups", "Whether backups are on, and this server's SSH key", "read", :platform,
        response: @state
      )

  def operation(:setup),
    do:
      op(
        "Backups",
        "Turn backups on: the target and the password; the server applies them (state applying, then on or failed); 422 already_on",
        "admin",
        :platform,
        body: @setup_body,
        response: @state
      )

  def setup_state(conn, _), do: data(conn, state())

  def setup(conn, params) do
    with {:ok, _} <- Backups.turn_on(params, actor(conn)), do: data(conn, state())
  end

  defp state do
    case Backups.setup_state() do
      %{state: {:failed, detail}, ssh_key: key} ->
        %{state: "failed", detail: detail, ssh_key: key}

      %{state: state, ssh_key: key} ->
        %{state: to_string(state), detail: nil, ssh_key: key}
    end
  end

  def run(conn, %{"kind" => kind}) do
    case Backups.status_dir() do
      nil -> reply(conn, {:error, :not_configured})
      dir -> reply(conn, Backups.request(dir, kind, conn.assigns.api_key))
    end
  end
end

defmodule QPBX.Web.RecordingController do
  @moduledoc """
  A call recording's audio for the portal: played in the page, or downloaded (`?download=1`).
  Tenant admins reach every recording, a user those of their own extension's calls
  (`QPBX.Telephony.Recordings`).
  """
  use QPBX.Web, :controller

  # sobelow_skip ["XSS.ContentType", "XSS.SendResp"]
  # The content type is fixed (audio/mpeg), never from the request; nosniff is set.
  def audio(conn, %{"id" => id} = params) do
    with {:ok, _} <- Ecto.UUID.cast(id),
         {:ok, audio, _format} <- QPBX.Telephony.recording_audio(conn.assigns.current_scope, id) do
      conn
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cache-control", "private, no-store")
      |> download(params["download"], id)
      |> put_resp_content_type("audio/mpeg", nil)
      |> send_resp(200, audio)
    else
      _ -> conn |> put_status(404) |> text("Not found")
    end
  end

  defp download(conn, nil, _id), do: conn

  defp download(conn, _, id),
    do:
      put_resp_header(conn, "content-disposition", ~s(attachment; filename="recording-#{id}.mp3"))
end

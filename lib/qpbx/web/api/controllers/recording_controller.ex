defmodule QPBX.Web.Api.RecordingController do
  @moduledoc """
  Call recordings (tenant keys): list, audio, delete; the rules for when calls are recorded;
  start and stop recording a live call whose rule is "on demand".
  """
  use QPBX.Web, :api_controller
  alias QPBX.{Core, Telephony}
  alias QPBX.Telephony.Recording

  @recording Schemas.of(Recording, "Recording")
  @mode %{type: ["string", "null"], enum: Core.recording_modes() ++ [nil]}
  @rules %{
    "x-name": "RecordingRules",
    type: "object",
    properties: %{
      tenant: %{type: "string", enum: Core.recording_modes()},
      extensions: %{
        type: "object",
        description: "extension id => mode",
        additionalProperties: @mode
      },
      routes: %{type: "object", description: "route id => mode", additionalProperties: @mode}
    }
  }

  def operation(:index),
    do:
      op("Recordings", "Recorded calls, newest first", "read", :tenant,
        params: Page.params(),
        response: {:list, @recording}
      )

  def operation(:audio),
    do:
      op("Recordings", "A recording's audio (MP3)", "read", :tenant,
        response: {:binary, "audio/mpeg"}
      )

  def operation(:delete),
    do: op("Recordings", "Remove a recording", "admin", :tenant, response: nil)

  def operation(:rules),
    do: op("Recordings", "When calls are recorded", "read", :tenant, response: @rules)

  def operation(:set_rule),
    do:
      op(
        "Recordings",
        "Set the company's rule, or an extension's or a route's (mode null: like the company)",
        "admin",
        :tenant,
        body: %{
          "x-name": "RecordingRuleInput",
          type: "object",
          required: ["target_type", "mode"],
          properties: %{
            target_type: %{type: "string", enum: ["tenant", "extension", "route"]},
            target_id: %{type: ["string", "null"], format: "uuid"},
            mode: @mode
          }
        },
        response: @rules
      )

  def operation(:record),
    do:
      op("Live calls", "Start or stop recording a call whose rule is on demand", "calls", :tenant,
        body: %{
          "x-name": "RecordInput",
          type: "object",
          required: ["action"],
          properties: %{action: %{type: "string", enum: ["start", "stop"]}}
        },
        response: %{type: "object", properties: %{recording: %{type: "boolean"}}}
      )

  def index(conn, params),
    do: paged(conn, Telephony.list_recordings(scope(conn)), params, order: :given)

  def audio(conn, %{"id" => id}) do
    with {:ok, _} <- Ecto.UUID.cast(id),
         {:ok, audio, _} <- Telephony.recording_audio(scope(conn), id) do
      conn
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_content_type("audio/mpeg", nil)
      |> send_resp(200, audio)
    else
      _ -> reply(conn, {:error, :not_found})
    end
  end

  def delete(conn, %{"id" => id}) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        reply(conn, Telephony.delete_recording(scope(conn), id, conn.assigns.api_key), 204)

      :error ->
        reply(conn, {:error, :not_found})
    end
  end

  def rules(conn, _), do: data(conn, Core.recording_policies(scope(conn)))

  def set_rule(conn, params) do
    reply(
      conn,
      Core.set_recording_policy(
        scope(conn),
        params["target_type"],
        params["target_id"],
        params["mode"],
        conn.assigns.api_key
      )
    )
  end

  def record(conn, %{"id" => id, "action" => action}) when action in ["start", "stop"] do
    reply(
      conn,
      Telephony.record_call(
        scope(conn),
        id,
        String.to_existing_atom(action),
        conn.assigns.api_key
      )
    )
  end

  def record(conn, _),
    do: reply(conn, {:error, {:bad_request, ~s(action must be "start" or "stop")}})

  defp scope(conn), do: conn.assigns.current_scope
end

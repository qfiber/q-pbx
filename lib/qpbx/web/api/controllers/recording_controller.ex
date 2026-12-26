defmodule QPBX.Web.Api.RecordingController do
  @moduledoc """
  Call recordings (tenant keys): list (with filters), audio, delete; the rules for when calls
  are recorded; how long they are kept and the storage they take; start and stop recording a live call whose rule is "on
  demand".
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

  @retention %{
    "x-name": "RecordingRetention",
    type: "object",
    properties: %{
      days: %{type: ["integer", "null"], description: "the company's choice; null: the plan's"},
      max: %{type: ["integer", "null"], description: "the plan's most; null: no limit"},
      min_days: %{
        type: ["integer", "null"],
        description:
          "none younger than this is removed, by hand or when storage is full; null: no minimum"
      },
      in_force: %{type: ["integer", "null"], description: "kept this many days; null: no limit"}
    }
  }

  @storage %{
    "x-name": "RecordingStorage",
    type: "object",
    properties: %{
      used_bytes: %{type: "integer"},
      limit_bytes: %{type: ["integer", "null"], description: "the plan's; null: no limit"},
      left_bytes: %{type: ["integer", "null"]},
      kept_bytes: %{type: "integer", description: "younger than min_days, so not removed"},
      over_bytes: %{
        type: "integer",
        description: "how much of kept_bytes is over the plan"
      }
    }
  }

  def operation(:index),
    do:
      op(
        "Recordings",
        "Recorded calls, newest first (at most 1000; narrow with the filters)",
        "read",
        :tenant,
        params:
          Page.params() ++
            [
              query("after", "from this day (YYYY-MM-DD, the company's time zone)", %{
                type: "string",
                format: "date"
              }),
              query("before", "up to and including this day", %{type: "string", format: "date"}),
              query(
                "number",
                "part of the caller's or called number, or as the company dials it"
              ),
              query("extension", "an extension's number: calls it was on"),
              query("direction", "inbound, outbound, internal or conference", %{
                type: "string",
                enum: Telephony.recording_directions()
              })
            ],
        response: {:list, @recording}
      )

  def operation(:retention),
    do: op("Recordings", "How long recordings are kept", "read", :tenant, response: @retention)

  def operation(:set_retention),
    do:
      op(
        "Recordings",
        "Set how long recordings are kept (days 1 to the plan's most; null: the plan's; older ones are removed in the daily prune) and at least (min_days, no more than days; null: no minimum). One not given stays as it is",
        "admin",
        :tenant,
        body: %{
          "x-name": "RecordingRetentionInput",
          type: "object",
          properties: %{
            days: %{type: ["integer", "null"]},
            min_days: %{type: ["integer", "null"]}
          }
        },
        response: @retention
      )

  def operation(:storage),
    do:
      op(
        "Recordings",
        "The storage recordings take, and what is left of the plan's",
        "read",
        :tenant,
        response: @storage
      )

  def operation(:audio),
    do:
      op("Recordings", "A recording's audio (MP3)", "read", :tenant,
        response: {:binary, "audio/mpeg"}
      )

  def operation(:delete),
    do:
      op(
        "Recordings",
        "Remove a recording (409 must_be_kept while younger than the retention's min_days)",
        "admin",
        :tenant,
        response: nil
      )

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

  def index(conn, params) do
    case Telephony.list_recordings(scope(conn), params) do
      {:error, message} -> reply(conn, {:error, {:bad_request, message}})
      list -> paged(conn, list, params, order: :given)
    end
  end

  def retention(conn, _), do: data(conn, Core.recording_retention(scope(conn)))

  def set_retention(conn, params),
    do:
      reply(
        conn,
        Core.set_recording_retention(scope(conn), params, actor(conn))
      )

  def storage(conn, _), do: data(conn, Telephony.recording_space(scope(conn)))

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
        reply(conn, Telephony.delete_recording(scope(conn), id, actor(conn)), 204)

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
        actor(conn)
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
        actor(conn)
      )
    )
  end

  def record(conn, _),
    do: reply(conn, {:error, {:bad_request, ~s(action must be "start" or "stop")}})
end

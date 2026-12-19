defmodule QPBX.Web.Api.LiveCallController do
  @moduledoc """
  Click-to-call and live calls (tenant keys with the `calls` scope): ring an extension, then
  call a number from it; list, hang up and transfer the tenant's live calls. Platform keys
  list every tenant's (with `tenant_id`) and hang up any.
  """
  use QPBX.Web, :api_controller
  alias QPBX.Telephony

  @live %{
    "x-name": "LiveCall",
    type: "object",
    properties: %{
      call_id: %{type: "string", format: "uuid"},
      direction: %{type: ["string", "null"], enum: ["internal", "inbound", "outbound", nil]},
      from: %{type: ["string", "null"]},
      to: %{type: ["string", "null"]},
      extension_id: %{
        type: ["string", "null"],
        format: "uuid",
        description: "the calling extension"
      },
      rung: %{
        type: "array",
        items: %{type: "string", format: "uuid"},
        description: "the extensions it rang"
      },
      answered: %{type: "boolean"},
      answered_at: %{type: ["string", "null"], format: "date-time"},
      started_at: %{type: "string", format: "date-time"},
      tenant_id: %{type: "string", format: "uuid", description: "platform keys only"}
    }
  }

  @to %{
    type: "string",
    description: "an extension number, an E.164 number or a feature code",
    example: "+442079460123"
  }

  def operation(:create),
    do:
      op(
        "Live calls",
        "Click-to-call: ring the extension's phones (showing the number), then call the number from it when one answers. The answer's call_id is the call's id in call.* events.",
        "calls",
        :tenant,
        body: %{
          type: "object",
          required: ["extension_id", "to"],
          properties: %{extension_id: %{type: "string", format: "uuid"}, to: @to}
        },
        status: 202,
        response: %{type: "object", properties: %{call_id: %{type: "string", format: "uuid"}}}
      )

  def operation(:index),
    do:
      op(
        "Live calls",
        "Calls in progress: the tenant's, or every tenant's for a platform key (with tenant_id)",
        "calls",
        :any,
        response: {:list, @live}
      )

  def operation(:listen),
    do:
      op(
        "Live calls",
        "Listen, whisper or barge-in (a supervisor): ring extension_id's phones; when one answers, it joins the call of the extension numbered extension: listen (unheard), whisper (heard by that extension only) or barge (heard by both sides). While listening, keys switch: 0 listen, 2 whisper, 3 join. Audited, and on both calls' paths. Needs the admin scope (hearing calls unnoticed is a company admin's).",
        "admin",
        :tenant,
        body: %{
          type: "object",
          required: ["extension_id", "extension", "mode"],
          properties: %{
            extension_id: %{type: "string", format: "uuid", description: "the supervisor's"},
            extension: %{
              type: "string",
              description: "the number of the extension to listen to",
              example: "101"
            },
            mode: %{type: "string", enum: Telephony.listen_modes()}
          }
        },
        status: 202,
        response: %{type: "object", properties: %{call_id: %{type: "string", format: "uuid"}}}
      )

  def operation(:hangup),
    do:
      op(
        "Live calls",
        "Hang up a call (422 emergency_call for an emergency call, or another call of an extension on one)",
        "calls",
        :any,
        response: nil
      )

  def operation(:transfer),
    do:
      op(
        "Live calls",
        "Blind transfer: the caller's side goes to the new destination, the other side is released (422 emergency_call as for hanging up)",
        "calls",
        :tenant,
        body: %{type: "object", required: ["to"], properties: %{to: @to}},
        response: nil
      )

  def create(conn, %{"extension_id" => ext_id, "to" => to}) do
    with {:ok, call_id} <-
           Telephony.originate(scope(conn), ext_id, to, actor(conn)),
         do: conn |> put_status(202) |> json(%{data: %{call_id: call_id}})
  end

  def create(_conn, _), do: {:error, {:bad_request, "extension_id and to are required"}}

  def listen(conn, %{"extension_id" => ext_id, "extension" => number, "mode" => mode})
      when is_binary(number) and is_binary(mode) do
    with {:ok, call_id} <-
           Telephony.listen(scope(conn), ext_id, number, mode, actor(conn)),
         do: conn |> put_status(202) |> json(%{data: %{call_id: call_id}})
  end

  def listen(_conn, _),
    do: {:error, {:bad_request, "extension_id, extension and mode are required"}}

  def index(conn, _) do
    scope = scope(conn)
    # The media server, the bridged channel and who may be listened to are internal.
    internal = [:media, :peer, :listening, :emergency]
    calls = scope |> Telephony.list_live_calls() |> Enum.map(&Map.drop(&1, internal))

    whole_list(
      conn,
      if(scope.kind == :platform, do: calls, else: Enum.map(calls, &Map.delete(&1, :tenant_id)))
    )
  end

  def hangup(conn, %{"id" => id}),
    do: reply(conn, Telephony.hangup_call(scope(conn), id, actor(conn)))

  def transfer(conn, %{"id" => id, "to" => to}),
    do:
      reply(
        conn,
        Telephony.transfer_call(scope(conn), id, to, actor(conn))
      )

  def transfer(_conn, _), do: {:error, {:bad_request, "to is required"}}
end

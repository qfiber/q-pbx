defmodule QPBX.Web.Api.ReachController do
  @moduledoc "Reach (tenant keys with the `calls` scope, #43): a call placed for the company, answered by a menu."
  use QPBX.Web, :api_controller
  alias QPBX.Reach.Call

  @call Schemas.of(Call, "ReachCall")
  @fields ~w(number ivr_id from_number prompt_id ring_seconds external_id)a
  @input Call
         |> Schemas.input("ReachCallInput", ~w(number ivr_id))
         |> Map.update!(:properties, &Map.take(&1, @fields))

  def operation(:create),
    do:
      op(
        "Reach",
        "Call a number; whoever answers gets the menu ivr_id. from_number: one of the company's numbers (default: its first); prompt_id: one of its recordings, played in this call instead of the menu's greeting; ring_seconds: 10 to 120, default 45; external_id: your own reference, in every event, with one unfinished call at a time. The call goes by the company's dial rules, routes and plan. Its steps come as reach.placed, reach.answered, reach.key, reach.connected and reach.ended (outcome: answered, no_answer, busy, failed or refused) webhooks and stream events.",
        "calls",
        :tenant,
        body: @input,
        status: 202,
        response: @call
      )

  def create(conn, params),
    do: reply(conn, QPBX.Telephony.reach_call(scope(conn), params, actor(conn)), 202)
end

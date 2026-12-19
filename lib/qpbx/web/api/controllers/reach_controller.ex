defmodule QPBX.Web.Api.ReachController do
  @moduledoc """
  Reach (tenant keys): a call placed for the company, answered by a menu (#43, scope `calls`); the
  rules those calls obey and the numbers not to call again (#44); the calls and what came of them
  (#45).
  """
  use QPBX.Web, :api_controller
  alias QPBX.Reach
  alias QPBX.Reach.{Call, OptOut, Settings}

  @day %{type: "string", format: "date"}
  @call Schemas.of(Call, "ReachCall")
  @fields ~w(number ivr_id from_number prompt_id ring_seconds time_zone external_id test)a
  @input Call
         |> Schemas.input("ReachCallInput", ~w(number ivr_id))
         |> Map.update!(:properties, &Map.take(&1, @fields))

  @rules %{
    rules: %{
      type: "array",
      items: %{
        type: "object",
        properties: %{
          days: %{type: "array", items: %{type: "integer"}, description: "1 Monday to 7 Sunday"},
          from: %{type: "string", description: "HH:MM"},
          to: %{type: "string", description: "HH:MM; at or before from: the next day"}
        }
      }
    }
  }
  @settings Settings
            |> Schemas.of("ReachSettings")
            |> Map.update!(:properties, &Map.merge(&1, @rules))
  @settings_input Schemas.input(Settings, "ReachSettingsInput", [], @rules)
  @opt_out Schemas.of(OptOut, "ReachOptOut")

  def operation(:create),
    do:
      op(
        "Reach",
        "Call a number; whoever answers gets the menu ivr_id. from_number: one of the company's numbers (default: the settings', else its first); prompt_id: one of its recordings, played in this call instead of the menu's greeting; ring_seconds: 10 to 120 (default: the settings'); time_zone: the called number's, for the calling hours; external_id: your own reference, in every event, with one unfinished call at a time; test: true to try a menu yourself: number is an extension's or the settings' test_number, and the calling hours, the calls to one number and the retries are left out. The call waits until the company's Reach settings let it be placed (due_at), and goes by its dial rules, routes and plan. One refused now comes back done, with its outcome. Its steps come as reach.placed (each try), reach.answered, reach.key, reach.connected and reach.ended webhooks and stream events. outcome: answered, no_answer, busy, failed, opted_out, cancelled or refused (reason: outside_hours, waited_too_long, number_limit, monthly_limit, not_in_plan, or the dial rule or cause).",
        "calls",
        :tenant,
        body: @input,
        status: 202,
        response: @call
      )

  def operation(:index),
    do:
      op("Reach", "The company's Reach calls, newest first", "read", :tenant,
        params:
          Page.params() ++
            [
              query("from", "asked for from this day (the tenant's time zone)", @day),
              query("to", "last day", @day),
              query("number", "part of the number called"),
              query("ivr_id", "calls with this menu", %{type: "string", format: "uuid"}),
              query("status", "", %{type: "string", enum: Call.statuses()}),
              query("outcome", "of finished calls", %{type: "string", enum: Call.outcomes()}),
              query("external_id", "your own reference")
            ],
        response: {:list, @call}
      )

  def operation(:show),
    do:
      op(
        "Reach",
        "A Reach call: its state, the keys pressed, each try (tried_at, and how it ended in tried_outcomes) and, once answered, its call_id in the call records",
        "read",
        :tenant,
        response: @call
      )

  def operation(:cancel),
    do:
      op(
        "Reach",
        "Give up a call still waiting to be placed, also between tries (outcome cancelled, with its reach.ended); one being dialled or done is refused (not_waiting)",
        "calls",
        :tenant,
        response: @call
      )

  def operation(:settings),
    do:
      op("Reach", "The rules the company's Reach calls obey", "read", :tenant,
        response: @settings
      )

  def operation(:put_settings),
    do:
      op(
        "Reach",
        "Change them. rules: the calling hours, the whole list (none: any time), in the called number's time zone (the call's, else time_zone, else the company's), use_holidays: not on its holidays; outside_hours: wait or refuse; max_wait_hours (1 to 168): how long a call may wait to be placed; calls_per_number (null: no limit) tries to one number in per_number_hours; at_once and per_minute: pacing; retries (0 to 10) after one of retry_outcomes (no_answer, busy, failed), retry_minutes apart; ring_seconds and from_number: for calls that do not say; test_number (null: none): the one outside number a test call may ring",
        "write",
        :tenant,
        body: @settings_input,
        response: @settings
      )

  def operation(:opt_outs),
    do:
      op("Reach", "The numbers Reach does not call again", "read", :tenant,
        response: {:list, @opt_out}
      )

  def operation(:add_opt_out),
    do:
      op(
        "Reach",
        "Add a number (as dialled or E.164); one already there is returned as it is",
        "write",
        :tenant,
        body: %{
          "x-name": "ReachOptOutInput",
          type: "object",
          required: ["number"],
          properties: %{number: %{type: "string"}}
        },
        status: 201,
        response: @opt_out
      )

  def operation(:remove_opt_out),
    do: op("Reach", "Take a number off the list: it can be called again", "write", :tenant)

  def create(conn, params),
    do: reply(conn, QPBX.Telephony.reach_call(scope(conn), params, actor(conn)), 202)

  def index(conn, params) do
    keyset_paged(conn, params, :inserted_at, fn limit, before ->
      tz = actor(conn).tenant.timezone
      Reach.list(scope(conn), params, tz, limit: limit, before: before)
    end)
  end

  def show(conn, %{"id" => id}) do
    with %Call{} = call <- Reach.get(scope(conn), id), do: data(conn, call)
  end

  def cancel(conn, %{"id" => id}),
    do: reply(conn, Reach.cancel(scope(conn), id, actor(conn)))

  def settings(conn, _), do: data(conn, Reach.settings(scope(conn)))

  def put_settings(conn, params),
    do: reply(conn, Reach.put_settings(scope(conn), params, actor(conn)))

  def opt_outs(conn, params), do: paged(conn, Reach.list_opt_outs(scope(conn)), params)

  def add_opt_out(conn, params),
    do: reply(conn, Reach.add_opt_out(scope(conn), params, "api", actor(conn)), 201)

  def remove_opt_out(conn, %{"id" => id}),
    do: reply(conn, Reach.remove_opt_out(scope(conn), id, actor(conn)), 204)
end

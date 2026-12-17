defmodule QPBX.Web.Api.WakeupController do
  @moduledoc "Wake-up calls (tenant keys, #52): the front desk's list; set, change and cancel."
  use QPBX.Web, :api_controller
  alias QPBX.Telephony
  alias QPBX.Telephony.Wakeup

  @wakeup Schemas.of(Wakeup, "Wakeup")

  def operation(:index),
    do:
      op(
        "Wake-up calls",
        "The company's wake-up calls: at (the company's local time), daily, next_at (the next attempt; null: none), tries, last_result (confirmed, snoozed or failed) and last_at",
        "read",
        :tenant,
        response: {:list, @wakeup}
      )

  def operation(:create),
    do:
      op(
        "Wake-up calls",
        "Set or change an extension's wake-up call (one per extension): at (HH:MM, the company's time zone), daily (every day, else once). At the time its phones ring; 1 confirms, 5 snoozes for 10 minutes; not confirmed, it is tried again (4 times in all, 5 minutes apart; /v1/call-settings), then an alert goes to the company's admins.",
        "write",
        :tenant,
        body: %{
          type: "object",
          required: ["extension_id", "at"],
          properties: %{
            extension_id: %{type: "string", format: "uuid"},
            at: %{type: "string", example: "07:30"},
            daily: %{type: "boolean", default: false}
          }
        },
        response: @wakeup
      )

  def operation(:delete),
    do: op("Wake-up calls", "Cancel a wake-up call", "write", :tenant, response: nil)

  def index(conn, _), do: whole_list(conn, Telephony.list_wakeups(scope(conn)))

  def create(conn, %{"extension_id" => ext_id} = params) when is_binary(ext_id) do
    with {:ok, w} <-
           Telephony.set_wakeup(scope(conn), ext_id, Map.take(params, ~w(at daily)), actor(conn)),
         do: data(conn, w)
  end

  def create(_conn, _), do: {:error, {:bad_request, "extension_id and at are required"}}

  def delete(conn, %{"id" => id}),
    do: reply(conn, Telephony.cancel_wakeup(scope(conn), id, actor(conn)), 204)
end

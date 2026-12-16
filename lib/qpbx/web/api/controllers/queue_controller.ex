defmodule QPBX.Web.Api.QueueController do
  @moduledoc "Call queues (tenant keys): agents, which one is offered a call first, the longest wait and where callers go after it."
  use QPBX.Web, :api_controller
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.Queue
  alias QPBX.Web.Api.AgentController

  @queue Schemas.of(Queue, "Queue")
  @input Schemas.input(Queue, "QueueInput", ~w(name))

  def operation(:index),
    do:
      op("Queues", "List queues", "read", :tenant,
        params: Page.params(),
        response: {:list, @queue}
      )

  def operation(:show),
    do: op("Queues", "Get a queue", "read", :tenant, response: @queue)

  def operation(:create),
    do:
      op("Queues", "Create a queue (agents in order)", "write", :tenant,
        body: @input,
        status: 201,
        response: @queue
      )

  def operation(:update),
    do:
      op("Queues", "Change a queue (agents given replace the list)", "write", :tenant,
        body: @input,
        response: @queue
      )

  def operation(:delete),
    do: op("Queues", "Delete a queue", "write", :tenant, response: nil)

  def operation(:live),
    do:
      op(
        "Queues",
        "A queue now: the callers waiting, those waiting to be called back and its agents' states (then follow queue.*, agent.* and call.* on the event stream)",
        "read",
        :tenant,
        response: %{
          type: "object",
          properties: %{
            waiting: %{type: "integer"},
            longest_wait_seconds: %{type: "integer"},
            callers: %{
              type: "array",
              description: "in their order",
              items: %{
                type: "object",
                properties: %{
                  call_id: %{type: "string"},
                  caller: %{type: ["string", "null"]},
                  since: %{type: "string", format: "date-time"},
                  ringing: %{type: "boolean", description: "an agent's phone rings for it"}
                }
              }
            },
            callbacks:
              objects(%{
                id: %{type: "string", format: "uuid"},
                number: %{type: "string", description: "called back on"},
                since: %{
                  type: "string",
                  format: "date-time",
                  description: "joined the queue: their place in it"
                },
                requested_at: %{type: "string", format: "date-time"},
                tried: %{type: "integer"},
                next_at: %{type: "string", format: "date-time", description: "not called before"},
                calling: %{type: "boolean", description: "being called now"}
              }),
            agents: %{
              type: "array",
              description: "in the queue's order",
              items:
                put_in(AgentController.agent_schema(), [:properties, :state], %{
                  type: "string",
                  enum: Telephony.queue_agent_states(),
                  description: "only an available agent is offered calls"
                })
            }
          }
        }
      )

  @count %{type: "integer"}
  @seconds %{type: "integer", description: "seconds"}
  @average %{type: ["integer", "null"], description: "seconds; null without such calls"}
  @counts %{
    answered: @count,
    abandoned: @count,
    overflow: @count,
    callback_requested: %{type: "integer", description: "hung up to be called back"}
  }
  @figures Map.merge(@counts, %{
             calls: @count,
             in_time: %{
               type: ["integer", "null"],
               description: "answered within the queue's target_seconds; null for a removed queue"
             },
             average_answer_seconds: @average,
             average_abandon_seconds: @average,
             longest_wait_seconds: @seconds,
             callback_answered: %{type: "integer", description: "called back, with an agent"},
             callback_failed: %{type: "integer", description: "callbacks given up"}
           })

  def operation(:report),
    do:
      op(
        "Queues",
        "The queues' and agents' figures over a range of days: by queue, day, hour of the day and agent",
        "read",
        :tenant,
        params: report_days() ++ [query("queue_id", "one queue only")],
        response: %{
          type: "object",
          properties: %{
            from: %{type: "string", format: "date"},
            to: %{type: "string", format: "date"},
            total: %{type: "object", properties: @figures},
            queues:
              objects(
                Map.merge(@figures, %{
                  id: %{type: "string", format: "uuid"},
                  name: %{type: ["string", "null"], description: "null for a removed queue"},
                  target_seconds: %{type: ["integer", "null"]}
                })
              ),
            days: objects(Map.put(@counts, :day, %{type: "string", format: "date"})),
            hours: objects(Map.put(@counts, :hour, %{type: "integer", description: "0 to 23"})),
            agents:
              objects(%{
                id: %{type: "string", format: "uuid", description: "the extension's"},
                number: %{type: ["string", "null"], description: "null for a removed extension"},
                name: %{type: ["string", "null"]},
                taken: @count,
                talk_seconds: @seconds,
                wrapup_seconds: @seconds,
                missed: %{type: "integer", description: "rung for a caller and not answered"},
                paused_seconds: @seconds,
                pauses:
                  objects(%{
                    reason: %{type: ["string", "null"]},
                    count: @count,
                    seconds: @seconds
                  })
              })
          }
        }
      )

  def report(conn, params) do
    with {:ok, report} <- scope(conn) |> Telephony.queue_report(params) |> bad_request(),
         do: data(conn, report)
  end

  def live(conn, %{"id" => id}), do: data(conn, Telephony.queue_live(scope(conn), id))

  def index(conn, params), do: paged(conn, Core.list_queues(scope(conn)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_queue!(scope(conn), id))

  def create(conn, params) do
    with {:ok, g} <- Core.create_queue(scope(conn), params, actor(conn)),
         do: data(conn, g, 201)
  end

  def update(conn, %{"id" => id} = params) do
    g = Core.get_queue!(scope(conn), id)

    with {:ok, g} <-
           Core.update_queue(scope(conn), g, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, g)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_queue(scope(conn), Core.get_queue!(scope(conn), id), actor(conn)),
        204
      )
end

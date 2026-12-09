defmodule QPBX.Web.Api.AgentController do
  @moduledoc "Queue agents (tenant keys): who is available, paused or logged out; change it."
  use QPBX.Web, :api_controller
  alias QPBX.Core

  @status %{type: "string", enum: Core.agent_statuses()}
  @reason %{
    type: ["string", "null"],
    enum: Core.agent_pause_reasons() ++ [nil],
    description: "only with paused"
  }

  @agent %{
    type: "object",
    properties: %{
      id: %{type: "string", format: "uuid", description: "the agent's extension"},
      number: %{type: "string"},
      name: %{type: "string"},
      status: @status,
      reason: @reason,
      since: %{
        type: ["string", "null"],
        format: "date-time",
        description: "null: never changed (available)"
      },
      queues: %{
        type: "array",
        items: %{
          type: "object",
          properties: %{id: %{type: "string", format: "uuid"}, name: %{type: "string"}}
        }
      }
    }
  }

  @doc "An agent's schema, also in a queue's live state."
  def agent_schema, do: @agent

  def operation(:index),
    do:
      op("Queue agents", "List the agents of your queues", "read", :tenant,
        response: {:list, @agent}
      )

  def operation(:show),
    do: op("Queue agents", "Get an agent", "read", :tenant, response: @agent)

  def operation(:update),
    do:
      op(
        "Queue agents",
        "Change an agent's status, for all its queues: available, paused or logged_out",
        "write",
        :tenant,
        body: %{
          type: "object",
          required: ["status"],
          properties: %{status: @status, reason: @reason}
        },
        response: @agent
      )

  def index(conn, _), do: whole_list(conn, Core.list_agents(scope(conn)))

  def show(conn, %{"id" => id}) do
    with %{} = agent <- Core.get_agent(scope(conn), id), do: data(conn, agent)
  end

  # The reason left out is none, never the last one.
  def update(conn, %{"id" => id} = params) do
    attrs = %{status: params["status"], reason: params["reason"]}

    with {:ok, agent} <- Core.set_agent_status(scope(conn), id, attrs, actor(conn)),
         do: data(conn, agent)
  end
end

defmodule QPBX.Web.Api.VoiceAgentController do
  @moduledoc "AI voice agents (tenant keys, #68): an outside service that answers calls over SIP. Passwords are never returned."
  use QPBX.Web, :api_controller
  alias QPBX.{Core, Telephony}
  alias QPBX.Core.VoiceAgent

  @voice_agent Schemas.of(VoiceAgent, "VoiceAgent")
  @input Schemas.input(VoiceAgent, "VoiceAgentInput", ~w(name sip_user host), %{
           password: %{type: ["string", "null"], writeOnly: true}
         })

  def operation(:index),
    do:
      op("AI voice agents", "List AI voice agents", "read", :tenant,
        params: Page.params(),
        response: {:list, @voice_agent}
      )

  def operation(:show),
    do: op("AI voice agents", "Get an AI voice agent", "read", :tenant, response: @voice_agent)

  def operation(:create),
    do:
      op(
        "AI voice agents",
        "Create an AI voice agent: sip_user and host (its SIP address; a public address), port, transport (tls unless set; its certificate must be valid for host), srtp (encrypted audio required; on unless set), username and password (the login it asks for, if any; an empty password keeps the saved one), answer_seconds, fallback_type, fallback_id or fallback_number (where the call goes when it does not answer, as for a number's destination; none: refused)",
        "write",
        :tenant,
        body: @input,
        status: 201,
        response: @voice_agent
      )

  def operation(:update),
    do:
      op("AI voice agents", "Change an AI voice agent", "write", :tenant,
        body: @input,
        response: @voice_agent
      )

  def operation(:delete),
    do: op("AI voice agents", "Delete an AI voice agent", "write", :tenant, response: nil)

  def index(conn, params), do: paged(conn, Core.list_voice_agents(scope(conn)), params)
  def show(conn, %{"id" => id}), do: data(conn, Core.get_voice_agent!(scope(conn), id))

  def create(conn, params) do
    with {:ok, a} <- Telephony.create_voice_agent(scope(conn), params, actor(conn)),
         do: data(conn, a, 201)
  end

  def update(conn, %{"id" => id} = params) do
    a = Core.get_voice_agent!(scope(conn), id)

    with {:ok, a} <-
           Telephony.update_voice_agent(scope(conn), a, Map.drop(params, ["id"]), actor(conn)),
         do: data(conn, a)
  end

  def delete(conn, %{"id" => id}),
    do:
      reply(
        conn,
        Core.delete_voice_agent(
          scope(conn),
          Core.get_voice_agent!(scope(conn), id),
          actor(conn)
        ),
        204
      )
end

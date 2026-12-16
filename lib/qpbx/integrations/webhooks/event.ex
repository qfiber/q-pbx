defmodule QPBX.Integrations.Webhooks.Event do
  @moduledoc """
  Bus events as webhook events: the type name and the JSON payload
  `{"id", "type", "version", "created_at", "tenant_id", "data"}`. `id` is the same for every
  endpoint and every resend of one event, so receivers can drop repeats.
  """
  alias QPBX.Events.{
    AgentChangeEvent,
    AgentStatusChanged,
    CallEvent,
    ConferenceEvent,
    ExtensionRegistration,
    FaxReceived,
    FaxSent,
    LimitReached,
    LocationChanged,
    QueueEvent,
    ReachEvent,
    RecordingReady,
    UsageThresholdReached,
    VoicemailReceived,
    WakeupEvent
  }

  @types for(t <- CallEvent.types(), do: "call." <> t) ++
           for(t <- ConferenceEvent.types(), do: "conference." <> t) ++
           for(t <- QueueEvent.types(), do: "queue." <> t) ++
           for(t <- WakeupEvent.types(), do: "wakeup." <> t) ++
           for(t <- ReachEvent.types(), do: "reach." <> t) ++
           for(t <- AgentChangeEvent.types(), do: "agent_change." <> t) ++
           ~w(agent.status_changed extension.registered extension.unregistered voicemail.received recording.ready
              fax.received fax.sent fax.failed limit.reached usage.threshold_reached location.changed)

  @doc "The event types an endpoint can subscribe to (the ones Q-PBX emits so far)."
  def types, do: @types

  @doc "The bus events webhooks are made from."
  def sources,
    do: [
      CallEvent,
      ConferenceEvent,
      QueueEvent,
      WakeupEvent,
      ReachEvent,
      AgentChangeEvent,
      AgentStatusChanged,
      ExtensionRegistration,
      VoicemailReceived,
      RecordingReady,
      FaxReceived,
      FaxSent,
      LimitReached,
      UsageThresholdReached,
      LocationChanged
    ]

  @doc "`{type, tenant_id, data}` for a bus event, or nil when no webhook carries it."
  def from(%CallEvent{type: t} = e), do: {"call." <> t, e.tenant_id, data(e, [:type])}

  def from(%ConferenceEvent{type: t} = e),
    do: {"conference." <> t, e.tenant_id, data(e, [:type])}

  def from(%QueueEvent{type: t} = e), do: {"queue." <> t, e.tenant_id, data(e, [:type])}
  def from(%WakeupEvent{type: t} = e), do: {"wakeup." <> t, e.tenant_id, data(e, [:type])}
  def from(%ReachEvent{type: t} = e), do: {"reach." <> t, e.tenant_id, data(e, [:type])}

  def from(%AgentChangeEvent{type: t} = e),
    do: {"agent_change." <> t, e.tenant_id, data(e, [:type])}

  def from(%ExtensionRegistration{type: t} = e),
    do: {"extension." <> t, e.tenant_id, data(e, [:type])}

  def from(%AgentStatusChanged{} = e), do: {"agent.status_changed", e.tenant_id, data(e, [])}
  def from(%VoicemailReceived{} = e), do: {"voicemail.received", e.tenant_id, data(e, [])}
  def from(%RecordingReady{} = e), do: {"recording.ready", e.tenant_id, data(e, [])}
  def from(%FaxReceived{} = e), do: {"fax.received", e.tenant_id, data(e, [])}
  def from(%FaxSent{status: "sent"} = e), do: {"fax.sent", e.tenant_id, data(e, [:status])}
  def from(%FaxSent{} = e), do: {"fax.failed", e.tenant_id, data(e, [:status])}
  def from(%LimitReached{} = e), do: {"limit.reached", e.tenant_id, data(e, [])}
  def from(%LocationChanged{} = e), do: {"location.changed", e.tenant_id, data(e, [])}

  def from(%UsageThresholdReached{} = e),
    do: {"usage.threshold_reached", e.tenant_id, data(e, [])}

  def from(_), do: nil

  @doc """
  The message for one bus event, as webhooks send it and the event stream pushes it:
  `{tenant_id, type, map}`, or nil when no webhook carries the event.
  """
  def message(event) do
    case from(event) do
      {type, tid, data} when is_binary(tid) ->
        {tid, type,
         %{
           id: Map.get(event, :id) || Ecto.UUID.generate(),
           type: type,
           version: Map.get(event, :version, 1),
           created_at: Map.get(event, :at) || DateTime.utc_now(),
           tenant_id: tid,
           data: data
         }}

      _ ->
        nil
    end
  end

  defp data(e, drop),
    do: e |> Map.from_struct() |> Map.drop([:id, :version, :tenant_id, :at | drop])
end

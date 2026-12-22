defmodule QPBX.Notify.Sources.Health do
  @moduledoc """
  Health and operations alerts (for `QPBX.Notify.Sources.actions/1`): health checks
  (`HealthChanged`: FreeSWITCH, Kamailio, PostgreSQL down; disk, certificate, backups, the job
  backlog), trunks (`TrunkStatusChanged`), a webhook given up (`WebhookDeadLettered`), a CRM
  connection paused (`CrmStatusChanged`; resolved when it works again), a
  wake-up call nobody confirmed after its last try (`WakeupEvent` `failed`, #52).
  Recovery resolves: a component back to ok, a trunk back up, that extension's next wake-up
  confirmed.
  """
  use Gettext, backend: QPBX.Notify.Gettext

  alias QPBX.Events.{
    AgentChangeEvent,
    CrmStatusChanged,
    HealthChanged,
    ServerUpdatesWaiting,
    TrunkStatusChanged,
    WakeupEvent,
    WebhookDeadLettered
  }

  alias QPBX.Notify.AlertText

  @doc "The alerts a health or operations event calls for."
  def actions(%HealthChanged{status: "ok", component: c}), do: [{:resolve, nil, "health:#{c}"}]

  # Trunks have their own alerts (TrunkStatusChanged).
  def actions(%HealthChanged{component: "trunk_registrations"}), do: []

  def actions(%HealthChanged{component: c} = e) do
    {kind, title} = health_kind(c, e.detail)
    severity = if kind == "service_down" or e.status == "error", do: "critical", else: "warning"

    [
      {:raise,
       AlertText.put(
         %{
           kind: kind,
           key: "health:#{c}",
           severity: severity,
           data: %{component: c, status: e.status}
         },
         title,
         {"%{detail}", %{detail: e.detail || e.status}}
       )}
    ]
  end

  def actions(%TrunkStatusChanged{up: false} = t),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "trunk_down",
           key: "trunk:#{t.trunk_id}",
           tenant_id: t.tenant_id,
           data: %{trunk_id: t.trunk_id}
         },
         {dgettext_noop("alerts", "Trunk down: %{name}"), %{name: t.name}},
         trunk_reason(t)
       )}
    ]

  def actions(%TrunkStatusChanged{up: true} = t),
    do: [{:resolve, t.tenant_id, "trunk:#{t.trunk_id}"}]

  def actions(%WakeupEvent{type: "failed"} = w),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "wakeup_failed",
           key: "wakeup:#{w.extension_id}",
           tenant_id: w.tenant_id,
           data: %{extension_id: w.extension_id, extension: w.extension, wake_time: w.wake_time}
         },
         {dgettext_noop("alerts", "Wake-up call not confirmed: %{extension}"),
          %{extension: w.extension}},
         {dgettext_noop(
            "alerts",
            "Extension %{extension}'s wake-up call at %{time} was tried %{tries} times and nobody confirmed it. Someone should check on the room."
          ), %{extension: w.extension, time: w.wake_time, tries: w.try}}
       )}
    ]

  def actions(%WakeupEvent{type: "confirmed"} = w),
    do: [{:resolve, w.tenant_id, "wakeup:#{w.extension_id}"}]

  def actions(%WakeupEvent{}), do: []

  def actions(%WebhookDeadLettered{} = w),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "webhook_dead",
           key: "webhook:#{w.endpoint_id}",
           tenant_id: w.tenant_id,
           data: %{endpoint_id: w.endpoint_id}
         },
         {dgettext_noop("alerts", "Webhook endpoint failing"), %{}},
         {dgettext_noop(
            "alerts",
            "%{url} did not accept %{event}, and the delivery was given up after its last try. See its delivery log."
          ), %{url: w.url, event: w.event_type}}
       )}
    ]

  def actions(%CrmStatusChanged{status: "working"} = c),
    do: [{:resolve, c.tenant_id, "crm:#{c.provider}"}]

  def actions(%CrmStatusChanged{} = c),
    do: [
      {:raise,
       AlertText.put(
         %{kind: "crm_paused", key: "crm:#{c.provider}", tenant_id: c.tenant_id, data: %{}},
         {dgettext_noop("alerts", "CRM connection paused"), %{}},
         {dgettext_noop(
            "alerts",
            "Calls are no longer logged in your CRM: %{reason}. Check its key under Integrations and save it again."
          ), %{reason: c.reason || ""}}
       )}
    ]

  def actions(%ServerUpdatesWaiting{servers: servers} = e) do
    security? = Enum.any?(servers, &(&1.security != []))

    {kind, title} =
      cond do
        e.urgent and security? ->
          {"os_security_update", dgettext_noop("alerts", "Security updates for your servers")}

        e.urgent ->
          {"os_updates", dgettext_noop("alerts", "A server needs a restart")}

        true ->
          {"os_updates", dgettext_noop("alerts", "Operating system updates are waiting")}
      end

    [
      {:raise,
       AlertText.put(
         %{kind: kind, key: "server_updates", data: %{servers: servers}},
         {title, %{}},
         Enum.flat_map(servers, &server_lines/1) ++
           [
             "\n\n",
             {dgettext_noop(
                "alerts",
                "Debian installs its updates by itself within a day; a restart is yours to do, when there are no calls. Platform > Server health has the details."
              ), %{}}
           ]
       )}
    ]
  end

  # An AI agent's change waits for an admin; resolved once someone decides.
  def actions(%AgentChangeEvent{type: "proposed"} = c),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "agent_change",
           key: "agent_change:#{c.change_id}",
           tenant_id: c.tenant_id,
           data: %{change_id: c.change_id, tool: c.tool}
         },
         {dgettext_noop("alerts", "An AI agent's change waits for approval"), %{}},
         {dgettext_noop(
            "alerts",
            "The agent using the API key %{key} asked for a change (%{tool}). Approve or reject it under Integrations > Agent changes; nothing changes until then."
          ), %{key: c.api_key_name, tool: c.tool}}
       )}
    ]

  def actions(%AgentChangeEvent{} = c),
    do: [{:resolve, c.tenant_id, "agent_change:#{c.change_id}"}]

  def actions(_), do: []

  defp server_lines(s) do
    updates =
      cond do
        s.security != [] ->
          [
            "\n\n",
            {dgettext_noop(
               "alerts",
               "%{server}: updates waiting: %{count}, of them for security: %{packages}."
             ), %{server: s.name, count: s.updates, packages: some(s.security)}}
          ]

        s.updates > 0 ->
          [
            "\n\n",
            {dgettext_noop("alerts", "%{server}: updates waiting: %{count}."),
             %{server: s.name, count: s.updates}}
          ]

        true ->
          []
      end

    if s.restart,
      do:
        updates ++
          [
            "\n\n",
            {dgettext_noop(
               "alerts",
               "The Q-PBX server %{server} finished installing updates that need a restart:"
             ), %{server: s.name}},
            "\n",
            s.restart |> String.split(", ") |> Enum.map_join("\n", &("• " <> &1))
          ],
      else: updates
  end

  defp some(names) when length(names) > 10,
    do: Enum.join(Enum.take(names, 10), ", ") <> ", …"

  defp some(names), do: Enum.join(names, ", ")

  # The trunk monitor's reasons, each a whole sentence to translate; anything else as given.
  defp trunk_reason(%{name: name, reason: "no address answers OPTIONS"}),
    do:
      {dgettext_noop(
         "alerts",
         "%{name}: no address of the carrier answers OPTIONS. Calls go to the next trunk of each route."
       ), %{name: name}}

  defp trunk_reason(%{name: name, reason: "registration failed"}),
    do:
      {dgettext_noop(
         "alerts",
         "%{name}: the carrier refused the registration. Calls go to the next trunk of each route."
       ), %{name: name}}

  defp trunk_reason(%{name: name, reason: "not registered at the carrier"}),
    do:
      {dgettext_noop(
         "alerts",
         "%{name}: not registered at the carrier. Calls go to the next trunk of each route."
       ), %{name: name}}

  defp trunk_reason(t),
    do:
      {dgettext_noop("alerts", "%{name}: %{reason}. Calls go to the next trunk of each route."),
       %{name: t.name, reason: t.reason}}

  # Kamailio answers, with its shared memory low (`QPBX.Web.Health.Checks.shm/1`).
  defp health_kind("kamailio", "low: " <> _),
    do: {"service_down", {dgettext_noop("alerts", "Kamailio is low on memory"), %{}}}

  defp health_kind(c, _detail), do: health_kind(c)

  defp health_kind(c) when c in ~w(postgres freeswitch kamailio nginx),
    do:
      {"service_down",
       {dgettext_noop("alerts", "%{service} is not answering"), %{service: service(c)}}}

  defp health_kind("firewall"),
    do: {"service_down", {dgettext_noop("alerts", "The firewall is not taking changes"), %{}}}

  defp health_kind("disk"), do: {"disk", {dgettext_noop("alerts", "Disk space low"), %{}}}

  defp health_kind("certificate"),
    do: {"certificate_expiring", {dgettext_noop("alerts", "Certificate expiring"), %{}}}

  defp health_kind("backups"),
    do: {"backup_failed", {dgettext_noop("alerts", "Backups failing"), %{}}}

  defp health_kind("emergency"),
    do: {"emergency_gap", {dgettext_noop("alerts", "Emergency calls may not go out"), %{}}}

  defp health_kind("oban_backlog"),
    do: {"queue_backlog", {dgettext_noop("alerts", "Background jobs piling up"), %{}}}

  defp health_kind(other),
    do: {"service_down", {dgettext_noop("alerts", "%{service} is failing"), %{service: other}}}

  defp service("postgres"), do: "PostgreSQL"
  defp service("freeswitch"), do: "FreeSWITCH"
  defp service("kamailio"), do: "Kamailio"
  defp service("nginx"), do: "nginx"
end

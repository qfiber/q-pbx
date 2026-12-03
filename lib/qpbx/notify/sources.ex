defmodule QPBX.Notify.Sources do
  @moduledoc """
  Where alerts come from: bus events become alerts (`actions/1`, pure: each event to
  `{:raise, attrs}` and `{:resolve, tenant_id, key}`), run by this process.

  - Security: Kamailio bans (`EdgeBanned`: failed SIP logins against a tenant's domain are that
    tenant's brute force; floods, scanners and rate bans are platform SIP attacks), office IPs
    that would have been banned (`EdgeAlert`), fraud rules (`FraudAlert`: blocked or not),
    portal logins (`LoginAlert`: a new address, a failed 2FA code, failures on an account, a
    blocked address).
  - Health: health checks (`HealthChanged`: FreeSWITCH, Kamailio, PostgreSQL down; disk,
    certificate, backups, the job backlog), trunks (`TrunkStatusChanged`), crash loops (3
    crashes of one kind of process within 5 minutes, from `QPBX.Notify.CrashWatch`).
  - Usage: thresholds (`UsageThresholdReached`), limits reached (`LimitReached`), the monthly
    summary (`UsageSummary`).
  - Operations: a phone unregistered for longer than `offline_minutes` (15 by default; config
    `:qpbx, QPBX.Notify`), a webhook given up (`WebhookDeadLettered`).
  - Personal: missed calls and voicemail, to the user of the extension.

  Recovery resolves: a component back to ok, a trunk back up, a phone registered again.
  """
  use GenServer
  use Gettext, backend: QPBX.Notify.Gettext
  require Logger
  alias QPBX.Core
  alias QPBX.Events

  alias QPBX.Events.{
    CallEvent,
    CallQuality,
    EdgeAlert,
    EdgeBanned,
    ExtensionRegistration,
    FraudAlert,
    HealthChanged,
    LimitReached,
    LoginAlert
  }

  alias QPBX.Events.{
    TrunkStatusChanged,
    UsageSummary,
    UsageThresholdReached,
    VoicemailReceived,
    WebhookDeadLettered
  }

  alias QPBX.Notify.Alerts
  alias QPBX.Notify.AlertText

  @sources [
    EdgeBanned,
    EdgeAlert,
    FraudAlert,
    LoginAlert,
    HealthChanged,
    TrunkStatusChanged,
    UsageThresholdReached,
    UsageSummary,
    LimitReached,
    WebhookDeadLettered,
    CallEvent,
    VoicemailReceived,
    ExtensionRegistration,
    CallQuality
  ]
  @crash_window 5 * 60
  @crash_count 3
  # Poor audio: an alert when 3 legs of a tenant's calls were poor within 15 minutes (one bad
  # call is not news); repeats are grouped as alerts are.
  @poor_window 15 * 60
  @poor_count 3

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc false
  # From QPBX.Notify.CrashWatch (the logger handler): a process of this kind crashed.
  def crashed(kind),
    do: GenServer.cast(__MODULE__, {:crashed, kind, System.monotonic_time(:second)})

  @impl true
  def init(_) do
    for s <- @sources, do: Events.subscribe(s)
    QPBX.Notify.CrashWatch.install()
    {:ok, %{offline: %{}, crashes: %{}, poor: %{}}}
  end

  @impl true
  def handle_info({:event, %ExtensionRegistration{} = e}, s), do: {:noreply, registration(e, s)}

  def handle_info({:event, %CallQuality{} = e}, s), do: {:noreply, call_quality(e, s)}

  def handle_info({:event, event}, s) do
    run(actions(event))
    {:noreply, s}
  end

  def handle_info({:offline, key, attrs}, s) do
    # A tenant deleted while its phone was away has nobody to tell (and no row to tie it to).
    if Map.has_key?(s.offline, key) and Core.get_tenant(attrs.tenant_id) != nil,
      do: run([{:raise, attrs}])

    {:noreply, %{s | offline: Map.delete(s.offline, key)}}
  end

  defp call_quality(%CallQuality{tenant_id: tid} = e, s) do
    now = System.monotonic_time(:second)
    times = Enum.filter([now | s.poor[tid] || []], &(now - &1 < @poor_window))

    if length(times) >= @poor_count do
      run([
        {:raise,
         AlertText.put(
           %{
             kind: "poor_call_quality",
             key: "call_quality:#{tid}",
             tenant_id: tid,
             data: %{call_id: e.call_id, trunk_id: e.trunk_id, mos: e.mos, loss_pct: e.loss_pct}
           },
           {dgettext_noop("alerts", "Poor call audio"), %{}},
           {dgettext_noop(
              "alerts",
              "%{legs} call legs had poor audio within 15 minutes (the last: MOS %{mos}, %{loss}% lost). Each call's trace says where: Calls, then the call."
            ), %{legs: length(times), mos: e.mos || "?", loss: e.loss_pct || 0}}
         )}
      ])
    end

    %{s | poor: Map.put(s.poor, tid, times)}
  end

  @impl true
  def handle_cast({:crashed, kind, at}, s) do
    times = Enum.filter([at | s.crashes[kind] || []], &(at - &1 < @crash_window))

    if length(times) >= @crash_count do
      run([
        {:raise,
         AlertText.put(
           %{kind: "crash_loop", key: "crash:#{kind}", data: %{process: kind}},
           {dgettext_noop("alerts", "Crash loop: %{process}"), %{process: kind}},
           {dgettext_noop("alerts", "%{process} crashed %{count} times within 5 minutes."),
            %{process: kind, count: length(times)}}
         )}
      ])
    end

    {:noreply, %{s | crashes: Map.put(s.crashes, kind, times)}}
  end

  # An unregistered phone: an alert if it stays away; registered again: cancelled or resolved.
  defp registration(%ExtensionRegistration{type: "unregistered"} = e, s) do
    key = "offline:#{e.device}"

    attrs =
      AlertText.put(
        %{
          kind: "device_offline",
          key: key,
          tenant_id: e.tenant_id,
          data: %{device: e.device, extension_id: e.extension_id}
        },
        {dgettext_noop("alerts", "Phone offline: %{device}"), %{device: e.device}},
        {dgettext_noop(
           "alerts",
           "Device %{device} of extension %{extension} has been unregistered for more than %{minutes} minutes (%{reason})."
         ),
         %{device: e.device, extension: e.extension, minutes: offline_minutes(), reason: e.reason}}
      )

    # offline_ms: tests only.
    ms = Application.get_env(:qpbx, QPBX.Notify, [])[:offline_ms] || offline_minutes() * 60_000
    ref = Process.send_after(self(), {:offline, {e.tenant_id, key}, attrs}, ms)

    %{s | offline: Map.put(s.offline, {e.tenant_id, key}, ref)}
  end

  defp registration(%ExtensionRegistration{type: "registered"} = e, s) do
    key = {e.tenant_id, "offline:#{e.device}"}
    if ref = s.offline[key], do: Process.cancel_timer(ref)
    run([{:resolve, e.tenant_id, "offline:#{e.device}"}])
    %{s | offline: Map.delete(s.offline, key)}
  end

  defp offline_minutes, do: Application.get_env(:qpbx, QPBX.Notify, [])[:offline_minutes] || 15

  defp run(actions) do
    for a <- actions do
      case a do
        {:raise, attrs} -> {:ok, _} = Alerts.raise(attrs)
        {:resolve, tid, key} -> :ok = Alerts.resolve_key(tid, key)
      end
    end

    :ok
  rescue
    e -> Logger.error("alerts: an alert source failed: #{Exception.message(e)}")
  end

  @doc "The alerts an event calls for."
  def actions(%EdgeBanned{reason: "auth failures", domain: domain} = e) when is_binary(domain) do
    where = if e.port, do: "#{e.ip}:#{e.port}", else: e.ip

    [
      {:raise,
       AlertText.put(
         %{
           kind: "brute_force",
           key: "sip_auth:#{e.ip}",
           tenant_id: Core.tenant_id_for_domain(domain),
           data: %{ip: e.ip, port: e.port, domain: domain}
         },
         {dgettext_noop("alerts", "Failed SIP logins from %{ip}"), %{ip: e.ip}},
         {dgettext_noop(
            "alerts",
            "%{address} was banned after repeated failed logins to %{domain}."
          ), %{address: where, domain: domain}}
       )}
    ]
  end

  def actions(%EdgeBanned{} = e) do
    where = if e.port, do: "#{e.ip}:#{e.port}", else: e.ip

    [
      {:raise,
       AlertText.put(
         %{
           kind: "sip_attack",
           key: "sip_attack",
           data: %{ip: e.ip, port: e.port, reason: e.reason}
         },
         {dgettext_noop("alerts", "SIP attack: %{reason}"), %{reason: e.reason}},
         {dgettext_noop("alerts", "%{address} was banned (%{reason})."),
          %{address: where, reason: e.reason}}
       )}
    ]
  end

  def actions(%EdgeAlert{ip: ip, reason: reason}),
    do: [
      {:raise,
       AlertText.put(
         %{kind: "sip_attack", key: "office_ip:#{ip}", data: %{ip: ip, reason: reason}},
         {dgettext_noop("alerts", "Office IP %{ip} would have been banned"), %{ip: ip}},
         {dgettext_noop(
            "alerts",
            "%{ip} hit the %{reason} limit. It is an office address, so it was not banned; check the phones there."
          ), %{ip: ip, reason: reason}}
       )}
    ]

  def actions(%FraudAlert{blocked: true} = e),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "fraud_block",
           key: "fraud:#{e.rule}",
           tenant_id: e.tenant_id,
           data: %{rule: e.rule}
         },
         {dgettext_noop("alerts", "Outbound calls blocked: %{rule}"), %{rule: e.rule}},
         {dgettext_noop(
            "alerts",
            "A fraud rule blocked the tenant's outbound calls: %{detail}. A platform admin can lift the block."
          ), %{detail: e.detail}}
       )}
    ]

  def actions(%FraudAlert{} = e),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "unusual_activity",
           key: "unusual:#{e.rule}",
           tenant_id: e.tenant_id,
           data: %{rule: e.rule}
         },
         {dgettext_noop("alerts", "Unusual calling: %{rule}"), %{rule: e.rule}},
         {"%{detail}", %{detail: e.detail || e.rule}}
       )}
    ]

  def actions(%LoginAlert{kind: "new_ip"} = e),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "login_new_ip",
           key: "login_ip:#{e.account_id}:#{e.ip}",
           tenant_id: e.tenant_id,
           data: account(e)
         },
         {dgettext_noop("alerts", "Login from a new address"), %{}},
         {dgettext_noop(
            "alerts",
            "Your account logged in from %{ip}, an address it has not used lately. If this was not you, change your password and end your other sessions."
          ), %{ip: e.ip}}
       )}
    ]

  def actions(%LoginAlert{kind: "failed_2fa"} = e),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "failed_2fa",
           key: "2fa:#{e.account_id}:#{System.unique_integer([:positive])}",
           tenant_id: e.tenant_id,
           data: account(e)
         },
         {dgettext_noop("alerts", "Wrong two-factor code"), %{}},
         {dgettext_noop(
            "alerts",
            "Your password was right but the code was wrong, from %{ip}. If this was not you, change your password."
          ), %{ip: e.ip}}
       )}
    ]

  def actions(%LoginAlert{kind: "account_failures"} = e),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "brute_force",
           key: "portal_account:#{e.account_id}",
           tenant_id: e.tenant_id,
           data: account(e)
         },
         {dgettext_noop("alerts", "Failed portal logins on an account"), %{}},
         {dgettext_noop("alerts", "%{detail} on one portal account."), %{detail: e.detail}}
       )}
    ]

  def actions(%LoginAlert{kind: "ip_blocked"} = e),
    do: [
      {:raise,
       AlertText.put(
         %{kind: "brute_force", key: "portal_ip:#{e.ip}", data: %{ip: e.ip}},
         {dgettext_noop("alerts", "Address blocked after failed portal logins"), %{}},
         {dgettext_noop("alerts", "%{ip} is blocked for %{time} after failed logins."),
          %{ip: e.ip, time: e.detail}}
       )}
    ]

  def actions(%HealthChanged{status: "ok", component: c}), do: [{:resolve, nil, "health:#{c}"}]

  # Trunks have their own alerts (TrunkStatusChanged).
  def actions(%HealthChanged{component: "trunk_registrations"}), do: []

  def actions(%HealthChanged{component: c} = e) do
    {kind, title} = health_kind(c)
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

  def actions(%UsageThresholdReached{} = u) do
    left = tenths(max(u.allowed - u.used, 0))

    severity =
      cond do
        u.percent >= 100 -> "critical"
        u.percent >= 90 -> "warning"
        true -> "info"
      end

    tail =
      cond do
        u.percent >= 100 ->
          [
            {dgettext_noop(
               "alerts",
               "Outbound calls are refused until the period ends on %{date}, as the plan says; emergency numbers still work."
             ), %{date: u.period_end}}
          ]

        u.run_out ->
          [
            {dgettext_noop("alerts", "%{left} minutes are left until %{date}."),
             %{left: left, date: u.period_end}},
            {dgettext_noop("alerts", "At this month's rate they run out on %{date}."),
             %{date: u.run_out}}
          ]

        true ->
          [
            {dgettext_noop("alerts", "%{left} minutes are left until %{date}."),
             %{left: left, date: u.period_end}}
          ]
      end

    [
      {:raise,
       AlertText.put(
         %{
           kind: "usage_threshold",
           key: "usage:#{u.limit}:#{u.period_end}:#{u.percent}",
           tenant_id: u.tenant_id,
           severity: severity,
           data: Map.take(u, [:limit, :percent, :used, :allowed, :period_end, :run_out])
         },
         {dgettext_noop("alerts", "%{percent}% of outbound minutes used"), %{percent: u.percent}},
         [
           {dgettext_noop(
              "alerts",
              "%{used} of %{allowed} outbound minutes used this month (%{percent}%)."
            ), %{used: u.used, allowed: u.allowed, percent: u.percent}}
           | tail
         ]
       )}
    ]
  end

  def actions(%UsageSummary{} = u) do
    lines =
      for {dir, t} <- Enum.sort(u.totals),
          do:
            {dgettext_noop(
               "alerts",
               "%{direction}: %{calls} calls, %{answered} answered, %{minutes} minutes."
             ), %{direction: dir, calls: t.calls, answered: t.answered, minutes: t.minutes}}

    [
      {:raise,
       AlertText.put(
         %{
           kind: "usage_summary",
           key: "summary:#{u.month}",
           tenant_id: u.tenant_id,
           data: %{month: u.month}
         },
         {dgettext_noop("alerts", "Usage for %{month}"), %{month: u.month}},
         lines
       )}
    ]
  end

  def actions(%LimitReached{} = l),
    do: [
      {:raise,
       AlertText.put(
         %{
           kind: "limit_reached",
           key: "limit:#{l.limit}:#{Date.utc_today()}",
           tenant_id: l.tenant_id,
           data: %{limit: l.limit}
         },
         {dgettext_noop("alerts", "Limit reached: %{limit}"), %{limit: l.limit}},
         {dgettext_noop("alerts", "A call was refused: %{detail}."),
          %{detail: l.detail || l.limit}}
       )}
    ]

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
            "%{url} did not accept %{event} for 24 hours; the delivery was given up. See its delivery log."
          ), %{url: w.url, event: w.event_type}}
       )}
    ]

  def actions(%CallEvent{type: "missed", extension_ids: ids} = c) do
    for id <- ids,
        %Core.User{} = u <- [Core.extension_user(id)],
        do:
          {:raise,
           AlertText.put(
             %{
               kind: "missed_call",
               key: "missed:#{c.call_id}:#{id}",
               tenant_id: c.tenant_id,
               user_id: u.id,
               data: %{call_id: c.call_id, from: c.from}
             },
             {dgettext_noop("alerts", "Missed call from %{from}"), %{from: c.from}},
             {dgettext_noop("alerts", "%{caller} called and nobody answered."),
              %{caller: c.from_name || c.from}}
           )}
  end

  def actions(%VoicemailReceived{} = v) do
    case Core.extension_user(v.extension_id) do
      %Core.User{} = u ->
        [
          {:raise,
           AlertText.put(
             %{
               kind: "voicemail",
               key: "vm:#{v.voicemail_id}",
               tenant_id: v.tenant_id,
               user_id: u.id,
               data: %{voicemail_id: v.voicemail_id}
             },
             {dgettext_noop("alerts", "New voicemail from %{from}"), %{from: v.caller_number}},
             {dgettext_noop("alerts", "%{caller} left a %{seconds} second message."),
              %{caller: v.caller_name || v.caller_number, seconds: v.duration}}
           )}
        ]

      nil ->
        []
    end
  end

  def actions(_), do: []

  defp account(e), do: %{account_type: e.account_type, account_id: e.account_id, ip: e.ip}

  # A number of minutes to a tenth; whole numbers without ".0".
  defp tenths(v) do
    m = Float.round(v / 1, 1)
    if m == trunc(m), do: trunc(m), else: m
  end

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

  defp health_kind(c) when c in ~w(postgres freeswitch kamailio),
    do:
      {"service_down",
       {dgettext_noop("alerts", "%{service} is not answering"), %{service: service(c)}}}

  defp health_kind("disk"), do: {"disk", {dgettext_noop("alerts", "Disk space low"), %{}}}

  defp health_kind("certificate"),
    do: {"certificate_expiring", {dgettext_noop("alerts", "Certificate expiring"), %{}}}

  defp health_kind("backups"),
    do: {"backup_failed", {dgettext_noop("alerts", "Backups failing"), %{}}}

  defp health_kind("oban_backlog"),
    do: {"queue_backlog", {dgettext_noop("alerts", "Background jobs piling up"), %{}}}

  defp health_kind(other),
    do: {"service_down", {dgettext_noop("alerts", "%{service} is failing"), %{service: other}}}

  defp service("postgres"), do: "PostgreSQL"
  defp service("freeswitch"), do: "FreeSWITCH"
  defp service("kamailio"), do: "Kamailio"
end

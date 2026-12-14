defmodule QPBX.Notify.Sources do
  @moduledoc """
  Where alerts come from: bus events become alerts (`actions/1`, pure: each event to
  `{:raise, attrs}` and `{:resolve, tenant_id, key}`), run by this process.

  - Security: Kamailio bans (`EdgeBanned`: failed SIP logins against a tenant's domain are that
    tenant's brute force; floods, scanners and rate bans are platform SIP attacks), office IPs
    that would have been banned (`EdgeAlert`), fraud rules (`FraudAlert`: blocked or not),
    portal logins (`LoginAlert`: a new address, a failed 2FA code, failures on an account, a
    blocked address), emails asking for a fax in an allowed sender's name (`FaxMailForged`).
  - Health: health checks (`HealthChanged`: FreeSWITCH, Kamailio, PostgreSQL down; disk,
    certificate, backups, the job backlog), trunks (`TrunkStatusChanged`), crash loops (3
    crashes of one kind of process within 5 minutes, from `QPBX.Notify.CrashWatch`).
  - Usage: thresholds (`UsageThresholdReached`), limits reached (`LimitReached`), the monthly
    summary (`UsageSummary`).
  - Operations: a phone unregistered for longer than `offline_minutes` (15 by default; config
    `:qpbx, QPBX.Notify`), an office's internet address changed with phones left at the old one
    (`Sources.Network`), a webhook given up (`WebhookDeadLettered`), a wake-up call not
    confirmed (`WakeupEvent`).
  - Personal: missed calls and voicemail, to the user of the extension.

  Recovery resolves: a component back to ok, a trunk back up, a phone registered again (the
  last of the phones left at an old address, too).
  """
  use GenServer
  use Gettext, backend: QPBX.Notify.Gettext
  require Logger
  alias QPBX.Core
  alias QPBX.Events

  alias QPBX.Events.{
    AgentChangeEvent,
    CallEvent,
    CallQuality,
    EdgeAlert,
    EdgeBanned,
    ExtensionRegistration,
    FaxMailForged,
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
    WakeupEvent,
    WebhookDeadLettered
  }

  alias QPBX.Notify.Alerts
  alias QPBX.Notify.AlertText
  alias QPBX.Notify.Sources.{Health, Network, Personal, Security, Usage}

  # The pure event-to-alert rules, by subject (`actions/1`).
  @security [EdgeBanned, EdgeAlert, FraudAlert, LoginAlert, FaxMailForged]
  @health [HealthChanged, TrunkStatusChanged, WebhookDeadLettered, WakeupEvent, AgentChangeEvent]
  @usage [UsageThresholdReached, UsageSummary, LimitReached]
  @personal [CallEvent, VoicemailReceived]
  @sources @security ++ @health ++ @usage ++ @personal ++ [ExtensionRegistration, CallQuality]
  @crash_window 5 * 60
  @crash_count 3
  # Poor audio: an alert when 3 legs of a tenant's calls were poor within 15 minutes (one bad
  # call is not news); repeats are grouped as alerts are.
  @poor_window 15 * 60
  @poor_count 3

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc false
  # From QPBX.Notify.CrashWatch (the logger handler): a process of this kind crashed, on any app
  # server; counted where this runs (the cell's leader).
  def crashed(kind), do: QPBX.Core.Leader.cast(__MODULE__, :counted, [kind])

  @doc false
  def counted(kind),
    do: GenServer.cast(__MODULE__, {:crashed, kind, System.monotonic_time(:second)})

  @impl true
  def init(_) do
    for s <- @sources, do: Events.subscribe(s)
    QPBX.Notify.CrashWatch.install()
    {:ok, %{offline: %{}, crashes: %{}, poor: %{}, network: Network.new()}}
  end

  @impl true
  def handle_info({:event, %ExtensionRegistration{} = e}, s) do
    {actions, network} = Network.seen(e, s.network)
    run(actions)
    {:noreply, registration(e, %{s | network: network})}
  end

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

  @doc "The alerts an event calls for (by subject: `Sources.Security`, `.Health`, `.Usage`, `.Personal`)."
  def actions(%s{} = e) when s in @security, do: Security.actions(e)
  def actions(%s{} = e) when s in @health, do: Health.actions(e)
  def actions(%s{} = e) when s in @usage, do: Usage.actions(e)
  def actions(%s{} = e) when s in @personal, do: Personal.actions(e)
  def actions(_), do: []
end

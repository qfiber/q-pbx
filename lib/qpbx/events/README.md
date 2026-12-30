# Events (`QPBX.Events`)

**Purpose:** the internal event bus: typed, versioned event structs on Phoenix.PubSub
(reaches every node in the cluster).

**Public API:** `publish(event_struct)`, `subscribe(EventModule)`. Subscribers receive
`{:event, struct}`. Each event module defines `topic/0` and a `version` field.

**Events defined:**
| Struct | Topic | Version | Fields | Emitted by |
| --- | --- | --- | --- | --- |
| `QPBX.Events.FirewallChanged` | `firewall` | 1 | `at`, `reason` | `QPBX.Firewall` |
| `QPBX.Events.SessionsRevoked` | `sessions` | 1 | `session_ids`, `at` | `QPBX.Core` (sessions) |
| `QPBX.Events.SipCredentialsChanged` | `sip_credentials` | 1 | `tenant_id`, `at` | `QPBX.Core` |
| `QPBX.Events.TenantsChanged` | `tenants` | 1 | `tenant_id`, `at` | `QPBX.Core` |
| `QPBX.Events.CallState` | `call_state` | 1 | `tenant_id`, `domain`, `extension`, `peer`, `call_id`, `state` (early, confirmed, terminated), `direction` (initiator, recipient), `at` | `QPBX.Telephony` (busy lamps) |
| `QPBX.Events.CallEvent` | `calls` | 1 | `type` (started, ringing, answered, transferred, parked, retrieved, ended, missed, emergency), `tenant_id`, `call_id`, `direction`, `from`, `from_name`, `to`, `extension_id` (the calling extension), `target` (`%{type: extension, extension_id, number}`, `%{type: external, number}` or `%{type: other}`), `disposition`, `cause`, `duration`, `billsec` (ended), `extension_ids` (missed), `slot` (parked, retrieved), `location` (`%{id, name, address, latitude, longitude, source}` or nil) and `callback_number` (emergency: a phone's call to an emergency number going out, #59), `at` | `QPBX.Telephony` (the call process, in order) |
| `QPBX.Events.ExtensionRegistration` | `registrations` | 1 | `type` (registered, unregistered), `reason` (unregister, expired), `tenant_id`, `extension_id`, `extension`, `device` (the login), `contact`, `user_agent`, `at` | `QPBX.Edge` (Kamailio's reports) |
| `QPBX.Events.AlertChanged` | `alerts` | 1 | `id`, `alert_id`, `tenant_id`, `event` (raised, repeated, acknowledged, resolved), `kind`, `category`, `severity`, `at` | `QPBX.Notify` |
| `QPBX.Events.NotificationsChanged` | `notifications` | 1 | `account_type` (user, platform_admin, reseller_admin), `account_id`, `at` | `QPBX.Notify` (a person's portal notifications changed: the bell) |
| `QPBX.Events.EdgeBanned` | `edge_bans` | 1 | `ip`, `port`, `reason`, `domain`, `at` | `QPBX.Edge` (a new ban) |
| `QPBX.Events.TrunkStatusChanged` | `trunk_status` | 1 | `trunk_id`, `tenant_id`, `name`, `up`, `reason`, `at` | `QPBX.Edge` (`TrunkMonitor`) |
| `QPBX.Events.HealthChanged` | `health` | 1 | `component`, `status`, `previous`, `detail`, `at` | `QPBX.Web` (`Health`, a status held two runs) |
| `QPBX.Events.UsageThresholdReached` | `usage` | 1 | `id`, `tenant_id`, `limit`, `percent`, `used`, `allowed` (minutes, or calls for `reach_calls_per_month`), `period_end`, `run_out`, `at` | `QPBX.Telephony` (`UsageAlerts`); also the `usage.threshold_reached` webhook |
| `QPBX.Events.UsageSummary` | `usage_summary` | 1 | `tenant_id`, `month`, `totals`, `at` | `QPBX.Telephony` (monthly cron) |
| `QPBX.Events.LoginAlert` | `logins` | 1 | `kind` (new_ip, failed_2fa, account_failures, ip_blocked), `account_type`, `account_id`, `tenant_id`, `ip`, `detail`, `until` (a block's end), `at` | `QPBX.Core` (sessions, login limits) |
| `QPBX.Events.WebhookDeadLettered` | `webhooks` | 1 | `tenant_id`, `endpoint_id`, `delivery_id`, `event_type`, `url`, `at` | `QPBX.Integrations` (a delivery given up after the platform's `webhook_retry_hours`) |
| `QPBX.Events.CrmStatusChanged` | `crm` | 1 | `tenant_id`, `provider` (hubspot), `status` (paused, working), `reason`, `at` | `QPBX.Integrations` (a CRM connection paused: its key refused or a call failed every try; working again when saved or removed) |
| `QPBX.Events.LimitReached` | `limits` | 1 | `tenant_id`, `limit`, `detail`, `at` | `QPBX.Telephony` (a call refused by admission) |
| `QPBX.Events.ConferenceEvent` | `conferences` | 1 | `type` (joined, left, muted, unmuted, locked, unlocked), `tenant_id`, `conference_id`, `member_id` (FreeSWITCH's number for the member in the room), `call_id`, `number`, `name`, `moderator`, `at` | `QPBX.Telephony` (`Rooms`, from FreeSWITCH's `conference::maintenance`) |
| `QPBX.Events.WakeupEvent` | `wakeups` | 1 | `type` (set, cancelled, calling, confirmed, snoozed, missed, failed), `tenant_id`, `wakeup_id`, `extension_id`, `extension`, `wake_time` ("07:30", local), `daily`, `next_at`, `try`, `at` | `QPBX.Telephony` (`Wakeups`, a wake-up call, #52) |
| `QPBX.Events.ReachEvent` | `reach` | 1 | `type` (placed, answered, key, connected, ended), `tenant_id`, `reach_call_id`, `external_id`, `call_id` (once answered), `number`, `from_number`, `ivr_id`, `key` (`%{ivr_id, menu, key, valid}`), `target` (connected), `outcome` (ended: answered, no_answer, busy, failed, opted_out, refused, cancelled), `reason`, `keys` (all so far), `test`, `at` | `QPBX.Reach` (a call placed for a company, #43) |
| `QPBX.Events.ReachCallChanged` | `reach_calls` | 1 | `tenant_id`, `reach_call_id` | `QPBX.Reach` (a Reach call asked for or changed in any way, for live pages; not a webhook, #45) |
| `QPBX.Events.QueueEvent` | `queues` | 1 | `type` (joined, answered, abandoned, overflow, callback_requested, callback_answered, callback_failed), `tenant_id`, `queue_id`, `queue_name`, `call_id` (callback_answered: the new call), `caller`, `agent_extension_id` (answered), `waited_seconds`, `callback_number`, `reason` (callback_failed), `at` | `QPBX.Telephony` (`QueueFlow`, a caller in a queue; `Callbacks`, #53) |
| `QPBX.Events.AgentStatusChanged` | `agents` | 1 | `tenant_id`, `extension_id`, `extension`, `status` (available, paused, logged_out), `reason` (paused: one of the company's own, or nil), `at` | `QPBX.Core` (`Agents`, a queue agent's status for all its queues) |
| `QPBX.Events.RecordingReady` | `recordings` | 1 | `tenant_id`, `recording_id`, `call_id`, `from`, `to`, `duration`, `at` | `QPBX.Telephony` (a recording was stored) |
| `QPBX.Events.RecordingStorageChecked` | `recording_storage` | 1 | `tenant_id`, `tenant_name`, `near`, `full` (`yes`, `almost`, `no`), `used_bytes`, `over_bytes`, `limit_bytes`, `min_days`, `at` | `QPBX.Telephony` (after a recording is stored or removed, and nightly) |
| `QPBX.Events.FaxReceived` | `faxes` | 1 | `tenant_id`, `fax_id`, `fax_box_id`, `status` (received, failed), `from`, `to`, `remote_station`, `pages`, `result`, `call_id`, `at` | `QPBX.Fax` (a fax box got a fax, or a fax call failed) |
| `QPBX.Events.FaxSent` | `faxes` | 1 | `tenant_id`, `fax_id`, `fax_box_id`, `status` (sent, failed), `to`, `pages`, `attempts`, `result`, `at` | `QPBX.Fax` (a sent fax went, or was given up) |
| `QPBX.Events.FaxMailForged` | `fax_mail_forged` | 1 | `tenant_id`, `sender`, `ip`, `at` | `QPBX.Fax` (an email asked for a fax in an allowed sender's name, and nothing proved it was theirs) |
| `QPBX.Events.CallQuality` | `call_quality` | 1 | `tenant_id`, `call_id`, `leg`, `trunk_id`, `mos`, `loss_pct`, `at` | `QPBX.Telephony` (a stored call leg's audio was poor: loss 3% or more, or MOS under 3.6) |
| `QPBX.Events.VoicemailReceived` | `voicemail` | 1 | `tenant_id`, `voicemail_id`, `extension_id`, `caller_number`, `caller_name`, `duration`, `at` | `QPBX.Telephony` (a message was left) |
| `QPBX.Events.VoicemailChanged` | `mwi` | 1 | `tenant_id`, `extension_id`, `new`, `saved`, `at` | `QPBX.Telephony` (a mailbox's counts changed) |
| `QPBX.Events.FraudAlert` | `fraud` | 1 | `tenant_id`, `rule`, `detail`, `blocked`, `at` | `QPBX.Telephony` (a velocity rule fired) |
| `QPBX.Events.ServerUpdatesWaiting` | `server_updates` | 1 | `urgent`, `servers` (`name`, `updates`, `security`, `restart`), `at` | `QPBX.Core` (`ServerUpdates`: operating system updates or a restart waiting, #72) |
| `QPBX.Events.EdgeAlert` | `edge_alerts` | 1 | `ip`, `reason`, `at` | `QPBX.Edge` (an office IP would have been banned) |
| `QPBX.Events.LocationChanged` | `locations` | 1 | `tenant_id`, `change` (created, updated, deleted, extension, device), `location_id`, `extension_id`, `device_id`, `numbers` (the company's numbers whose carrier address the change moved, `[%{number, location_id}]`, #62), `at` | `QPBX.Core` (a location, or where an extension or device is, #58) |
| `QPBX.Events.AgentChangeEvent` | `agent_changes` | 1 | `type` (proposed, applied, failed, rejected), `tenant_id`, `change_id`, `tool`, `summary`, `api_key_name`, `decided_by`, `at` | `QPBX.Core` (`AgentChanges`, an AI agent's change waiting for an admin, #66) |
| `QPBX.Events.ConfigChanged` | `config` | 1 | `tenant_id` (nil: platform), `kind`, `at` | `QPBX.Core` (telephony configuration and plans) |

`CallEvent`, `ConferenceEvent`, `QueueEvent`, `WakeupEvent`, `ReachEvent`, `AgentChangeEvent`, `AgentStatusChanged`, `ExtensionRegistration`, `LocationChanged`, `VoicemailReceived` and `LimitReached` also have an `id`,
filled by `publish/1` (a new UUID), so webhooks and the event stream name each event the same.
`QPBX.Events.ApiKeysRevoked` (topic `api_keys`, version 1, `key_ids`, `at`) is published by
`QPBX.Core` when a key is revoked; the event stream closes that key's sockets.

**Gotchas:** bump `version` and keep old fields when an event's shape changes; webhooks
(phase 3) will expose these structs.

- `CallRecorded` (topic `call_records`, v1): a call's record was stored (its a-leg, once, after
  the CDR importer's transaction): tenant, call id, direction, caller, destination, trunk,
  times, duration, talk seconds, result, hangup cause, note. Published by
  `QPBX.Telephony.Cdrs.insert_batch/2`; consumed by `QPBX.Integrations.Syslog`.

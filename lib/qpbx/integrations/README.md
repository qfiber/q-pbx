# Integrations (`QPBX.Integrations`)

**Purpose:** everything that reaches out to addresses tenants choose: the one outbound HTTP
client, webhooks and CRM connections (flows come later).

**Public API:** `request/3` (`QPBX.Integrations.OutboundHTTP`): `request(method, url, opts)` →
`{:ok, %{status, headers, body}}` for any HTTP status, or `{:error, reason}` (`:bad_url`,
`:https_required`, `{:blocked_address, ip}`, `:nxdomain`, `:timeout`, `:too_large`,
`:too_many_redirects`, `{:connect, reason}`, `{:http, reason}`). Options: `headers`, `body`,
`timeout` (whole exchange, default 10 s), `connect_timeout` (5 s), `max_body` (1 MB),
`max_redirects` (3). `resolve_public/1` resolves a host a tenant chose for another protocol (a
company's mail server, #17) with the same rule: `{:ok, ip}` to connect to, or
`{:error, {:blocked_address, ip} | :nxdomain | :timeout}`. `validate_host/2` does it for
a changeset's host field, and `check_tls/3` connects to that address and checks the certificate for
the host's name (an AI voice agent, #68). `check_destination/1` checks a URL without sending;
`validate_destination/2` does it for a changeset field (webhook endpoints, alert webhooks) and
turns a refusal into the field's error. Exported: `QPBX.Integrations.Address` (`public?/1`,
`allowed?/2`, `in_cidr?/2`; the range math is `QPBX.Core.IP`'s).

OpenID Connect sign-in with a company's provider (#92, `QPBX.Integrations.Oidc`): `oidc_discover/1`
(issuer and endpoints, kept in `Core.SsoSettings`), `oidc_flow/0`, `oidc_authorize_url/3`,
`oidc_claims/4` (code to verified claims; the userinfo endpoint when the ID token lacks email or
groups).

**What it guarantees:**
- HTTPS only, always (no setting turns plain HTTP on); no credentials in the URL.
- The host is resolved here (both families) and every answer must be a public address; one
  inside answer refuses the request. Inside: this host, private and shared networks,
  link-local (cloud metadata), multicast, reserved and documentation ranges, and every IPv6
  form carrying an IPv4 address (mapped, compatible, NAT64, 6to4, Teredo). Spellings such as
  `2130706433` or `0x7f.1` are parsed to the address they mean before the check.
- The connection goes to the checked address (Mint with `hostname:`), so the name is never
  resolved twice; Host, SNI and certificate verification use the name (system CA store).
- Each redirect is checked from the start; 303, and 301/302 after a POST, continue as GET
  without a body; `authorization` is dropped when the host changes.

**Installation settings** (`config :qpbx, QPBX.Integrations`; inventory
`qpbx_outbound_allow_cidrs`, `qpbx_outbound_ca_file`): `allow_cidrs` (inside networks the
operator trusts, such as a lab receiver; default none), `ca_file` (extra certificate
authorities, PEM, trusted next to the system's; default none). Tenants cannot change either.

**Telemetry:** `[:qpbx, :outbound, :request]` (`duration`; metadata `host`, `result`: the
status or the error reason).

**Event messages:** `event_message/1` (a bus event as webhooks and the event stream carry it:
`{tenant_id, type, %{id, type, version, created_at, tenant_id, data}}`, or nil) and
`event_sources/0` (the bus event modules they carry).

**A company that moves** (`QPBX.Moves`): while it is paused its webhooks and CRM calls wait; `take_up(tenant_id)` queues them in the new cell.

**Webhooks** (`QPBX.Integrations.Webhooks`; tables `webhook_endpoints`, `webhook_deliveries`,
row-level security):
- API (tenant scope, audited): `webhook_event_types/0`, `list_webhooks/1`, `get_webhook/2`,
  `change_webhook/2`, `create_webhook/3` (`{:ok, endpoint, secret}`), `update_webhook/4`,
  `delete_webhook/3`, `rotate_webhook_secret/3` (`{:ok, endpoint, secret}`),
  `list_webhook_deliveries/4` (newest first, `before: {inserted_at, id}`),
  `get_webhook_delivery/2`, `resend_webhook_delivery/3` (a new delivery of the same event id).
- An endpoint: HTTPS URL (refused at save when it resolves inside, and checked again on every
  delivery), event types, description, enabled, a secret (`whsec_...`, Cloak-encrypted, shown
  on creation and rotation only).
- Event types (`Webhooks.Event`): `call.started|ringing|answered|transferred|parked|retrieved|ended|missed|emergency` (#59), `conference.joined|left|muted|unmuted|locked|unlocked` (#33), `queue.joined|answered|abandoned|overflow` (#34), `queue.callback_requested|callback_answered|callback_failed` (#53), `wakeup.set|cancelled|calling|confirmed|snoozed|missed|failed` (#52), `reach.placed|answered|key|connected|ended` (#43), `agent_change.proposed|applied|failed|rejected` (#66), `agent.status_changed` (#35), `recording.ready`, `fax.received|sent|failed`,
  `extension.registered|unregistered`, `voicemail.received`, `limit.reached`,
  `usage.threshold_reached`, `location.changed` (#58; its `numbers`: those whose carrier
  address moved, for the operator to tell the carrier, #62). Body:
  `{"id", "type", "version", "created_at", "tenant_id", "data"}`; `id` is the same for every
  endpoint and resend of one event.
- `Webhooks.Dispatcher` (started by the application; off in tests) subscribes to the bus and
  calls `Webhooks.dispatch/1`: a delivery row and an Oban job per endpoint in one transaction.
- `Webhooks.Worker` (queue `webhooks`, 10 at once): POST with `x-qpbx-event-id`,
  `x-qpbx-event-type`, `x-qpbx-timestamp`, `x-qpbx-signature: v1=<hex HMAC-SHA256 of
  "<timestamp>.<body>">` (`Webhooks.Signature`: `sign/3`, `valid?/6`, 5-minute tolerance; `post/4` sends one signed
  try and returns its log, for these deliveries and Notify's alert webhooks);
  2xx delivers; otherwise retried after 30 s, doubling to at most 6 h apart, until `webhook_retry_hours` (the platform's limit, 24 hours)
  have passed, then dead (`WebhookDeadLettered`). Every attempt is logged on the delivery
  (time, status or error, duration, the answer's first 2 KB). Disabled or removed endpoints
  are not sent to.
- `Webhooks.Prune` (Oban cron, 03:17 daily) deletes deliveries older than 30 days.

**Events:** emits `WebhookDeadLettered` and `CrmStatusChanged`; consumes `CallRecorded` for
CRM connections and for webhooks and the live stream every event
in `Webhooks.Event.sources/0`: `CallEvent`, `ConferenceEvent`, `QueueEvent`, `WakeupEvent`,
`ReachEvent`, `AgentChangeEvent`, `AgentStatusChanged`, `ExtensionRegistration`,
`VoicemailReceived`, `RecordingReady`, `FaxReceived`, `FaxSent`, `LimitReached`,
`UsageThresholdReached`, `LocationChanged`.

**Gotchas:**
- Tests pass `resolver:` (a fun from host to address tuples) and `cacerts:`; never use them in
  application code.
- HTTP/1.1 only, one connection per request (no pool): these are low-volume calls.
- Webhook deliveries run in parallel, so they can arrive out of order (and a retry arrives
  later than newer events): receivers order by `created_at` and drop repeats by `id`.

**CRM connections** (`QPBX.Integrations.Crm`, spec phase 8; tables `crm_connections`,
`crm_calls`, row-level security; plan feature `crm`). HubSpot first (DECISIONS 2026-12-22).
Written from HubSpot's API documentation and tested against a fake HubSpot; **not yet tried
with a real HubSpot account**.
- API (tenant scope, audited without the key): `crm_providers/0`, `get_crm/2`, `change_crm/2`,
  `put_crm/4` (`token`, `enabled`; a new key is checked with the CRM first, and saving resumes a
  paused connection; `{:error, :not_in_plan}`), `delete_crm/3`, `test_crm/2` (`:ok` or
  `{:error, text}`), `crm_calls/3` (the latest logged calls). Exported schemas: `Crm.Connection`,
  `Crm.Call`.
- `Crm.Adapter` is the behaviour (`check/1`, `find_contact/2`, `log_call/3`); errors are
  `{:unauthorized, text}` (the key no longer works), `{:refused, text}` (this request only) or a
  text (tried again). `Crm.HubSpot`: a service key as bearer token to `https://api.hubapi.com`
  (`config :qpbx, QPBX.Integrations.Crm.HubSpot, base:` for tests); contacts searched on
  `hs_searchable_calculated_phone_number` and `_mobile_number` with the national number (a
  listed country's from `Core.Countries.split/1`, else the number without its first 1, 2 or 3
  digits); calls as `/crm/v3/objects/calls` (direction, status from the record's disposition,
  duration in ms, both numbers, the body a link to `/app/calls/<call id>` on the portal, never the
  audio), associated with the contact (type 194), or with none when HubSpot does not know the
  number.
- `Crm.Listener` (once per cell, off in tests) hands each `CallRecorded` to `Crm.dispatch/1`:
  inbound and outbound calls only, for enabled, unpaused connections of a company whose plan has
  `crm`; a `crm_calls` row (one per connection and call) and a `Crm.Worker` job (queue `crm`,
  5 at once) in one transaction.
- `Crm.Worker`: up to 10 tries with the webhooks' pauses. A refused key, or the last try failing,
  pauses the connection (`paused_at`, `last_error`) and publishes `CrmStatusChanged` (the
  "CRM connection paused" alert, resolved when it is saved again or removed); a request the CRM
  refuses fails that call only. Calls of an off or paused connection are `skipped`.
- `Crm.Prune` (Oban cron, 03:19 daily) deletes logged calls older than 30 days.

**Records and the audit log to syslog (4-30, `QPBX.Integrations.Syslog`, `docs/LOGS.md`):** every 5 s the
audit entries not sent yet (`syslog_audit`; `Core.next_audit_exports/1`, `audit_exported/1`; message id
`audit`, `<133>`), marked only when the connection still stands 300 ms after; a change of server is sent to
the old one first. For records it subscribes to `CallRecorded`,
`FaxReceived` and `FaxSent`; when the platform settings switch it on (`syslog_enabled`,
`syslog_host`, `syslog_port`, `syslog_transport` udp/tcp/tls), sends one RFC 5424 line per
record: `<134>1 <time> <base domain> qpbx - call|fax - {json}` (local0.info; the JSON has the
tenant id, slug and name, the numbers, times, durations, result). TCP and TLS keep one
connection with RFC 6587 octet-counting frames; TLS verifies the server against the system's
authorities and `syslog_ca_pem`. While the server cannot be reached up to 1000 lines wait in the process
(oldest dropped first), retried every 10 s. `syslog_test/1` sends a test line with fresh
settings (the Settings page and `POST /v1/platform-settings/test-syslog`). Gotcha: on a
cluster every node would send each record (one sender to elect then).

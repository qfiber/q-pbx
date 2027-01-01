# Web (`QPBX.Web`)

**Purpose:** Phoenix endpoint (on 127.0.0.1:4000 behind nginx), LiveView portal (languages from
`config :qpbx, :locales`, RTL supported), health endpoint, REST API `/v1`, live event stream
`/v1/socket`.

**Public API:** `QPBX.Web.Endpoint`, `QPBX.Web.Telemetry`, `QPBX.Web.Api.RateLimit` (started by `QPBX.Application`);
`QPBX.Web.setup_url/2` (an account's absolute setup link, on its own address by `Core.portal_url/1`;
usable without a running endpoint).

**Health:** `QPBX.Web.Health` (exported; started by `QPBX.Application`): `current/0`, `run/1`,
`put/1`, `overall/1`. Routes `/health` and `/health/details`. Config `:qpbx, QPBX.Web.Health`
(`interval`, and per-check keyword lists `disk`, `certificate` (`path`, and `tenants_dir`: every
tenant certificate is checked too, and one near expiry, i.e. a failing renewal, is named; so is a
name still waiting for its DNS record or refused by Let's Encrypt, from the status files of
`qpbx-acme-tenants`, read by `Core.TenantCertificate.state/2`, which the organization's platform
page also shows),
`freeswitch`, `kamailio`, `nginx` (`address`: a TCP connect to 443), `oban_backlog`, `backups`: `status_dir` with the backup jobs' `db.json` and `files.json`, error
when a run failed or none ran, warning when the last success is over 26 h old); a check with no
config reports `not_configured` and does not count. `firewall` takes no config: the last
reconcile of `QPBX.Firewall.sync_status/0` (error when `qpbx-fwd` refused a set or the sync is
gone, warning when over 5 minutes old). `emergency` takes none either: an error naming each gap
of `QPBX.Web.EmergencyWarnings` (#60), `not_configured` with no companies and no routes.

**Operating system updates** (`QPBX.Web.ServerUpdatesParts`, #72): `banner/1`, shown by
`Layouts.app` on a platform admin's pages while anything waits (`@shell.server_updates`, read when
a page opens; always empty for a company's accounts), and `details/1` on Server health.
`GET /v1/server-updates`, `POST /v1/server-updates/check`.

**Emergency warnings** (`QPBX.Web.EmergencyWarnings`, #60): `list/2` from
`Core.emergency_coverage/0` and `Edge.trunk_status/0`: `{:no_routes, country}` (companies in a
country with no emergency route), `{:trunk_off, route}` (its trunk switched off or deleted),
`{:trunk_down, route, reason}` (the trunk monitor sees it down), `{:no_location_sent, route}`
(its trunk sends no location while companies of its country have some, #61),
`{:numbers_unaddressed, route, count}` (its carrier keeps addresses by number, and that many
companies' numbers have none, #62), `{:inside_number, company, numbers}` (a company number
that is also an emergency number of its country, made before the route); `text/1` in the
reader's language. Company admins see their country's emergency numbers, read-only, on "Who can
call what" (`DialRulesParts.emergency_card/1`), which also says when no rule allows an outside
number yet. On top of the platform dashboard and in the numbering page's emergency routes
(`Platform.EmergencyParts.warnings/1`), with a fixed note there (check with each carrier how it
takes emergency calls and locations, and that it takes the numbers as dialled); the health check
`emergency`. Companies see, above their locations, the extensions, devices and numbers an
emergency call would carry no location for (`Core.unlocated/1`).

**Numbers' addresses** (#62): `GET /v1/numbers/locations` (a platform key: every company's
numbers; a tenant key: its own) and `GET /v1/numbers/:id/location`, each number with `source`
(`callback`, `default` or null) and its `location` (`Api.NumberController`); as CSV
(`NumberLocationsController`, English columns, numbers E.164) from `/platform/numbers/addresses`
(numbers page) and `/app/locations/numbers` (Locations page, company admins). Changes reach
companies' webhooks as `location.changed` with `numbers`; the platform has no webhooks of its
own, so an operator's script reads the list (shortcut: a platform webhook when an operator
asks).

**Portal routes:** `/login`, `/platform/login`, `/2fa` (a recovery code works too),
`/2fa/setup` (then the recovery codes, shown once; `/2fa/recovery` goes on; every account sets
up a second factor before its first session),
`/setup/:token`, `/locale/:locale`, `/logout`; platform LiveViews under `/platform`
(`/platform` the dashboard, `/platform/tenants` the list, new tenant, `/platform/tenants/:id` (edit, limit overrides, users with new setup
link, reset 2FA and sign out everywhere, another tenant admin, delete it with its slug typed;
`DELETE /v1/tenants/:id?confirm=<slug>` the same), `/platform/admins`, `/platform/audit`,
plans and `/platform/plans/:id` to edit one, firewall, trunks, numbers, numbering, protection, fraud); tenant LiveViews under
`/app`. The tenant configuration pages (`/app/extensions`, `/app/extensions/:id` (each device online
or offline by Kamailio's live table, `Edge.registered_devices/0`, as on the extensions list; both then follow
`ExtensionRegistration` events, `LiveHelpers.online_after/2`; "Calls
it takes": voice only, fax only, voice and fax, and the fax box, when the plan includes fax),
`/app/numbers` (each number's destination: the form shows the fields of the kind picked; its
hold music, `PromptsLive.hold_choices/1`),
`/app/numbers/:id/flow` (the call-flow editor: `QPBX.Web.CallFlow` builds the tree and applies
a change through Core; hook `FlowDnD` in `assets/js/app.js` sends drops as `assign`),
`/app/conferences`, `/app/conferences/new`, `/app/conferences/:id` (`ConferencesLive`: name,
number, the participants' and moderator PINs, never shown, "No PIN" to drop one, waiting for
the moderator; a room is a destination in every picker and the call-flow editor; a saved room's
page lists who is in it now with mute, remove, lock and record, `ConferenceNow`, refreshed by
`ConferenceEvent`),
`/app/paging-groups`, `/app/paging-groups/new`, `/app/paging-groups/:id` (`PagingGroupsLive`: name,
number, the extensions whose desk phones speak),
`/app/queues`, `/app/queues/new`, `/app/queues/:id` (`QueuesLive`: name, number, which agent is
offered a call, the offer's ring time, the longest wait, the rest after a call, the agents in
order, where callers go after the longest wait, the music they wait with, and whether callers may ask to be called back
(#53), whose waiting ones the queue's live page lists; a queue is a destination in every picker, and
the call-flow editor shows its agents and its overflow branch `{"q_overflow", id}`). The
pickers' lists: `DestinationFields.choices/1`,
`/app/calls/reports` (`CallReportsLive`, #21: the calls with the outside by dates, number and
extension; CSV from `CallReportsController`); it and the queue reports share `ReportParts`.
`/app/queues/reports` (`QueueReportsLive`: the queues' and agents' figures by dates and queue,
charts with `Chart.columns/1`; `/app/queues/reports/export?part=queues|agents` as CSV),
`/app/queues/:id/live` (`QueueLive`, the wallboard: callers waiting, the longest wait, agents by
state, read every second; agents' statuses changed there, `AgentStatus`),
`/app/ring-groups`, `/app/ring-groups/new`, `/app/ring-groups/:id` (members in order, added
and removed with `members_sort`/`members_drop`; each member's own ring time),
Form errors are translated in the "errors" domain: every message a changeset or a check writes
is listed in `QPBX.Web.ErrorMessages` (a test scans the code for missing ones); a message that
varies uses bindings (`{"clashes with %{code}", code: c}`). `/app/fax-boxes` (`/new`, `/:id`: name, email recipients one a line, who may send by email where the server takes mail, the users who see its
faxes, retention, tries and minutes between when sending; which numbers point at it; a notice
when the plan has no fax), `/app/faxes`
(the inbox, admins and users: both directions newest first, the number and station id, box,
pages, state and result; "Send a fax" with a box, a number and a PDF or TIFF (live upload),
view or download the PDF from `FaxController` `/app/faxes/:id/document`; admins remove;
updated live on `FaxReceived` and `FaxSent`); "A fax box" in the destination picker and the call-flow
editor; API `/v1/fax-boxes` and `/v1/faxes` (`POST` with the document as the body and `to`,
`fax_box_id` in the query; `/:id/document`, `DELETE`),
`/app/extensions/:id/registrations` (each device's registration state and attempts with what
to do; a "no answer" checked against the bans; `GET /v1/extensions/:id/registrations`), the
call history's "Only calls with a problem" filter (`problems=1` in the API and the CSV),
Live calls: `/app/live-calls` (`Tenant.LiveCallsLive`, tenant admins: hang up, transfer, and
Listen, Whisper and Join on an answered call for an admin with an extension: their own phone
rings, `LiveCallsParts.listen_buttons/1` and `listen/4`, `POST /v1/calls/listen` (the `admin`
scope: hearing calls unnoticed is a company admin's, not a click-to-call integration's), #51; the
same on a queue's live page for an agent on a call, `AgentStatus`) and
`/platform/calls` (`Platform.CallsLive`: every company's, hang up, open a call by its id), one
table in `LiveCallsParts` refreshed every 2 seconds; the API's `GET /v1/calls/live` and
`POST /v1/calls/:id/hangup` take platform keys too. Calls in progress also show among the
records on the dashboard (`/app`: the company's for admins, a user's own) and above the first
unfiltered page of `/app/calls` (#30): `LiveCallsParts.follow/1` subscribes to `CallEvent` and a
one-second clock, so a call shows as ringing, then "Call in progress" with its talk time
counting (`answered_at`), and stays, marked ended, until its record is imported (at most 30 s). `/app/calls/:id` and `/platform/calls/:id`
(a call's diagnosis: the path it took (`CallPathParts`, a sentence per step, also the API's
`path`), "What
happened" (`DiagnosisText` words each hint, with the brand's product name; the API's trace has `hints` with an
`explanation`),
`CallTraceLive` with `CallTraceParts`: the leg's audio in plain numbers, the SIP ladder (a
column per party, each row opens to the message), text and pcap downloads from
`TraceController` (`/app/calls/:id/trace`, `/platform/calls/:id/trace`); the call history has
a Diagnose link per call; `GET /v1/calls/:id/trace` with `format` json, text or pcap),
`/app/dial-rules` (who can call what: try a number, a rule with live examples of what its
pattern matches, presets, permission groups and their extensions; rules listed by who they are
for, the most exact first; parts in `DialRulesParts`; `/v1/dial-rules`, `/v1/dial-groups`,
`POST /v1/dial-rules/check` with a plain-language `explanation`; a blocked call's note in the
call history and the CSV), `/app/incoming-rules` (who can call in: try a caller, a rule for the
company or one number (these numbers, private callers, everyone else; let in, blocked or sent
elsewhere with the destination picker), quick buttons "let in only the callers listed" and
"block private callers"; rules listed by number in the order they decide; parts in
`IncomingRulesParts`; `/v1/incoming-rules`, `POST /v1/incoming-rules/check`), `/app/recordings` (everyone: recordings to search (from and to days, number, extension for
admins, direction; the list's server-side filters), play and download, admins also remove them,
set the rules, how long recordings are kept and at least, and see the storage they take (`RecordingsParts`); `?id=` opens on one; audio at
`/app/recordings/:id/audio`; `/v1/recordings` (the same filters as query parameters),
`/v1/recording-retention`, `/v1/recording-storage`, `/v1/recording-rules`, `POST /v1/calls/:id/recording`; the call history links each recorded
call), `/app/parking` (the calls parked now, kept up to date from call events, and the settings;
`/v1/parking`, `/v1/parking/calls`), `/app/call-settings` (`CallSettingsLive`, #71: the times and tries of the
company's calls, its queue agents' pause reasons, its limits on faxes by email; `/v1/call-settings`), `/app/feature-codes` (each code, its default beside a changed one; `/v1/feature-codes`),
`/app/ivrs`, `/app/ivrs/new`, `/app/ivrs/:id` (the greeting and the wrong-key message each as
one select of the tenant's and the system prompts, keys with the shared destination picker,
ring tone or hold music while connecting), `/app/announcements`, `/app/announcements/new`,
`/app/announcements/:id` (#48: a recording from the tenant's prompts, skippable, and where the
call goes after it with the shared picker; `/v1/announcements`; an `an_next` branch in the
call-flow editor), `/app/voice-agents`, `/app/voice-agents/new`, `/app/voice-agents/:id` (#68: an
outside AI service's SIP address, login and fallback; `/v1/voice-agents`, which never returns the
password, only `password_set`; a `va_fallback` branch in the call-flow editor), `/app/wakeups` (`WakeupsLive`, #52: the front desk's wake-up calls, set, changed and cancelled,
next attempt and last result, live from wake-up events; `/v1/wakeups`, `WakeupController`),
`/app/contacts`, `/app/contacts/new`, `/app/contacts/:id` (`ContactsLive`,
#50: the phonebook with search, numbers typed the local way in one field, a speed dial;
`/v1/contacts`; `GET /app/contacts/export`, `ContactsController`, the import's columns with
numbers the national way), `/app/locations`, `/app/locations/new`, `/app/locations/:id`
(`LocationsLive`, #58: the company's locations for emergency calls, an address, coordinates, a
call-back number, office networks, the default; `/v1/locations`, `LocationController`; a
location on the extension form, and per device on its extension's page and on "My extension"
as "Where I am now", `LocationParts`; `PATCH /v1/devices/:id` takes `location_id`), the prompts page's "Use as hold music"
(`PUT /v1/prompts/hold-music`),
`/app/time-conditions` (open or closed now, "Close now" and "Back to the schedule"),
`/app/time-conditions/new`, `/app/time-conditions/:id` (open hours, holidays, code, the two
destinations), `/app/holidays`,
`/app/prompts` (the prompt library: upload, listen, remove; the system prompts; audio at
`/app/prompts/:id/audio` and `/app/prompts/system?path=`, tenant admins only), `/app/routes`,
`/app/office-ips`, `/app/number-format`,
`/app/extensions/:id/voicemail` (mailbox and greetings), `/app/voicemail` (messages, played
in the browser; playing marks heard), `/app/calls` (call history with filters in the URL,
daily totals), `/app/users` (invite, extension, role, new setup link, sign out everywhere,
remove), `/app/audit` (the tenant's own audit log)) are in the
`:tenant_admin` live session: tenant users are sent back to `/app`. `QPBX.Web.NumberInput`
turns numbers typed the local way into E.164 with the scope's number rule before Core sees
them. A device's SIP password is shown once, after creation or reset.

**REST API (`/v1`, `lib/qpbx/web/api/`):**
- Pipeline: `QPBX.Web.Api.Auth` (key from `Authorization: Bearer qpbx_...`, checked in the
  database on every request; then `QPBX.Web.Api.RateLimit`: per key per minute, the plan's
  `api_rate_limit_per_minute` with tenant overrides, platform keys the platform's limit
  (`api_requests_per_minute`, 600); headers `x-ratelimit-limit`, `x-ratelimit-remaining`, `retry-after` on 429).
  Assigns `api_key` and `current_scope` (`Core.scope_for(key)`); the key is the audit actor.
- Controllers `use QPBX.Web, :api_controller` and describe every action in `operation/1`
  (`summary`, `tag`, `scope`, `audience` `:tenant | :platform | :any`, `params`, `body`,
  `response`, `status`). `QPBX.Web.Api.Authorize` enforces scope and audience from it (403
  `missing_scope` / `wrong_key_kind`) and `QPBX.Web.Api.Spec` builds the OpenAPI 3.1 document
  from the router and the same descriptions: a `/v1` route without one fails the tests.
- One error format (`QPBX.Web.Api.Error`): `{"error": {"code", "message", "details"}}`; action
  `{:error, _}` through `QPBX.Web.Api.Fallback`, raised errors (not found, malformed id)
  through `QPBX.Web.ErrorJSON`.
- Lists: `QPBX.Web.Api.Page` (`limit` 1 to 200, `cursor`, `next_cursor`; ordered by id, or
  with `order: :given` in the list's own order: faxes, recordings and voicemail, newest
  first, the cursor being the last item seen and an error once it is gone). Alert titles and
  messages in the portal are the reader's language (`QPBX.Notify.alert_text/2`).
- POST with `Idempotency-Key` (`QPBX.Web.Api.Idempotency`): the first response is kept 24
  hours and replayed (`idempotent-replayed: true`); another body with the same key is 422
  `idempotency_key_reused`; 409 while the first runs; 5xx responses are not kept.
- In a cell of a directory that does not answer, adding a name (a company, number, phone, user, key) is 503
  `directory_unavailable`, and 503 `directory_limited` at a limit of the directory or of what one organization may try there; a name another cell has is
  the same 422 as one taken here. An import then ends with `stopped: true` in its report. The directory's own
  limits are in `/v1/platform-limits` on a directory only, a cell's on a cell only.
- Records: `QPBX.Web.Api.Schemas.render/1` and `of/3` / `input/4` (OpenAPI) derive both the
  JSON and its schema from the Ecto schema; redacted fields and a fixed list of secret names
  (password hashes, TOTP secrets, PIN hashes, file keys) are never rendered; loaded has-many
  associations nest (`extras/1` adds a few derived values: a device's SIP username, a user's
  role, a route's trunk ids, a conference room's `pin_set` and `moderator_pin_set`).
- Conference rooms: `GET/POST /v1/conferences`, `GET/PATCH/DELETE /v1/conferences/:id`
  (`pin`, `moderator_pin`, `remove_pin`, `remove_moderator_pin` in; never out); live (scope
  `calls`): `GET /v1/conferences/:id/live` (members, locked, recording), `POST
  /v1/conferences/:id/actions` (`action`: mute, unmute, kick with `member_id`; lock, unlock,
  record, stop_recording; 422 `not_live`, `no_member`, `not_in_plan`, `bad_action`).
- Paging groups: `GET/POST /v1/paging-groups`, `GET/PATCH/DELETE /v1/paging-groups/:id`
  (`extension_ids` given replace the saved list).
- Queue reports: `GET /v1/queues/report` (scope `read`; `from`, `to`, `queue_id`: `total`,
  `queues`, `days`, `hours`, `agents`).
- Queues: `GET/POST /v1/queues`, `GET/PATCH/DELETE /v1/queues/:id` (agents in order; a list
  given replaces the saved one; `max_wait_seconds` null for no limit); `GET /v1/queues/:id/live` (scope `read`: `waiting`, `longest_wait_seconds`,
  `callers`, `agents` with their `state`; then follow `queue.*`, `agent.status_changed` and
  `call.*` on the event stream).
- The platform's limits (platform keys): `GET/PATCH /v1/platform-limits` (`/platform/limits`,
  `Platform.LimitsLive`, Administration).
- Billing (platform keys): `GET /v1/billing/prices`, `PUT/DELETE /v1/billing/prices/:plan_id`,
  on a directory `GET /v1/billing/removed-cells`, `DELETE /v1/billing/removed-cells/:id`, `GET /v1/billing/claimed-months`,
  `POST /v1/billing/claimed-months/:id/{accept,refuse}` (`from`),
  `GET /v1/billing/discounts`, `PUT /v1/billing/discounts/{tenants,resellers}/:id`; the currency is
  `billing_currency` in `/v1/platform-settings` (`/platform/billing`, `Platform.BillingLive`).
  Statements: `GET /v1/billing/statements` (`month`, `status`; also a reseller's key: its own approved
  ones), `GET .../:id`, `POST .../draft` (`month`), `POST .../:id/approve`; pages
  `/platform/billing/statements` and `/reseller/statements` (`Account.StatementsLive`), each with
  `/export` (approved ones as CSV, `StatementsController`; its last column, `further`, only on a directory or in a cell that is or was in one).
- Faxes by email against abuse (platform keys): `GET/PATCH /v1/fax-mail` (also on
  `/platform/protection`).
- Queue agents: `GET /v1/agents`, `GET/PATCH /v1/agents/:id` (the id is the extension's; `status`
  available, paused or logged_out, `reason` with paused, one of `pause_reasons` in `/v1/call-settings`; for all the agent's queues).
- Controllers use `QPBX.Web.Api.Helpers` (`op/5` one-line descriptions, `data/3`, `paged/3`,
  `reply/3`, `query/3`, `keyset_paged/4` for call records, the audit log and deliveries,
  `whole_list/2`, `scope/1`, `actor/1`, `bad_request/1`). Each calls the same public functions the portal page does.
- Routes (`router.ex`, one `/v1` scope behind the key pipeline): platform `tenants` (with
  users, setup links, sign-out), `plans`, `trunks`, `numbers` (add, assign, remove),
  `number-classes`, `emergency-routes`, `firewall`, `protection` (+ `bans`), `fraud`
  (+ `blocks`), `platform-admins` (list, setup link, sign-out); either kind: `me`, `api-keys`
  (admin; list and revoke), `audit`,
  `numbers` (read), `number-format`; tenant `extensions` (+ `devices`, `PATCH devices/:id` (its kind), a device's UnifiedPush address `devices/:id/push`, `mailbox`,
  `greetings`), `voicemails` (+ `audio-link`), `users` (admin), `routes`, `office-ips`,
  `calls` (+ `export` CSV; `history/export`, calls and faxes in one CSV; `POST /v1/calls` click-to-call, `calls/live`, `calls/:id/hangup`,
  `calls/:id/transfer`: the `calls` scope), `usage/daily`, `webhooks` (admin: + `rotate-secret`,
  `deliveries`; `webhook-deliveries/:id`, `/resend`). Numbers are E.164 in the API (no local formats).
  A device's SIP password and a new key's token are in the creating response only; setup
  links are only emailed, never returned.
- Voicemail audio: `POST /v1/voicemails/:id/audio-link` gives a `Phoenix.Token` link valid 5
  minutes, `GET /v1/voicemail-audio/:token` (`VoicemailAudioController`, no key) serves it.
- Public: `GET /v1/openapi.json` and `GET /v1/docs` (the explorer: this app's own script
  `assets/js/api_explorer.js`, portal CSP, DOM built without `innerHTML`; an operation with a
  binary body, such as a greeting, gets a file input and sends the file as it is). Both take
  `?for=tenant` or `?for=platform` (`Spec.document/1`): only the operations that kind of key may
  call; the portal links companies to the tenant one. `QPBX.Web.Api.Spec.unkeyed/0` lists the `/v1`
  controllers outside the key pipeline.
- Parity: `test/qpbx/web/api/parity_test.exs` maps every portal page event to its API route;
  a new portal action without one fails it.

**MCP server (`/mcp`, `McpController`, `lib/qpbx/web/mcp/`):** for AI agents, MCP's Streamable
HTTP transport, stateless (no session id, JSON replies, GET and DELETE 405). A company key with
`read` in `Authorization: Bearer` (`Api.Auth.key/1`, shared with the API); platform keys 403, a
browser `Origin` other than the request's host 403. `initialize`, `ping`, `tools/list`,
`tools/call`; notifications 202. `Mcp.Tools`: read-only tools, each one `GET /v1/...` run inside
the app with the caller's key (`Mcp.Request`: `Router.call` on a built conn carrying the checked
key in its private data, which `Api.Auth.key/1` takes and names "<key> (MCP: <tool>)" for the
audit log; the API's scope checks, row-level security, rate limit and output), the input schema
from the endpoint's `operation/1`; only the
tools the key's scopes allow are listed; lists at most 50; `diagnose_call` without the SIP
messages' full text, `find_calls` without the media counters. Text in results is the company's
data, written by others; `initialize`'s instructions tell agents to treat it as data. The API
keys page shows a new company key's `claude mcp add` line.
`Mcp.Writes` (#66): tools that change things, for keys with `write` (`calls` for call control,
`admin` for recording rules), each a `POST`/`PUT`/`PATCH`/`DELETE` to `/v1` (input: path
parameters, the endpoint's body, `reason`; a PATCH requires nothing). Everyday ones apply at
once (a number's destination, an IVR, a time condition and its override, a holiday, a ring
group, an extension, a mailbox; place, transfer and hang up calls); dial rules and groups,
incoming rules and recording rules are stored as a proposal (`Core.propose_agent_change/3`)
and the agent gets `waiting_for_approval` and a `check_change` tool (a `write` key's); a body
with a field the endpoint does not take is refused (it would be shown to the admin, never run);
with the company's
switch on, every change waits. `/app/agent-changes` (`Tenant.AgentChangesLive`, nav
Integrations): approve (`Writes.apply_change/3` runs the stored request with the key, if it
still works, named "MCP: <tool>, approved by <admin>") or reject; the switch. Not in the API
on purpose (the parity test lists it as personal): a key never approves an agent's change.

**Event stream (`/v1/socket`, `lib/qpbx/web/api/stream/`):** Phoenix channels over WebSocket
(`/v1/socket/websocket?vsn=2.0.0`, no long-polling). `EventSocket` takes a tenant's API key
with the `read` scope from the handshake header `Sec-WebSocket-Protocol: phoenix,
base64url.bearer.phx.<base64 of the key, no padding>` (the Phoenix JS client's `authToken`;
keys never contain characters that would break that header), never from the URL; counts one
request against the key's rate limit; any origin (no cookies). `auth_token: true` is a
top-level socket option in the endpoint (Phoenix 1.8 overwrites one inside `websocket:`; a
test guards it). Socket id `api_key_socket:<key id>`: `SessionReaper` closes it on
`ApiKeysRevoked`. `EventChannel` (`events`): join `{"types": [...]}` (optional, webhook type
names, default all; unknown ones refused), pushes `"event"` with the webhook body
(`QPBX.Integrations.event_message/1`), own tenant only; re-checks the key every minute
(expiry, deleted tenant).

**API keys page:** `QPBX.Web.Account.ApiKeysLive` at `/app/api-keys` (tenant admins),
`/reseller/api-keys` (reseller admins) and `/platform/api-keys` (platform admins): create (name, scopes, expiry 30/90/365 days or never;
the key shown once; after the password and a current 2FA code), list by prefix with last use,
revoke. Keys are made only here: no key makes a key, a platform admin or a tenant admin, or
clears someone's 2FA (no such `/v1` route; `/v1/users` takes the `tenant_user` role only).

**Reseller keys:** `Api.Auth.key/1` turns a reseller's key into its company's for the request when
`X-Tenant` names one (404 `no_such_tenant` for others', 400 on any other key). Without it
`Api.Authorize` lets it call only operations with `reseller: true` (`Helpers.op/5`), whose actions
then get a scope of kind `:reseller`: `/me`, `/api-keys`, `/audit`, `/tenants` (users, suspend), `/plans`
(read) and `/numbers` (`tenant_id` only). `?for=reseller` shows these in the explorer. The event
stream takes company keys only.

**Webhooks pages:** `/app/webhooks` (`WebhooksLive`: list, add with the secret shown once and
how to check a signature) and `/app/webhooks/:id` (`WebhookLive`: change, turn off, new secret,
remove; the delivery log with each attempt and answer, send again), tenant admins.

**Health alerts:** `QPBX.Web.Health` publishes `HealthChanged` when a component's status
changes and holds for two runs (`changes/2`); the first status seen is the baseline,
`not_configured` is never news. The `trunk_registrations` check reads `QPBX.Edge.trunk_status/0`.
Plans and the platform tenant page edit usage alert thresholds ("50, 80, 90, 100"; a tenant's
empty field: the plan's).

**Notifications:** the bell (layout attr `unread`, assigned by `Auth`'s `on_mount` for every
signed-in page and kept current through `NotificationsChanged`). `on_mount` gathers what the
layout needs (locale, account, bell count, idle timeout) into `@shell`; every signed-in page
renders `<Layouts.app flash={@flash} {@shell}>`. `Account.NotificationsLive` (`/app/notifications`,
`/platform/notifications`): the person's notifications (read, acknowledge) and settings
(channels per category, quiet hours, time zone); a user reaches it under Me, a platform admin
next to My account (it is theirs, not the platform's). `Account.AlertsLive` (`/app/alerts` tenant
admins, `/platform/alerts`): alerts with filters, acknowledge, resolve, who was told and resend,
a test notification, shared recipients and alert webhooks; platform: mandatory categories. On a directory a cell's alert
is not acknowledged or resolved here (422 `in_its_cell` in the API): its row, as in the notifications, and its own page here, where its email leads, open the same alert in the cell, the one that counts what is not shown here the cell's list.
`AlertAckController`: `GET /alerts/ack/:link` (a page with a button: mail scanners open links)
and `POST` (acknowledges; no login, the token is the permission). API: `/v1/alerts` (+
`/:id`, `/acknowledge`, `/resolve`, `/notifications`, `test`), `/v1/notifications/:id/resend`,
`/v1/alert-channels` (admin), `/v1/alert-rules` (platform). A person's own settings and bell
are portal-only (a key is not a person).

**My extension:** `/app/me` (`:tenant_user` live session, every tenant user): a Call box
(click-to-call from the user's own extension), the user's own extension's voicemail, recent calls, forwarding and DND,
its status as a queue agent (`AgentStatus`, only when it is in a queue), and devices (read only).

**Voicemail audio:** `GET /app/voicemail/:id/audio` (`VoicemailController`): the decrypted
message for a signed-in tenant admin of its tenant, or for the tenant user whose own extension
it belongs to (404 otherwise), `cache-control: private,
no-store`. Deleting an extension deletes its mailbox (files included) first.

**Call records export:** `GET /app/calls/export` (`CallsController`, tenant admins; the same
filters as the Calls page; `send_csv/4` is shared with the API's export): CSV streamed in chunks; a cell starting with `=`, `+`, `-` or `@`
that is not a plain number gets a leading `'` (no spreadsheet formulas from caller names).
**Calls and faxes together:** `GET /app/history/export` (`HistoryController`, tenant admins;
`send_csv/4` shared with the API's `GET /v1/history/export`): one CSV, oldest first, columns
`time,type,direction,from,to,duration,pages,result,id`, a row per call (its a-leg) and per fax
received or sent (sent faxes have no call record); filters `from` and `to` (days, the
tenant's time zone). Linked from the Calls page with its days.

**Kamailio:** `POST /internal/kamailio/registration` (`KamailioController`): loopback only and
`X-QPBX-Secret` equal to `QPBX.Edge.event_secret/0` (refused while unset); hands the report
to `QPBX.Edge.registration_report/1` (204, or 422 for an unknown extension).

**Cells of a directory:** `POST /directory/join`, `/directory/heartbeat`, `/directory/settings`, `/directory/reseller`, `/directory/pass`, `/directory/shares`, `/directory/moves`, `/directory/moves/switch`, `/directory/hand_up` and
`/directory/index/reserve`, `release`, `replace` (`DirectoryController`,
`QPBX.Directory`): 404 unless this installation is a directory (plug `QPBX.Web.DirectoryOnly`); all but joining need
`X-Cell-Certificate`, taken only when the connection itself comes from loopback
(`RealIP.loopback?/1` on the peer, not on `remote_ip`). `GET /internal/directory/cell` tells the directory's
nginx which cell a request is for (`X-Original-URI` and the client's own headers; answer in `X-QPBX-Cell`):
403 for anything nginx passed on for a client.

**A company that moves** (`MoveController`, `QPBX.Moves`): `POST /move/buckets`, `/move/rows`, `/move/files`, `/move/late`, only for the cell it goes to, by its certificate; 404 for everyone else.
`GET /.well-known/acme-challenge/:token` (nginx, for a token it has no file of): sends a certificate authority on to that cell; 404 for any other address.
While it is paused for the switch, and in the old cell after it, its keys and changes to it through `/v1` answer 409 `moving`, SCIM 503, and its people
read at the sign-in that it is moving.

**Signing in on a directory** (`QPBX.Directory.enabled?/0`, `SessionController`): `/login` shows
`AuthHTML.find_cell/1` (the email only, with the human check and the blocks of `LoginProtection`); the answer is
`to_cell/1`, a link to `Directory.login_cell/2`'s address with the email in the fragment, followed by script
(`data-continue` in `app.js`; a redirect would be held against `form-action`). It is alike for an email nobody has,
and counts as no failed sign-in, nor does a human check that did not pass. A platform admin's email is as unknown as
any; the page links to `/platform/login` where the admin list allows the visitor. No cell joined: a message. A cell of a
directory links from `/login` back to the directory's ("Use another email"), and from `/platform/login` and `/reseller/login`
to where the directory opens it ("Sign in on the directory"), not on a company's own address, nor on one of a reseller of the cell's own. On any installation the sign-in form takes an `#email=`
from the address into its field (at most 255 characters) and out of the address bar. A language chosen on the directory
is not carried over. `/platform/login` and `/reseller/login` sign in on the directory as anywhere; the latter says there that admins
of a reseller kept in one cell sign in at that cell's own address. A cell's `/reseller/login` says to everyone that whose account on the directory is set up signs in there only.

**Inviting a cell** (`Platform.CellsLive`): name and address, and while the directory is new whether it is an existing installation that hands up its settings; the token
is shown once with the command for the cell. On a directory a reseller's page has one button that mails a setup link to each of its admins without a password (`setup_link_moved` to those who came with a first cell); so has
a cell that has left its directory, for those who signed in there.

**Entering a cell** (`CellController`, `QPBX.Directory`'s README): on the directory `/platform/cells` (`Platform.CellsLive`) and the
reseller's home page (only those chosen for it on `/platform/resellers/:id` or by `PUT /v1/resellers/:id/cells`, both on a directory only) list the cells; `POST /platform/cells/:name/open` or `/reseller/cells/:name/open` answers `to_cell/1`, a page
that leads to the cell's `/enter#pass=…`. There (404 unless in a directory, and on a company's or reseller's own address)
`app.js` moves the pass into the form and out of the address bar, and the person's click posts it: `Auth.enter/2` signs them
in without a second factor. A pass that does not work counts as a failed sign-in; a directory that does not answer does not. A
platform admin's address must be on the cell's admin list, if it has one. Their `My account` in the cell offers only its
sessions and the directory's address; the admins list no setup link.

`?page=` (`company` and `alert` with `id`, `new_company`, `calls`, `alerts`, `audit`, `health`) opens that page there: `CellPage` makes the path, and checks it again in the cell.

**Pages over all cells** (on a directory only, else 404; read-only, each row opens its page in the cell): `/platform/cells/companies`
and `/reseller/cells/companies` (`Cells.CompaniesLive`; `/new` chooses the cell of a new one, for the platform the one with the
fewest extensions first), `/platform/cells/calls` and `/reseller/cells/calls` (`Cells.CallsLive`, asked again 3 seconds after each
answer), and each cell's health on `/platform/cells` (every 10 seconds). Moves between cells (#10), for the platform only and not read-only:
`/platform/cells/moves` (`Cells.MovesLive`; `/new/:organization` starts one, from the company's row) and `/platform/cells/moves/:id` (`Cells.MoveLive`, read every
3 seconds: the copy, what stands in the way, the DNS records, the switch, the old copy), their pieces in `Cells.MoveParts`. In a cell a company that is paused or gone says so on its
page (`TenantParts.moving_note/1`), and nothing of it is changed (`LiveHelpers.unless_moving/2`). The cells are asked beside the page
(`CellsParts.ask/2`, after a page's first question a fifth of a second later, so that paging fast asks for the last page only); a silent one is named, to a reseller without the reason. `/platform/cells/alerts` and `/reseller/cells/alerts`
(`Cells.AlertsLive`: the open ones first, by cell, state, category and severity), `/platform/cells/audit` (by cell and organization) and
`/reseller/cells/audit` (`Cells.AuditLive`, by cell): 100 rows a page of all cells and the directory's own together (without the cells' alerts that the directory tells: they come from their cells), `?before=` further back
(`Directory.all_history/4`; `CellHistory` answers for a cell and for the directory itself, only what the pages show, each text cut). An alert's
row opens that alert where it is (`Account.AlertLive`, `/platform/alerts/:id` and `/reseller/alerts/:id`), to acknowledge and resolve. The menu's Organizations, Calls, Alerts and Audit log lead there, a reseller's
Numbers is left out, and `/platform/tenants/new` goes on to the choice of the cell. The directory's own organizations, if any, are linked below the list;
it makes no new organization or number, also by `/v1` and CSV (422 or the row's error: made in a cell).
A reseller's home page and `/platform/resellers` show its use over all cells (`Directory.reseller_use/1`). On a directory
both show its calls at once of its limit (`Directory.reseller_calls/1`), the platform's page with each cell's share
and a hint when the limit is lower than the number of cells the reseller may be in.

**FreeSWITCH:** `POST /internal/freeswitch/dialplan` (`FreeswitchController`): loopback only
(a request through nginx carries the client's address) and HTTP basic auth with FreeSWITCH's
password; answers `QPBX.Telephony.dialplan_xml/1`. nginx returns 404 for `/internal/`.

**Design:** colours from Meow's web palette as daisyUI themes in `assets/css/app.css` (light
and dark, the dark theme declared first so a light theme chosen by hand beats a dark system;
brand teal for actions, cyan for links and icons, amber for the one call to action),
plus the roles daisyUI has no name for (`night`, `hairline`, `muted`, pale icon tiles) as
Tailwind colours. Fonts: IBM Plex Sans, Vazirmatn for Arabic (`priv/static/fonts`, SIL OFL).
`Layouts.app`: a night sidebar with the pages grouped by task (platform: overview, customers,
telephony, security, monitoring, administration; tenant: me, team, routing, security,
integrations), fixed on the reading-start side and sliding in on phones (a checkbox, no
script; the sidebar, its page groups and the top tools are in `Layouts.Nav`); `app.js` marks
the current page. A form placed on a page, in a page-level section or
in that section's box is drawn as a card (`.page > form` and the rules beside it in
`app.css`; search boxes excluded). `Layouts.auth`: the sign-in pages, a night panel beside the
form card. Without an account `Layouts.app` is a plain page (the alert acknowledge page).
`/app/account` and `/platform/account` (`QPBX.Web.Account.AccountLive`, everyone): name and
language, password, 2FA (a new phone, off while a passkey remains; drawn by
`Account.AccountParts`), passkeys and security keys (add, remove; never the last factor),
recovery codes, sessions. Changing a second factor asks for the password and a current code,
counted as sign-in attempts from the page's address. A button
with `data-passkey` (`create` or `get`) and its options runs the browser's WebAuthn call
(`app.js`), fills its form's hidden fields and sends the form, a plain POST or `phx-submit`.
"Reset 2FA" sits beside "New setup link" on the users and admins lists (portal only). `/platform/emails` (platform admins only): each email's subject and text per language with a
preview (`/v1/email-templates`, platform keys). The top bar's language menu (`#language-menu`, a focus dropdown with no script) lists every
configured language in its own script. `Layouts.credit/1` ("Q-PBX by" the qFiber logo, linked
to q-pbx.org, the commit built, from `QPBX.Web.BuildInfo` and linked to GitHub, and the source
code link the AGPL asks for) sits at the bottom of
the sidebar and under the sign-in card; `QPBX.Web.Logo.qfiber/1` draws
`priv/static/images/qfiber.svg` inline in the logo colour. Emails carry no credit.

**Shared pieces (use these, not page-made markup):** `QPBX.Web.UI`, imported on every page:
`avatar` (letter tile), `chip` (coloured label; tones `:brand`, `:accent`, `:warm`, `:ok`,
`:danger`, `:plain`), `section` (icon, title, hint) and `field_group` (a group inside it),
`form_actions` (the Save bar), `setup_link` (a setup link shown once), `severity_tone/1`,
`state_tone/1`, `direction_icon/1`. Every list is `QPBX.Web.PagedTable` (a LiveComponent:
pages of 25, a search box when given `search`, an empty box with `empty`, `focus` to open on
the page holding a just-saved row; the table keeps the component's id; row events still go
to the page). Call records keep their server paging. `QPBX.Web.DestinationFields.fields/1`
is the destination picker (every kind, then only its field; a kind with nothing to pick yet
says so and links to where one is made) for any form with
`<prefix>_type/_id/_number` fields (prefix `""`: plain `type`, `id`, `number`, as IVR keys); the form's change event must redraw it. The audit log (`QPBX.Web.AuditTable`,
the latest 300 entries in a `PagedTable`, searchable) reads as sentences: who, what they did
(one phrase per action), to what, with the changed values as tags (ids left out); names come
from the entry's stored labels when the account or tenant is gone.
Plan limits in groups: `QPBX.Web.PlanFields` (`limits/1`; `grouped/0` covers every limit,
checked by a test). The number format form (platform default and a tenant's own):
`QPBX.Web.NumberRuleFields` (`fields/1`, `to_form/1`, `params/1`). Steps several pages share
live in `QPBX.Web.LiveHelpers` (`setup_link_sent/3`). Reseller admins sign in at `/reseller/login` (`Auth` `:reseller_admin`, `require_reseller_admin`)
and use `/reseller` (`Reseller.DashboardLive`, which opens the wizard until it is finished),
`/reseller/tenants` (`Platform.TenantsLive` by scope; one: `Reseller.TenantLive`, pieces shared with
the platform's in `TenantParts`), `/reseller/admins`, `/reseller/audit`, `/reseller/calls`, `/reseller/numbers` (the
list to choose who has a number: `NumberParts`, shared with the platform's),
`/reseller/usage` (`Account.UsageLive`, also `/platform/usage` over every company); `POST /reseller/tenants/:id/open` lets the admin into `/app` as that company's
(`Auth.open_tenant/2`; its account there is a `ResellerAdmin` with `tenant` set, so match on
`User.role/1`, not on `%User{}`; pages of a person's own redirect), `DELETE /reseller/open` leaves,
`/reseller/welcome` (`Reseller.WelcomeLive`, steps in `Reseller.WelcomeParts`, the DNS help and
check shared with `/app/domain` (`Tenant.DomainLive`, `/v1/domain`) in `DomainParts` and `DomainCheck`) `/reseller/notifications` (a bell too) and `/reseller/account`. `/brand/:id/:theme` serves a reseller's or company's logo
(`BrandController`, public). `QPBX.Web.Brand` assigns `@brand` (the signed-in account's, else the
address's) to every page: title, icon, logo, support links; one of its own hides "Q-PBX by qFiber",
never the source link (AGPL). A company's own: `/app/brand` (`Tenant.BrandLive`, forms shared in
`BrandParts`), `/v1/brand`, `/v1/brand/logos/:theme`. The live socket's origins: `QPBX.Web.Origin`. API:
`PATCH /v1/resellers/:id/brand`, `PUT`/`DELETE /v1/resellers/:id/logos/:theme`. Resellers (`ResellersLive`): `/platform/resellers`, `/new` and `/:id` (name, slug, the plans it
may use, limits, its admins invited and removed (`/v1/resellers/:id/admins`), its organizations, delete refused while it has some); the organization page
puts a company under a reseller and the organizations list names it; API `/v1/resellers`
(platform keys; `has_tenants` on delete) and `reseller_id` on `PATCH /v1/tenants/:id`. Suspend and
Resume on the organization and reseller pages (`POST /v1/tenants/:id/suspend`, `/resume`, the same
under `/v1/resellers/:id`); a suspended organization's sign-in says so, its keys get 403 `suspended`. In a cell of a directory its resellers are only
read on all these pages (`LiveHelpers.managed/3`; their own wizard without the address) and 409 `set_by_directory` in `/v1`; only
an admin the cell itself has there can be removed (one of the directory's: 422 `directory_account`). Plans: the list, `/platform/plans/new` and `/platform/plans/:id` are
separate pages.
`lab/done-when/portal-shots.mjs` takes review screenshots (desktop and phone, light and dark,
English and Arabic).

**Dashboards:** `/app` (`Tenant.HomeLive`) and `/platform` (`Platform.DashboardLive`), cards
from `QPBX.Web.Dashboard` that open their page (live calls and phones online have none: plain
cards), refreshed every 15 seconds; `/platform` shows the first steps (plan, organization, extension;
`Platform.FirstStepsParts`) until any extension exists, never on a directory; on a directory's cell `/platform` says on top why it does not take the directory's settings. `/platform/health` (`Platform.HealthLive`): every health
check with what it checks, its result and the last run; "Check now" runs them at once.
Under the checks, the server (`QPBX.Web.ServerInfo`: operating system, uptime, load, memory from
`/proc`; FreeSWITCH's, Kamailio's and PostgreSQL's versions) and the `/health/details` address
with its token (sent to the browser only when shown). Settings > Updates shows what `qpbx status`
does (`ServerInfo.release/0`: the file `qpbx-upgrade publish` writes into
`QPBX_SERVER_STATUS_DIR`, hourly and after every upgrade or rollback; absent on a server built
with Ansible alone).
`/platform/health/backups` (`Platform.BackupsLive`, files read by `QPBX.Web.Health.Backups`): per
kind (database, files) the last 30 runs, the output of the last run and of the last failed run,
and the backups held; above them the setup (`setup.json`, written by `qpbx-backup-config`:
target, schedule, what is kept, the lock). Backups count as set up once `setup.json` is there
(the status folder exists before). While they are off, `Platform.BackupSetup` (a live component,
also on the welcome page) turns them on: `Health.Backups.turn_on/2` saves the settings through
Core and leaves `backup-setup/request` for root's `qpbx-backup-setup.path`; `setup_state/0`
follows the result (`backup-setup/result.json`) and gives the SSH key for an SFTP target. In a cell the
app servers that do not run the backups ask the one that does (`node`, `QPBX_BACKUP_NODE`). The
same through `GET` and `POST /v1/backups/setup` (platform keys; 422 `already_on`). "Back up now" (and `POST /v1/backups/:kind/run`, platform
keys with `admin`; 422 `running` or `not_configured`) leaves `request-<kind>` in the status
folder, audited as `backup.requested`; root's `qpbx-backup-request.path` starts that backup and
removes the file (its name only is read). A run in progress shows from the job's
`<kind>.running`. Tenant admins:
live calls, calls today, outbound minutes this month against the cap, phones online, open
alerts, new voicemail, users, numbers, the latest calls and open alerts; a tenant user: their
extension, voicemail and unread notifications. Platform: server health with each component,
tenants, live calls, phones online, trunks up, open alerts, SIP bans, numbers.

**Logo:** `priv/static/images/logo.svg` (source, brand teal `#174355`: the hexagon mark as
filled paths, the name as one stroked path), `logo-dark.svg` (for dark backgrounds, used by
the README), `logo-mark.svg` (the hexagon alone: the SVG favicon; `favicon.ico`, 16/32/48, is
made from it), `email-logo.png` (the dark one at 72 px high, on the emails' night colour).
`QPBX.Web.Logo.logo/1` draws it inline from `logo.svg` (read at compile time) in the theme's
colour (`.qpbx-logo` in `app.css`). The website uses the same files.

**Auth (`QPBX.Web.Auth`):** the cookie holds `session_token` (checked in the database on every
request, LiveView event and every 30 s) and `live_socket_id` (`sessions:<id>`);
`QPBX.Web.SessionReaper` broadcasts "disconnect" there when Core announces revoked sessions.
`pending` holds an account between password and TOTP for 5 minutes. With a passkey, `/2fa`
offers it beside the code field (`POST /2fa/passkey`) and `/2fa/setup` offers one instead of the
app (`POST /2fa/setup/passkey`); the challenge sits in the session and is used once, and a
refused passkey counts as a wrong code. On an own domain (`Core.custom_domain?/1`) no passkey is
offered: `/2fa` names the default address. `QPBX.Web.AddressRule` (browser pipeline): `/platform`
answers 404 on a company's or reseller's address, `/reseller` on a company's or another
reseller's. The cookie is signed and
encrypted (`encryption_salt` in the endpoint); in production its name is `__Host-_qpbx_key`, which no other host can
set (`_qpbx_key` where `:secure_cookies` is off). Signing out, and a second step that ended, lead to the account's own
kind of sign-in page. `log_in/3` writes the audit entry
`account.login` (IP, browser, `method`: `totp`, `passkey` or `recovery`) and `login_failed/3`
`account.login_failed` for a wrong password or code (`kind`; no account when the email matched
none; what was typed is never written). A failed login looks up only the kind of account its
page signs in (`/login` users, `/platform/login` platform admins). When an account's 2FA step
is refused (10 wrong codes), its pending login ends and `/2fa` sends it back to the login
page. Pages pass
`idle_timeout={@idle_timeout}` to `Layouts.app` for the idle warning (JS hook `IdleWarning`).

**Events emitted:** none (an API key's changes are audited by Core). **Events consumed:**
`SessionsRevoked`, `ApiKeysRevoked`, `NotificationsChanged` (the bell), and in `EventChannel` the stream's sources (`CallEvent`,
`ExtensionRegistration`, `VoicemailReceived`, `LimitReached`).

**Real client IP:** `QPBX.Web.RealIP` (first plug in the endpoint) takes `X-Real-IP` only from
loopback peers, i.e. nginx. Use `conn.remote_ip` everywhere; never read forwarding headers.

**Request log:** one-time links (`/setup/:token`, `/alerts/ack/:link`,
`/v1/voicemail-audio/:token`) are not logged (`Endpoint.log_level/1`); the parameters `token`
and `link` are filtered like passwords. nginx logs those paths without the token.
Live sockets (`/live`, connect info `:peer_data` and `:x_headers`) get theirs from
`RealIP.client_ip/2`.

**Admin pages by address:** `QPBX.Web.AdminIP` (browser pipeline, after the account is fetched)
answers 404 to any `/platform` path (its login included) and to any request of a signed-in
platform admin when `QPBX.Firewall.admin_allowed?/1` refuses the address; `Auth`'s
`:platform_admin` mount checks the live socket's own address (redirect to `/`), and
`Api.Auth` answers 404 `not_found` to platform keys from elsewhere (company keys unaffected).
The firewall page and the platform firewall API pass the requester's address, so a change
that would shut them out is refused (`admin_lockout`). An open page keeps working after the
list changes until it reconnects.

**Login protection:** `QPBX.Web.LoginProtection` (plug on login, 2FA and setup controllers:
429 for blocked IPs, `failed/3`, `succeeded/2` (only once the second step passed),
`human?/2`, `captcha_assigns/1`). Every form gets the human check; addresses in a platform
`login` firewall entry are never blocked by the limits, but their wrong 2FA codes still count
for the account. `QPBX.Web.Captcha` (`provider/0`, `verify/2`, `widget/1`) with `Pow`, `Turnstile`,
`FriendlyCaptcha`, `CaptchaEU`; `Captcha.PowStore` remembers used challenges (per node).
`Captcha.config/0` is the installation's settings with the platform settings page's on top
(read at each check; if the settings cannot be read, the installation's alone).

**FreePBX, FusionPBX and 3CX import:** `/platform/tenants/:id/import` (`Platform.TenantImportLive`, linked from the
tenant's page): upload a FreePBX or 3CX backup or a FusionPBX export (`Migration.backup_dry_run/2` tells
them apart) (`.tar.gz`, 3CX's `.zip`; up to the platform's `backup_upload_mb`, 200 MB; copied to the temporary folder,
deleted when the page closes or after the import), the dry run's report item by item, then
Import; API `POST /v1/tenants/:id/freepbx-import`, `.../fusionpbx-import` and `.../threecx-import`
(`FreePBXImportController`; the body; `?apply=true` imports) through `QPBX.Migration`. The page
shows the command that downloads and runs the FusionPBX export script; the guide is
`docs/MIGRATION.md`.

**CSV import:** `QPBX.Web.CSVImportLive`, one page for four imports, each linked by an "Import"
button on its list page: `/app/extensions/import` (live action `:extensions`),
`/app/contacts/import` (`:contacts`), `/app/numbers/import` and `/platform/numbers/import`
(`:numbers`; the columns follow the session's scope). The template downloads from a `data:` link (no route); the file (up to the platform's `csv_upload_mb`, 2 MB,
read into memory, never written to disk by the page) is checked at once (the dry run, row by
row), kept in the page's state, and imported by Import. API: `POST /v1/extensions/import`
(tenant keys), `POST /v1/contacts/import` (tenant keys) and `POST /v1/numbers/import` (either
kind), the CSV as the body (`text/csv`, `?apply=true` imports), and their `GET
.../import-template` (`Api.CSVImportController`).

**Reach:** `/app/reach` (`ReachLive`: the calls, live from `ReachCallChanged`, read again at most twice a
second; test calls; cancel) and `/app/reach/calls/:id` (`ReachCallLive`), both in the words of
`ReachParts`; `GET /v1/reach/calls`, `/:id`, `POST /:id/cancel`. `/app/reach/settings` (`ReachSettingsLive`: the rules, off without the plan's feature) and
`/app/reach/opt-outs` (`ReachOptOutsLive`); `/v1/reach/settings`, `/v1/reach/opt-outs`. Open hours in
a form are `HoursFields` (also a time condition's).

**Number format:** `NumberRuleFields` on `/platform/numbering`, `/platform/tenants/:id/number-format`
(a company's, its country included; `/v1/tenants/:tenant_id/number-format`) and `/app/number-format`
(its own, the country only shown): a country
fills the form in (`pick_country`, nothing saved), the ring tone by country; without the
platform's, `/platform/tenants/new` says so and Core refuses the company.

**Platform settings:** `/platform/settings` (`Platform.SettingsLive`, Administration): what the new
company form starts with (time zone, language),
whether emergency calls are recorded (with the warning that the law may forbid it; also a
step of the welcome page), outgoing email with a test email, and the sign-in check with the proof-of-work strength (under
Advanced, open when one is set)
(presets from 30,000 to 1,500,000 numbers searched; measured in Chrome at about 250,000 tries a
second on a fast desktop, the labels quote half that); the API is `GET/PATCH
/v1/platform-settings` and `POST /v1/platform-settings/test-email` (502 with the reason when
the mail server refuses). Mobile push: off or a push gateway (its address, needed;
notification pushes on or off; the page names no gateway or app). Tenants: `/app/mobile-push` (`MobilePushLive`: the company's
relay token, write-only, its first 8 characters shown, "saved for another gateway" when the
address moved; the wait, ringback, "Check with the gateway", a switch per extension; also on
the extension page); API `GET/PATCH /v1/push-settings` (`token_prefix`, `token_usable`,
`wait_seconds`, `ringback`), `POST /v1/push-settings/check` (204, 400 off or no token, 502
with the reason). HubSpot (`/app/crm`, `CrmLive`, plan feature `crm`): the service key (write-only, checked
when saved), on or off, a test, removing it, the latest 20 calls logged; `GET/PUT/DELETE
/v1/crm/hubspot` (`key`, `enabled`; 404 when not connected, 422 `not_in_plan`), `POST
/v1/crm/hubspot/test` (204, or 502 with HubSpot's reason), `GET /v1/crm/hubspot/calls`. A company's own email server (#17): `/app/email` (`MailSettingsLive`, under
Integrations: server, port, login, write-only password, sender; "Send me a test email" to the
signed-in admin; Remove; off with a note when the plan lacks `smtp`); API `GET/PATCH
/v1/mail-settings` (`password_set`, `in_use`; 422 `not_in_plan`), `POST /v1/mail-settings/test`
(`{to}`: 204, or 502 with the reason in plain words). Single sign-on (#92, `docs/SSO.md`):
`/app/single-sign-on` (`SsoLive`, portal only), `GET /sso/:org` and `/sso/callback` (`SsoController`, on the
company's portal address; `Auth.after_sso/2` starts the session without our second factor). `/scim/v2`
(`ScimController`, `QPBX.Web.Scim`): SCIM 2.0 for the company's directory, with the token made on that page.

**Content-Security-Policy:** `QPBX.Web.CSP` (browser pipeline). No inline scripts: put JS in
`assets/js` or `priv/static`. A new outside script host goes into its provider entry.

**Languages:** `QPBX.Web.Locale` (`all/0`, `codes/0`, `options/0`, `dir/1`).

**Gotchas:**
- The web layer calls other areas only through their public API modules. It depends on
  `QPBX.Repo` only for the health check's `SELECT 1` and the Oban backlog count.
- Messages written in other areas' changesets must be listed in `QPBX.Web.ErrorMessages`
  to be translated. After `mix gettext.extract --merge`, fill in the `ar` `.po` files.
- Wrap LTR values (emails, domains, codes) in `dir="ltr"` so they render right in Arabic.

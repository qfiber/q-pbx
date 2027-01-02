# Edge (`QPBX.Edge`)

**Purpose:** Kamailio integration. Kamailio is the only SIP entry point and keeps no
configuration of its own: it loads read-only views in the `kamailio` database schema into
memory (role `qpbx_kamailio`, nothing else readable) and this area tells it to reload when
something changes. Configuration: `ansible/roles/kamailio/templates/kamailio.cfg.j2`.

| Kamailio module | View | What |
| --- | --- | --- |
| htable `domains` | `kamailio.domains` | tenant default and own domain -> tenant id; `alias:<own domain>` -> default domain (realm and location); `moving:<default domain>` -> `out` (it is about to move to another cell: registrations last 60 seconds at most) or `gone` (it is there: REGISTER gets 503 and the connection closes) |
| htable `credentials` | `kamailio.credentials` | `user@domain` -> HA1 |
| htable `trunks` | `kamailio.trunks` | edge id -> `trunk id;tenant id;auth mode;registrar URI`, `reg:<trunk id>` -> edge id, and `own:<edge id>` -> our address for that carrier |
| dispatcher | `kamailio.dispatcher` | IP trunks: set = trunk edge id, one destination per address |
| permissions | `kamailio.address` | SIP allow lists: group 1 platform, group 2 tenant office IPs (tag = tenant); group 1000 + edge id: a registration trunk's carrier addresses (`edge_registrar_addresses`) |
| uac | `kamailio.uacreg` (always empty) | registration trunks: records pushed over JSON-RPC |
| htable `settings` | `kamailio.settings` | protection thresholds from the admin panel (`edge_settings`) |
| htable `ipban` | `kamailio.ipban` | stored bans with their expiry, loaded at Kamailio start (`edge_bans`) |

**Protection (2-4), in Kamailio:** for every request from outside, IP trunks' carriers (their
addresses, as routing recognises them; since 4-19) skip all checks, and the platform SIP
allowlist skips all but one: a phone failing to log in from it is banned by its port (#26);
banned addresses (`ipban`: `<ip>` or `<ip>|<port>`) are dropped silently;
scanner user agents and floods (requests per address in 2-second buckets) ban the whole
address; REGISTER and INVITE are limited
per address and port per minute (503 over the limit, a ban at three times); failed logins
(wrong password, unknown user, someone else's user) ban the address and port, and many of
them the whole address, except failures for a login that does not exist (most often a deleted
device that keeps registering, from a new port on each reconnect) and failures from an
allowlisted address: past the address limit those ban the failing phone's port, never the
address, so the other phones behind it go on (#26). Kamailio's reason is "auth failures
<domain> <login>". Tenant office IPs, for requests to their own tenant only (the From
domain, the To domain for REGISTER, maps to the entry's tag through `peer_tag_avp`), skip flood
detection, get three times the per-phone failure limit, and are never banned as a whole:
`edgealert` flags them instead. To any other tenant an office IP is an ordinary address. One
address in two tenants' lists counts for the first entry only (the module returns one tag).
Thresholds are set in the admin panel (Platform > SIP protection; `edge_settings`, one row)
and applied live. `QPBX.Edge.Bans` (every 5 s) stores every new ban in `edge_bans` (so a
restarted Kamailio loads it back, expiry included), carries whole-address bans to
`QPBX.Firewall.ban/4` (nftables, with a timeout), raises `EdgeAlert` for flagged office IPs,
and lifts Kamailio's whole-address bans of addresses that turned out to be allowed (an office
IP's only when the failed logins were for its own tenant); per-phone bans stay. Counters stay in memory
(windows of 2 s to 15 min).

**Busy lamps, presence, voicemail lights (2-0b):** Kamailio's presence server (in memory)
answers phones' SUBSCRIBE for `dialog`, `presence` and `message-summary` (digest auth, own
tenant only) and their PUBLISH of their own presence. `QPBX.Edge.Presence` turns every
`CallState` into a `pua_json` dialog update (POST to Kamailio's localhost `/presence`), every
`VoicemailChanged` into a message-summary update, and publishes every extension's counts
(`QPBX.Telephony.voicemail_counts/1`) at start, on extension changes (one round per tenant 2 s after a burst of them), every 5 minutes, and at
once when Kamailio restarted (its start time moved). Queue agents' lamps (#35,
`QPBX.Core.agent_lamps/1`: `*45<number>` logged in, `*46<number>` paused) are `dialog` updates on
`AgentStatusChanged`, after queue, extension and feature code changes, and in the same rounds; they
expire in 10 minutes, so one no longer published goes off. A device with a label logs in as
`<extension>-<label>` and subscribes to its own login: Kamailio maps a `message-summary`
subscription to the extension number (every device of an extension shares its mailbox).
A phone renews where it subscribed (the answer's Contact is that address, port and transport); a renewal is known by
its call id and tags, and its To must be of the phone's own company.

**Telling a phone to fetch its settings (`check_sync/3`):** a SIP NOTIFY `Event: check-sync` to
every address the device registered from (`ul.lookup`), sent by Kamailio (`tm.t_uac_wait`) over
the phone's own connection, behind NAT to the address its REGISTER came from. A phone that
challenges it (401/407; Grandstream does by default, and it stays on) gets it again on the same
call (CSeq 2) with the digest answer from the device's SIP password (`Edge.Digest`, MD5 with or
without `qop=auth`). `{:ok, [reply code]}` or `{:error, :not_registered}`. Used by
`QPBX.Provisioning.provision_now/2`.

**Phones over TLS with `sips:` URIs (Grandstream's default):** the hop to FreeSWITCH is plain SIP
on the loopback, so `route[TO_CORE]` turns a `sips:` request URI into `sip:` (FreeSWITCH would
otherwise answer with a `transport=tls` Contact that the ACK and BYE cannot reach: the call
dropped at 32 s), and in-dialog requests to FreeSWITCH always go to its plain loopback address.
`lab/tools/sips_call.py` checks it (in `phase2-voicemail.py`).

**AI voice agents (#68):** an INVITE from FreeSWITCH with `X-QPBX-Agent`
(`<transport>;<address>;<port>;<host>`, removed here) goes to that address, SNI the host, and the
call's `Call-ID` is kept in the htable `agents`: `route[AGENT_DST]` sends every later request of the
call there too, whatever Contact the service gave. `route[AGENT_REPLY]` drops answers over TLS from a
server whose certificate does not name the host (the authorities are checked on connecting, the
name is not, and `event_route[tls:connection-out]` cannot refuse a connection in 6.0.1). No answer
at all for 5 s is a failure. A REFER from it with headers in its Refer-To (`?Replaces=`) gets 403.
Gotcha: Kamailio keeps one connection per address, so a service with a certificate per customer
name on one address works for the first name only while that connection is open.
Connections Kamailio opens over TLS (agents, carriers) trust the system's authorities and
`qpbx_outbound_ca_pem` (`[client:default]`); a carrier's certificate is not checked for its name.

**FreeSWITCH's address stays inside:** `route[HIDE_CORE]` rewrites the Contact of what FreeSWITCH
sends out (`route[FROM_CORE]`, its in-dialog requests, `onreply_route[MANAGE_REPLY]`):
`127.0.0.1:5080`/`:5082` becomes the service IPv4/IPv6 with `qpbx-core=5080`/`5082`;
`route[UNHIDE_CORE]` puts the request URI back on in-dialog requests that carry it, before
`loose_route`. Once per message: textops edits stack, so not in `route[RELAY]` (the trunk
failover relays again).
Behind NAT (`qpbx_public_ipv4`) this also decides which of the server's addresses the other side gets, in the Contact, the
SDP and Record-Route (`OWN_ADDR`, `RECORD_ROUTE`): the public one, or the private one for a party with a private address.
A trunk's `own_address` (#128) comes before both, in the Via of its calls too. `$avp(own)` holds it for a transaction. Record-Route
carries it as `qpbx-own`, so that later requests of the call bring it back: `OWN_ROUTE` reads it and puts the server's address in the
Route, which Kamailio would not take for its own. Our OPTIONS and REGISTER keep the public address in Via.

**Public API:** `get_settings/0`, `change_settings/2`, `update_settings/2` (audited, announces
`ConfigChanged` "edge_settings"), `list_bans/0`, `lift_ban/2` (Kamailio, database and the
automatic firewall block; audited); `rpc/2` (any Kamailio JSON-RPC method, on the default
edge), `rpc_all/2` (on every edge), `rpc_at/3` (on one), `urls/0` (every edge's JSON-RPC URL,
`QPBX_KAMAILIO_JSONRPC_URL` comma separated, the default first), `host/1`; `reload/1`
("credentials", "domains", "trunks", "settings"), `reload_trunks/0` (trunks htable and dispatcher), `reload_allowlist/0`
(the reloads reach every edge; so do presence publications and ban lifts);
`registration_report/1` (handled on the cell's leader, `QPBX.Core.Leader.run/4`: it keeps where
each phone is), `event_secret/0`; `QPBX.Edge.Registrations` (`sync/0`, `record/1`,
`refresh_sources/1`); `QPBX.Edge.Reloader`, `Bans`, `Presence` and `TrunkMonitor` (started by
the application under `QPBX.Core.Leader`, once per cell; not in tests: `config :qpbx,
:edge_workers`). With several app servers each edge sends its registration reports to one of
them and, when a report cannot be delivered, to the next (that report is lost; the phone's next
refresh reports again).

**Events consumed:** `SipCredentialsChanged` (credentials), `TenantsChanged` (domains),
`ConfigChanged` kind "trunks" (trunks, dispatcher, registrations), "media_servers" (the
dispatcher's set 0: media servers, drained or not) and "edge_settings"
(settings), `FirewallChanged` (allow
lists). Every minute: allow lists (entries expire) and registrations (a restarted Kamailio
has none). `CallState` (busy lamps), `ConfigChanged` "extensions" and `VoicemailChanged` (voicemail lights).
**Where a name leads:** `leads_here(name)`: `{true or false, addresses}`, whether its DNS record is this cell's.

**Registered devices:** `registered_devices/0`: `{sip_user, domain}` for every contact in
Kamailio's location table (`ul.dump brief`; `[]` when Kamailio does not answer), for the
dashboards. A trunk the monitor reported down that is deleted or disabled is reported up
("removed"), so its alert ends with it.

**Events emitted:** `EdgeAlert`, `EdgeBanned` (every new ban: ip, port, reason; `domain` for
failed logins, and `login`, the login that failed last (cut to 64 printable characters), from
Kamailio's reason "auth failures <domain> <login>"; the brute-force alert names the login), `ExtensionRegistration`,
`TrunkStatusChanged`. Registration reports: `registered`, `unregistered`, `expired` become
`ExtensionRegistration`; `refreshed` (a renewal, Kamailio's `save` code 2) is no event, and it
and `registered` call `QPBX.Telephony.registration_seen/2` (a call waiting for a woken mobile
app dials it). Every report also calls `QPBX.Telephony.device_contact/5` with the address it
registered from (nil when gone), its transport (`proto`) and the edge that sent the report, so a
phone on IPv6 is dialled through FreeSWITCH's IPv6 profile, one on TLS offered SRTP, and in a
cell every call to it goes through the edge that holds it; `sync_device_families/0` (the
reloader, 2 s after start, retried) tells call control the current ones from Kamailio's
`ul.dump` (a contact's socket: `tls:` for TLS, in brackets for IPv6). Phones behind NAT over TCP/TLS get `set_forward_no_connect()` on INVITEs: a gone
connection (a closed app) fails at once.

**Trunk monitor (`QPBX.Edge.TrunkMonitor`, every 15 s):** an IP trunk is down when no address
of its dispatcher set is active (`dispatcher.list` FLAGS starting with A), a registration
trunk when its `uac.reg_dump` flags lack registered (4); a change seen two rounds in a row
publishes `TrunkStatusChanged`; `trunk_status/0` (the `trunk_registrations` health check; read
from the leader).
Gotcha: `ds_ping_reply_codes` lists live answers code by code; never `class=4` or `class=5`,
which include the 408 and 5xx the transaction layer makes when nothing answers (a dead
carrier would stay active).

**Registration reports:** Kamailio reports each device login's real changes to the app: after
`save("location")` returns 1 (a new contact: `registered`) or 3 (removed: `unregistered`), and
from `event_route[usrloc:contact-expired]` (`expired`, with the address the phone was reached
at: its REGISTER's source behind NAT, not its private Contact); renewals are not reported. Every
UDP phone (behind NAT or with its own public address in its Contact; TCP and TLS are not
pinged, their connection tells) that stops answering the keep-alive OPTIONS (every 30 s) is dropped after
`qpbx_kamailio_keepalive_timeout` (120 s; nathelper's `keepalive_timeout`) and reported
`expired` like a run-out registration: its NAT path is gone (the office's internet address
changed, the phone is off), so it reads as unregistered and calls take its no-answer steps at
once instead of ringing into nothing until its registration ends. A TCP or TLS phone is
registered only while its connection is there (#56; usrloc's `handle_lost_tcp`, checked every
5 s), then reported `expired` too. A registered phone's connection may stay idle for an hour
(`tcp_set_connection_lifetime`; any other one 120 s on TCP, 10 minutes on TLS); one whose far end vanished without a word
ends after about 120 s (`tcp_keepidle` and its probes; `tcp_send_timeout`, also the sockets'
TCP_USER_TIMEOUT, with data on its way). It POSTs
JSON (`event`, `aor`, `contact`, `ua_hex`: the user agent hex-encoded) with
`http_async_client` (package `kamailio-extra-modules`; its own worker, the SIP reply is not
held) to `/internal/kamailio/registration` on the app (127.0.0.1:4000; in a cell the first app
server's cell address, which takes reports from the cell's addresses only) with `X-QPBX-Secret`
(`kamailio_event_secret` in `/etc/qpbx/secrets.json`; `/etc/kamailio/db.cfg` for Kamailio,
`QPBX_KAMAILIO_EVENT_SECRET` for the app, `event_secret/0`). `registration_report/1`
(`QPBX.Edge.RegistrationEvents`) finds the extension (the login's part before the first dash,
at the To domain), tells Core where the device is (`Core.device_registered/3`: an office
network's location, #58) and publishes `ExtensionRegistration`. Expected behaviour: Kamailio keeps
registrations in memory and writes them through to `kamailio.location`, so a restart keeps
UDP ones (TCP and TLS phones read as offline until they reconnect on their own, without an
`expired` report); while it is down nothing rings anyway.

**What Kamailio does with a new request:**
- From FreeSWITCH (127.0.0.1:5080): with `X-QPBX-Trunk-Edge: <edge id>` to that trunk (IP
  trunk: its addresses by priority, next address after 4 s or a 408/5xx; registration trunk:
  its registrar, answering 401/407 with the registration's credentials (its `auth_username`, else its `username`) and a higher CSeq, which
  the `dialog` module keeps for the rest of that call); else to the phone
  registered as the R-URI (`user@tenant-domain`).
- From a registration trunk's carrier (the number called is the To user): R-URI user = the trunk id Kamailio registered as, and
  the source address one of the trunk's addresses (`allow_source_address` group 1000 + edge
  id). `Registrations.refresh_sources/1` resolves the trunk's hosts (IPv4 and IPv6) into
  `edge_registrar_addresses` on every sync (each trunk change and every minute) and reloads
  the allow lists when they change. From any other address the INVITE is an ordinary one
  (unknown From domain: 403; else a digest challenge).
- IPv6 carriers: an IP trunk's IPv6 addresses go to the dispatcher in brackets (Kamailio sends
  from its IPv6 socket); calls arriving over IPv6 go to FreeSWITCH's IPv6 profile. A
  registration trunk at an IPv6 registrar is added with `socket` and `contact_addr` set to the
  service IPv6 (`service_ipv6/0`; all: `service_ips/0`, from `QPBX_SERVICE_IPS`, behind NAT the public IPv4 address first), so it registers from it and the
  carrier sends its calls there. Registered over TLS, `contact_addr` is the TLS port with `;transport=tls`
  (IPv4: `service_ipv4/0`, in a cell the default edge's, `QPBX_EDGE_SERVICE_IPV4`); behind NAT (`behind_nat?/0`) a trunk's `own_address` takes its place.
- From an IP trunk's carrier: source address in the dispatcher.
- Else a phone: digest auth with the tenant domain as realm; the From user must be the
  authenticated user. REGISTER the same (To user).
- To FreeSWITCH it adds `X-QPBX-Source` (`device` or `trunk`), `X-QPBX-Tenant`,
  `X-QPBX-Auth-User` (devices) or `X-QPBX-Trunk` (trunk id). `X-QPBX-*` headers from outside
  are removed.

**Gotchas:**
- FreeSWITCH reaches phones with R-URI `user@tenant-domain` and `sip_route_uri=sip:<edge>:5060`
  (`fs_path` does not work: sofia resolves the domain first), and trunks by sending to
  `<edge>:5060` with `X-QPBX-Trunk-Edge`. `<edge>` is 127.0.0.1 on a single server; in a cell
  the phone's edge (from its registration report), or for trunks and unknown phones the default
  edge (`QPBX_EDGE_SIP`: the media server's own, else the first). Registration trunks register
  from the default edge only, so a carrier sees one registration.
- In a cell each edge holds only its own phones' registrations (no sharing: a call goes to the
  edge with the phone's connection); `registered_devices/0`, `check_sync/3` and
  `sync_device_families/0` ask every edge. Kamailio trusts FreeSWITCH by its cell address and
  port and the address the request arrived on; the firewall drops packets that claim a cell
  address on an interface it is not routed through.
- With more than one edge, Kamailio's DMQ (UDP 5070 on the inside address, KDMQ from the cell's
  edges only) replicates the `ipban`, `edgealert` and `failures` (failed logins) tables, so a ban
  or a password guess spread across edges counts on all; an edge that starts copies the others'
  tables (`dmq_init_sync`). The flood and rate counters (`counters`) stay on each edge: they
  change on every request.
  DMQ has no processes of its own (`num_workers` 0): Kamailio does not count them, and a setting
  changed with `cfg.seti` then crashes it.
- In-dialog requests from outside may only go to FreeSWITCH (anti-relay rule).
- Kamailio `$var(...)` cannot hold "no value": test htable entries and headers directly.
- `$shtinc` does not create a missing key: set it to 0 first.
- Registrations are written through to the table `kamailio.location` (usrloc `db_mode` 1; the
  one table Kamailio writes) and loaded at start, so a restart leaves every UDP phone reachable;
  TCP and TLS phones are left out (`db_clean_tcp`: their connection is gone) until they reconnect
  themselves.
- A REGISTER replaces the login's older contacts (`save("location", "0x04")`): one login
  is one device, and a stale contact would be forked to, holding a busy or redirect from the
  real device until the stale branch times out.
- `ipban` is loaded from the database at start only (`db_expires`); never `htable.reload` it
  at run time, the view lags Kamailio by up to 5 s.
- nftables does not filter loopback, so the lab check reads the block sets
  (`lab/done-when/phase2-protect.py`).
- Reloads are rate-limited by Kamailio (one per 5 s per module); failures are retried 5
  times, 5 s apart.
- How long phones may stay registered (`registration_min_seconds`, `registration_max_seconds` in the
  settings): Kamailio's own `registrar` settings, changed while it runs (`reload_settings/0`:
  `cfg.seti`, module `cfg_rpc`) and set again when it starts (`event_route[core:worker-one-init]`).
- Trunk host names are resolved at reload and every minute (the periodic reload); an address that does not
  resolve is skipped (the rest of the trunk still loads).
- Registration passwords leave the app only over the JSON-RPC socket (localhost; in a cell the
  cell's network, which must be private or WireGuard); they are in no database view.
- TLS: `/usr/local/sbin/qpbx-kamailio-tls` writes `tls.cfg` with one SNI profile per tenant
  certificate; it runs after every certificate change, then `tls.reload` (only when the
  certificates or profiles changed: each reload keeps the old OpenSSL contexts in shared memory). The key exchange
  groups (post-quantum X25519MLKEM768 first, classic after) come from Kamailio's own OpenSSL
  config, `/etc/kamailio/openssl.cnf` (`OPENSSL_CONF` in its unit; the TLS module has no option
  for them), from `qpbx_tls_groups`; it covers SIP over TLS both ways.
- Lab check: `lab/done-when/phase2-edge.py <vm-ip> <host-ip>`.

**Kamailio's memory:** shared memory is 256 MB on servers with 2 GB or more
(`qpbx_kamailio_shm_mb`): TLS keeps a context per tenant certificate in every process. The
health check (`Checks.kamailio`, `core.shmmem`) errors under 20% or 16 MB free; the server's
`qpbx-kamailio-guard` timer restarts Kamailio under 10 MB (OpenSSL's TLS stops working around a
known bug there); a crash is systemd's (`Restart=always`: Kamailio ends
as if all were well when one of its processes cannot start).


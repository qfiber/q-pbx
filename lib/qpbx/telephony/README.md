# Telephony (`QPBX.Telephony`)

**Purpose:** call control. FreeSWITCH asks for a dialplan (`mod_xml_curl`) on every new call;
the answer parks it under Elixir's control, and one process per call drives it over the
event socket.

**How a call runs:**
1. A phone or carrier sends INVITE to Kamailio, which tags it (`X-QPBX-Source`, `-Tenant`,
   `-Auth-User` or `-Trunk`) and forwards it to FreeSWITCH (127.0.0.1:5080; in a cell the media
   server with the fewest calls from that edge, on its cell address, `QPBX_FS_SIP` lists them).
2. FreeSWITCH POSTs to `/internal/freeswitch/dialplan` (web area; loopback or a media server's
   address (`media_server?/1`), and FreeSWITCH's password only; nginx refuses `/internal/`). `Dialplan.xml/1` answers: `qpbx_call=true`,
   `continue_on_fail=true`, `hangup_after_bridge=false`, `sched_hangup +30 NORMAL_TEMPORARY_FAILURE`,
   park. The hangup is for a call no process takes: the call process cancels it
   (`Call.take/1`, `sched_cancel`; again after a blind transfer). Not `park_timeout`: the park
   loop checks it between steps (event lock) and ended menus and IVRs at 30 s.
   If the app does not answer within 3 s, FreeSWITCH's static dialplan answers 503 (a carrier
   fails over to the number's backup), except a phone's emergency call: it bridges the global
   variable `qpbx_em_<tenant id>_<number>`, the dial string of `Router.emergency_dial/3` (set
   quoted: unquoted, a second `=` is `global_setvar`'s "only if it equals"). `EmergencyFallback` (on the leader,
   started before the event sockets) sets them on each media server when its socket connects and
   a second after a change to emergency routes, trunks, numbers, number rules or companies, only
   those that changed (a removed one unset). Without the app: the company's first number shown,
   no admission, no call-back; a FreeSWITCH restarted while the app is down has none (503).
3. `ESL.Connection` (one inbound event socket per media server, port 8021; see Media servers)
   gets `CHANNEL_PARK`; `Calls.dispatch/1` starts a `Call` (DynamicSupervisor, `Registry` by
   channel UUID).
4. `Call` asks `Router.plan/2` for an action tree and walks it: `bridge` through `sendmsg`,
   then the busy / no answer / failed branch from the bridge's `originate_disposition`. A
   carrier failure (503, timeout, out of order) moves to the next trunk; busy and no answer are
   final. Answered: when the bridge ends the call ends.

`freeswitch_version/0`: FreeSWITCH's version over the event socket (the first media server), nil
when it does not answer (the platform's Server health page).

**Media servers (`Media`, `Media.Sftp`, `MediaServer`; cells step 5):** the app drives every
media server in `config :qpbx, QPBX.Telephony.Media, hosts:` (`QPBX_MEDIA_HOSTS`; one server:
`127.0.0.1`) with one `ESL.Connection` each (registered by host in `ESL.Hosts`). Each event
carries `QPBX-Media-Host`, and each channel is registered to its server's connection
(`ESL.Channels`, gone at hangup or when the connection drops), so `Connection.api/2`,
`bgapi/2`, `execute/5` and `hangup/2` take a channel UUID (or a host) and reach the right
server; the call's state keeps its server (`call.media`). A call the app starts (click-to-call,
a fax sent) goes to `Media.pick/0`: the connected, undrained server with the fewest channels.
Files: the app's own server (`127.0.0.1`, or `local:`, `QPBX_MEDIA_LOCAL`) shares the media
folder and CDR spool on disk. For another one, a command that names a file of the media folder
first copies it there over SFTP (`Media.push_refs/2`, once while unchanged; copies of files
the app has since deleted go when a call there ends), and a file FreeSWITCH wrote (recording,
voicemail, greeting, received fax) is brought back before the app reads it (`Media.pull/2`,
then deleted there). SFTP is one connection per server (`Media.Sftp`, OTP's client, account
`qpbx-files`, key and known hosts in `/etc/qpbx/fwd-ssh`). The table `media_servers` follows
the configuration at start-up (`Media.sync/0`) and is Kamailio's dispatcher set 0 (call load,
algorithm 10); `drain_media/3` (Platform > Server health, or `QPBX.Release.media_drain/2` by
`qpbx rpc`) disables a server there and in `pick/0`: its calls go on, new ones go elsewhere;
audited (`media_server.drain`, `media_server.back`), and the last server taking calls is refused
(`{:error, :last_active}`). `media_servers/0` lists them (drained, connected, channels in use). Emits `ConfigChanged` kind `media_servers` (the edges reload the
dispatcher). When a media server's event socket drops, its channels stay with it: back within
30 s, the ones FreeSWITCH still has (`show channels`) go on and the others end; down longer,
all end. An ended one's call process gets a `CHANNEL_HANGUP_COMPLETE` (cause
`NETWORK_OUT_OF_ORDER`) as if from FreeSWITCH, so the live calls and call events stay true.

**SIP traces (troubleshooting):** Kamailio's `siptrace` mirrors every SIP message it receives
or sends as HEP3 (its protocol byte: 17 UDP, 6 TCP, 22 TLS) to `Trace.Collector` (UDP, 127.0.0.1:`QPBX_HEP_PORT`, default 9060, in a cell every address (`QPBX_LISTEN_IP`) for
the edges, the firewall admitting the cell's servers; started
with the event socket). It keeps call and registration messages (`INVITE` dialogs, `REGISTER`;
not `OPTIONS`, `SUBSCRIBE`, `NOTIFY`), attributes each Call-ID to a tenant (Q-PBX's
`X-QPBX-Tenant` header, which the router also puts on the legs FreeSWITCH places and Kamailio
removes before anything leaves; a tenant's SIP domain; or `claim/2` by the call process, for
calls from shared trunks), drops Call-IDs no tenant takes within 30 seconds, caps what waits,
removes digest secrets, SDP SRTP keys (`inline:`) and `X-QPBX-*` headers (`Trace.Sip.redact/1`) and writes in batches
(table `sip_messages`). Call records gain the leg's `sip_call_id` and `facts` (FreeSWITCH's
`rtp_audio_*` counters, codecs, the SDP's announced address against `remote_media_ip`, how the
SIP side ended). `call_trace/2` (`Traces`): the legs, their messages, the ladder (lanes: the
outside parties, Q-PBX, and FreeSWITCH for platform admins; the tenant view leaves out
Q-PBX-to-FreeSWITCH messages and masks internal addresses; `QPBX_SERVICE_IPS` tells Q-PBX's own
addresses) and `path`; `leg_audio/1`; `call_trace_text/2` (with the reader's product name), `call_trace_pcap/1`. `Trace.Prune` (Oban,
hourly) keeps the plan's `sip_trace_days` (7 when not set).

**A call's path (#21, `Call.Trail`, table `call_paths`):** the steps a call took, in order, stored
as one row when its process ends (an error is logged, the call is not held up) and read in
`call_trace/2` as `path`; `QPBX.Web.CallPathParts` words them. Routing plans every branch at once,
so a step is left on the action it leads to (`Trail.via/2`: the number, an incoming rule, a time
condition's branch, a ring group, a forward) and counts only when `Steps.run/2` runs that action;
the call process adds what it alone knows (the key pressed, who was rung and how that ended,
transfers, parking, voicemail, recording). A new kind of step: list it in `Call.Trail`, word it in
`CallPathParts`. Names are kept as they were. At most 200 steps; past that the newest replaces the
last. No path for calls before this, or whose process was not there at the end (an app restart).

**Fax (receiving):** a destination `fax_box` routes to `%{op: :fax}` (the box must exist and the
plan include `fax`, else `FACILITY_NOT_SUBSCRIBED`). `Call.FaxCall`: answer, the trunk's fax settings
(`fax_mode` t38: T.38 asked for; t38_passthrough: followed when the sender switches; g711: never;
`ecm`), `fax_ident` set to the number dialled, `rxfax` into the temporary folder; when it completes, or the caller hangs up,
the `fax_*` variables and the file go to `QPBX.Fax.received/1` once, and the call ends. Media
runs on a timer (`rtp-timer-name=soft` on the SIP profile): without it FreeSWITCH reads audio only
when a packet arrives, and a fax, a prompt or a digit timer waits for the far end to speak first.

**Extension call types:** `Router.ring_extension` looks at the extension's `call_type` first:
`fax` routes to its fax box like a `fax_box` destination (forwarding, DND and phones play no
part); `mixed` returns `%{op: :fax_detect, fax, otherwise}` (`otherwise` the usual ringing).
The call process (`Call.FaxCall.detect/1`) answers, sets `transfer_ringback`, starts
`spandsp_start_fax_detect set qpbx_fax_tone=true 10` and plays 6 seconds of ringing; when the
playback completes it stops detection and reads `qpbx_fax_tone` (`tone_heard?/1`): the fax, or
the usual steps (the caller keeps hearing ringing). No fax box, a deleted one or no fax in the
plan: audio. Ring groups ring members' phones directly, whatever their call type.

**Mobile wake-up** (`PushWake`, as the FreePBX Meow Push module): `Router.ring_devices` marks
the dial of a `push_wake` extension (`push: %{ext_id, number}`); the call process
(`PushWake.prepare/2`, when `QPBX.Notify.push_ready?/1`) sends the wake-up in the background
(call token `qpbx-<call uuid>`; at most 6 a minute per extension, an ETS table the `PushWake`
process owns), `ring_ready` when the tenant's `ringback` is on, and puts
`sip_h_X-Meow-Push=<token>` in the dial's globals. The dial goes at once. Its result
(`dialled/2`, by the originate disposition, not by ringing: `ring_ready` rings the caller's own
channel) says whether it reached a phone (not: 480 no contact, 477 a sleeping app's old
connection gone, which FreeSWITCH reports as `NORMAL_UNSPECIFIED`, timeouts); one that did not waits in the call process for
`registration_seen/3` (registry `PushWaiters`, `{tenant_id, extension_id}`; Edge calls it on
every REGISTER, renewals too, with the device's login) up to `wait_seconds` from the wake-up, then
dials once more. A desk phone's registration does not count (kind desk phone, with a MAC and no push
address; without a MAC it may be an app, since the form and the imports name any device so).

**A woken app joining (`PushJoin`, #124):** when the extension's desk phone already rings, the app
that registers gets a leg of its own (`originate ... &park()`, its result by `qpbx_push_leg` from
`Calls`), unless a leg of the call already rings it (`show channels`, `originating_leg_uuid`; one without an
answer yet went to the app's old connection and is ended), once per dial.
Answered: `uuid_answer` on the caller, then `uuid_bridge <caller> <leg>`, which ends the dial. The
caller must be the answered side, or the bridge's events name the app's channel. From then on the
call's state has `joined`: the dial's own end is ignored, the conversation's is CHANNEL_UNBRIDGE,
and a changed `transfer_history` there is a transfer. The ring time
running out, a transfer, or another phone answering ends the app's leg (`uuid_kill`); the other phones
declining does not.

**IPv6 phones:** FreeSWITCH has one SIP profile per address family the server has: `qpbx`
(127.0.0.1:5080, media on the service IPv4) and `qpbx6` (127.0.0.1:5082, media on the service
IPv6), because it offers one media address per call and picks IPv6 by itself only for ICE.
Kamailio sends calls that arrive over IPv6 to 5082. `device_contact/5` (`DeviceFamilies`, an ETS
table fed by Edge's registration reports and its startup sync) remembers the logins registered
over IPv6, those over TLS and the edge each is on; `Router.device_legs/2` dials the IPv6 ones
through `qpbx6`, every other one through `qpbx`, offers SRTP to the TLS ones
(`rtp_secure_media_outbound=optional`), and routes each leg through its phone's edge
(`sip_route_uri`; the default edge, `QPBX_EDGE_SIP`, when not known). In a cell both profiles
listen on the media server's cell address and take SIP from the cell's edges only.
Every device leg sets `sip_invite_domain` to the tenant's SIP domain: the phone sees the caller
as `sip:<number>@<domain>`, not FreeSWITCH's loopback address. A carrier leg sets it to the
domain a registration trunk registers in (`Trunk.domain/1`: its own, or its first address), else to the service
address in the trunk's family (`QPBX.Telephony.Service`'s `ips`, from `QPBX_SERVICE_IPS`; none
set: FreeSWITCH's own). A registration trunk with `from_account` gets the account at that domain as From (`sip_invite_from_uri`)
and the number in P-Asserted-Identity; one with `srtp`, `rtp_secure_media=mandatory`. A carrier's leg (`Router.Helpers.carrier_leg/3`) names the carrier in
the request line and To (its first address with the port when not 5060, or a registration
trunk's registrar) and reaches Kamailio through `sip_route_uri`; Kamailio picks the address and
fails over as before. An IPv6 carrier differs: FreeSWITCH can send neither an IPv6 request line
from its IPv4 socket nor an IPv6 `sip_invite_domain`, so it dials Kamailio at
its default edge (127.0.0.1:5060 on a single server) with `sip_invite_from_uri` and `sip_invite_to_uri` given whole, and Kamailio
(`route[CARRIER_RURI]`) writes the address it picked into the request line, on failover too. A
dial string's variables keep the brackets of a `<sip:user@[IPv6]>` URI; any other value still
goes through `fs_text/1`.
`refresh_device_legs/1` leaves a carrier's leg (it has `X-QPBX-Trunk-Edge`) as planned.
Every dial rebuilds its device legs from the phones' state then (`Router.refresh_device_legs/1`):
a mobile app woken after the call was planned registers in between. Edge's report updates the
table before it tells a waiting call the phone registered.
Carriers whose addresses are IPv6 (`QPBX.Core.Trunk.ipv6?/1`) are dialled through `qpbx6`
too; the others through `qpbx`.
Cancels (`timeout`, `caller_gone`, `answered_elsewhere`) only when the wake-up woke something (or its
answer has not come yet). A ring group's step with members whose app wakes by push wakes them all
and waits until one registers (or the wait's end), then dials once; an app that registers later does
not join it.

**Fax (sending):** `send_fax(fax_id)` queues `FaxSend` (Oban queue `fax`, one try per job; the
queue runs on the cell's leader only, `LeaderQueue`, which asks Oban until it runs, and a try cut off with its leader runs once
more there through Oban's Lifeline, after 30 minutes):
`QPBX.Fax.prepare/1` makes the TIFF, `FaxDial` routes the number like a call
(`Router.outbound`: dial rules, the route, its trunks; each dial carries `trunk_id`), admits it
(`Admission.admit_outbound`, left after), and per carrier `originate`s `&txfax(tiff)` with
`origination_uuid` registered in `QPBX.Telephony.Registry` to follow its events, the box's
number as `fax_ident`, the trunk's fax settings (`QPBX.Telephony.FaxVars`, shared with
received faxes); a carrier failure moves to the next trunk,
busy and no answer end the try, 20 minutes at most. Billed seconds go to `Usage`. The result
goes to `QPBX.Fax.outcome/2`; `{:retry, s}` schedules the next job. No call record (CDR) is
written for a sent fax; the fax log is its record.

**Hints (`Diagnosis`, pure):** `call_hints/1` turns a trace into `%{level, key, party, args}`
(problem, warning, info): one-way audio, no audio at all, behind NAT (corrected), poor audio
(loss from `rtp_audio_in_flaw_total`, MOS), no ACK (`RECOVERY_ON_TIMER_EXPIRE` on an answered leg: the 32-second
drop), media timeout, refusals by an outside party by SIP code (a carrier's refusal that the
next trunk recovered is a warning; Q-PBX's own 401/407 challenge is not a refusal), a party
that never answered (a phone: `phone_no_response`, with the address it registered from, which is
stale after the office's internet address changed), a password never sent or wrong, a dial
rule. Keys, not sentences: the
portal words them. `device_registrations/2` (by login; messages carry their `from_user`):
attempts newest first (`registered`, `unregistered`, `wrong_password`, `unknown_device`,
`forbidden`, `rate_limited`, `{refused, code, reason}`, `no_answer`; Q-PBX's first challenge
folded in) and the state (`registered` until, `expired` when not renewed, `failing`,
`unregistered`, `unknown`). Call records filter `problems` ("1"): a leg failed, ended by a
media timeout or an unconfirmed answer, or answered without any audio.

**Routing (`Router`, no side effects (it reads the cache and the clock); carrier calls in `Router.Carrier`, extensions and their features in
`Router.Extensions`, calls leaving the company (outside-line prefix, emergency numbers, dial
rules, a route's trunks) in `Router.Outbound`, shared lookups and dial-string pieces in `Router.Helpers`, all reached
through `Router`):** phone to extension (all its devices, through Kamailio with
`sip_route_uri`, offered the caller's codec first and then all of ours, `media_mix_inbound_outbound_codecs`); extension features: forward always, do not disturb (busy), call waiting off
(busy while on a call, one it answered or placed: `Calls.in_use/0`), forward on busy, forward on no answer (after `no_answer_seconds`),
follow-me (its numbers ring after the devices); forwarding loops stop after 5 hops. Phone to a
special number (the rule's `special_numbers`, after the tenant's own extensions and groups):
as dialled, class `local`, through the tenant's route for any number (no prefixes). Phone to
an outside number: the tenant's number rule to E.164, the tenant's own numbers stay inside,
else the first matching outbound route, its trunks in order with `X-QPBX-Trunk-Edge` and only
the trunk's codecs (`absolute_codec_string`) (Kamailio
fails over across a trunk's addresses), the number rewritten for the carrier, caller ID per
trunk (the extension's outside caller ID or the tenant's first number; `own_number` trunks
their own; the name is the number), each trunk rung for the company's `outside_ring_seconds`
(an emergency call 60). Dial rules (`Router.allowed/2`, `QPBX.Core.DialRules`) are
decided for the extension placing the call (`ctx.by`): the phone dialling, or the extension
whose forwarding or follow-me sends a call out; calls the tenant's routing sends out (a ring
group, a number's destination, an IVR, a carrier call transferred) follow the rules for
everyone. A blocked dial is refused with `OUTGOING_CALL_BARRED` after `ivr-not_have_permission`
as early media, the call record's `note` is `dial rule: <name or pattern>` (names pass
through `Router.Helpers.fs_text/1`: nothing that FreeSWITCH could expand; `switch.conf` also
sets `api-expansion` off) and the audit log
has `call.blocked`; a blocked forward is not taken (the call goes on as without it, to
voicemail), a blocked follow-me or ring-group number is left out. A forward that cannot be
taken (blocked, a wrong target, too many hops) goes to voicemail. A message played before a
call ends (`say/2`, `say_unanswered/3`) starts with `sched_hangup +20`: `sleep` and `playback`
are paced by the caller's audio, so a phone that sends none would otherwise hold the call. "Try a number":
`explain_dial/3` (`DialCheck`) answers with the same functions on the same snapshot.
A dial rule with PINs (#88): `Router.allowed/2` answers `{:pin, rule}`; when the phone
placing the call can type it (`asks_pin`: not a forward, follow-me or a company destination,
which such a rule refuses), the router plans `%{op: :dial_pin, rule, then}` and `DialPinFlow`
answers, asks once, and on one of the rule's PINs runs `then` (audit `dial_rule.pin_used`
naming whose, `pin_of`), else refuses it as the rule's block (`call.blocked`). A rule's time
condition is read at the call's time. "Try a number" says when a PIN is needed (`pin`).
shortcut: a call placed without a phone (click-to-call, Reach) is refused by a PIN rule; let
the portal ask for the PIN when someone needs it.

The outside-line prefix (#87, the company's call settings): `Router.without_prefix/2` takes it off
a number a phone dials (or a phone transferring a carrier call) before anything else sees it;
after it only an outside number is planned (9102 is not extension 102), and an emergency number
is reached with and without it. With `outside_prefix_only`, an outside number without it is
refused (`UNALLOCATED_NUMBER`; inside numbers and speed dials as before). The call's record, events
and lamps carry the number without it. "Try a number" answers `needs_prefix` for such a number.
Incoming call rules: `Router.plan_did` asks `QPBX.Core.inbound_decision/3` before the number's
destination. The caller is `:private` when the carrier withheld it (`Caller-Privacy-Hide-Number`,
from Privacy: id), sent none, or sent something that is not a number ("anonymous"); else its
E.164. Block: `%{op: :note}` (the call record's `note` `incoming rule: <name, pattern or
match>`) then `CALL_REJECTED` (SIP 603), no message; send: the note, then the rule's
destination. "Try a caller": `explain_inbound/3` (`InboundCheck`), the same decision.
Emergency numbers (`Router.emergency_route/3`): those of the company's country (its number
rule's calling code), through their platform trunk, showing the extension's outside number or
else the company's first; a carrier that allows only its own number gets the company's first and,
refused, the call again at once with its own. For an hour after it (`emergency_callback_minutes`), a call from outside to the
number it showed rings the extension that made it first, past its do not disturb, forwarding and
call waiting, then the number's own route (`EmergencyCallbacks`, table `emergency_callbacks`;
step `emergency_callback` on the call's path); while the app is down, see step 2. The caller's
location (#61): through a trunk set to `with_call`, before each try `Call.EmergencyLocation`
sets `sip_multipart` on the caller's channel to a PIDF-LO (`PidfLo`: the location
`Core.login_location/2` gives, civic and point each in a `<dm:device>`, method `Wiremap` for
an office network else `Manual`, the entity the call-back number) with its `Content-ID`, and
adds `Geolocation: <cid:...>` and `Geolocation-Routing: yes` to the leg; FreeSWITCH copies the
part to the carrier's leg and sends a multipart INVITE. Any other trunk, or a caller with no
known location: `sip_multipart` unset (not even a multipart the phone sent). Not on the calls
FreeSWITCH places while the app is down. FreeSWITCH's per-part `Content-Length` also counts the
`Content-ID` line (MIME parts are split by their boundaries). Carrier to a
number: the DID in any form (E.164, without +, national), backup numbers as their main
number, a tenant's own trunk only for its numbers; destination extension or an outside number
(shown with the called number); the caller shown nationally.

**Call settings (#71):** `Cache.settings/1` (a tenant id or its snapshot) gives the company's
`QPBX.Core.CallSettings`; the flows take them as an argument. Every time or try a company may want
to change is there, not in an attribute.

**Cache (`Cache`, ETS):** each tenant's snapshot (`QPBX.Core.telephony_tenant/1`), the
platform's and the DID index, loaded on first use and all dropped on `ConfigChanged`,
`SipCredentialsChanged` or `TenantsChanged`. A tenant's extensions and the DID index are keyed
entries, never part of a value handed out: the snapshot's `extensions` is a handle, and
`Cache.extension(t, :id | :number | :login, key)`, `Cache.logins/1` and `Cache.did(dids, :number
| :id, key)` copy only the entry they find (a snapshot taken before a change still works: the
entries load again). Keys carry a generation that each change moves on, so a load under way during
a change leaves nothing that is found later. Never read it inside `Scope.run/2`: it would load under
that tenant's restrictions. They also take plain lists and maps, which the router's tests build. A
tenant with 20,000 extensions: the cache about 90 MB, the app 125 MB more
(`lab/done-when/large-tenant.py`; before, every lookup copied the whole tenant and the CDR
importer alone passed 1 GB).

**Exported schemas** (for the API's records and documents): `Cdr`, `Fraud.Settings`,
`Fraud.Block`, `Voicemail.Mailbox`, `Voicemail.Message`, `Voicemail.Greeting`.

**Call control runs once per cell:** `control_children/0` (the event sockets, SFTP, the media
servers' table, the CDR import, the fax queue) runs under `QPBX.Core.Leader` on one app server;
the others answer FreeSWITCH's dialplan requests too (it asks each app server in turn, 3 s each),
and the functions below that read live state (`connected?/0`, `freeswitch_version/0`,
`active_calls/0`, `media_servers/0`, live calls, click-to-call, hang-up, transfer, parked calls,
`lift_fraud_block/2`, `registration_seen/2`, `device_contact/5`) run on the leader. When the
leader stops, calls in progress keep their audio, but their call processes are gone: a call
waiting in an IVR or a queue, or one transferred later, is not handled any more (shortcut: no
hand-over of live calls; when a cell's leader must change during busy hours). Ring groups'
round-robin turns start over on the new leader.

**Moving a company** (`AtWork`, for `QPBX.Moves`): `at_work(tenant_id)`, how many of its calls and faxes go on, emergency calls aside; `end_calls/1`; `remove_moved_tenant/1` removes the old cell's copy, files included, and `tenant_files/1` names them; `take_up_faxes/1` queues in the new cell
what is still to be sent. Reach calls, wake-ups and callbacks of a paused company are not placed, its faxes wait (`Core.moving_tenants/0`).

**Public API:** `dialplan_xml/1`, `connected?/0`, `active_calls/0`, `curl_password/0`;
`fraud_settings/0`, `change_fraud_settings/2`, `update_fraud_settings/2`, `list_fraud_blocks/0`,
`lift_fraud_block/2`; call records for tenant admins: `search_cdrs/4` (filters `from`, `to`,
`number`, `direction`, `disposition`, `leg`, `extension` (one extension's calls: its own a-legs
and the legs that rang it, one row per call); `limit`, `offset`, `before: {started_at, id}`
(keyset paging, newest first by time then id)), `stream_cdrs/4` (all matches,
oldest first, inside a transaction), `usage_daily/2`, `usage_by_tenant/2` (every company, or a reseller's own; one month), `outbound_seconds/3` (companies' outside talk time per class from the records' legs to carriers, `destination_class`, for billing), `cdr_directions/0`; voicemail for tenant admins (scope first): `mailbox/2`, `change_mailbox/2`,
`save_mailbox/4`, `delete_mailbox/3` (rows and files; call it before deleting the extension),
`list_voicemails/2` (`{message, extension_id}`), `voicemail_audio/3`, `save_voicemail/4`,
`delete_voicemail/4` (a last `ext_id` limits each to one extension's mailbox: a tenant user's own), `greetings/2`, `greeting_kinds/0`, `put_greeting/5` (MP3 or WAV by
content, up to the platform's `audio_upload_mb`, 5 MB), `delete_greeting/4`; `voicemail_counts/1` (`%{extension_id => {new,
saved}}`, for the voicemail lights); the prompt library (`Prompts`, `Prompt`):
`delete_tenant/2` (`TenantRemoval`: the tenant's stored files, prompts, voicemail messages and
greetings, recordings and faxes, collected first, the tenant deleted through Core, then the
files; `{:ok, tenant, %{files: removed}}`; a plain hold-music copy in the temp folder stays until
a reboot); `list_prompts/1`, `upload_prompt/4` (WAV or MP3 as uploaded, the same size, encrypted, names
unique per tenant), `delete_prompt/3`, `prompt_audio/2`, `system_prompts/0` (a curated list of
the installed prompts, by the English one's path; the full set also holds joke prompts, so only
these are offered), `system_prompt?/1`, `system_prompt_file/2` (its file in the company's
language);
`child_spec/1` (started by the application; the event socket only with `config :qpbx,
QPBX.Telephony, esl: true`, i.e. production, except a directory).

**Echo test, transfers, redirects:** `*43` (from a phone) bridges to a FreeSWITCH loopback
channel (`loopback/qpbx-echo-<language>/public/XML`); `Dialplan` serves that destination only to loopback
channels: answer, a voice saying what it is, a beep, then echo. A blind transfer (REFER) moves the
caller's channel back into the dialplan: the call process sees FreeSWITCH's
`transfer_history` grow on the finished bridge and the next `CHANNEL_PARK` carries the new
destination, which `Router.transfer/3` routes with the same caller (a carrier call stays in
its number's tenant). Attended transfers (REFER with Replaces) are done by FreeSWITCH
itself. A 302 from a phone is followed (`sip_redirect_contact_user_0`), up to 3 times; a dial
that rang a carrier (any `X-QPBX-Trunk-Edge` leg) ignores it and takes its failure branch.

**Call admission (`Admission`, 2-6):** an emergency call passes every concurrent cap; a reseller's
`max_concurrent_calls` counts over all its companies (the snapshot's `reseller`), in a cell of a directory up to the cell's share of it
(`put_call_shares/1` keeps the shares in memory, `reseller_calls/1` counts, `reseller_refused?/1` tells that one was refused, or a Reach call held back, for it, all on the leader; before the first, the share in the database;
the refusal's detail is then `cell_share`); a suspended company (the snapshot's `suspended`, R-1b)
has every call refused when it starts (from its phones `OUTGOING_CALL_BARRED`, to its numbers
`UNALLOCATED_NUMBER`) and at every carrier bridge, except emergency calls. When a call starts, the tenant's total and inbound
concurrent caps and the calling extension's own cap; before every bridge to a carrier (each
trunk dial carries `trunk_call: %{e164, class, emergency}`): emergency numbers pass (audited
`call.emergency`; once per call, the first carrier tried, the event `call.emergency` with the
phone's location (`Core.login_location/2`) and call-back number (the location's, else the number
shown), and the call is made
private, `Call.Emergency`: nobody hangs it up or transfers it, `{:error, :emergency_call}`, listens to it,
or records it unless the platform's `record_emergency_calls` says so; the service calling back and the
extension's other calls the same); otherwise the destination class must be in the plan's
`allowed_destination_classes` (an empty list allows none; the classes are the platform's list,
`Core.list_destination_classes/0`), no fraud block for a class marked `risky`, the
outbound concurrent cap, the class's minutes per hour, day and month, the total outbound
minutes per day and month. Admitted calls get `execute_on_answer='sched_hangup +N'` on
their carrier legs with the seconds the tightest cap has left; a phone rung with an outside number (ring
group, follow-me) that answers uses no minutes and frees the outbound slot (`Call.Limits.start_talking/2`). When admission refuses the outside numbers of a
group, follow-me or forward, the action's `refused` runs instead (the phones alone, else the next step). Refusals (`OUTGOING_CALL_BARRED`, 403; a full cap
`NORMAL_CIRCUIT_CONGESTION`, 503, which reaches phones as 500 through Kamailio) are audited
(`call.refused`) and announced (`LimitReached`). Concurrency is counted from live call
processes (`Registry` `QPBX.Telephony.Active`); calls that go on through a restart of the app are not counted afterwards (known limit). One admission per destination number, so
carrier failover does not count twice.

**Usage (`Usage`, for the minute caps; billing uses the call records):** outbound talk time per tenant, class and hour (`call_usage`), recorded
when a carrier call's bridge ends; day and month in the tenant's time zone.

**Velocity (`Fraud`):** attempts to `risky` classes per tenant in memory: more than
`international_spike_calls` in `spike_minutes` (10), or one in the tenant's quiet hours, raises
`FraudAlert` (audited, once per hour per rule) and, as the settings say, blocks the tenant's
calls to those classes for `block_hours` (`fraud_blocks`). Lifting a block also
clears the attempts that caused it. Settings and blocks: Platform > Fraud protection.

**Destinations (`Destinations`):** `route/5` sends a call to a `QPBX.Core.Destination`
(extension: rung with its forwarding and voicemail; voicemail: its mailbox; external: out
showing the called number; hangup: refused normally); numbers (DIDs) and calls to the
tenant's own numbers go through it; `ring_group` goes to `RingGroups`; `conference` (and a
phone dialling a room's number) becomes `%{op: :conference, room: room}`; `queue` (and a phone
dialling its number) `%{op: :queue, queue: q, caller: caller, overflow: <action>}`
(`Destinations.queue/4`). A short number's target: `Router.dialable/2`.

**Paging and intercom (`Paging`, #39):** a paging group's number, or feature code `page` (`*48`)
and an extension, becomes `%{op: :page, legs: dial_strings}`: the caller is answered and joins
`page-<call id>@page`, a conference of its own that calls every desk phone (`conference_set_auto_outcall`,
`outcall_flags=mute`, 10 s), and hears a beep when it may speak; it ends with the caller. Nothing
follows it, so the call process has no further step. The phones' legs carry the caller's
`originating_leg_uuid`, which makes them legs of the page in the call records. `intercom` (`*47`) and
an extension is a plain `:dial` to its devices without forwarding or voicemail. Both send
`Call-Info: <sip:domain>;answer-after=0`, on which the phone answers by itself. Busy
(`USER_BUSY`) when nobody is left to call: do not disturb, on a call, the caller itself, no desk
phone. `Features` only returns `{:intercom | :page, number}`; the router, which knows the
caller, plans it. The `page` conference profile is in the `freeswitch` role.

**Call queues (`Queues`, `QueueFlow`, #34):** `Queues` is one process on the cell's leader
(`control_children/0`) holding every queue's waiting callers (first come, first served) and
every agent's state (offered, on a queue call, resting until, unreachable until, free since,
answered calls today per queue). It offers a caller to the free agents its strategy picks
(`{:queue_offer, ext_ids}` to the call process): free means available (the snapshot's
`agents_out` has the paused and logged-out ones, `QPBX.Core.Agents`), not offered, not in
`Calls.in_use/0` (a call it answered or placed), not on do not disturb, not resting
(`wrapup_seconds` after a queue call) and not unreachable (an offer whose dial failed keeps it
out 30 s). An offer not answered sends the agent to the back (free since now) and the caller
waits 3 s for the next. Ticks every second; monitors the callers. Its state is lost when it
restarts; the call processes monitor it and join again (`fewest_calls` counts start over:
shortcut noted in the module). `queue_live/2` (tenant scope) is a
queue now for the wallboard (#36): callers waiting in order, the longest wait, its agents each with
a `state` (`queue_agent_states/0`) by the same rule that decides the offers (`agent_state/3`).
`call_report/2` (tenant scope, `CallReports`, #21): the calls with the outside over a range of days:
totals, by day, hour, number, extension and ring group (ring groups from `call_paths`, the rest from
`cdrs`). A carrier's call is one whose a-leg has a trunk (one forwarded out again has direction
`outbound`); it was answered when a phone's leg was, or it reached a conference room or fax box: the
a-leg itself is answered by a menu or voicemail too. Days from `ReportRange`, as the queue reports.
`queue_report/2` (tenant scope, `QueueReports`, #37): the queues' and agents' figures over a range
of days, from `queue_calls`, the agents' legs in `cdrs` (talk time) and Core's pauses.
`QueueFlow` is the caller's side in the call process (state
`queue`): answered first, then the queue joined (an offer's `uuid_break all` would drop the
queued `answer`), the hold music or ringing as `playback`, started again when it ends
(`endless_playback` starts its file again after a `uuid_break`, and when it runs nested the
commands sent meanwhile wait behind it), an offer rung with the music as ringback for
`ring_seconds`, the result back to `Queues` (`answered/2`, `missed/2`). An answered offer ends
the call with the conversation. With the queue's `announce_seconds` (#38) the caller hears their
place and estimated wait (`Queues.standing/1`: position x (average call + rest) / agents working;
the average is kept in `Queues`, so there is no estimate until a call has ended) 2 s after joining
and then every so often: `uuid_break`, the sentence, the music from its start. While a phone rings
it is put off (`due`) until that offer fails; an offer that comes during the sentence waits for
its end (`held`). `ivr-you_are_number_one.wav` is a joke recording: not used.
`max_wait_seconds` leads to the overflow action. Each wait is a
`queue_calls` row (`QueueCall`: the agents who were rung and did not answer in `missed`, the rest
after an answered call, joined, left, `outcome` answered, abandoned or overflow, the
agent) and `QueueEvent`s.

**Queue callback (`CallbackFlow`, `Callbacks`, `Callbacks.Scheduler`, `Callbacks.Turn`, #53):** with
the queue's `callback_enabled`, a caller waiting longer than `callback_after_seconds` is told the
key (`CallbackFlow.open/1`, then with every announcement); pressed (a `DTMF` event: FreeSWITCH
sends one as an application reads the key), the music stops, `Queues.choosing/2` keeps the place but
takes no agent, and the number is read back or typed, then confirmed with 1. Taken only when the
company could call it itself (`Placed.callable?/2`: not an emergency number, dial rules, plan,
route); an extension's own calls are called back there. The row of the wait becomes the callback
(`QueueCall`, outcome `callback_requested`, `callback_status` `waiting`); a second one to the same
number in the same queue is not added. Every second the scheduler (leader only) gives each due one
without a process a `Turn`: it joins the queue with the time the caller first joined, so the place
is theirs, also after a restart; offered one agent (also in a ring-all queue), it places the call
with that agent kept busy; answered, the new call (`call.reach.callback`, source `:reach`) takes
over place and agent (`Queues.take/4`), says why it calls and rings them. From there it is a caller
like any other: hanging up or the longest wait ends the callback as failed. Not answered: the agent
is free at once, and it is due again after `callback_retry_minutes`, up to `callback_tries`; given
up `callback_max_hours` after it was asked for. No free line is not a try. `queue_live/2` lists them
(`callbacks`), `queue_report/2` counts them. A voicemail that answers counts as the caller.

**Conference rooms (`ConferenceFlow`, #32):** the call process's steps for one caller, like
`VoicemailFlow`: a room with a PIN asks for it (`conference/conf-enter_conf_pin.wav`, three
tries, then `conf-bad-pin` and goodbye); the moderator PIN joins with `+flags{moderator}`, the
participants' PIN (or nothing, when the room has only a moderator PIN) as a participant, with
`+flags{wait-mod}` when the room waits for its moderator. A room without PINs joins at once.
Every room is `qpbx-<room id>@qpbx` (`name/1`; `@qpbx-ar` when callers hear Arabic); the profiles are a static
`conference.conf` from Ansible (tones on join and leave, "you are the only person", 0 mutes,
and while waiting for the moderator "the conference will start shortly" every 10 s).
Leaving the room ends the call. The prompts come in `qpbx-sounds` (its `conference` folder).
Digits with a prompt: `Answer.collect/4` (voicemail and rooms). A phone's call takes its
extension's number and name as its own caller ID before joining (`set_profile_var`): a room
names its members by it, and a phone's would be its device login.

**Rooms in progress (`Rooms`, #33):** a duplicate-key `Registry` of the calls in each room with
the media server it runs on (it empties itself as calls end). Joining takes a lock (`:global`,
this node) so two first callers cannot start one room on two servers; a caller whose call landed
on another server is bridged there (`{sip_h_X-QPBX-Conference=<room>;<role>}sofia/qpbx/conference@<host>:5080`),
and that server's dialplan answer joins the leg to the room directly (`Dialplan`, with
`qpbx_room_leg=true`, which the CDR importer skips: the call's record is the first server's). In a
cell FreeSWITCH takes SIP from the other media servers for this (`sofia.conf`). `live/1`: the
room as FreeSWITCH has it (`conference <name> json_list`: members with moderator, muted,
talking, seconds; locked; recording). `act/3`: `mute`, `unmute`, `kick` a member; `lock`,
`unlock`; `record` (`conference <name> recording start`, MP3 in the private temporary folder,
named `conf-<room>-<start>.mp3`), `stop_recording`. FreeSWITCH's `conference::maintenance` events
(the event socket subscribes to them; `Calls.dispatch/1` sends them here, not to a member's call)
become `ConferenceEvent`; its `stop-recording` (stopped, or the room ended) stores the file
through `Recordings.store/2` once written (`Media.written/2`, shared with call recordings):
direction `conference`, `call_id` FreeSWITCH's id for that run of the room, `from` the room's
name, `to` its number, admins only. Public: `conference_live/2`, `conference_actions/0`,
`conference_action/5` (tenant scope, the room checked through Core; audited
`conference.<action>`; `record` needs the plan's `recording`), run on the leader.

**Ring groups (`RingGroups`, 4-2):** a group (from the tenant snapshot's `ring_groups`) becomes
a chain of dial actions: `all` one dial with every member's legs for the group's time;
`sequential` one dial per member, the next on no answer, busy or failure; `round_robin` the same
starting one member further each call (`Cache.next_turn/1`, an ETS counter on the cell's leader,
kept when the cache clears on a configuration change; it starts over when the leader changes). An extension member rings its phones only (no forwarding or voicemail; on do
not disturb, gone or without phones it is skipped); an outside member goes through its route's
first trunk, and each step's riskiest outside number goes to admission (`trunk_call`). Then the
group's `no_answer` destination, or refused (`NO_ANSWER`). Phones dial a group by its number
like an extension.

**Announcements (#48):** `Destinations` turns an `announcement` destination into
`%{op: :announcement, next: action}`, its next destination routed at once (hops + 1, as a
queue's overflow; none: hang up). The call process answers, sets `playback_terminators` (any key
when skippable, else none: FreeSWITCH's default would let `*` end it) and the ring tone for what
follows, plays the tenant's prompt (`Prompts.play_file/2`, the plain copy kept for #29) and, on
its completion, unsets the terminators and runs the next action. A removed recording goes
straight to the next step. The call's path gets an `announcement` step.

**AI voice agents (#68, `QPBX.Telephony.VoiceAgents`):** `create_voice_agent/3` and
`update_voice_agent/4` are Core's with the host checked first (public addresses only).
`Destinations` turns a `voice_agent` destination into `%{op: :voice_agent, agent, caller, called,
next: fallback}`; the call process resolves the host again, checks its certificate (TLS) and dials
one leg through Kamailio, which the `X-QPBX-Agent` header tells the address to use and the name to
expect. The agent gets the caller's number (`anonymous` when hidden), `X-Called-Number` and
`X-Call-ID` (the call's id in the records and the API). Not reachable, refused, silent or
redirecting: the fallback, or the call ends. Not an outside call for admission. Its login goes
before the dial string in a `%[...]` (`login/1`): FreeSWITCH logs each dial and keeps it in the
call record, without those. The login's variables are in the agent's leg's own call record file
until it is imported; the database does not keep them.
An agent's REFER goes through `Router.agent_transfer/3`: an extension, ring group or queue, else the
fallback. Transfers asked for through the portal or API are not limited. The path gets a
`voice_agent` step.

**IVR (`IvrFlow`, 4-4):** `Destinations` turns an `ivr` destination into `%{op: :ivr}` (with the
caller, hops and the number to show); the call process runs `IvrFlow` like voicemail: answer,
then `play_and_get_digits` with the greeting (one try per attempt, no terminator so `#` can be
a key; up to 6 digits with direct dial, ending 2 s after the last key; variable
`qpbx_ivr<attempt>`). A key with an option routes its destination with hops from 0; direct
dial rings the extension typed; nothing pressed, or a wrong key (the menu's wrong-key message,
else "that was an invalid entry"), plays the same menu again up to `attempts` (a nested menu
replays itself), then the `timeout_*` or `invalid_*` destination (hops + 1),
or goodbye. A tenant prompt is decrypted into the temporary folder for the menu and removed
when it ends or the caller hangs up; a system prompt not on the offered list plays silence.
Routing on from a menu sets `transfer_ringback` (the answered caller would hear silence): a
the company's ring tone (`Steps.ring_tone/1`, from its number rule) or, with `connect_with: music`, the hold music.

**Music while a group rings:** a ring group's `caller_hears` (`ringing`, `music`): its own dial
steps carry `music: true` and the call sets `ringback` and `transfer_ringback` to the hold music
file (when the tenant has one), so the caller hears it instead of ringing. The FreePBX import
maps the group's "Ring" setting (a music class name means music).

**Caller names and speed dials (#50):** a call from a carrier whose caller number is in the
company phonebook (the snapshot's `contacts.names`, by E.164; a hidden number is not looked
up) takes the contact's name: on the legs to the phones (`origination_caller_id_name`, also
after a transfer), and on the action as `caller_name`, which the call process puts on its own
channel (`set_profile_var caller_id_name`) and in `call.caller_name` before the first event, so
call events (`from_name`, webhooks), push messages (`callerName`), voicemail and the record
(`qpbx_caller_name`, read first by `Cdrs`) carry it. Carriers here send no name, and one sent
is not taken (`caller_from/3` starts with none), so the phonebook's always applies. A phone
dialling a speed dial goes to the contact's main number as if dialled (`Router`, before the
special and outside numbers): dial rules, the company's own numbers and outbound routes as
usual.

**Hold music (4-4):** a tenant marks one prompt (`set_hold_music/3`, `prompts.hold_music`, one
per tenant by a partial unique index). `Prompts.hold_file/1` keeps one plain copy in the
private temporary folder (`hold-<id>.<format>`, written under a unique name and renamed),
removed when the prompt is unmarked or deleted. The call process exports `hold_music` on its
first dial, so whichever side holds, the other hears it. Per number and queue (#49): a number's
`hold_prompt_id` rides on the routed action (`hold_prompt`, `Router.Carrier.plan_did/3`) and the
call process exports it at once (`Steps.hold_music/2`, the prompt's plain copy from
`Prompts.play_file/2`); a queue's replaces it when the call joins. The most specific wins: the
queue, then the number, then the company's. A removed prompt falls back to the company's. The
same music plays wherever the call hears hold music after that: on hold, parked, waiting in a
queue, a ring group or menu set to music. FreeSWITCH takes key presses in every
form (`liberal-dtmf`: RFC 2833, SIP INFO, in-band).

**Recording before connecting (#29):** a phone's call out (to a number or a special number,
through `Router.outbound` or `special`) carries its extension's `announce_prompt_id` in
`trunk_call.announce`; an extension's forwarding or follow-me does not (it goes out on that
extension's behalf), but has the forwarding extension's own in `trunk_call.notice`, played only when the
call is one always recorded (#99). The call step (`Call.Steps.Dial`) adds `group_confirm_key=exec` and
`group_confirm_file='playback file_string://silence_stream://1000!<file>'` (a second of
silence first: a mobile's audio often opens a moment after it answers) to each outside leg (a phone rung with
it by follow-me is connected at once): FreeSWITCH answers the carrier's leg, plays the file to it, then
bridges, so the caller hears ringing until then. At most 30 seconds of it, the company's
`announce_max_seconds`
(`playback_timeout_sec`, with `playback_timeout_as_success`); the call process clears that
variable on the carrier's channel when the bridge comes up (hold music played to it later is
not cut). The file is `Prompts.play_file/2`, a plain copy
like the hold music's (`prompt-<id>.<format>`) removed with the prompt; a prompt not the
tenant's or deleted plays nothing. The ring time is each leg's (`leg_timeout`), and `call_timeout` longer by the message, so one that
answered late still hears all of it. The called party hanging up during it ends the originate with
`NORMAL_CLEARING`, which `Call.outcome/1` counts as busy (no other trunk tried), not as a carrier
failure; the caller's channel has `sip_ignore_remote_cause=true`, so it gets 486 from that cause
(FreeSWITCH would otherwise answer 500 from the called party's BYE).

**Recording (`Call.Recorder`, `Recordings`, 4-7):** when a dial starts, the rule for it is
settled (only with the plan's `recording` feature; route rules from `trunk_call.route_id`; an
emergency call, or another call of an extension on one, only when the platform allows it:
recording under way stops).
A ring group's step carries `ring_exts` (number => extension id): each member's rule is known
and the one that applies is the answering member's, read from its leg's `qpbx_callee` at the
bridge (`*1` is bound before the dial if any member is on demand).
`always` starts `uuid_record` (MP3 at 16 kHz, FreeSWITCH's global `record_sample_rate`, the private temporary folder) when the call is connected;
`on_demand` binds `*1` on both sides before the bridge (`bind_meta_app` to a CUSTOM
`qpbx::record` event, which the event socket subscribes to; one press reaches both bindings,
so a second toggle within 2 s is ignored), and `Telephony.record_call/4` (the API) does the
same; after each start `uuid_buglist` must show the recording attached, else it is started
once more and the reply logged. When the call ends, each stretch recorded is stored once FreeSWITCH has finished writing
it (its size stops changing): encrypted (`recordings` area), `recordings` row with the call's
`call_id`, `RecordingReady`, then the plan's `recording_storage_gb` enforced (`Recordings.Space`): the oldest
go first, but none younger than the company's `recording_min_days` (#98): then new ones are still
stored, over the plan. `recording_space/1` (`%{used_bytes, limit_bytes, left_bytes, kept_bytes, over_bytes}`; over: what must be kept and does not fit);
`RecordingStorageChecked` after each stored or removed recording and nightly. `delete_recording/3`
refuses a younger one (`{:error, :must_be_kept}`); `recording_kept_until/2` says when it may go.
Only deleting the company removes them all.
What the other party hears before the call is connected is part of the recording (#99): an announcement
is recorded on the caller's channel as it plays when any rule of the company is `always` (whom the call
reaches is not known yet), a message to the called party on each leg from its answer
(`execute_on_answer_heard`) when the dial's rule is `always` or
the call is being recorded already (transferred: the recording then ends and a new one opens with the message). When the call is connected and recorded, those files are
joined in front of its first stretch (`Recordings.Mp3`: frames of the same rate, the tags left out); else they are
deleted when the call ends. A greeting of a menu, a queue's prompts and a call recorded with `*1` are not covered. The
recording's `started_at` stays the moment it was connected; its duration is measured from the audio.
Under 1 KB (a call with no audio) is not kept. Admins see all recordings, a user those of
calls their extension was on; call records link to them (`recordings_for_calls/2`).
`list_recordings(scope, filters)` (4-27; `Recordings.Filters`): `after`/`before` (days in the
tenant's zone, both included), `number` (in `from` or `to`, as typed or made E.164 with the
tenant's numbering), `extension` (a number: calls it was on, `extension_ids`), `direction`
(`recording_directions/0`); newest first, at most 1000; `{:error, message}` for a filter that
does not fit; other keys (paging) ignored. Retention: `Recordings.prune/0`, daily at 02:53 by
`Recordings.Prune` (Oban cron, `calls` queue), removes each tenant's recordings older than
`Core.recording_retention_days/1` (rows in one tenant transaction, then the files).

**Prompts and hang-ups:** a fixed "say it, then hang up" sequence (feature codes, the
office-closed switch, "not available") is sent with FreeSWITCH's `event-lock`
(`Connection.execute/5`, `lock: true`), so the hangup waits for the prompt; nothing that must
be interruptible (recording a message, parked hold music) uses it. An extension with no mailbox
and nowhere else to go tells the caller "not available and does not have voicemail" as early
media, then refuses the call as before (not answered, not charged), with its own cause
(`sip_ignore_remote_cause=true`: not the failed dial's SIP code, such as a phone's 477).

**Call parking (`Parked`, 4-6):** the router (with `ctx.transfer` set by `transfer/3`) turns a
transfer to the tenant's park number into `%{op: :park, slot: nil}` (the first free slot), a
transfer to a slot into `%{op: :park, slot: s}`, and a phone dialling a slot into
`%{op: :retrieve}`. The parked call's own process holds its slot in the `ParkSlots` registry
(`{tenant_id, slot}`, freed when it ends), plays the hold music (`endless_playback`; a soft
beep without one), lights the slot's lamp (`slot@domain`, so a phone key watching the slot
shows it), publishes `call.parked` and starts the timeout. Retrieving: the slot's process
releases it (lamp off, `call.retrieved`, `picked`) and the phone `intercept`s it. Not taken in
time: back to the extension it was connected to (`reroute/2`, its usual no-answer steps after);
no slot free: straight back. `Telephony.parked_calls/1` lists them (portal, API).

**Calls the system places (`Placed`):** Reach calls and queue callbacks. The number is routed like a
phone's call (`Router.outbound`), admitted, and the route's trunks tried: `originate ... &park()`
with `qpbx_source=reach` and `qpbx_placed=<id>`, the result in its BACKGROUND_JOB (busy and no
answer are final, a failure goes to the next trunk). Answered, the parked leg is a call with source
`:reach`, whose outside costs `Call.Reach` holds. Its slots (the company's, its reseller's, the outbound one) go to the call
process for a Reach call; a callback's stay with its own process (`Callbacks.Turn`), which lasts as long as the call.

**Reach (`ReachPlacer`, `ReachDial`, `Call.Reach`, `ReachSweep`, #43, #44):** `reach_call/3` checks a company's call
(`QPBX.Reach.submit/3`); it waits in the database until the company's rules let it go.
`ReachPlacer` (leader only) asks `QPBX.Reach.take/4` every second for the due ones, within the
company's pacing, the free lines of its plan and its reseller, and 100 ringing at once in a cell shared among the
companies, queues `ReachDial` for each (Oban queue `reach`, leader only, never run twice) and
counts them for the plan's usage alerts. A plan's last line taken meanwhile puts the call back. The job places it (`Placed`). Answered, the
parked leg has `call.reach` (the call's id, menu, recording, class
and seconds left): `Routing.decide/1` gives the menu (`IvrFlow`, `greeting` in the action is the
call's own recording), the caller is the person called, and the company's number is shown on
calls out. `Call.Reach` holds the outside leg's slots, minutes and time cap (set again after a
transfer, which clears scheduled hang-ups), removes the leg's `sip_h_X-QPBX-Trunk-Edge` (FreeSWITCH
copies `sip_h_*` to the phones it rings, and Kamailio would send them to the carrier) and tells
`QPBX.Reach` each step. Records: the outside leg is the call's `a` leg, outbound, noted "Reach".
`ReachSweep` (every 10 minutes) ends calls whose job or call process is gone.
A test call (#45) to one of the company's extensions rings its phones (`Router.click_legs/2`) as an
internal call: no carrier, no minutes; a sleeping mobile app is not woken.

**Wake-up calls (`Wakeups`, `WakeupFlow`, `Wakeups.Scheduler`, #52):** table `wakeup_calls`
(RLS), one per extension: `at` (a local time of day in the company's time zone), `daily`,
`next_at` (UTC; nil: nothing more to place), `tries`, `calling_at` (an attempt waiting for its
result), `last_result` (confirmed, snoozed, failed) and `last_at`. Set and cancelled from the
portal and the API (`list_wakeups/1`, `set_wakeup/4`, `cancel_wakeup/3`, audited `wakeup.set`
and `wakeup.cancel`) and by feature code `wakeup` (`*68`): alone, the time is asked (HHMM, `0`
cancels, `play_and_get_digits`), or dialled after the code; said back ("set for" and the time,
`Voice` `{:clock, h, m}`); setting again keeps whether it repeats. The scheduler runs once per
cell (`control_children/0`) and every 15 seconds: due wake-ups ring the extension's phones as
click-to-call does (`Router.click_legs/2`, `originate ... &park()`), from the company's first
number, named "Wake-up", ringing 45 seconds (`wakeup_ring_seconds`), with `qpbx_wakeup=<id>` (no SIP request can set
it). Each try is its own process (`Wakeups.Attempt`): an extension whose app wakes by push is
woken first and dialled at once with the push token (`PushWake.wake_app/5`); FreeSWITCH's
BACKGROUND_JOB for the originate comes back to the try (`Calls.dispatch/1` finds
`qpbx_wakeup` in its arguments); a dial that reached no phone waits for the app to register
(the company's push wait) and is dialled once more, else the push is cancelled; a dial that
fails (not reached, not answered, busy) is a missed try at once. Answered, the call process routes it to `%{op: :wakeup}` (`Routing.decide/1`), restarts the
wait (`Wakeups.answered/1`), plays the message up to three times and takes 1 (confirmed: thanks,
goodbye) or 5 (snoozed for the company's `wakeup_snooze_minutes`, 10 by default, said to the
caller as `{:again_in, minutes}`; the tries start again); anything else is a missed
try. No result 75 seconds after an attempt was placed or answered (longer where the phones ring
longer) is a missed try; one that
cannot be placed too. Missed: again in 5 minutes; the fourth missed (`wakeup_retry_minutes`, `wakeup_tries`) is `failed` (the alert
`wakeup_failed`). Finished, a daily one moves to the next day, a once one keeps its result with
no `next_at`. A clock change: a time that does not exist that night is the first moment after
it. The call's record is the extension's leg from the company's number, its path `wakeup` and
`wakeup_result`. Each change publishes `WakeupEvent` (webhooks `wakeup.*`).

**Listen, whisper and barge-in (`Listen`, #51):** feature codes `listen` (`*30`), `whisper`
(`*31`) and `barge` (`*32`) with an extension number plan `%{op: :listen, mode:, ext_id:,
number:}`. Allowed for an extension with `may_listen`, or a call with `qpbx_listen=true` (the
portal's and the API's: `listen/5` rings the supervisor's extension through click-to-call, for
company admins, without needing `may_listen`); otherwise "you do not have permission" and a 403,
audited `call.listen_refused`. The channel: `Listen.target/3` over the call summaries, among the
tenant's answered calls other than the supervisor's: the call the extension placed (its own
channel), or the leg ringing it (the summary's `peer`, set on CHANNEL_BRIDGE from the other
leg's `qpbx_callee`); none is `NO_USER_RESPONSE`. An emergency call (or the
service calling back) is never found, nor any other call of an extension on one, whose phone may have
joined the two: summaries carry `emergency` and `listening`; an ended listener is audited
`call.listen_ended`. Found: audited `call.listen` (call, extension,
mode, by), `listen` on the supervisor's path and `listened` on the target's; the supervisor is
answered and runs `eavesdrop <channel>` with DTMF on (0 listen, 1 and 2 and 3 FreeSWITCH's own
switches, `*` stops) and is hung up when it ends. Whisper sets `eavesdrop_whisper_bleg` (into what
the channel's own phone hears, checked in the lab), barge both sides. No beep, no queue-scoped
permission (DECISIONS 2026-12-12). A call on another media server: a bridge to
`sofia/qpbx/eavesdrop@<host>:5080` with `X-QPBX-Eavesdrop: <uuid>;<mode>`, whose dialplan runs
the same applications (`Dialplan.xml/1`, a checked UUID and mode, `qpbx_room_leg` so it makes
no record; not tried in the single-server lab). The live call summaries now carry `media` and
`peer` (the API drops both).

**Feature codes (`Features`, 4-5):** the router asks `Features.plan/2` first, with the tenant's
codes from the snapshot (`feature_codes`, defaults from `QPBX.Core.FeatureCodes`): voicemail,
echo, do not disturb on/off/toggle, forwarding on (with an extension or a number, kept E.164)
and off for all, busy and no answer; the call process saves the change on the calling
extension (audited as the phone) and says "enabled" or "disabled". Pickup: `pickup<ext>` or
`pickup_any` asks `Calls.claim_ringing/3` for a call of the tenant ringing that extension (or
any; a dial to a carrier is never picked up); the ringing call marks itself `picked` (its
interrupted bridge is no no-answer; the end of the new conversation hangs it up) and returns
its channel, which the picker answers and `intercept`s. Ring groups are picked up with
`pickup_any` only (their dial has no single extension). Queue agents (#35): `agent_login` (`*45`)
and `agent_pause` (`*46`, or with one digit a reason) plan `%{op: :agent, what:, for:}`; either
with a number after it is the agent's lamp name and works only for the caller's own number. The
call process runs `QPBX.Core.toggle_agent/4` and says "logged in", "logged out", "enabled"
(paused) or "disabled". A code the tenant chose wins over a default added later that is the same.

**Time conditions (4-3):** `Destinations` sends a `time_condition` to its open or closed
destination by `QPBX.Core.time_condition_open?/4` with the tenant's time zone and holidays from
the snapshot (`ctx.now` when given, for tests; else the clock). `*28<code>` from a phone plans
`%{op: :toggle_time_condition}`: the call process switches it through Core (audited as the
phone), answers, says "enabled" (closed now) or "disabled" (back to the schedule) and hangs up;
an unknown code is `UNALLOCATED_NUMBER`. Numbers reach it as `%Did{}` structs from the cache:
read fields with `Map.get`, not `[]`.

**Voicemail (`Voicemail`, `VoicemailFlow`, 2-7):** one mailbox per extension (`mailboxes`:
PIN hashed with Argon2, 4 to 10 digits, not all one digit or a run; optional email, audio
attached or not), greetings (`greetings`: unavailable, busy, temporary; the temporary one wins
while it exists) and messages (`voicemails`: caller, duration, folder new or saved); audio in
`QPBX.Storage`, encrypted. An extension's unanswered or busy call ends in
`%{op: :voicemail}` (unless forwarding applies); with an enabled mailbox the call process
answers, plays the greeting (uploaded, or "the person at extension N is not available"), a
tone, and records up to 180 s (MP3, # or 5 s of silence ends it; `voicemail_max_seconds`,
`voicemail_silence_seconds`) into `/run/qpbx-media`;
then the recording is encrypted into storage and the plain file removed, also when the caller
hangs up mid-message. Without a mailbox the call ends as before. `*97` from a phone
(`VoicemailMenu`; without a mailbox: answered, "this feature is not available"): its own mailbox behind the PIN (3 tries, `voicemail_pin_tries`), the counts ("2 new messages, 1
saved message"), then the main menu: 1 new messages, 2 saved ones, 0 mailbox options, # goodbye.
Each message is announced ("message 1, received today at 10:58, from ...", FreeSWITCH's `say`
in the tenant's time zone) and played; 7 deletes, 9 saves, 5 repeats, # goes on (a new message
heard is saved); after the last, "no more messages" and the main menu. Mailbox options: 1
records the unavailable greeting (listen, save, record again; `Voicemail.put_greeting/5`), 2
changes the PIN (twice, the portal's rules; `Voicemail.save_mailbox/4`). `say` needs the
`languages` section in `freeswitch.xml` and the time zones the freeswitch role makes from the
system tzdata (`timezones.conf.xml`). The steps of the greeting, the menu and IVRs go to
FreeSWITCH with the event lock, so each starts after the one before. Decrypted
copies for playback live in the temporary folder only while they play. Each change of a
mailbox's counts publishes `VoicemailChanged` (voicemail lights); a new message also
`VoicemailReceived` and, with an email address, `QPBX.Notify.deliver_voicemail/1`. Prompts
come from the `qpbx-sounds` package (our own, `packaging/sounds/files/`; the English ones keep
FreeSWITCH's file names and folder, `sound_prefix`).

**The language of the prompts (`Voice`, #12):** callers hear the tenant's `voice_language`, or its
`locale` when that is empty, when it is in `config :qpbx, :voice_languages` (the languages the
package has recordings in: English, Arabic, Hebrew), else English. The flows name prompts by their
English path and use `{:number, n}`, `{:received, at, time_zone}`, `{:messages, counts}` and
`{:standing, standing}` where a sentence is built differently in each language; `Call.Steps` turns
them into FreeSWITCH applications with `Voice.apps/2` and `prompt/2`, the only place that knows the
language. Arabic and Hebrew recordings have their own names, the same in both, in
`/usr/share/qpbx/sounds/<ar|he>/8000/`; their numbers (`Voice.number/2`: 145 is 100, "and 5",
"and 40" in Arabic; 100, 40, "and 5" in Hebrew) and dates (`date_time/4`; a day, an hour and a
minute are whole recordings, in the form the language says them in; Arabic ends with am or pm,
Hebrew with the part of the day) are put together there, as FreeSWITCH's `say` knows neither.
A new prompt needs a line in `Voice` and a recording in each (`voice_test.exs` fails without
them). FreeSWITCH's own recording of a call misses what is said while the phone still sends a key
tone; the caller hears it.

**Call records (`Cdrs`, `CdrImporter`, 2-8; the tenant admins' search in `Cdrs.Search`):** FreeSWITCH writes every leg as JSON into the
spool (`mod_json_cdr`, `/var/lib/qpbx/cdr-spool`); `CdrImporter` (with the event socket, so
production only) reads each media server's spool (over SFTP for another server) files at least 2 s old every 2 s, up to 500 a round, stores them in one
batch (`cdrs`, one row per leg, unique by leg UUID, so a re-import is harmless) and deletes
them, then publishes `CallQuality` for each leg whose audio was poor (`Diagnosis.poor_audio?/1`,
the hints' rule, on FreeSWITCH's RTP and RTCP counters). While the app or Postgres is down the
files wait: the spool is the queue. Unreadable
files, and one whose values PostgreSQL refuses, move to `bad/` (logged as an error). Loopback legs (echo test) are skipped; a leg whose tenant no longer
exists is kept without one. The call process tags the a-leg when routing starts (`export
qpbx_tenant`, `qpbx_caller`, `qpbx_direction`; `set qpbx_destination`; `qpbx_direction=outbound`
when a carrier is tried, also when admission refuses the call); dial legs carry `qpbx_callee` (extension number or E.164) and,
towards carriers, `qpbx_trunk_id`. A b-leg's call is its `originating_leg_uuid`. Outcome:
answered, busy, no_answer (also a ring group phone that lost to another, `LOSE_RACE`, or one
taken by pickup, `PICKED_OFF`), failed. New a-legs roll up into `usage_daily` (calls, answered,
talk seconds per tenant, day in the tenant's time zone, direction). Portal: Calls (search,
CSV export, the last 14 days).

**Busy lamps:** the call process publishes `CallState` for the calling extension (initiator:
early, confirmed) and each extension rung (recipient: early, confirmed, terminated when not
answered there); everything goes terminated when the call ends. The caller is named by
extension number.

**Call events (`Call.Events`):** the call process publishes `CallEvent` at each step, in
order and synchronously: `started` once routed (direction internal, inbound or outbound),
`ringing` on the first `CHANNEL_PROGRESS` or `CHANNEL_PROGRESS_MEDIA` of each dial (the event
socket subscribes to both), or when the dial starts if the caller is already answered (an IVR
or greeting before it: `CHANNEL_ANSWER` marks the call `up`, and FreeSWITCH then sends no
progress), `answered` on `CHANNEL_BRIDGE`, `transferred` when a REFER moves
the call, `ended` at hangup (disposition answered, voicemail, busy, no_answer or failed;
cause, duration, billsec from the hangup event), then `missed` when it rang extensions and
nobody answered (calls to carriers are never missed). A call no tenant claimed publishes
nothing. A 302 redirect is not a transfer.

**Click-to-call and live calls (`ClickToCall`, tenant scope):** `originate/4` (scope,
extension id, target, actor; `{:ok, call_id}`): `bgapi originate` rings the extension's devices
(30 s, showing the target) with `qpbx_*` channel variables (tenant, source device, a device
login, destination; no SIP request can set those); answered, the leg parks and `Call` routes it
as that device dialling the target, so admission, records and `call.*` apply; the call id is
the leg's `origination_uuid`. Not answered: FreeSWITCH's failed BACKGROUND_JOB is logged.
`listen/5` (#51, above), `listen_modes/0`, `reach_call/3` (#43, above), `list_wakeups/1`, `set_wakeup/4`,
`cancel_wakeup/3` (#52, above). `list_live_calls/1` (`Calls.summaries/0`: each call process's summary, oldest first, with
`rung` (the extensions it rang), `answered` and `answered_at`; a platform scope gets every tenant's), `hangup_call/3` (a platform scope may end any call)
(`uuid_kill`: a hangup message would wait behind the running bridge), `transfer_call/4`
(`uuid_transfer <id> <target> XML public`: the caller's side is re-parked and re-routed, the
other side released). Targets: extension numbers, E.164, feature codes, or local forms through
the tenant's number rule; anything else is refused before FreeSWITCH sees it, and so is a call that is, or may carry, an
emergency call (`{:error, :emergency_call}`). Audited.

**Usage alerts (`UsageAlerts`):** after a carrier call's minutes are added, the month's
outbound minutes against `outbound_minutes_per_month`: each threshold (the tenant's, else the
plan's) crossed by that call publishes `UsageThresholdReached` once (minutes to a tenth, the
period end, the run-out at the month's daily average). `UsageAlerts.Summary` (Oban cron, the
1st at 06:00 UTC, queue `calls`) publishes `UsageSummary` per tenant from `usage_daily`.

**Events consumed:** `ConfigChanged`, `SipCredentialsChanged`, `TenantsChanged` (cache).
**Emitted:** `CallState`, `CallEvent`, `UsageThresholdReached`, `UsageSummary`, `LimitReached`, `FraudAlert`, `VoicemailReceived`,
`VoicemailChanged`.

**Gotchas:**
- Every tenant text that enters a dial string or a channel variable (extension and caller
  names, rule names in `qpbx_note`) goes through `Router.Helpers.fs_text/1`: FreeSWITCH splits
  dial strings on `|` and `:_:` before it reads the `{}`/`[]` variables, and expands `${...}`.
- Without `continue_on_fail=true` FreeSWITCH hangs up the caller after a failed bridge, so
  no failover or forwarding could follow.
- An extension is "on a call" from `CHANNEL_BRIDGE` until its call process ends;
  `CHANNEL_EXECUTE_COMPLETE` of a bridge comes only when the bridge is over.
- FreeSWITCH's 503 reaches a carrier as 500 through Kamailio (a proxy must not pass 503
  upstream, RFC 3261 16.7).
- SRTP from phones (SDES `a=crypto` on RTP/AVP, as Meow sends): FreeSWITCH globals
  `rtp_allow_crypto_in_avp=true` and `rtp_secure_media_inbound=optional`, and the sofia
  profile with `enable-soa=false` (sofia-sip's offer/answer otherwise turns the SRTP answer
  into `m=audio 0`). Calls FreeSWITCH places to phones registered over TLS offer SRTP the same way
(SDES on RTP/AVP; a phone that answers without `a=crypto` gets plain RTP); to phones on UDP or
TCP plain RTP, since the keys would cross the network in clear.
- Concurrency and velocity counts are per node (in memory); with two nodes (HA) only the
  active one carries calls.
- FreeSWITCH runs the applications the call process sends in order; the voicemail flow waits
  only for the last one of each batch (`play_and_get_digits` always ends a batch).
- The call process is split: `Call` (start and calls), `Call.Channel` (channel events),
  `Call.Routing` (deciding), `Call.Steps` (with `Steps.Dial`: admission, the bridge and what
  follows a dial; `Steps.Say`: prompts, flows, hold music) and `Call.Features` (doing), `Call.Lamps` (busy
  lamps), `Call.Limits` (admission, minute cap, usage).
- Lab check for call records: `lab/done-when/phase2-cdrs.py <vm-ip>`.
- Lab check for voicemail: `lab/done-when/phase2-voicemail.py <vm-ip>`.
- Lab check with real calls: `lab/done-when/phase2-calls.py <vm-ip>` (endpoints in
  `lab/tools/sipua_daemon.py`).

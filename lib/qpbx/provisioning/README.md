# Provisioning (`QPBX.Provisioning`)

**Purpose:** phones fetch their configuration over HTTPS, built from the database on each
request (no files on disk). Grandstream phones and adapters, Yealink phones and DECT bases, Fanvil
phones, Poly VVX and Edge E phones, Cisco phones on multiplatform firmware, Snom D series phones and M
series DECT bases, Unify OpenStage and OpenScape Desk Phone IP phones (their WPI exchange,
not a file), and the Alcatel SP2503G. The setup guide is `docs/PHONES.md`.

**How a phone gets its config:** the phone asks `https://<portal>/prov/cfg<mac>.xml` (Grandstream)
or `https://<portal>/prov/<mac>.cfg` (Alcatel, Yealink, Fanvil and Poly, told apart by the
User-Agent; a request without one gets Alcatel's; a Poly then asks for `<mac>-qpbx.cfg` and
`<mac>-directory.xml`) `https://<portal>/prov/<mac>.xml` (Cisco MPP; Snom, by the User-Agent) or
`https://<portal>/prov/snom<model>-<MAC>.htm` (Snom), the portal's own name and certificate
(`QPBX.Web.ProvisioningController`); `file/2` tells the brand from the file name and, when
several brands ask for the same name, the phone's User-Agent (`format` in the request). Only a MAC registered on a device
gets one. A device that gets a MAC (`QPBX.Core.Provisioned`) keeps its SIP password encrypted
(its config must carry it), gets its own fetch password (`prov_secret`, encrypted) and a 7-day
window in which it may fetch without it: a factory-reset phone knows no password yet. The config
sets that password on the phone; its first fetch with it (HTTP Basic over HTTPS) closes the
window, and from then on a fetch without it gets 401 with a challenge. A fetch without it in the
window shortens the window to 10 minutes from then (the rest of that start's files), so a
guessed MAC never has days to fetch again; an unknown MAC gets the same 401 as a known one. A
password reset of the
device keeps the fetch password and opens a new 7-day window (a factory-reset phone has lost its
fetch password; a working phone closes the window at its next fetch); the next config carries
the new SIP password. Zero touch: DHCP option 66 on the office router set to
`https://<portal>/prov` points a factory-reset Grandstream at the server.

**Public API:**
- `file(name, user_agent)`: `{:ok, brand, mac}` for a file name a brand's phones ask for, else
  `:error`; `content_type(brand)`.
- `fetch(%{format, mac, password, ip, user_agent, base_url})` (`format` a brand, `:grandstream`
  the default, `:alcatel`, `:yealink`, `:fanvil` or `:poly`; `file` the name asked for): `{:ok, file}`, `{:error, :unauthorized}`
  (no or a wrong password once the window is closed; also no such MAC, or a device whose SIP
  password was never kept: the answer tells a guesser nothing) or `{:error, :not_found}` (Poly's
  shared `000000000000-directory.xml`, which names no phone).
- `fetches(scope, device_id, limit \\ 20)`: a device's latest fetches, its organization only;
  `last_fetches(scope, device_ids)`: the latest of each (the extension page's status column).
- `workpoint_message(body)`: a Unify phone's WPI message, `{:ok, message, mac | nil}` or
  `:error`; `workpoint_max_bytes/0`; `workpoint(message, ip, base_url)`: the XML answer (#67).
- `provision_now(scope, device_id)`: tells a provisioned, registered phone to fetch its settings
  now (`QPBX.Edge.check_sync/3`, which answers the phone's challenge with its SIP password); `:ok` or `{:error, :no_mac | :not_registered | :not_found |
  {:refused, codes}}`. The portal's "Provision now" and `POST /v1/devices/{id}/provision` (202;
  422 without a MAC, 409 not registered or refused).
- `sip_proxy()`: a cell's SIP proxy name (see Templates), or nil.
- `phonebook(%{mac, file, password})` (#50): the company phonebook for a provisioned device, only
  with its own fetch password (the config set it; no first-fetch window, not logged): `{:ok, xml}`,
  `{:error, :not_found}` (a file name other than these) or `{:error, :unauthorized}` (also an
  unknown MAC).
  Served at `https://<portal>/prov/pb/<mac>/phonebook.xml` (Grandstream's) and `.../yealink.xml`
  (Yealink's remote phonebook: `<YealinkIPPhoneDirectory>`, a `<DirectoryEntry>` per contact or
  extension with a `<Telephone>` per number, no groups) (same rate limits; 401 with a challenge).
  `Phonebook` writes Grandstream's XML phonebook (`<AddressBook>`): the contacts (group 1, with
  their company and numbers the national way), then the extensions (group 2); the group names
  "Contacts" and "Extensions". A Grandstream phone's config (not an
  adapter's) sets P330 3 (HTTPS), P331 the path (host/path; the phone adds `phonebook.xml`),
  P332 30 minutes, P333 1 (entries edited on the phone are replaced), P6713 and P6714 its user
  and password: numbers from FreePBX's Grandstream endpoint templates (GRP2612 to GRP2670), not
  yet checked on a phone. The phone takes changes at its next download (30 minutes at most).

**Fetch log (`provisioning_logs`, row-level security; tenant NULL for an unknown MAC):** every
fetch with its result: `ok`, `first_fetch`, `password_needed`, `wrong_password`, `unknown_mac`,
`no_password`, `not_unify`. The web layer refuses more than the platform's `provisioning_requests_per_minute` (30) fetches a
minute from one address (an IPv6 /64 counts as one) or 6 for one
MAC (429) before this, and does not log those (a flood would fill the table).

**Brands (#81):** each brand is one module implementing `QPBX.Provisioning.Brand`: `files/0`
(file-name regexes, the MAC as first capture), `user_agent/0` (a regex, or nil for the brand
served when no other brand asking for that name matches; one brand per file name may have nil;
a name only one brand asks for is that brand's whatever the User-Agent), `content_type/0` and
`config/3` (the device, the portal's address and the file asked for: a Poly asks for three).
`config/3` starts from `QPBX.Provisioning.Settings.build/2`, the
values every brand writes (account, TLS port, registration time, a cell's edges, voicemail code,
keys as `{:blf, ext, label}` / `:line` / `:none` or nil when unmanaged, POSIX time zone,
fetch user and password, config and phonebook URLs), and only writes them in its
format; a model's key count from a table of names (`Settings.key_count/2`). To add a brand: the module, its entry in `@brands` in `provisioning.ex`, a test with a
sample device's file. Grandstream's and Alcatel's files were the same byte for byte before and
after the move to `Settings`.

**Templates:** `Grandstream` writes the P-value XML (`<gs_provision>`, `cfg<mac>.xml`), which
the phone applies without a reboot: account 1 is the device's extension (its login and kept
password) on the organization's SIP domain over TLS 5061 with SRTP offered, NAT keep-alive every
20 s, registration every 2 minutes (a TLS phone does not notice Kamailio restarting and is back
at its next refresh, about a minute), the organization's voicemail code and MWI, and the config
server with the phone's own
password. In a cell with two edges (`config :qpbx, QPBX.Provisioning, edges:`,
`QPBX_PHONE_EDGES`, site A's first; Ansible's `qpbx_edge_public` per edge) the phone also gets
P48 outbound proxy (the first edge) and P20047 backup outbound proxy (the second), both on 5061;
the SIP server stays the organization's domain, which tells the edge the tenant (those two
numbers from Sangoma's endpoint manager templates, not yet checked on a phone). An HT8xx
adapter's ports with a device get the same, in their own fields (port 1 P48 and P2333, port 2
P748 and P2433, read from the HT802's settings pages; the backup checked on one, which applies
them only after a reboot). `sip_proxy/0`: a cell's SIP proxy name (`QPBX_SIP_PROXY`, `sip.<base
domain>`), shown with a new device's password for phones set up by hand; nil on a single
server. P-values checked against a GRP2612G's exported configuration (firmware 1.0.9.78);
the module lists them. The organization's time zone as a POSIX rule (P64, `PosixTz` from the
system tzdata, written the way the phone writes its own). No brand sets the phone's language: Q-PBX
sets up calling, not the screen. Keys (`Core.DeviceKey`, positions 1 to 16): a device whose keys were never set
keeps the phone's own; once set, all sixteen are written (BLF on an extension with its label,
key 1 the line, the rest none), so a key cleared in the portal is cleared on the phone. Found by
exporting a GRP2612G's configuration before and after changing keys and time.

An analog adapter (kind `ata`; `Ht8xx`, HT801 and HT802) gets one config for its ports: each
port with a device is its account (login, kept password, the organization's domain over TLS
5061, SRTP offered, keep-alive NAT, registration every 2 minutes, MWI, random SIP and RTP
ports) with the fax-safe settings (A-law then u-law only, T.38 with a re-INVITE on the fax
tone, a fixed low jitter buffer, no silence suppression); a port without a device is switched
off (an account left from an earlier provider stops registering). The adapter sends its fetch
password unasked (P20713): it otherwise answers only a challenge, and none comes in the
first-fetch window, which would then stay open. The time zone is P64
`customize` with the POSIX rule in P246. P-values
read from an HT802's own settings pages (firmware 1.0.43.11), each field's name next to its
label, port 2's by the same label as port 1's.

An Alcatel SP2503G (`Alcatel`, firmware 1.6.0) gets Fanvil's text format (`VoipText`, the writer
it shares with Fanvil phones: `<<VOIP CONFIG FILE>>Version:2.0002`, modules, `Name :value` with the name padded to 19),
with only what Q-PBX manages: account 1 as the device's extension over TLS 1.2 on 5061 (its
default TLS 1.0 is refused) with SRTP, registering every 2 minutes, `*97` for voicemail, a cell's
edges as proxy and backup proxy (otherwise the organization's domain as proxy), fetching from
here with its own password (HTTP Basic), and the time zone (`Time Zone` in quarter hours from
UTC, summer time from the POSIX rule). Passwords as the phone writes them: `$EP^%39]` and base64.
It asks for `SP2503.cfg` (the model's file) first; that gets 404 and it goes on. Keys as on the
Grandstream phones (all sixteen once set, key 1 the line): `Fkey1` to `Fkey16` of the 28 beside
the screen (7 a page; 17 to 28 stay the phone's own), BLF as `<extension>@1/bc<extension>` (account 1, the phone's "BLF/NEW CALL", the number it calls). Language is not
set: the phone keeps its own. Names and values read from the phone's exported
configuration before and after setting each by hand.

A Yealink (`Yealink`, #82: T3x, T4x, T5x desk phones, W60B and W70B DECT bases) asks for its
model's common file (`y0000000000XX.cfg`: 404, and it goes on) and `<mac>.cfg`, which holds
everything in Yealink's `key = value` format after `#!version:1.0.0.1`: account 1 over TLS 5061
(`transport_type` 2) with SRTP optional, registering every 2 minutes, keep-alive every 20 s, MWI
and the voicemail code; a cell's edges as outbound proxy 1 and 2 (otherwise none); keys as
`linekey.N` (15 line, 16 BLF with value and label, 0 none; `.line` 1), as many as the model has
(`Yealink.key_count/1` from the device's model text: T31 2, T33 12, T42U 15, the rest and models it
does not know 16, Q-PBX's most); `static.auto_provision.server.*` with the phone's own password
and a daily check; the remote phonebook (refresh 3600 s, the shortest it takes; names of callers
from it); `local_time.time_zone` (`+2`, `+5:30`) with summer time by week from the POSIX rule
(`PosixTz.parts/1`; Yealink's days run 1 Monday to 7 Sunday). A DECT base: its handsets are devices of kind `desk_phone`
sharing the base's MAC, each with its handset number (`port`, 1 to 10); account N and
`handset.N.incoming_lines`, `dial_out_lines`, `dial_out_default_line` are handset N's, an account
without a handset `enable = 0`; no keys. Names and values from Yealink's administrator guides
(SIP-T2/T3/T4/T5 V86.60, IP DECT V85.20 and V85.40); not checked on a phone. Unchecked too: the
provisioning User-Agent (matched on "Yealink") and whether the phone answers the challenge.

A Fanvil (`Fanvil`, #83: X series, V61 to V65; User-Agent `Fanvil X4U 2.12.20 <mac>`) gets the
same format through `VoipText` (its time zone and keys written as the Alcatel's): account 1 over
TLS 1.2 with SRTP as on the Alcatel, plus keep-alive (`SIP1 NAT UDPUpdate` 2, `SIP1 UDPUpdate
TTL` 20); the SIP password in clear (`SIP Pswd Encryption` 0, as Fanvil templates write it);
fetching from `Download Server IP` (the whole address) over HTTPS (`Download Protocol` 5) once a
day (`Download Mode` 2, `Download Interval` 24 hours) with its own password, no common file
(`Download CommonConf` 0); keys as many as the
model has (`Fanvil.key_count/1`: X1S and X3SG 2, X3U and X303 3, X301 none, V61 12, the rest 16).
Names from the Fanvil templates of NethVoice (Tancredi), Wazo (provd) and FusionPBX (Fanvil's own
documents were offline), not checked on a phone. Not written: the company phonebook (its names in this
format are not known); the V66 and V67 use another layout and get this file
unchecked.

A Poly (`Poly`, #84: VVX on UC Software 5 and 6, Edge E on PVOS; User-Agent `FileTransport
PolycomVVX-VVX_450-UA/...`, matched on "poly") asks for `<mac>.cfg`, the master file:
`APP_FILE_PATH` `sip.ld` (not here: it keeps its firmware), `CONFIG_FILES`
`[PHONE_MAC_ADDRESS]-qpbx.cfg` (`<mac>-phone.cfg` is reserved for the phone's own uploads, which
are not taken), `CONTACTS_DIRECTORY` this server's `/prov`. `<mac>-qpbx.cfg` is one
`<polycomConfig>` element whose attributes are the settings: `reg.1.address` `<login>@<domain>`
with the domain (or a cell's two edges) as `reg.1.server.1` and `.2` over TLS 5061, expires 120;
SRTP offered (`reg.1.srtp.*`, `sec.srtp.*`); `nat.keepalive.interval` 20; MWI (`msg.mwi.1.*`,
callback mode contact, the voicemail code); keys by `lineKey.reassignment.enabled` and
`lineKey.N.category` (`line`, `BLF` taking the next `attendant.resourceList.N` in key order,
`unassigned`), as many as the model has (`Poly.key_count/1`: VVX 150 and 201 2, 250 4, 301, 311
and 350 6, 4xx and 501 12, Edge E100 8, the rest 16); `tcpIpApp.sntp.gmtOffset` in seconds with
summer time by week (`date` 1, 8, 15, 22 or `dayOfWeek.lastInMonth`, `dayOfWeek` 1 Sunday);
`device.prov.*` (each with `.set`,
and `device.set`) fetching from here over HTTPS with its own password, `prov.polling.*` daily,
the directory on a check-sync. `<mac>-directory.xml` is the company phonebook in Poly's contact
directory format (`Phonebook`: an `<item>` per number with `<fn>` and `<ct>`), with the fetch
password and the first-fetch window as the config. Names from Poly's UC Software 5.4.1
administrator and 2019 provisioning guides, the Edge E PVOS 8.5 guide and Wazo's UC Software 6.4
templates; not checked on a phone. Not served: Edge B (another format); unknown: whether the
phones trust the portal's certificate authority.

A Cisco on multiplatform firmware (`Cisco`, #85: 6800, 7800, 8800 and 9800 series; User-Agent
`Cisco-CP-8851-3PCC/11.3.7 (<mac>)`, matched on "cisco"; enterprise firmware out of scope) is
pointed at `<mac>.xml` (its own first file is named by its model, so `Profile_Rule` is set to
`https://<portal>/prov/$MA.xml` by hand or by DHCP option 66 or 160). Cisco's flat XML
(`<flat-profile>`, an element per setting, `ua="na"`): line 1 (`User_ID_1_`, `Auth_ID_1_`,
`Password_1_`, `Proxy_1_` domain:5061, `SIP_Transport_1_` TLS, expires 120,
`Secure_Call_Option_1_` Optional, NAT keep-alive every 20 s), a cell's edges as
`Outbound_Proxy_1_` and `Alternate_Outbound_Proxy_1_`; `Voice_Mail_Number` and
`Voice_Mail_Enable_1_`; keys as `Extension_N_` (1 for the line, else `Disabled`), `Short_Name_N_`
and `Extended_Function_N_` (`fnc=blf+sd;sub=<ext>@$PROXY;nme=<label>`), as many as the model has
(`Cisco.key_count/1`: 6821 and 7821 2, 6841 to 6861, 7841 and 9841 4, 6871 and 9851 6, 7811 and
7832 none, 8800 and 9861 10, the rest 16); the company phonebook as an XML directory service
(`/prov/pb/<mac>/cisco.xml`, `<CiscoIPPhoneDirectory>`, `XML_User_Name` and `XML_Password` the
phone's); `Time_Zone` `GMT+02:00` and `Daylight_Saving_Time_Rule` (`start=<month>/<day>/<weekday
1 Monday to 7 Sunday on or after the day; -1 the last>/<hour>`); fetching daily and on a
check-sync, `Profile_Rule` itself with the phone's password (`[--uid phone --pwd …]`). Names from
Cisco's administration guide for 6800, 7800 and 8800 MPP phones, its 7800 provisioning guide and
the MPP templates of Wazo and FusionPBX; not checked on a phone. Unknown: the 9800's User-Agent
and whether it takes the XML directory, whether the phones trust the portal's certificate
authority, the phonebook past one page (32 entries a page).

A Snom (`Snom`, #86: D series desk phones, M series DECT bases; User-Agent `Mozilla/4.0
(compatible; snomD785-SIP …)` or `… Snom M700 …`, matched on "snom") pointed at
`https://<portal>/prov/` asks for `snom<model>-<MAC>.htm`; a base also `<MAC>.xml` (a lower case
`<mac>.xml` is Cisco's or Snom's by the User-Agent). Both get Snom's XML settings
(`<settings><phone-settings>`, `idx` an identity, `perm="R"`): a desk phone's identity 1
(`user_name`, `user_pname`, `user_pass`, `user_host` the domain, `user_outbound`
`<host>:5061;transport=tls`, a cell's two edges as a comma failover list, `user_expiry` 120,
`user_srtp` on with `user_savp` optional, `keepalive_interval` 20, `user_mailbox` the voicemail
code); `<functionKeys>` from index 0, `line`, `blf <ext>|<pickup code>` (the company's `pickup`
feature code, now in `Core.provisioning_device/1`'s map and `Settings`' `pickup`) with its label,
or `none`, as many as the model has (`Snom.key_count/1`: D120 to D150 2, D717 3, D713 4, D315 and
D712 5, D375 12, the rest 16); the company phonebook as remote directory 1 (`extdir_url`,
`extdir_user`, `extdir_password`, hourly) in Snom's `<tbook>` 2.0 (`/prov/pb/<mac>/snom.xml`);
`timezone` a code from Snom's list (`priv/provisioning/snom_timezones.txt`, from Tancredi's Snom
template; a zone not listed gets none); `setting_server` `https://<portal>/prov/{mac}.xml` with
`http_client_user` and `http_client_pass` (a base's `http_client_password`) the phone's,
`update_policy` settings only, polling daily. A DECT base (devices sharing its MAC, each with its
handset number): server 1 (`user_host`, `user_outbound`, `srv_sip_transport` tls, `user_srtp`
and `srv_srtp_auth` on), extension N for handset N (`subscr_sip_hs_idx` N,
`subscr_sip_ua_data_server_id` 1, `user_mailnumber`), the others `user_active` off; no keys, no
phonebook, only a cell's first edge. Names from Snom's settings wiki, its M900/M700/M300
provisioning guide and the Snom templates of Wazo, Tancredi and FusionPBX; not checked on a
phone. Unknown: the HTTP login a desk phone sends for its settings, whether the phones trust the
portal's certificate authority.

A Unify OpenStage or OpenScape Desk Phone IP on SIP firmware (`Unify`, #67) fetches no file: it
posts WPI messages (`<WorkpointMessage>`, items as `<Item name index>`) to
`https://<portal>/DeploymentService/LoginService` (its DLS address with port 443, or DHCP option
43 sub-option 3 `sdlp://<portal>:443`), `ProvisioningController.workpoint/2`. Stateless, as in
Gemeinschaft 5: a message asking for something gets `ReadAllItems`; the phone's items (`reply-to`
ReadAllItems, with `mac-addr` and `device-type`) get `WriteItems` with its settings, or
`CleanUp` for a MAC that is no device here or a device of another brand (a model that is no
OpenStage or OpenScape; logged `not_unify`: WorkPoint has no password, so it would give anyone
another brand's account details); a device without a model takes the phone's `device-type` at its
first exchange; anything else `CleanUp`; each answer
(`<DlsMessage>`) repeats the nonce. The phone sends no password and takes any certificate, so
its SIP password goes only once, in the device's first-fetch window, which that closes (logged
`first_fetch`); later exchanges write the rest (`ok`); a new device password opens it again.
Read without an XML parser: a handful of known elements by pattern, at most 512 KB, any `<!`
(document type, entities) refused. The items: `e164` and `sip-user-id` the login, `sip-pwd`,
`sip-name`, `display-id-unicode`, `reg-addr`/`registrar-addr` the domain and 5061,
`sgnl-gateway-addr-user` the outbound proxy (a cell's first edge), `sip-transport-user` 2,
`reg-ttl` 120, `realm`, `voice-mail-e164`, `blf-code` the pickup code; keys by index from 1,
`function-key-def` 59 with `stimulus-led-control-uri` and `key-label` for a busy lamp, 0 for an
empty key, a line key left alone, as many as the model has (`Unify.key_count/1`: OpenStage 40 6,
60 8, 80 9, 20 none, the rest 16; the model from the phone's `device-type`); `sntp-tz-offset`
and the summer time items as they are at the exchange. Item names from Gemeinschaft 5 (run
against real phones) and Pentagrid's published messages; Unify's developer guide could not be
had. Unknown until a phone is here: TLS's value in `sip-transport-user`, SRTP's item, whether the
phones connect with the TLS nginx accepts, split messages (`fragment`), the time items.

**Events:** none yet.

**A company that moved to another cell** (#10): `provision_all(tenant_id)` tells all its phones to fetch their settings, which then name the new cell's portal (`tenants.moved_address`).

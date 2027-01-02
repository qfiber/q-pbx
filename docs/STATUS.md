# Status

**Version 1.0 released 2027-01-01** (`v1.0.0`); newest release: `v1.3.0` (2027-01-02).
**Current phase:** 4 — routing, recording, basic fax, Meow and migration (the 1.0 release): 4-30 and 4-29 (go-live) done: in production since 2026-12-03, two weeks without a critical alert met 2026-12-31 (alerts caused by an upgrade do not count). The Meow wake-up condition met (2026-12-19). Phases 1 to 3 done. Released as a beta from v0.2.0-beta.1 (2026-12-19): 1.0's features are in and its conditions met.
**Last updated:** 2027-01-02

## Phase 1 goal

From `docs/SPEC.md`, "Build phases", phase 1:

- One Mix project `qfiber/q-pbx` with boundary checks, CI building the FreeSWITCH and app
  packages, Ansible roles, single-server lab, wildcard certificate, health endpoint.
- Project memory files and the session hook; firewall module and helper.
- Tenants, plans, users, roles, 2FA, audit log, English and Arabic RTL portal shell.

**Done when:** a platform admin creates a tenant with a plan, a tenant admin logs in with 2FA
in either language, and an allowlist change reaches nftables through the helper.

## Task breakdown

Each task ends with tests passing and this file updated in the same commit.

| # | Task | Scope | Tests / proof |
| --- | --- | --- | --- |
| P1-01 | Repo and Mix project | `git init`; Phoenix app with LiveView, Ecto/Postgres, Oban; `boundary` configured; area folders `lib/qpbx/{core,events,firewall,notify,web}/` with `QPBX.<Area>` public API modules and a `README.md` each; `mix format`, Credo strict, Dialyzer; Commands section of `docs/DEVELOPING.md` filled in | A deliberate cross-boundary call fails `mix compile`; `mix test` green |
| P1-02 | Doc checks | CI script that flags a change to a module's public API module without a change to that module's `README.md` | Script tests (changed / unchanged cases) |
| P1-03 | Core: plans and tenants | `plans` (typed limit columns + JSONB `features`), `tenants` (`sip_domain`, `timezone`, `locale`, `plan_id`, `limit_overrides`); effective-limit resolution (plan + override); unique SIP domain under the platform base domain | Unit tests |
| P1-04 | Core: accounts, roles, audit log | `platform_admins`; `users` (one tenant each) with `user_roles` (tenant admin, tenant user); one-time setup links (minimal SMTP mailer in `QPBX.Notify` plus a CLI command); Postgres RLS safety net on tenant tables (moved here from P1-03: the first tenant-owned table is `users`), Argon2 hashing, session expiry, TOTP 2FA (required for platform admins), `audit_logs` written for every admin change | Unit tests: hashing, TOTP verify/replay, role checks, audit entry per change; RLS test proving a tenant-scoped query cannot see another tenant's rows |
| P1-05 | Portal shell (EN/AR RTL) | LiveView layout with `dir="rtl"` for Arabic, gettext `en` and `ar`, locale switch; login and 2FA pages; platform admin: create plan, create tenant with plan, create tenant admin; tenant admin: landing page and 2FA enrolment | LiveView tests for the full Done-when flow in both locales |
| P1-06 | Health endpoint | `GET /health` (200 `ok` / 503 `degraded`/`down`, no details); `GET /health/details` (token); checker runs every 10 s and caches. Phase 1 checks: PostgreSQL, disk space, Oban backlog, certificate expiry, FreeSWITCH event socket reachable, Kamailio JSON-RPC reachable. Trunk registrations report `not_configured` until phase 2 | Unit tests per check; endpoint tests for each status and for missing/bad token |
| P1-07 | `qpbx-fwd` helper | Separate Go service on a local Unix socket, three commands only (add to set, remove from set, replace set); validates every address and set name against an allowed list; cannot touch rules or chains; writes current nftables state to disk after each change; systemd unit with only `CAP_NET_ADMIN` | Tests for command parsing and validation (rejects bad addresses, unknown sets, extra commands); integration test against real nftables in a Debian 12 VM |
| P1-08 | Firewall module | `firewall_entries` (scope SSH/SIP/HTTPS/all, platform or tenant level, optional expiry, reason, author), audited; allowlist wins over auto-bans; removing the last management IP is refused; applies changes through the helper; PubSub broadcast to all nodes plus 60 s reconcile against the DB; expiry removal | Unit tests for rules; reconcile test with a fake helper; end-to-end test with the real helper |
| P1-09 | Ansible roles and playbook | Roles `kamailio`, `freeswitch`, `qpbx_app`, `postgres`, `storage`, `nftables`, `hardening`, `monitoring`; one `site.yml`; single-host inventory. Phase 1 depth: packages installed, systemd units with the spec's hardening, nftables default deny with named sets, PostgreSQL 16 on localhost, storage folder, unattended upgrades, AppArmor profiles in complain mode, `qpbx-fwd` installed. Kamailio and FreeSWITCH installed and running with minimal config (FreeSWITCH SIP on 127.0.0.1 only); real call config is phase 2 | `ansible-lint`; playbook run twice against a fresh Debian 12 VM with no changes on the second run |
| P1-10 | Certificates | Ansible role `certificates` with acme.sh, two modes: wildcard through DNS-01 (Cloudflare default, any acme.sh DNS provider) or per-hostname through HTTP-01 (portal, SIP name, provisioning, and each tenant domain on tenant create); reload hooks for the web server and Kamailio; expiry feeds the health check | Issuance against a local ACME test server (Pebble) in both modes; renewal hook dry run |
| P1-11 | CI | Format, Credo, Dialyzer, boundary, tests with a Postgres service; doc check from P1-02; build the app as a `mix release` `.deb` on Debian 12; build a FreeSWITCH `.deb` from source (SignalWire token as a CI secret) with only sofia, xml_curl, event_socket, spandsp, conference, callcenter, opus | CI green; both packages install on a fresh Debian 12 VM |
| P1-12 | Lab bring-up and Done-when | Run the playbook on the local Debian 12 VM lab (bridged to the host LAN; no IPv6 on that LAN yet) with the CI packages; run the three Done-when checks and record the results here honestly | Done-when results below |

Out of scope for phase 1, on purpose: the modules `telephony`, `edge`, `fax`, `storage`,
`integrations` and `provisioning` are created in the phase that first needs them,
not as empty stubs now. `notify` starts in phase 1 with only the setup-link mailer. Kamailio in-memory sync of firewall lists waits for phase 2, when
Kamailio gets its real config.

## Done

- A trunk address with spaces around it (#108, 2026-12-31): trimmed on save, saved ones cleaned by a migration; a call nobody replied to reads as `no_response`, not as an answer without an ACK.
- Registration trunks with strict carriers (#16, #106, 2026-12-31): a higher CSeq on the call resent with credentials, the account in From
  (`from_account`), SRTP required (`srtp`), a TLS Contact; and two bugs found on the way: calls out over TCP or TLS left over UDP, calls in
  got 404 (the request line has the trunk id; the number is now taken from To). Lab (`lab/done-when/carrier-registration.py`, a simulated
  carrier that refuses what voip.ms refuses, UDP and TLS with SRTP): 31/31. Not tried: a real carrier (the reporter's voip.ms next), fax over an SRTP
  trunk, an IPv6 registrar with these settings, a carrier that names the number called in the request line.
- Our address for a carrier (#128, 2027-01-02): `own_address` on a trunk, for a server behind NAT with a carrier on a private line (why: `docs/DECISIONS.md`).
  Found on the way: the answer to a change during a call named `127.0.0.1` in its Contact, for every phone behind NAT. Lab (`behind-nat.py`, two
  carriers on a private line, by address and by registration): 55/55. Not tried: a real carrier (the reporter offered), TLS or SRTP on such a line, failover.
- A single server behind NAT (#104, 2026-12-31): `qpbx_public_ipv4`, `QPBX_PUBLIC_IP` in the installer (why: `docs/DECISIONS.md`).
  Lab (`lab/done-when/behind-nat.py`, port forwarding in network namespaces): 29/29, real calls and audio between an outside phone, one on the
  private network and a carrier, both also over TLS, lamps, a trunk's registration, no private address sent outside. Not tried:
  a real router, a fresh installation behind NAT, fax, SRTP, trunk failover, own domains' certificates. A registrar on the private network gets the public address.
- Documentation for q-pbx.org/docs (2026-12-31): `docs/guide/`, 26 pages in the first five parts (start, install, platform, organization,
  phones). The setup pages followed in Chrome on a lab server with v0.2.0-beta.11 and a simulated carrier (28 checks): `*43`, an outside call
  and an emergency call on real SIP. Not followed: a fresh server, Let's Encrypt and own certificates, email, backups, calls in, desk phones, push.
  Still to write: the titles without a link in `docs/guide/README.md`. Found on the way: "Who can call what" said that no rules allow every number; they block all.
- Certificate mode `external` (#102, 2026-12-30): the operator's own certificate, handed over by `qpbx certificate`
  (`scripts/test/certificate_test.py`). Lab, a fresh server and its installer: a certificate without the right names refused before
  anything is installed; installed with a good one; a renewal during an encrypted call (920 packets back, none broken, nothing
  restarted), two wrong ones refused; to `per_host` (Pebble) and back: without a wildcard the companies keep their own certificates,
  with one they are dropped, a Let's Encrypt renewal leaves it alone, and a repair without the files keeps it.
  Not tried: a cell's other servers taking the copy, a certificate of a public authority.
- A cell's leader after a cut link (2026-12-30, `Core.Leader`): when a leader started anew just as the link to the other app server came back, its
  registration went over the other's there, before `:global` compared the two halves; that one kept its children and watched nobody, so both ran the
  once-per-cell work and it never took over again. Each now looks every 2 s whether the name is still its own. Two nodes with the link cut and healed
  while only one side had noticed: 178 of 180 rounds ended with two leaders before, none of 228 with it.
- The directory, step G-8, the standby (#9, 2026-12-30, `docs/DIRECTORY.md`): two directory servers and a witness in one inventory, by the
  cell's own data failover and app cluster, without Valkey; one name with two addresses, which a cell's requests try in turn
  (`Directory.Client`); a certificate challenge of one server answered through the other. The playbook refuses to make a directory of a server with companies
  before it changes anything. A server alone, a cell and a directory alone get the same files as before. Tested in containers with one cell (`ci/cell/directory.py`):
  a running directory grows without the cell joining again; the standby gone (changes wait up to 11 s), the primary stopped hard and cut off (its database
  moved in 29 to 36 s, everything lasting again after 39 to 53 s), no answered change missing; a server that cannot serve refuses its visitors by the firewall
  (`qpbx-directory-door`); cells compare their names with the next heartbeat after the database moved; the witness, the standby and the first server lost and replaced.
  `ansible/checks.yml` stops every server with nothing written on a wrong inventory (a fresh server first, two installations, a server with companies, an
  own database, no private network), for a cell by hand too. Open: an app that cannot reach the database for its first five starts stays stopped
  (`StartLimitBurst`) until someone starts it. Lab, three real servers over WireGuard (2026-12-30): a running
  directory grew into the pair, the first run stopped halfway; the primary's power cut in both directions: the database moved in 30 and 31 s, a cell's new
  names went through again after 38 and 57 s, its heartbeat after 46 and 97 s, all 80 answered changes there each time, the server back as a replica in
  15 s, and a phone's encrypted calls in the cell went on throughout. Both servers' certificates must be of an authority the cells trust: two self-signed
  ones are refused. Not tried: a certificate from a public authority, a restore of the pair. Not built: `install.sh` and
  `qpbx cluster` for a directory, an alert or a line in Server health for a standby that is missing or behind.
- An upgrade and the nightly file backup no longer get in each other's way (2026-12-29): on a server with S3 backups under a
  bucket lock, the automatic upgrade to beta.8 found restic's repository locked (exit 11) and rolled back. The
  prune repacked small young files and then retried deleting them against the bucket lock for up to two hours; it now
  repacks nothing under a lock (`--max-repack-size 0`), `qpbx-backup-config apply` and a restore read without a lock, and a
  backup first removes a dead server's lock. Reproduced and checked with restic 0.18.0 in a Debian 13 container
  (young files removed: 28 before, 0 after) and on the lab server (upgrade step under a running prune; backup and file
  restore after a prune killed halfway). Not tried: a whole server rebuilt with a dead server's lock left.
- The Ansible collections come from GitHub at fixed versions (2026-12-28): Ansible Galaxy was down for days (503), and with it
  CI, the call tests and the release bundle, which all installed them from there.
- The recording notice is part of the recording (#99, 2026-12-26): an announcement on a call in, and an extension's message on
  a call out, are recorded as the other party hears them and joined in front of the call's recording
  (`Call.Recorder`, `Recordings.Mp3`); forwarded and follow-me calls that are recorded play the forwarding extension's.
  A call transferred outside while it is recorded plays it too, and its recording starts anew with it.
  A message now plays whole to a party that answers just before the ring time ends. Lab
  (`lab/done-when/recording-notice.py`): 35/35, `announce.py` 10/10, `announcements.py` 8/8. Not tried: a cell whose
  FreeSWITCH is on another server.

- Recordings that must be kept (#98, 2026-12-26): the company's days at least (`tenants.recording_min_days`, Recordings page,
  `/v1/recording-retention`), respected by the storage limit (`Recordings.Space`), the nightly prune and the Remove button
  (`/v1` 409); storage used and left on the page and at `/v1/recording-storage`; alerts nearly full (platform limit
  `recording_storage_percent`) and when what must be kept does not fit. Lab (`lab/done-when/phase4-recordings.py`): 22/22.

- The directory, step G-5 part 1 (#9, 2026-12-26, `lib/qpbx/directory/README.md`): plans and prices, destination classes,
  prefixes, number format, special numbers, platform limits, email texts, currency, date format and clock are
  changed on the directory only. The heartbeat's answer has their version; a cell with another one takes all of it in one
  transaction or none, and from the first copy on only reads them (portal, `/v1` 409, commands). A copy that would let a
  refused call through, make an expensive number cheap or a risky class not risky, or leave a billed company unbilled is
  refused whole and says what the directory lacks (dashboard, `directory_status()`, `directory_cells()`).
  Another order of classes is refused too. While a copy is refused so, the cell's settings can be changed there.
  `directory_leave()` takes a cell out, its copies then its own, and each app server's nginx stops trusting the directory; a
  directory made anew at the same address counts as another. Tested through real nginx with a second database as the
  cell (`ci/roles/test.sh directory`), and on three lab servers, a directory and two cells (`lab/done-when/directory.mjs`
  23/23: settings, sign-in in Chrome, the directory down, a cell leaving). Not tried: a cell with several app servers, a
  real call after a copy. Part 2: resellers and admins.
- Plans limit a company's users and API keys (`max_users`, `max_api_keys`, 2026-12-26, #9): 1,000 and 100 unless the
  platform changes or empties them, wherever they are made (portal, `/v1`, single sign-on, SCIM). `Core.PlanLimit`
  replaces four copies of the check.
- The directory, step G-4, signing in (#9, 2026-12-26, `lib/qpbx/directory/README.md`): `/login` and
  `/reseller/login` on a directory ask for the email and send the person to their cell's own address, the email in
  the fragment; an unknown email gets a cell too. The cell's page leads back for a mistyped one. Signing out leads
  to the account's own kind of sign-in page; the session cookie is `__Host-_qpbx_key` in production. nginx limits
  `/reseller/login` as `/login`. Tested through real nginx (`ci/roles/test.sh directory`), in Chrome and Firefox,
  and on three lab servers. Not tried: Safari.
- The directory, step G-3, the front door (#9, 2026-12-26, `lib/qpbx/directory/README.md`): its nginx asks the
  app which cell a request is for (`/v1`, MCP, event stream, SCIM, provisioning) and passes it there over
  verified TLS with a certificate of its own, without the visitor's cookie; a cell takes the client's address
  only from that certificate, and its nginx learns the authority at the join, without the playbook. Tested
  through real nginx (`ci/roles/test.sh directory`) and in the lab on two servers with AppArmor (requests,
  `X-Tenant`, the cell down, both restarted). Not tried: a cell with several app servers, a CDN in front of a
  cell, real phones.
- The directory, step G-2, the index (#9, 2026-12-26, `lib/qpbx/directory/README.md`): a cell reserves slugs,
  domains, numbers, MACs, emails and key hashes in the directory before writing them (portal, `/v1`, imports,
  SCIM, single sign-on), releases them after the commit, and compares its whole list every hour. A name another
  cell has is refused as one taken here; with the directory down nothing new is added, the rest goes on. An
  installation in no directory does not change. A removed cell keeps its names until `directory_release`; a cell
  is told of 1,000 taken names an hour and holds 200,000 at most (platform limits, a directory's only); an email
  is one cell's in both kinds of account; an import stops when the directory does not answer, and run again
  adds the rest. Tested with one installation as directory and cell over HTTPS,
  four cells racing for the same names, and through real nginx (`ci/roles/test.sh directory`). Not tried: two real
  cells, a long list. Open: a cap on users and API keys per company.
- The directory, step G-1, its server (#9, 2026-12-26): role `directory` (PostgreSQL, the app without
  telephony, nginx checking the cells' certificates), refused beside any other role or server; the
  authority made before nginx (`QPBX.Release.directory_authority()`). `ci/roles/test.sh directory`: cells
  join and send heartbeats through real nginx; none, a self-made, a forged and a removed one refused.
  Found on the way: the playbook failed on a server alone with `media`, `data` or `witness` (the update
  checks' key, the portal's backup setup), fixed.
  Not tried: a real server, backups and a restore there, certificates other than self-signed. Not built:
  the installer and `qpbx cluster` for it, the standby.
- The directory, step G-1, the app's part (#9, 2026-12-25, `lib/qpbx/directory/README.md`): cells invited with
  a one-time token, joining with a certificate signed by the directory's own authority, a heartbeat from
  the cell's leader. Off unless `QPBX_DIRECTORY=true`. Left of G-1: a lab check.
- A cell with its master key in a key service (#8, #90, 2026-12-26): every app server holds the first one's wrapped
  copy. `lab/done-when/cluster-key-service.py` with the real AWS KMS and with OpenBao (`lab/tools/openbao.sh`): installed,
  grown, refused, a server lost and replaced, the whole cell lost and rebuilt (OpenBao 21/21 in one run; AWS the same steps in
  two). The playbook's own check of a first server without the app, or a directory, with a key service: not tried. Found on the way: no install with a key
  service got past Ansible's check of its settings; a dead server's database connections (kept two hours) left none for the
  other's Kamailio, which ended and was not started again; a server joining while Debian updated itself stopped. #90
  is closed with these two; Google Cloud KMS and Azure Key Vault are tested against stand-ins of their APIs only.
- Cells, faults fixed before release (#8, 2026-12-25), found by a code review and a security check of steps 1
  to 3: two moves of files to S3 at once could delete one; S3 keys were not tried; a first installation that
  stopped before etcd ran could not go on; a cell installed halfway could be upgraded; a removal could not
  be run again; certificates were copied as root and a missed copy never retried; etcd, Patroni and
  Sentinel took any local account; the witness held every secret; the removal did not say which keys still
  work; and, when these fixes were checked twice more, the certificates' account could become root through a
  link during an install, a rollback or a restore. `lab/done-when/cluster-faults.py` causes most of them. Not built: changing the master key; an alert
  when the S3 store stops taking files.
- Cells from the installer, step 3 (#8, 2026-12-25): a whole cell from its backups, as a single server that
  grows again. `lab/done-when/cluster-restore.py` 16/16: three servers lost, back on a fresh one in 4 minutes
  with the last change before the loss, then a cell again. Found on the way: an installer cell's backups
  failed as soon as the database was on another server than the first, and the others called them "not
  set up"; the restore wanted perfect health. Open: `qpbx restore` in place on a cell (it refuses and says
  how). Not tried: SFTP backups in a cell made by the installer (`ci/cell/test.py` covers the roles).
- Cells from the installer, step 2 (#8, 2026-12-25): `qpbx cluster remove` (calls drained, database and
  Valkey moved, its vote out of etcd and Sentinel; `--lost`), and a new server taking the place.
  `lab/done-when/cluster-remove.py` 21/21 on three VMs, after `cluster.py` 19/19 again. Found on the way: a
  server for phones only, invited by a single server, was installed at once and failed (it now waits for the
  cell's three votes), and the lab's simulated caller sent its Route headers in the wrong order, which only
  shows between two servers (`lab/tools/sipua_daemon.py`). Not tried: a removed server with only the
  media role.
- Cells from the installer, step 1 (#8, 2026-12-25, `docs/CLUSTER.md`): `qpbx cluster invite|status|apply`,
  `install.sh --join`, role `cell_net` (WireGuard), local files moved to S3. `lab/done-when/cluster.py` 19/19
  on three VMs: a single server with a company and phones grew into a cell, calls between its servers, a
  restart and a database failover. Found on the way: AppArmor kept the app from the S3 store's CA file, and
  changed firewall rules were loaded only at the end of a run; a former primary that held writes the other
  never got did not rejoin (Patroni could not log in to compare histories; `ci/cell/test.py` failed on it
  now and then and makes that case every time now). Open in #8: upgrades of a cell
  (`qpbx upgrade` refuses there; the ordered ones are #11). Not tried: `per_host` and `wildcard` certificates copied between real servers, NAT.
- Logs to an outside server (2026-12-24, `docs/LOGS.md`): next to call records, the audit log (from the
  database, in commit order, marked once sent) and the server's journal (rsyslog as a forwarder, root helper
  `qpbx-log-export`), with the log server's own CA. `lab/done-when/log-export.py`. Open: a cell's servers
  without the app do not send theirs.
- Single sign-on, S-1 (#92, 2026-12-24, `docs/SSO.md`): OpenID Connect per company (settings page,
  `/sso/<company>`, roles from groups, accounts at the first sign-in, "this way only" for users).
  S-2, SCIM 2.0 (`/scim/v2`): the company's directory adds, changes and disables users; a disabled user
  is signed out at once (also on the Users page and in `/v1/users`). `lab/done-when/sso.mjs` with a real
  Keycloak (SCIM by its documented requests: Keycloak does not send any). Not tried from Entra ID or Okta.
- 3CX import (#91, 2026-12-23): a 3CX 20 backup (made without a password) on the import page,
  `/v1/tenants/:id/threecx-import` and `QPBX.Release.threecx_import` (`Migration.ThreeCX`);
  holiday, break and closed routes become time conditions in front of each group, queue and menu.
  Tested on a real backup of a 3CX 20 lab system with a sample company (its trimmed copy is the
  fixture); `lab/done-when/threecx-import.py` 11/11 with real calls. Desk phones must be
  provisioned again: 3CX's login names are random. Not seen on a customer's backup yet. Also fixed: every
  import's report said "not taken" for greetings it had taken.
- Billing, B-4 (2026-12-23): `billing.mjs` 14/14 with real calls: talk time, lines, totals, CSV and page
  match the call records to the second. Its first run found two errors, fixed: a ring group's or
  follow-me's call answered by a phone was billed as an outside one, and a call an app restart cut
  loose was not billed. Billing now sums the records' legs to carriers, each with its own
  `destination_class`. The plans' minute caps and usage alerts counted
  such a group call too, and cut it off: fixed 2026-12-24. Billing's plan is done; the fix is in production since v0.2.0-beta.6.
- Callers' names that are not UTF-8 (2026-12-23, found on the lab server while checking B-3): the
  dialplan request was refused (the call failed) and one record held up all the others. Fixed;
  `phonebook.py` 10/10 with a real call named in Latin-1. On production since v0.2.0-beta.5; no record
  was held up there.
- Billing, B-3 (2026-12-23): the statements pages (platform and reseller), approval with a number,
  the approved ones as CSV and `/v1/billing/statements`; a month is worked out only once it is over.
  On production since v0.2.0-beta.5, no prices set.
- Billing, B-2 (2026-12-23): the calculation (`Billing.Charges`: by the day, plan changes,
  suspensions, included minutes, rounding by currency) and a draft statement per customer on the 2nd
  of the month, made again on demand.
- Billing, B-1 (2026-12-23, `docs/BILLING.md`): the currency, plan prices and discounts
  (Customers > Billing, `/v1/billing`), and the hourly record of each company's day that a month will
  be charged from. Not on a server yet.
- Brand in the diagnosis texts (2026-12-23): hints, the ladder's column, registration states and
  advice, and the text download say the reader's product name (`Core.brand/1`), also in `/v1`; so do
  the authenticator app's entry, a passkey's name and test notifications.
- Benchmarks (2026-12-19, v0.2.0-beta.1; q-pbx.org/benchmarks, with the raw logs): a fresh start
  before each test, CPU and memory read from the hypervisor (the vCPU's time less KVM's halt
  polling). On 1 vCPU / 1 GB: 100 G.711 calls (807 MB), 100 recorded (929 MB of 967), 50 Opus to
  A-law; on 2 vCPU / 2 GB: 200 G.711, 200 recorded (1,312 MB of 1,974), 100 Opus to A-law. No
  failed call, MOS 4.49 or better. Without restarts between tests the 1 GB server ran out of memory
  and the kernel stopped the app (100 recorded calls, then on the way to 200). Encrypted
  calls (`load.py --phones`: phones on TLS calling each other, SRTP on both legs): 2 vCPU / 2 GB
  carried 200 (51% CPU, against 25% for the same calls in plain RTP), 150 recorded (49%) and 200
  recorded with no CPU to spare (79%, 99% at the busiest); 1 vCPU / 1 GB carried 100 (863 MB), but
  ran out of memory with 100 recorded (27 of 200 calls failed, the app killed and restarted).
  Recorded calls, encrypted or not, now and then carry 20 ms of silence from FreeSWITCH in place of
  the voice (up to 0.2% of the packets compared). `load.py` now also measures the audio coming back to the far end,
  and samples the server without starting a command of the app's.
- `load.py` reviewed (2026-12-19): a duplicated packet at the far end counted as 65,535 lost and a
  late one as lost (the published runs all show 0 lost: unaffected); a run that fails or is
  interrupted now removes its company, plan and firewall entry, and says so when it cannot. Lab:
  SIPp calls, phones with SRTP, and an interrupted run leaving nothing.
- The installer repairs a server whose app is stopped (2026-12-19): the check for other programs
  on its ports runs only before the first install's answers are saved. Lab: Kamailio's
  configuration deleted and the app stopped, all back in 57 s.

- 4-19 Hardening and capacity (done, 2026-12-01):
  - AppArmor in enforce mode for the app, FreeSWITCH, Kamailio, nginx and qpbx-fwd. What
    complain mode logged on the lab over five boots was added, each with its reason (tenant
    certificates for the expiry check and TLS by domain, the outbound CA file, the system prompts,
    the fax converters, FreeSWITCH's xml_curl files in its private /tmp, GSSAPI's folder, Ansible's
    `kamailio -c` check, nginx's master capabilities). The converters (`timeout`, `prlimit`,
    `tiff2pdf`, `tiffinfo`, `gs`) inherit the app's profile: the services run with
    NoNewPrivileges, under which a switch to their own profile is refused. With enforce on, the
    whole call suite passed on the lab (63 of 63: fax both ways, push, webhooks, IVRs, recording);
    the kernel refused one read (`/etc/papersize`, by ghostscript), now allowed. CI cannot check
    this (its container has no AppArmor).
  - Kamailio: IP trunks' carriers (their addresses, as routing recognises them) skip the flood and
    per-minute limits, as the platform allowlist does: a busy carrier sends many INVITEs from one
    address and was limited to 30 a minute, then banned.
  - Load test (`lab/load/load.py`; the lab server: 4 vCPU (i5-13600), 4 GB): SIPp on the backup VM
    as a carrier at both ends, every call two legs through Kamailio and FreeSWITCH with G.711 audio
    both ways. 120 concurrent calls for 90 s (240 calls): all answered; the server 90-98% idle,
    FreeSWITCH 10-20% of one core, about 900 MB used; MOS 4.5 on all 480 legs, no loss. 300
    concurrent (540 calls, 60 s): all answered; 75-90% idle, FreeSWITCH under 50% of one core; MOS
    4.49 at worst, loss 0.5% at most. The spec's sizing (8 vCPU, 16 GB for 100+) holds with room;
    not measured: Opus transcoding, recording and fax under load, TLS/SRTP phones.
  - Call quality alerts: each stored leg with poor audio (loss 3% or more, or MOS under 3.6, the
    hints' rule, from FreeSWITCH's RTP and RTCP counters) is announced (`CallQuality`); 3 within 15
    minutes for a tenant raise "Poor call audio" for its admins (repeats grouped).

- 4-18 FreePBX importer (done, 2026-12-01): a new area, `QPBX.Migration` (the user's choice),
  reads a FreePBX 15-17 backup (`.tar.gz` from its Backup module) without unpacking it and
  carries into a tenant: extensions with one device each, keeping FreePBX's SIP secret (login =
  the extension number, so phones need only the new server and domain), voicemail boxes (PIN,
  email, attach) and greetings, ring groups, IVR menus with their recordings, time conditions
  (hours and weekdays), and the destinations of the tenant's numbers. A dry run first, item by
  item (new, already here, with notes, not carried over, and why); then the import, which can be
  run again (it skips what exists). From the tenant's platform page (upload up to 200 MB), the
  API (`POST /v1/tenants/:id/freepbx-import`) and on the server (`QPBX.Release.freepbx_import/3`
  through `bin/qpbx rpc`). Checked against the production FreePBX 17.0.33 backup (copied to a
  private folder, never into the repository): 4 extensions with their secrets, the ring group
  (a member that no longer exists left out), the IVR with its recording, the main number to the
  ring group; the second number reported as not on this server yet. That backup showed that
  FreePBX keeps DIDs as the carrier sends them (a national number without its 0): the importer
  reads that form too. Tests use a made-up backup in the same layout covering mailboxes, weak
  PINs, greetings, IVR keys, time conditions, outside ring group members and unsupported
  destinations. Found on the way: voicemail's audit entries failed under row-level security
  when the actor was not a tenant user (a platform admin); audit entries now take the tenant
  from their details as well. Not imported: queues, announcements, custom destinations, call
  recording rules, FreePBX portal users (reported, or to invite).

- 4-17 Meow, mobile wake-up (done, 2026-12-01; redesigned at the user's request: as the FreePBX
  Meow Push module does it, nothing of Meow built in, no QR login, no RFC 8599, no relay
  changes). Routing > Mobile app: the company's own relay token (made in the Meow licence portal
  for its SIP domain; write-only, shown by its first 8 characters, sent only to the gateway host
  it was saved for), the wait (3 to 30 s, 10 by default), ringing while it waits, "Check with the
  gateway", and the extensions to wake (also a switch on each extension's page; API
  `/v1/push-settings`, an extension's `push_wake`). A call to such an extension: the wake-up
  (call token `qpbx-<call id>`, the caller; at most 6 a minute per extension), ringing to the
  caller, the dial at once with `X-Meow-Push` (an open app rings now); a dial that reaches no
  phone waits for the extension to register and dials again; nothing in time: the cancel
  (`timeout`) and the no-answer steps; the caller hanging up: the cancel (`caller_gone`).
  Kamailio now reports renewals to call control too (a woken app often keeps its contact), and a
  phone behind NAT over TCP/TLS whose connection is gone fails at once instead of being
  connected to. The platform setting keeps the provider, the gateway's address and notification
  pushes (the platform token of 4-16 is gone, and so is `sipDomain` in the requests: each
  tenant's token names its domain, as on FreePBX). Lab (call suite section `push`, the HTTPS
  receiver as the gateway, SIPp as the app): the wake-up 0.7 s after the call with the tenant's
  token; the first dial finds no contact; the app registers 1.7 s later (1 s of it the test's
  own pause); the call rings it with the same token and is answered. Still to do with a real
  phone: a closed Meow app on Android and iOS through the real relay (needs a tenant token from
  the licence portal); a stale TLS contact (a killed app) is covered by the Kamailio change but
  was not reproduced in the lab (SIPp phones use UDP). Ring groups ring members' phones directly,
  without the wake-up.

- 4-16 Push (done, 2026-12-01): mobile push behind one behaviour (`QPBX.Notify.Push`), the
  provider a platform setting (Administration > Settings > Mobile push: off or a push gateway,
  its address (empty: qFiber's), the token, write-only and dropped when the address moves to
  another server, notification pushes on or off, "Check with the gateway"). The gateway adapter
  follows the Meow relay's protocol (wake with the call token and caller, cancel with a reason)
  and adds the tenant's SIP domain to every request and a notification request; filtered to the
  relay's character sets, 3 s at most, a breaker after 5 failures in a row. Notification pushes:
  a person's third channel, for users with an extension, missed calls, voicemail and warnings,
  when switched on. Tests against a fake HTTPS gateway. (Changed in 4-17: no platform token and
  no `sipDomain`; each tenant has its own token.)

- 4-15 Incoming call rules (done, 2026-12-01): Routing > Who can call in. Calls from outside
  are let in, blocked or sent elsewhere (any destination: voicemail, an IVR, hang up...) by
  who is calling, for the whole company or one number: callers by a pattern written as in the
  dial rules, private callers (withheld, no caller ID, or not a number), or everyone else. The
  most exact pattern wins (the number's own rule before the company's), then the private rule,
  then everyone else; no rule: let in. Quick buttons: "let in only the callers listed" (everyone
  else blocked) and "block private callers". "Try a caller" answers in a sentence with the
  rule. A blocked caller is refused (603) without a message; blocked and sent calls carry the
  rule in the call history. API `/v1/incoming-rules`, `POST /v1/incoming-rules/check`. Lab
  (call suite section `incoming`, real SIP): an allowed caller answered, the blocked one
  refused (603), a private one sent to hang up, both rules in the call records. Also fixed in
  the suite: the time-condition and IVR sections relied on the ring-group section for the
  extension ids (they failed when run alone).

- 4-14 Extension call types (done, 2026-12-01): an extension takes voice only (as before), fax
  only or voice and fax (Extensions > an extension > "Calls it takes", shown when the plan
  includes fax; API `call_type`, `fax_box_id`). Fax only: every call to it is received as a fax
  into the chosen fax box, without listening first and without ringing phones (forwarding and
  do not disturb do not apply). Voice and fax: the call is answered with ringing while
  FreeSWITCH listens 6 seconds for a calling fax machine's tone; heard, it becomes a fax into
  the box; otherwise the phones ring as usual (the caller keeps hearing ringing; the call
  counts as answered from the start). No box (deleted) or no fax in the plan: voice only. Lab:
  the fax peer's 2-page fax to a number pointing at a fax-only extension and then at a mixed
  one: both received, the mixed one after "fax tone heard". A voice call to a mixed extension
  (no tone, the phones ring) was tested with the fake FreeSWITCH only. Ring groups ring their
  members' phones whatever the call type.

- 4-13 Fax sending (done, 2026-12-01): Team > Faxes has "Send a fax" (a fax box to send from,
  the number as dialled, a PDF or TIFF up to 20 MB); the API takes the same as
  `POST /v1/faxes?to=…&fax_box_id=…` with the document as the body. The fax is logged as
  queued and sent by a job (queue `fax`): the document becomes a fax TIFF (ghostscript at
  204x196, A4, in a limited process), the number goes the way a call would (dial rules, the
  route, its trunks in order with failover, call admission, minutes), the box's number is the
  caller ID and fax ident, and `txfax` sends it with the trunk's fax settings (T.38 mode t38,
  t38_passthrough or g711, and ECM; now also used when receiving). Busy, no answer and failures
  are tried again as the box says (tries, minutes between; 3 every 5 minutes by default);
  refusals (a dial rule, the plan) are final. The end is logged (pages, remote station,
  duration, result), emailed to whoever sent it (editable template "Fax sent or not") and
  announced (`fax.sent` or `fax.failed` webhooks, `FaxSent` event). Plans can cap the fax pages
  sent per month. The inbox shows both directions and each fax's state (waiting, trying again,
  sent, failed). Lab: a 2-page PDF through the API reached the fax peer with 2 pages in 23 s,
  ECM. Not done: JPEG and PNG documents (4-24); a retry after a real busy or no answer was
  tested with the fake FreeSWITCH only.

- 4-12 Fax receiving (done, 2026-12-01): fax boxes (Routing > Fax boxes: name, who gets each
  fax by email, which users see its faxes besides admins, how long they are kept) as a
  destination anywhere a call can go (numbers, IVR keys, time conditions, ring groups' no
  answer, the call-flow editor). A call to one is answered and received (`rxfax`; T.38 followed
  when the sender asks); the fax becomes a PDF (`tiff2pdf` in a limited process), is stored
  encrypted, logged (sender number and station id, pages, duration, result; a failed fax with
  its reason), emailed to the recipients with the PDF attached (editable template "New fax"),
  and announced (`fax.received` webhook). The fax inbox (Team > Faxes, also for users a box
  names) lists them live, opens and downloads the PDF; admins remove them. Retention per box
  and the plan's fax storage (oldest documents first). API: `/v1/fax-boxes`, `/v1/faxes`. The
  plan must include fax. Lab: a second FreeSWITCH on the backup VM (the fax peer,
  `ansible/fax-peer.yml`, lab only) faxes 2 pages to a number through Kamailio as a carrier;
  received in 20 s with ECM, kept as PDF, its email queued. CI cannot reach a fax peer yet (the
  fax section reports SKIP there); fax both ways in CI is 4-21. Email-to-fax is planned for
  phase 7 (the spec has the plan).
  Found and fixed on the way, affecting every call: FreeSWITCH's SIP profile had no media
  timer (`rtp-timer-name`), and this build then reads audio only when a packet arrives, so
  prompts, digit timers and fax waited for the far end to send first (the silent test caller
  that held a message for minutes in 4-9, the IVR timers that needed audio in 4-4). Two
  FreeSWITCH instances faxing each other exchanged no audio at all until it was set. Also: the
  call suite's section helper was shadowed by a check's variable (`want`), which broke CI's full
  run of 4-11 (renamed); the platform's trace view crashed on a leg without a tenant (fixed).

- 4-11 Hints and registrations (done, 2026-11-30): a call's diagnosis starts with "What
  happened" in plain language, most serious first, saying what to do: no audio reached Q-PBX
  from a phone (turn off SIP ALG; it announced a private address), no audio either way, behind
  NAT and corrected (nothing to do), poor audio (loss, MOS), the answer never confirmed (the
  32-second drop: NAT or SIP ALG), audio stopped, a carrier's or phone's refusal by its code
  (404, 480, 486, 488 codecs, 403, 401/407 trunk login, 5xx; "the call then went out through
  the next trunk" when failover saved it), a party that never answered, a password never sent
  or wrong, a dial rule; "Nothing unusual" otherwise. Each device has a registration history
  (Extension > Registration history): its state ("Registered until", "Not registered since: the
  device stopped renewing", "the last attempt failed") and attempts with address, phone model
  and result (registered, wrong password, unknown login, refused, rate limited, no answer:
  "banned" when the address is). The call history filters "Only calls with a problem". API:
  `hints` in `/v1/calls/:id/trace`, `/v1/extensions/:id/registrations`, `problems=1`. Lab: each
  case made with SIPp (one-way audio, no ACK, a carrier's 503 before failover, a wrong password)
  shows its hint. Testing changed with it: the call suite runs by sections (`--only`; the whole
  suite at the end of a phase and in CI) and a deploy can be limited (`--tags app`), a fix-and-
  retest round about 4 minutes instead of 30. Found on the way, in the suite itself: its API
  helper passed URLs to the shell unquoted, so a query's parameters after the first `&` were
  dropped (checks with several filters tested less than they said); a new check had reused the
  name of the results list, hiding two failures; and the 4-10 checks had landed in the cleanup
  block. All three fixed.
- 4-10 SIP capture and ladder (done, 2026-11-30): every call has a diagnosis page (Calls >
  Diagnose, `/app/calls/:id`; platform admins `/platform/calls/:id` by call id): what each leg's
  audio did in plain numbers (packets received and sent, loss, jitter, MOS, codec, the address
  the phone announced against where its audio came from, "No audio arrived from this side"),
  and the SIP ladder (a column per party: the phone or carrier, Q-PBX, FreeSWITCH for platform
  admins; a row per message, timed from the first; each opens to the full message). Text and
  pcap downloads; `GET /v1/calls/:id/trace` (json, text, pcap). Kamailio mirrors SIP as HEP3 to
  the app on the loopback; only messages of a tenant's calls and registrations are kept,
  digest secrets removed, for the plan's `SIP traces kept (days)` (7 when empty). Plain-language
  hints and the registration history come in 4-11.
- 4-9 Dial rules (done, 2026-11-30): "Who can call what" (`/app/dial-rules`, Routing menu).
  Rules allow or block numbers written the way people dial (`052XXXXXXX`, `00.`, `0[2-4]X.`;
  live examples of what a pattern matches, a legend, mistakes explained in words), for
  everyone, a permission group or one extension; the most specific wins, then the most exact
  pattern, so order never matters. Presets (block abroad, block all outside numbers, mobiles
  only for Israeli numbering). "Try a number" answers in one sentence ("0521234567: allowed by
  the group's rule “Mobiles”. It goes out on the route Israel through Bezeq.") from the same
  code and snapshot as a real call. Every path to a carrier is checked: dialling, click-to-call,
  the extension's own forwarding and follow-me (so `*72` cannot get round a block), ring groups
  and number destinations (everyone's rules). A blocked caller hears "you do not have
  permission" (early media) and gets 403; the call record and the audit log name the rule.
  API: `/v1/dial-rules`, `/v1/dial-groups`, `POST /v1/dial-rules/check`. Changed on the way: a
  forward that cannot be taken now goes to voicemail instead of ending the call; a message
  played before ending a call (a refusal, "not available", a feature code's answer) ends it
  within 20 seconds even when the phone sends no audio (FreeSWITCH paces the message by the
  caller's audio; a test caller without audio held the call for minutes). Lab: a
  blocked number refused without reaching a carrier, then allowed by 101's own rule. Later:
  rules by time of day, a PIN to override, spend per user. Known: a carrier call that an
  extension transfers out follows everyone's rules, not that extension's.
- 4-8 Visual call-flow editor (done, 2026-11-29): `/app/numbers/:id/flow` (a "Call flow" link on
  each number) draws the number's routing as a tree: time conditions (open, closed), IVR menus
  (each key, "add a key", no key, wrong keys), ring groups (members, nobody answers), down to
  extensions, voicemail, outside numbers or hang up; a menu already on the way is shown as
  "back to", not again. A palette (searchable) lists every place a call can go: drag an item
  onto a branch, or click it and then the branch (touch, keyboard); a branch's × sends it
  nowhere (an IVR key is removed); each box links to its form. Changes go through the same Core
  functions and checks as the forms (`QPBX.Web.CallFlow`). Fixed on the way: removing an IVR's
  last key was ignored (the form and the API). Outside numbers are set in the forms.
- 4-7 Recording (done, 2026-11-29): `/app/recordings` (everyone: play and download; admins also
  remove and set the rules), `/v1/recordings`, `/v1/recording-rules`,
  `POST /v1/calls/:id/recording`; webhook `recording.ready`; the call history links each
  recorded call. Always, never or on demand (`*1` during the call, or the API) for the company,
  an extension or a route, the most specific winning; only with the plan's `recording`
  feature; MP3, encrypted; the oldest removed past the plan's storage. Lab: the SIPp suite 39/39
  with three new checks (always: a real call stored as an 11 s MP3 and played through the API;
  `*1` pressed by the caller; the API on a live call). Found on the way and fixed: the file was
  read before FreeSWITCH finished writing it; `*1` raised an event of the wrong kind, reached both
  sides' bindings (start then stop at once), and ran seconds late unless inline. Seen once, not
  explained: a recording started through the API in the same instant the caller pressed a key
  left no file.
  Also from phone tests on the same day: feature-code prompts were cut off by the hangup (the
  "say it, then hang up" sequences now wait, `event-lock`); a call to an extension with no
  phone online and no voicemail now hears "not available and does not have voicemail" instead
  of silence; an extension can no longer forward to itself (a loop that ended in "no route").
- Form error messages in every language (2026-11-29): the project's own validation messages
  ("is not this tenant's", "clashes with *72", ...) were shown in English in Arabic; all 61 are
  now listed in `QPBX.Web.ErrorMessages` and translated, and a test fails when a message in the
  code is missing there (varying parts are bindings such as `%{code}`, never built strings).
  Recording also checks, after each start, that FreeSWITCH attached it to the call, tries again
  once and logs what FreeSWITCH said when not (the case seen once in 4-7, not reproduced in ten
  controlled tries). Both went into the 4-7 commit by mistake, before their own checks; checked
  afterwards: the full gate, and the lab's call suite.

- 4-6 Call parking (done, 2026-11-29): `/app/parking` (the calls parked now, live, and the
  settings) and `/v1/parking`, `/v1/parking/calls`; webhooks `call.parked` and
  `call.retrieved`. Transfer to 70 (first free slot) or straight to a slot (71-78); dial the slot
  to take the call; after 45 seconds it rings whoever parked it; the parked caller hears the hold
  music; each slot's lamp lights for phone keys watching it. Lab: the SIPp suite 36/36 with three
  new checks (a call transferred to 70 parked in 71 by 102 and taken by 101 dialling 71, the slot
  free again; one left in 72 rings 102 after the timeout). Not checked yet on a desk phone: a key
  watching a slot lighting.

- 4-5 Feature codes (done, 2026-11-28): `/app/feature-codes` and `/v1/feature-codes`. FreePBX's
  defaults, editable per tenant: voicemail `*97`, echo `*43`, do not disturb `*78`/`*79`/`*76`,
  forwarding all `*72<number>`/`*73`, busy `*90`/`*91`, no answer `*52`/`*53`, pickup `*8` (any
  ringing extension) and `**<extension>`, the office-closed switch `*28<code>`. Lab: the SIPp
  suite 33/33 with four new checks (do not disturb on and off, forwarding on and off, said back
  and saved; a carrier call ringing 102 picked up by 101 with `**102` and with `*8`, the ringing
  phone cancelled, the call ending cleanly when the picker hangs up). Park and retrieve move to
  4-6, recording on demand to 4-7.

- My account and recovery codes (2026-11-28, from review): a "My account" page for everyone
  (name and language, password, 2FA on a new phone, on, or off for tenant users, recovery codes,
  sessions); ten recovery codes handed over when 2FA is set up, each signing in once in place
  of the 6-digit code; "Reset 2FA" for admins next to "New setup link" (portal and API).
  Password resets stay with admins (a setup link); there is no self-service reset.
  Accounts that set up 2FA before recovery codes existed see a warning to make some. The 2FA
  part is rows (authenticator app, recovery codes, turn off) whose action asks for the
  password in place when clicked.
- Branded HTML emails (2026-11-28, from review): every email has the Q-PBX logo on the brand
  colour, a heading (an alert's title under its severity, in its colour), the text, one
  button for its main link, and a footer saying why the person gets it; right to left in
  Arabic; plain text beside it. The emails page previews the real HTML as you type.

- Language menu, credit, editable emails (2026-11-28, from review): the top bar's languages are a
  dropdown, each in its own script (ready for community languages); "Q-PBX by qFiber"
  (q-pbx.org), the version and the source code link (AGPL-3.0 section 13) at the bottom of the
  sidebar and under the sign-in card, with the commit the server was built from (linked to
  GitHub) instead of a version number; platform admins reword every email per language at
  Administration > Emails (`/v1/email-templates`) with a preview, or put it back; emails carry
  no credit.

- 4-4 IVR (done, 2026-11-28): `/app/ivrs` and `/v1/ivrs`. A greeting (an uploaded prompt or
  a system one), keys 0-9, * and # to any destination, menus inside menus (a wrong key replays
  the menu it was pressed in), direct dial to extensions, how long to wait and how many times
  the menu plays; no key or a wrong key plays it again (a wrong key first hears the menu's own
  wrong-key message), then the call goes to the timeout or wrong-key destination, or hears
  goodbye. Music on hold: one of the tenant's prompts, marked on the prompts page
  (`PUT /v1/prompts/hold-music`), played to callers on hold and, when a menu asks for it, while
  a key's destination rings (else a ring tone; an answered caller heard silence before).
  FreeSWITCH now takes key presses as SIP INFO too (`liberal-dtmf`). 16 new tests (426 in
  all). Lab: the SIPp suite 29/29 with six new checks (two menus through the API; key 1;
  a nested menu; a wrong key in it replays it, its message heard once; direct dial; the hold
  music set on the live call for hold and while connecting). Not yet checked in the lab:
  nothing pressed through the last try (unit tests only; SIPp sends audio for 7 s at a time),
  and a phone pressing hold to hear the music (the variable is checked, not the sound): try it
  on the Grandstream. After review: the destination picker offers every kind even when there
  is nothing of it yet (before, "An IVR menu" was hidden on a tenant with one menu), and says
  so with a link to create one.

- 4-3 Time conditions and holidays (done, 2026-11-28): `/app/time-conditions`,
  `/app/holidays`, `/v1/time-conditions` (with `POST .../override`) and `/v1/holidays`. Weekly
  open hours in the tenant's time zone (a range past midnight ends the next day), one holiday
  list per tenant that each condition follows or ignores, an open and a closed destination,
  and a "closed now" switch in the portal, the API and from a phone (`*28<code>`, which says
  "enabled" or "disabled"). Numbers, ring groups and other destinations can point at a
  condition. 14 new tests (410 in all), including time zones, the October clock change,
  overnight ranges and holidays by local date. Lab: the SIPp suite 23/23 with four new checks
  (a condition made through the API; open, the number reaches the open destination; `*285`
  from a phone closes it; closed, the number is refused as set).

- 4-2 Ring groups (done, 2026-11-28): `/app/ring-groups` and `/v1/ring-groups`. All at once,
  one after another, or taking turns (round robin); a ring time for the group and, optionally,
  per member; members are extensions (their phones; skipped on do not disturb) or outside
  numbers (out through the routes, checked by call admission); where the call goes when nobody
  answers (any destination, or refused). Phones dial a group by its number; extensions and
  groups share the short numbers. Numbers and other destinations can point at a group; the
  destination picker is now one shared component (`QPBX.Web.DestinationFields`). 13 new tests
  (396 in all). Lab: the SIPp suite 19/19 with three new checks (a group made through the API;
  one after another, the busy member skipped and the next answering; a number pointed at the
  group, nobody answering, its voicemail answering); the portal check 15/15.

- 4-1 Destinations and prompts (done, 2026-11-28): one destination kind for wherever a call
  goes (`QPBX.Core.Destination`: extension, straight to an extension's voicemail, an outside
  number, hang up; ring groups, IVRs, time conditions and fax boxes join with their tasks),
  routed by `QPBX.Telephony.Destinations`; numbers use it, and the numbers page shows only the
  fields of the kind picked. A prompt library per tenant (`/app/prompts`, `/v1/prompts`): WAV
  or MP3 uploaded as is (FreeSWITCH plays both), encrypted, listened to in the browser, and 19
  curated English system prompts (the full sound set has joke prompts, never offered). 8 new
  tests (383 in all). Lab: the SIPp suite 16/16 with two new real calls (a number straight to
  voicemail answered; a number set to hang up refused, 480). Found in the lab: numbers reach
  routing as `%Did{}` structs and `did[:field]` broke every inbound call; fixed with
  `Map.get`, and a router test now uses a struct.

- Repeated notifications (2026-11-28, from a lab report): a trunk that stayed down produced a
  "Repeated" notice after every app restart (the trunk monitor sees it again, the open alert
  counts a repeat), even after it was acknowledged. Now repeats are counted without telling
  anyone when the alert is acknowledged, or when it is a condition (trunk or service down,
  phone offline, disk, certificate, backups, job backlog); attacks and fraud still repeat
  their notice at most every 15 minutes. The notifications page shows one row per alert with
  how many notices ("×4", first at 16:57); marking it read marks them all. 2 new tests (377
  in all).

- Proof-of-work strength (2026-11-28): platform admins choose how hard the built-in sign-in
  check is (light, normal, strong, very strong, maximum: 30,000 to 1,500,000 numbers a browser
  searches; normal, 60,000, stays the default; changed 2026-12-08, see above), shown only while proof of work is the check;
  also `pow_max_number` in the API. Times on the labels are a typical computer's (measured in
  Chrome on a fast desktop at about half of them).

- Platform settings page (2026-11-28): Administration > Settings for outgoing email (mail
  server, port, login, password, sender; a "send a test email" that answers at once, the
  reason in plain words when it fails) and the sign-in check (proof of work, Turnstile,
  Friendly Captcha, Captcha.eu or none, with site key and secret). An empty field uses the
  installation's value (Ansible), shown as its hint; passwords and secrets are encrypted,
  never shown or audited, and an empty one keeps the saved one; changes apply to the next
  email or sign-in. Also in the API (`/v1/platform-settings`). 4 new tests (375 in all; lab: the test email through the installation's server and a portal-set one, a refused server reported in plain words, the sign-in check switched from the settings and back).

- Audit log made readable (2026-11-28, from a lab report): entries read as sentences ("Dana
  Levi turned on two-factor authentication", "System (lab) created extension 104 Lab") with
  the changed values as tags; each entry now keeps the names of who, what and which tenant
  as they were (migration `audit_labels`), so a removed account no longer shows as "Removed
  account" and a removed tenant's entries show "Acme Dental (removed)" instead of "—". The
  "Removed account" in the report was right but unhelpful: the lab's screenshot run removes
  its tenant and user afterwards. Pages of 25 with a search. Found in the lab: a change
  holding a list of maps (a trunk's addresses) crashed the page; fixed, with a test. 1 new
  test (371 in all). Entries written before this change keep the old fallbacks.

- Alert delivery review (2026-11-28, from a lab report): "who was told" is one row per person
  or address with each channel and its state, a summary ("36 recipients · 36 sent · 36
  retrying") and a search; an alert email whose last attempt fails is now given up (it stayed
  "Retrying" forever); email errors are kept in plain words ("The mail server refused the
  connection.") with the raw reason beside them. The long list in the report was real: 39
  platform admins left over by the lab checks each got the alert; the checks now remove the
  admins they create, and the lab's leftovers are gone. 1 new test (370 in all).

- Shared portal components (2026-11-28): `QPBX.Web.UI` (avatar, chip, section, field group,
  form actions, setup link, alert and call tones) and `QPBX.Web.PagedTable` (search, pages of
  25, empty box, opening on a just-saved row) used by every list page: tenants, plans,
  numbers, numbering, trunks (with each trunk's live status), platform admins, firewall, SIP
  protection, fraud, users, extensions (phones online), routes, office IPs, webhooks and their
  deliveries, voicemail, API keys, sessions, alerts, notifications; forms in titled sections
  (extension, my extension, mailbox, trunk, routes, protection, fraud, notification settings);
  call records and the audit log keep their server paging, restyled. Plans: a New plan button;
  new and edit forms on their own pages. Plan editing, reported broken in the design review
  (the edit form sat under the list), works since this change (confirmed in the portal; the
  exact cause was not isolated). Local package builds reuse the voice prompts package
  already in `out/` (its version is pinned). 2 new tests (369 in all). Lab: screenshots
  reviewed, phase 1 check and 2-2 portal check passed.

- Tenants and plans pages restyled (2026-11-28): the tenant list with search, a tile, the
  domain and plan per row; the new-tenant form in two sections (company, first admin); a
  tenant's page with its settings in sections (details, usage alerts, limits grouped as
  accounts, calls at the same time, outbound minutes, storage, API and a class-by-period
  grid of minutes), its users with their actions, adding an admin; plans listed with
  minutes, destinations, features and how many tenants use each, the same grouped limits in
  the form, destination classes as checkboxes. Pages of 25 for tenants and plans (the page in
  the URL; after a save the list opens on the page that holds it). The table's action column
  no longer cuts off its buttons. Lab scripts drive Chrome at a desktop size (below 1024 px
  the menu is the phone's slide-in panel). 4 new tests (367 in all). Lab: phase 1 check 8/8,
  2-2 portal check 15/15, screenshots reviewed.

- 3-13 follow-up (2026-11-28, from review): the light theme chosen by hand now wins on a
  computer set to dark (daisyUI's "follow the system" rule came after the light theme; the
  dark theme is declared first again; checked in Chrome with a dark system); a server health
  page (`/platform/health`, under Monitoring): each of the 8 checks with what it checks, its
  result and the last run, and "Check now"; the dashboard's health card and components panel
  open it; live calls and phones online are plain cards (no page behind them). 2 new tests
  (363 in all).

- 3-13 Portal design pass (done, 2026-11-28): Meow's colours (light and dark), IBM Plex Sans
  and Vazirmatn; a night sidebar with the pages grouped by task, sliding in on phones, the
  current page marked; page headers, tables and forms as cards; a new sign-in page (night
  panel with the hexagon and sound rings, the form in a card) for login, 2FA and setup;
  dashboards for tenant admins, tenant users and platform admins, every card opening its page
  (the tenant list is now `/platform/tenants`). Found and fixed: a trunk deleted while down
  kept its "trunk down" alert open (the monitor now reports it up, "removed"). 4 new tests
  (361 in all): the dashboards, registered devices from Kamailio's dump, the removed trunk.
  Reviewed in screenshots from the lab (`lab/done-when/portal-shots.mjs`): sign-in, both
  dashboards, extensions, users, my extension, plans and trunks, at desktop and phone widths,
  light and dark, English and Arabic. Not reworked page by page: the individual pages keep
  their content and order; they changed through the shared layout, components and form cards.

- 3-12 Done-when verification (done, 2026-11-28): `lab/done-when/phase3.py` runs every phase
  3 lab check and the spec's four conditions; all met (results below). New check
  `lab/done-when/phase3-usage.py` for the usage condition. Found and fixed: an 80% usage
  alert is info (the spec's severity), and a person's email carried warning and critical
  only, so the tenant admin got the webhook but no email; usage reports (thresholds, the
  monthly summary) now go to a person's email at any severity (DECISIONS).

- 3-11 Leftovers (done, 2026-11-28): the API explorer sends binary bodies: an operation whose
  body is not JSON (greetings now, fax documents later) gets a file input with the accepted
  types, and the file goes as it is (browser type names such as `audio/x-wav` mapped to the
  API's). Lab: `lab/done-when/phase3-explorer.mjs` 7/7 in Chrome (a WAV greeting uploaded
  from the page, then listed; no CSP violations). Stale entries removed from the known bugs
  (login limits, Kamailio SNI, the office IPs page and session revocation all exist now) and
  from the login limits' description (brute-force alerts exist since 3-9).

- 3-10 Call tests in CI (done, 2026-11-28): the SIPp suite (`ci/calls/run.py`) gains a webhook
  endpoint added through the API and delivered to an HTTPS receiver on the server (a
  throwaway CA made by `ci/calls/test.sh` and given to the playbook, the receiver's address
  the one inside address allowed); extension 105 and its phone created through the API,
  registering and answering a call at once; `call.answered` and `call.ended` webhooks with
  valid signatures; the outbound failover call now talks 32 seconds, past 50% of the plan's
  one minute, and the tenant gets the usage alert ("0.5 of 1 … 0.5 minutes are left") and the
  signed `usage.threshold_reached` webhook. Run locally in the CI container: 17 passed, 0
  failed. Without `QPBX_CALLS_RECEIVER` (against the lab) the webhook checks are skipped.

- Logo updated (2026-11-28): new wordmark; same hexagons, so the favicons are unchanged.

- 3-9 Alert sources (done, 2026-11-28): security (Kamailio bans: failed SIP logins become the
  targeted tenant's brute-force alert, floods and scanners a platform SIP attack; office IPs
  spared; fraud rules; portal logins from a new address, wrong 2FA codes, failures on an
  account, blocked addresses), health (FreeSWITCH, Kamailio and PostgreSQL down, disk,
  certificate, backups, job backlog from the health checks; trunks down from a new trunk
  monitor reading Kamailio's dispatcher and registrations; crash loops from crash reports),
  usage (thresholds per plan, 50/80/90/100 % by default, overridable per tenant, once per
  period with minutes used and left, the period end and the run-out date; limits reached; a
  monthly summary), operations (a phone unregistered for 15 minutes, a webhook given up),
  personal (missed calls and voicemail to the extension's user); recovery resolves. Plans and
  tenants edit the thresholds in the portal; `usage.threshold_reached` is a webhook type. 16
  new tests (357 in all): one per source, the two-in-a-row rule for health and trunks,
  thresholds firing once, the login events from Core, a crash loop, a phone back before and
  after its alert, the threshold fields. Lab: `lab/done-when/phase3-sources.py` 6/6: real
  calls crossed 50% of a 1-minute allowance (the alert says 0.7 of 1 used, 0.3 left); a
  shared trunk's carrier stopped answering (trunk down after 70 s, resolved 30 s after it
  answered again); FreeSWITCH stopped (critical after 15 s) and started (resolved); twelve
  wrong SIP passwords from one phone got it banned and the tenant a brute-force alert naming
  its domain. Found and fixed: Kamailio's OPTIONS pings counted its own timeout as an answer,
  so a dead carrier was never marked inactive (a phase 2 setting); the phase 2 edge check
  passes 23/23 with the fix.

- 3-8 Notification service (done, 2026-11-28): alerts (kind, key, category, severity; open,
  acknowledged, resolved) with repeats of an open key counted and told at most every 15
  minutes ("37 more since 14:02"); the catalogue's audiences (platform admins, the tenant's
  admins, the user); each person's channels per category (portal, email; email carries
  warning and critical), mandatory categories set by platform admins, quiet hours (critical
  excepted) and at most 20 emails an hour per address; shared recipients and alert webhooks
  per tenant and for the platform (signed and retried like webhooks; generic or Alertmanager
  format); English and Arabic emails with an acknowledge link (a page with a button), "back to
  normal" when resolved, hard bounces caught at send time; the portal bell with a live unread
  count, `/app|platform/notifications` (list, read, acknowledge, own settings) and
  `/app|platform/alerts` (filters, acknowledge, resolve, who was told and resend, test,
  channels, mandatory categories); API `/v1/alerts`, `/v1/notifications/:id/resend`,
  `/v1/alert-channels`, `/v1/alert-rules`. 17 new tests (341 in all): grouping, audiences,
  preferences and mandatory categories, quiet hours, the rate cap, email in both languages,
  the acknowledge link, bounces, shared channels and webhook bodies, retries and resend, the
  bell updating live, the pages, the API. Lab: `lab/done-when/phase3-alerts.py` (real SMTP to a
  catcher on the backup VM, signed alert webhooks in both formats to the HTTPS receiver, a hard
  bounce, acknowledge from the email link through nginx, resolved): 14/14 after a fix; the
  first run found `GET /v1/alerts/:id` answering 500 (a bare record given to the reply helper,
  as in 3-5), now handled by the helper itself.

- 3-7 Click-to-call and call control (done, 2026-11-28): `POST /v1/calls` (the `calls`
  scope) and a Call box on My extension ring the extension's phones (showing the number), then
  call the number from it as if the phone had dialled it (routing, admission, records and
  `call.*` events unchanged); `GET /v1/calls/live`, `POST /v1/calls/:id/hangup` (`uuid_kill`)
  and `/transfer` (blind, the caller's side). Targets validated before FreeSWITCH sees them.
  2 new tests (324 in all) plus a fake FreeSWITCH test of the whole flow (the originate
  command and its tags, the answered leg routed as 101 calling 102, listing, refusals for
  another tenant and bad targets, transfer and hang-up commands), request tests and the
  portal button. Lab: `lab/done-when/phase3-click.py` 12/12 with real phones through the API:
  101 rang first showing 102, then 102 rang from 101; the live call listed; transferred to
  103 (103 rang); hung up (nothing left live); a click to an outside number reached the test
  carrier; one to an international number the plan does not allow rang 101, then admission
  refused it (the carrier got nothing). Found in the lab: hanging up with a hangup message
  waited behind the running bridge; it now uses `uuid_kill`.

- 3-6 WebSocket event stream (done, 2026-11-28): `/v1/socket`, a Phoenix channel `events`
  for a tenant's API key with the read scope, the key in the handshake header (never the
  URL), optional event-type filter, each message the webhook body; own tenant only; revoking
  the key closes its streams at once (`ApiKeysRevoked`), and each channel re-checks its key
  every minute. Bus events now carry an `id` set at publish, shared by webhooks and the
  stream. 7 new tests (322 in all): own tenant's events only, the shared id, type filters,
  refused keys (none, wrong, no read scope, platform, expired), revocation and expiry closing
  the stream, the portal socket keeping its origin check, and the endpoint option that
  passes the key on (a lab run found it was being
  overwritten in Phoenix 1.8: the unit tests could not see it, the test now guards it). Lab:
  `lab/done-when/phase3-stream.mjs` 9/9 through nginx: two tenants' streams at once, tenant
  A's phones register and call (A's stream: both registrations, then started, ringing,
  answered, ended in order; B's stream: nothing), a stream filtered to `call.answered` got
  only that, a connection without a key refused, revoking A's key closed its stream within
  half a second of the revoke command starting (B's stayed open).

- 3-5 Webhooks (done, 2026-11-28): tenant endpoints (HTTPS URL refused at save when it
  resolves inside, event types, signing secret shown once, encrypted, rotatable), events
  `call.*`, `extension.registered|unregistered`, `voicemail.received`, `limit.reached` from
  the bus; one delivery and Oban job per endpoint per event, sent at once through the 3-4
  client; HMAC-SHA256 signature over timestamp and body with the event id; retries 30 s
  doubling to 6 h apart for 24 hours, then dead (`WebhookDeadLettered`, for 3-9); a delivery
  log with every attempt and answer, resend (same event id); pruned after 30 days. Portal
  `/app/webhooks` and `/app/webhooks/:id`; API `/v1/webhooks` (admin scope) with
  deliveries and resend; parity test extended. 9 new tests (315 in all): a signature test
  vector computed independently, endpoint rules (HTTPS, internal addresses, events, other
  tenants), dispatch to the right endpoints only, signed delivery to a local HTTPS server,
  retry schedule, dead after 24 hours with the event, resend, an address that turns internal
  refused at delivery, paging and pruning, the portal pages and the API. Lab:
  `lab/done-when/phase3-webhooks.py` 10/10: endpoints made through the API (an internal and an
  `http://` address refused), real registrations and a real call delivered to the HTTPS
  receiver on the backup VM in order, every one signed correctly, **18 to 76 ms from event to
  receiver** (clock difference between the VMs taken out), a receiver answering 500 logged and
  kept for retry. Plain HTTP removed from the outbound client the same day (HTTPS only, always).

- 3-4 Outbound request safety (done, 2026-11-28): `QPBX.Integrations.request/3`, the one HTTP
  client for tenant-chosen addresses (new integrations area): HTTPS only, always (final
  decision; the first version had an installation setting for plain HTTP, removed), no
  credentials in URLs; the name resolved here and every
  answer checked against inside ranges (loopback, private, shared, link-local, multicast,
  reserved, documentation, and IPv6 forms carrying IPv4: mapped, compatible, NAT64, 6to4,
  Teredo); one inside answer refuses the name; the connection pinned to the checked address
  (Host, SNI and certificate checked for the name); every redirect checked again (303 and
  POST-after-301/302 become GET, authorization dropped across hosts); limits on connect time,
  total time and response size; telemetry. Installation settings `qpbx_outbound_allow_cidrs`
  and `qpbx_outbound_ca_pem` (the lab: the backup VM, and the lab CA from `lab/tools/lab-ca.sh`
  for its HTTPS test receiver). 10 new tests
  (306 in all) against local HTTP and HTTPS servers: inside addresses in every spelling, a
  name with a mixed answer, redirect chains to inside addresses, loops, 303/307, the
  authorization header across hosts, size and time limits, the certificate checked for the
  name while connecting to the pinned address. Lab: `lab/done-when/phase3-outbound.py` 16/16
  from the server with real DNS and certificates (a public HTTPS site answered; expired and
  wrong-name certificates refused; the HTTPS receiver on the backup VM reached and plain HTTP
  to it refused; 127.0.0.1,
  `localhost`, `2130706433`, `[::1]`, `[::ffff:127.0.0.1]`, 169.254.169.254, the server's own
  and the router's LAN address, and `localtest.me` (a public name for 127.0.0.1) refused; the
  receiver's redirects to loopback and to the metadata address refused).

- 3-3 Call events (done, 2026-11-28): the call process publishes `CallEvent` (version 1) in
  order: `started` (direction internal, inbound or outbound), `ringing` (the far end rings:
  FreeSWITCH's progress events, now subscribed), `answered`, `transferred`, `ended`
  (disposition, cause, duration, billsec), `missed` (rang extensions, nobody answered).
  Kamailio reports registration changes (new, removed, expired contacts; not renewals) to
  `/internal/kamailio/registration` (loopback and a shared secret) through
  `http_async_client` (new package `kamailio-extra-modules`), and Edge publishes
  `ExtensionRegistration` (registered, unregistered with reason unregister or expired), with
  `voicemail.received` and `limit.reached` already there. 4 new tests (296 in all): fake
  FreeSWITCH (answered, missed, transferred in order), the report endpoint (events,
  unknown extensions, loopback and secret). Lab: `lab/done-when/phase3-events.py` 14/14 with
  real SIP (three phones register, an answered call: started, ringing, answered, ended; a
  call that rings out: started, ringing, ended, missed by 103; an unregister; a phone that
  stopped renewing reported expired). Not in the lab: a real transfer (the lab SIP agent
  cannot send REFER; covered by the fake FreeSWITCH test). The explorer's binary uploads are
  now part of 3-11.

- 3-2 API resources (done, 2026-11-28): everything built so far through `/v1`, calling the
  same functions the portal pages call. Platform: tenants (created with their first admin,
  changed; their users, setup links, sign-out), plans, trunks, numbers (add, assign, remove),
  number classes, emergency routes, firewall entries, SIP protection and bans, fraud settings
  and blocks, platform admins. Either kind: API keys (admin scope), audit log, numbers (read),
  number format. Tenant: extensions with devices (SIP password returned once), mailboxes,
  greetings (raw MP3 or WAV upload), voicemails (audio through a signed link valid 5 minutes),
  users (admin scope), outbound routes, office IPs, call records (paged in the database) and
  their CSV export, daily usage. Records and their OpenAPI schemas are derived from the Ecto
  schemas, secrets left out by rule; one security component for every route, each route only
  declaring its scope and key kind. Numbers are E.164 in the API; setup links are only
  emailed. A parity test maps every portal page action to its API route (a new portal action
  without one fails it). 17 new tests (292 in all). Lab: `lab/done-when/phase3-api.py` 47/47
  through nginx (the 3-1 checks plus a tenant created through the API, a number pointed at an
  extension, a device added through the API registering over SIP with the returned password
  and refused after a reset, a greeting upload, a voicemail played from its link and a
  tampered link refused, the CSV export, users, routes, the tenant's audit log) and
  `lab/done-when/phase3-explorer.mjs` 5/5 in Chrome (87 operations listed, no CSP violations).
  Seen on the way: after the lab VMs were restarted the backup VM came up on 192.168.10.84
  instead of .85 (DHCP); the lab inventory now uses .84 (2026-11-28). That
  showed a playbook bug, fixed: the backup role pinned the target's host key only when its
  known_hosts file was missing, so a moved target failed strict checking; it now scans an
  address once when the file has no entry for it. Database and files backups to .84 verified.

- 3-1 API foundation (done, 2026-11-28): API keys per tenant and for the platform
  (`api_keys`: SHA-256 of a `qpbx_` key shown once, scopes read/write/calls/fax/admin, expiry
  30/90/365 days or never, last use; row-level security), portal pages `/app/api-keys` (tenant
  admins) and `/platform/api-keys` (create, list by prefix, revoke). `/v1` pipeline: key on
  every request (revocation and expiry act at once), per-key rate limit from the plan's
  `api_rate_limit_per_minute` (platform keys 600 by default) with `retry-after`, scope and key
  kind checked from each action's own description, one error format, cursor pages,
  `Idempotency-Key` on POST (24 hours, replay, refused for another body, 5xx not kept), the
  key named in the audit log. OpenAPI 3.1 at `/v1/openapi.json`, built from the router and the
  actions' descriptions (an undocumented `/v1` route fails the tests); explorer at `/v1/docs`
  with this app's own script under the portal's CSP. First routes: `/v1/me`, `/v1/tenants`
  (platform), `/v1/extensions` (list, get, create); the rest is 3-2. 23 new tests (275 in
  all). Lab: `lab/done-when/phase3-api.py` 21/21 through nginx (keys, scopes, tenant
  isolation, idempotent replay, pages, rate limit 3/min answered 429 on the fourth request,
  audit, expiry, revocation) and `lab/done-when/phase3-explorer.mjs` 5/5 in Chrome (the
  explorer sends requests with a typed key, shows answers and errors, no CSP violations).

- CLI and portal parity (2026-11-27): every operator command of the release CLI now has a
  portal page, apart from install-time and internal ones (`migrate`, `wrap_master_key`,
  `seed_management_ips`, `list_sip_domains`). New: platform tenant page (edit name, plan, time
  zone, language; per-tenant limit overrides against the plan's values; its users; another
  tenant admin), platform admins page (add, new setup link, sign out everywhere), audit log
  (platform-wide with a tenant filter; each tenant's own for its admins), and new setup link
  and sign out everywhere on the tenant Users page. The old standalone SIP credential API
  (`create_sip_credential` and friends) is used by nothing but its tests since devices took
  over; left as is. Lab: a "Demo Company" tenant with three extensions, a voicemail and three
  logins (kept outside the repository). 251 tests.
- Fixed (2026-11-27): in production the theme script (`theme-<digest>.js`) answered 404, so the
  light/dark choice was not applied before the page drew: `Plug.Static`'s list of allowed
  names did not cover the fingerprinted copy. Note for the lab: the portal answers live
  connections only on its own address (`portal.pbx.lab.test`); opened under another name it
  shows "Something went wrong" (the origin check refuses the WebSocket, by design).

- 2-12 Done-when verification (done): `lab/done-when/phase2.py` runs every phase 2 lab check
  and reports the spec's five conditions; a new `phase2-tenants.py` shows two tenants with the
  same numbers calling in, out and internally with no crossover, and changes applying on the
  next call with Kamailio and FreeSWITCH not restarted. All met; results below.

- 2-11 Leftovers (done): plans can be edited (`/platform/plans/:id`: limits, classes and
  features shown as saved; a save announces `ConfigChanged` "plans", so tenants' calls use the
  new limits at once); the certificate health check also checks every tenant certificate and
  names one near expiry (a failing renewal); FreeSWITCH without cairo, X11, pixman, fontconfig,
  FreeType, PNG and Theora (75 package dependencies down to 56): they came through Debian's
  libshout3 and libtheora, so the package now builds libshout without Theora (pinned to Xiph's
  published checksum) and configures without PNG and FreeType; the secrets file in the
  encrypted backup was done in 2-10. Also fixed: `<.button>` with an extra class lost its own
  classes (the login page's buttons were unstyled). Lab with the new FreeSWITCH: voicemail
  19/19 (MP3 through our libshout), calls 29/29, CDRs 16/16, admission 21/21, SIPp 11/11, Meow
  94/94. Then (added to 2-11 on 2026-11-27): tenant users linked to their own extension:
  tenant admins get a Users page (invite with a setup link, link an extension, change role,
  remove; the last admin stays), and every tenant user gets My extension (its voicemail with
  playback, recent calls, forwarding and DND, devices); the audio endpoint serves a tenant user
  their own extension's messages only. 247 tests.

- 2-10 Backups and restore (done): roles `backup` (pgBackRest with continuous WAL archiving,
  AES-256 encrypted with a cipher in the secrets file, full on Sundays and differential
  nightly; restic of `/etc/qpbx` and the data folder nightly with retention, its password from
  the inventory; over SFTP with a pinned host key) and `backup_target` (a chrooted SFTP-only
  account per target, a folder per installation); `qpbx-backup db|files`, systemd timers,
  status files and a `backups` health check; `restore.yml` (new backup key, restic first so the
  original secrets come back, pgBackRest to the latest state or a point in time, then
  site.yml, owners fixed, healthy). Lab: a second VM as the target; `phase2-restore.py` 8/8:
  **restore onto a fresh VM in 2.5 minutes** (plus 0.8 to create the VM), with the row written
  after the file backup present (WAL replay), a voicemail decrypting byte for byte and a
  device registering with its old password; the source's backups carry on afterwards. Found
  on the way: the lab VM script died silently when it raced its own IP lookup (SIGPIPE with
  pipefail) and its `destroy` wiped every lab VM's host key; libssh2 needs every host key type
  pinned; OpenSSH refuses a private key its group can read. 236 tests.

- 2-9 Automated call tests (done): SIPp scenarios (`ci/calls/scenarios/`: register, answer,
  refuse, and generated calling variants for phones, phones with audio, carriers) driven by
  `ci/calls/run.py` against a real install: registration (right and wrong password), two
  tenants with the same extension numbers (each call rings its own tenant's phone only), an
  outbound call failing over from a 503 carrier to the next, a premium number barred before any
  carrier, an inbound call to a number, voicemail with audio, and the call records of all of
  it. In CI (`.github/workflows/calls.yml`, `ci/calls/test.sh`) the real playbook installs
  everything into a fresh Debian 12 systemd container (inventory `ansible/inventories/ci`,
  `qpbx_in_container`: no AppArmor loading, no chrony, no realtime scheduling). 11/11 in the
  container (from scratch, about 4 minutes locally) and on the lab VM. Found by installing from
  scratch: the storage role needed `acl` (now a base package); a host without public IPv6 got
  its link-local address as Kamailio's service address (now ignored); `nginx -t` as root left
  a root-owned PID file that stopped nginx starting on a fresh install (now removed). Found by
  the tests: a call refused by admission was recorded as internal (now outbound).

- 2-8 CDRs (done): one row per call leg from FreeSWITCH's JSON spool, imported in batches
  every 2 s and removed after (the spool is the queue while the app or database is down;
  re-imports are harmless); legs tagged by the call process with tenant, direction,
  extension numbers and trunk; daily roll-up (`usage_daily`); portal Calls page with filters,
  paging and the last 14 days; CSV export (streamed, spreadsheet formulas neutralised). The
  call process is split into `Call`, `Call.Lamps` and `Call.Limits`. Lab:
  `phase2-cdrs.py` 16/16 (internal answered and busy, outbound with its trunk and E.164 number,
  inbound with its leg to the phone, spool emptied, a call made while the app was stopped
  imported once it was back, daily totals); the lab's 798 older spooled legs imported in one
  round. Found in the lab: a b-leg's `call_uuid` is its own, so legs did not group into their
  call (now by `originating_leg_uuid`). 235 tests.

- 2-7 Voicemail (done): new `QPBX.Storage` area (per-file AES-256-GCM, data key wrapped by
  the master key, local backend; plain media only in tmpfs `/run/qpbx-media`, shared with
  FreeSWITCH); a mailbox per extension (PIN hashed, email with or without the audio),
  greetings (unavailable, busy, temporary; MP3 or WAV upload), unanswered and busy calls to
  the mailbox (greeting, tone, record, encrypt), `*97` (PIN, counts, play, 7 delete, 9 or #
  keep, 5 repeat), email with the audio (Oban `notify`, the job holds only the file key),
  portal pages for mailbox, greetings and messages (browser playback through an audio
  endpoint for the tenant's admins), voicemail lights with real counts, events
  `VoicemailReceived` and `VoicemailChanged`; English prompts in a new `qpbx-sounds` package.
  Lab: `phase2-voicemail.py` 19/19 with real calls (unanswered call to the mailbox, 5 s message
  stored encrypted and nothing left in tmpfs, email built with the MP3, light on, three wrong
  PINs hung up, right PIN plays and deletes with 7, light off, file gone, a custom greeting
  played from a temporary copy removed after). Found in the lab: deleting an extension left
  its audio files (now deleted first). 229 tests.

- 2-6 Call admission and fraud protection (done): concurrent caps per tenant (total, inbound,
  outbound) and per extension; destination classes per plan (premium, i.e. the high-cost
  prefixes, only when allowed); outbound minute caps per class per hour, day and month, plus
  the total per day and month, with calls cut off when a cap runs out; talk time recorded per
  class and hour; velocity rules (international spike, quiet hours) that alert and block
  international and premium calls, with a platform page to set them and lift blocks;
  emergency calls pass every limit and are logged; refusals audited and announced
  (`LimitReached`, `FraudAlert`). Lab: `phase2-admission.py` 21/21 with real calls (premium
  and barred classes refused, second outbound and inbound call refused, emergency through
  a full cap, a local call cut off after its one minute and the next refused, a spike of 4
  international calls blocking the 4th, local and emergency still working, lifting
  restoring international); `phase2-calls.py` 29/29 and Meow 94/94 still pass. Found in the
  lab: lifting a block let the same spike block again at once (the window is now cleared).
  217 tests.

- 2-5b Echo test, transfers, redirects, SRTP (done; moved into phase 2 by decision, see
  DECISIONS): `*43` echo (loopback service with a tone prompt), blind and attended
  transfers, following a 302; SRTP from phones accepted; a new registration replaces the
  login's older contacts. Meow's live engine test now passes completely (94/94: echo with
  audio, Opus over SRTP on TLS with no loss, DTMF, hold, busy lamps, redirect, blind and
  attended transfer, conference and recording with sound). `phase2-calls.py` 29/29 (adds
  echo and SRTP), and the 2-4, 2-3, 2-2 and phase 1 checks still pass. Found in the lab:
  FreeSWITCH turned every SRTP offer into a call without audio (sofia-sip offer/answer,
  `m=audio 0`); a stale registration of the same login held a busy or redirect for up to
  20 s. Remaining feature codes stay in phase 4.

- 2-0b Busy lamps with Meow (done): Meow's live engine test against the lab (tenant `meow`,
  TLS and UDP lines, optional SRTP): its busy lamp section passes completely (idle, ringing as
  the one called naming 101, on a call, idle), presence (Available) and the voicemail light are
  served, and calls between the two lines pass (answer, busy 486, cancel 487). 60 of 95 checks
  pass; every failure needs the `*43` echo service (feature codes, phase 4): echo, audio levels,
  call statistics, hold, conference, recording, and redirect and transfers aimed at `*43`.
  Found and fixed: FreeSWITCH refused optional SRTP (`a=crypto` on RTP/AVP, 488) until
  `rtp_allow_crypto_in_avp`. Since then (2-5b and later): 302s and transfers are covered by the
  lab checks; real two-way audio confirmed by hand on 2026-11-27 (Meow on a desktop,
  registered to Demo Company as 101-meow, `*43` echo: his own voice back). Grandstream: Phase D.

- 2-5 Call control (done): new area `QPBX.Telephony`. FreeSWITCH asks the app for a dialplan
  (`mod_xml_curl`, loopback and a password; nginx refuses `/internal/`) and parks every call;
  one Elixir process per call drives it over the event socket. Routing: extension to
  extension (all devices), forwarding (always, busy, no answer), do not disturb, call waiting,
  follow-me, outbound with the number rule, routes, carrier failover and caller ID per trunk,
  emergency numbers, inbound numbers (any form, backup numbers) to their destination; a
  configuration cache in memory dropped on every change; a static fallback (503) when the app
  does not answer. Lab: `lab/done-when/phase2-calls.py` 20/20 with real calls through Kamailio
  and FreeSWITCH (phones and two simulated carriers); 2-4, 2-3, 2-2 and phase 1 checks still
  pass. Found and fixed in the lab: FreeSWITCH hung up the caller after a failed bridge (no
  failover could follow) until `continue_on_fail`; call waiting marked an extension busy only
  after its call ended; the device login reached carriers as the caller's name. 199 tests.

- Logo added (from the design file, cleaned of editor metadata; renders pixel-identical):
  header of every page, larger on the login page, favicons (SVG and ICO), README (light and
  dark variants). Colour follows the theme, including the system's dark mode.

- 2-4 follow-up (done): protection thresholds moved from Ansible variables to the admin panel
  (Platform > SIP protection), applied by Kamailio within seconds with no restart (flood
  detection now counts per address in 2-second buckets instead of pike, whose threshold is
  fixed at start); every ban (one phone or a whole address) is stored in the database and a
  restarted Kamailio loads it back with its expiry; active bans are listed on the same page
  and can be lifted (Kamailio, database and firewall). Lab: `phase2-protect.py` 31/31 (adds:
  a limit changed live, bans surviving a Kamailio restart, a 60 s ban ending on time after a
  restart, lifting); 2-3, 2-2 and phase 1 checks still pass. 172 tests.

- 2-4 Edge protection (done): in Kamailio, the platform SIP allowlist is never limited;
  scanner user agents and floods (pike) ban the address; REGISTER and INVITE limited per
  address and port (30 a minute by default, 503, a ban at three times); failed logins ban the
  address and port (10 in 15 min) and then the whole address (30); tenant office IPs skip
  flood detection, get three times the per-phone limit and are never banned as a whole (an
  `EdgeAlert` and an audit entry instead). Whole-address bans go to nftables through
  `QPBX.Firewall.ban/4` with a timeout: `qpbx-fwd` now supports element timeouts (block sets
  `flags interval, timeout`), so bans expire in the kernel even while the app is down, and
  survive a helper restart with the time they had left. Kamailio bans of addresses that turn
  out to be allowed are lifted within 5 s. Thresholds are Ansible variables. Lab:
  `lab/done-when/phase2-protect.py` 22/22, and the 2-3, 2-2 and phase 1 checks still pass.
  Found and fixed in the lab: `$shtinc` does not create counters (nothing was counted);
  a ban could hit an office IP added seconds earlier. 166 tests; `qpbx-fwd` unit and
  integration tests cover timeouts.

- 2-3 Kamailio edge (done): phones authenticate REGISTER and INVITE (realm = tenant domain,
  From/To user = authenticated device); carriers recognised by source address (IP trunks, via
  dispatcher) or by the R-URI user Kamailio registered as (registration trunks); every new
  call goes to FreeSWITCH with `X-QPBX-Source`, `X-QPBX-Tenant`, `X-QPBX-Auth-User` or
  `X-QPBX-Trunk`, and outside `X-QPBX-*` headers are removed; calls from FreeSWITCH reach
  registered phones or a trunk (`X-QPBX-Trunk-Edge`) with failover across its addresses and
  OPTIONS pings marking dead ones; registration trunks registered by Kamailio with the
  password pushed over JSON-RPC (in no database view) and reconciled every minute; NAT
  (nathelper, contact aliases, OPTIONS keepalives); in-dialog relaying to outside addresses
  refused; TLS 5061 with one SNI profile per tenant certificate (generated `tls.cfg`, reloaded
  after each certificate change); allow lists (platform SIP allows, tenant office IPs) loaded
  into Kamailio and reloaded on change; all reloads without a Kamailio restart, and a restart
  restores everything. Lab: `lab/done-when/phase2-edge.py` 23/23 (simulated carriers on the
  host). Found and fixed in the lab: Kamailio `$var` turns "no value" into 0 (an unknown
  domain was challenged instead of refused, and in-dialog requests from phones would have been
  refused); a registration trunk sharing a host with an IP trunk made inbound matching
  ambiguous (registration trunks left the dispatcher). Known limits: weight is stored but the
  dispatcher uses priority order only; a trunk host name that does not resolve is skipped until
  the next trunk change; per_host tenant certificates issued before this change do not signal
  their renewals (re-issue them once). 156 tests.

- 2-2 Telephony data and portal pages (done): extensions with call features (DND, call
  waiting, forwarding, follow-me, outside caller ID; plan's `max_extensions` checked under a
  lock); devices, each with its own SIP login `<extension>-<label>` and a password shown once;
  platform and tenant trunks with several addresses, encrypted registration passwords, caller
  ID mode, fax mode and an IP address owned by one IP trunk across tenants; DIDs with backup
  numbers; outbound routes with ordered trunk failover and number rewrite; emergency routes on
  platform trunks; number rules (platform default, tenant override, Israel built in) and
  destination class prefixes (premium = the high-cost list); `QPBX.Core.Numbers` (local
  dialing to E.164, display, class, route selection). Every change announces `ConfigChanged`.
  Tenant admin pages: extensions, devices, numbers, outbound routes, office IPs, number format;
  platform pages: trunks, numbers, numbering. Arabic texts added (to review). Lab:
  `lab/done-when/phase2-config.mjs` 15/15 (a device's one-time password registers; removing
  the device refuses it at once). Found and fixed in the lab: forms kept their old values after
  a save. 153 tests. Not done: a portal page for tenant-owned trunks (Core functions exist);
  country short forms (Israeli 1-800, star numbers) in number rules; DNS SRV for trunk hosts.

- 2-1 Kamailio database view and phone login (done): `sip_credentials` (HA1 only; 24-character
  passwords from the cryptographic generator, shown once; RLS; audited without hashes);
  read-only views `kamailio.credentials` and `kamailio.domains` for the new `qpbx_kamailio`
  role (no other rights); Kamailio loads them into memory (htable) and authenticates
  REGISTER per tenant domain (digest realm = tenant domain; a credential registers only its
  own user); new area `QPBX.Edge` reloads Kamailio's tables over JSON-RPC when Core announces
  `SipCredentialsChanged` or `TenantsChanged` (after commit). Tenant slugs are locked after
  creation. Verified in the lab: two tenants with the same extension 101 register separately;
  wrong password, the other tenant's password, registering another user and an unknown domain
  are refused; a password reset applies at once with no Kamailio restart; second playbook run
  `changed=0`. Fixed on the way: a failed write inside a tenant scope crashed instead of
  returning the error (rollback added). 10 new tests (123).

- 2-0a Busy-lamp trial (done): Kamailio 6.0.8 from the Kamailio project's repository (key
  pinned by checksum, presence, `pua_json` and PostgreSQL modules). On the lab, with a spike
  config (`lab/spike/kamailio-presence.cfg`) and a scripted subscriber
  (`lab/spike/subscribe.py`): JSON updates posted to Kamailio produced correct NOTIFYs for
  busy lamps (early, confirmed, terminated, with the other party's identity), presence (open,
  "On the Phone", on-the-phone activity) and voicemail lights (2 new / 5 saved, then 0 / 7);
  presence ran entirely in memory with no database. Found: a never-used extension came out
  with an empty body (fixed with `force_dummy_dialog`, now a proper idle document), and the
  first voicemail notification is empty until Elixir publishes counts (a design rule now).
  Meow's parser (read in its source) accepts all of these. Design written into the spec
  (Architecture). The lab is back on the production config.

- Project docs created: `docs/DEVELOPING.md`, `docs/STATUS.md`, `docs/DECISIONS.md`, `CHANGELOG.md`.
- P1-01 Repo and Mix project: Phoenix 1.8 app (`QPBX`, binary ids), Oban (queue `notify`),
  areas `core`, `events`, `firewall`, `notify`, `web` with boundaries; public API modules live
  inside their folders (`lib/qpbx/core/core.ex`). `QPBX.Repo` is its own boundary. Credo
  strict and Dialyzer pass. `scripts/check_boundary_enforced.sh` proves a forbidden reference
  fails the build. AGPL-3.0 `LICENSE` added.
- P1-02 Doc checks: `scripts/check_module_docs.sh <base>` fails when
  `lib/qpbx/<area>/<area>.ex` changed without `lib/qpbx/<area>/README.md`. Tests:
  `scripts/test/module_docs_test.sh`.
- P1-03 Core: plans and tenants. `plans` with typed limit columns (nil = unlimited),
  allowed destination classes and a `features` map; `tenants` with slug, `sip_domain`
  (`<slug>.<sip_base_domain>`), IANA time zone (bundled `tz` data), locale (`en`/`ar`), plan
  and `limit_overrides`; `QPBX.Core.effective_limits/1`. Dev/test DB user is the non-superuser
  `qpbx`. 9 tests.
- P1-04 Core: accounts, roles, audit log (core part). `platform_admins`; `users` (one tenant
  each, email unique across tenants, citext) with `user_roles` (`tenant_admin`,
  `tenant_user`); Argon2 passwords (12 to 256 chars, constant-time miss); signed setup tokens
  valid 48 h that stop working once the password changes; TOTP via NimbleTOTP with
  replay protection and one window of clock drift, secret encrypted with Cloak
  (`QPBX.Core.Vault`, key `QPBX_CLOAK_KEY`); `audit_logs` written in the same transaction as
  every change, never containing passwords or secrets; RLS (`QPBX.Repo.RLS`) on `users`,
  `user_roles`, `audit_logs` with `QPBX.Core.with_tenant/2`. 11 tests.
- P1-04 remainder: setup-link email (`QPBX.Notify.deliver_setup_link/2`, Oban queue `notify`,
  English/Arabic RTL, SMTP via `QPBX_SMTP_*` in prod; completed jobs pruned after a day) and
  the release CLI `QPBX.Release` (`migrate/0`, `create_platform_admin/2`, `setup_link/1`).
- P1-05 Portal shell: English and Arabic (`dir="rtl"`) with a language switch kept across
  login; separate logins `/platform/login` and `/login`; two-step login with TOTP; setup link
  page then 2FA enrolment (mandatory for platform admins, skippable for tenant users);
  12-hour sessions; platform pages for plans and for creating a tenant together with its first
  tenant admin in one transaction (the setup link is shown once and emailed); tenant landing
  page. Tests cover the whole Done-when portal flow in both languages, plus wrong password,
  wrong code, enrol-or-no-session, role separation, expiry, one-time links and the
  open-redirect guard. 39 tests in total.
- P1-06 Health endpoint: `QPBX.Web.Health` runs checks every 10 s (each in its own task,
  3 s timeout) and caches in ETS. `GET /health` returns 200 `ok` or 503 `degraded`/`down`
  with no details; `GET /health/details` needs `Authorization: Bearer $QPBX_HEALTH_TOKEN`
  (16+ chars). Checks: PostgreSQL, disk free %, Oban backlog, certificate expiry (warn under
  14 days), FreeSWITCH event socket (TCP connect; ESL login in phase 2), Kamailio JSON-RPC
  `core.version`, trunk registrations (`not_configured` until phase 2). `down` = a critical
  component (PostgreSQL, FreeSWITCH, Kamailio) in error. 10 new tests; smoke-tested on a dev
  server.
- P1-07 `qpbx-fwd` helper (Go, stdlib only) in `fwd/`: see `fwd/README.md`. Unit tests for
  parsing, validation (injection attempts, wrong family, zones, unknown ops/sets/fields,
  size limit), script generation, save/restore and tampered state; integration test against
  real nftables in a Debian 12 container (replace/add/remove, refusals leave rules unchanged,
  state restored after a simulated reboot): passing.
- P1-08 Firewall module: `firewall_entries` (RLS, audited, unique per level/tenant/kind/
  scope/cidr), 12 named sets, cluster-wide `FirewallChanged` event plus 60 s reconcile, expiry,
  last-management-IP protection with row locks, lockout guard, tenant entries limited to SIP
  allow and narrow prefixes; helper client over the Unix socket; platform page
  `/platform/firewall` (EN/AR); `QPBX.Release.seed_management_ips/1`. 23 new tests (62 in total).
- Fix: row-level security policies could fail with "invalid input syntax for type uuid" on a
  connection that had earlier run a tenant-scoped transaction (Postgres may evaluate both sides
  of `OR`, and the leftover setting is `''`). Policies now use `NULLIF` before the cast
  (migration `fix_rls_policy_cast`); regression check added. Found by repeated test runs.
- Docs renamed for the open source repo: `docs/DEVELOPING.md` and a `README.md` per module.
- P1-09 Ansible roles and playbook (`ansible/`): `site.yml` with roles `hardening`, `nftables`,
  `postgres`, `storage`, `certificates` (self-signed mode only so far), `kamailio`,
  `freeswitch`, `qpbx_app`, `monitoring`. Packages built in Debian 12 containers
  (`packaging/`): FreeSWITCH 1.10.12 (sofia-sip 1.13.17, spandsp pinned, only the listed
  modules, dependencies derived from the linked libraries), the app release and `qpbx-fwd`.
  Lab VM script `lab/create-vm.sh` (Debian 12 cloud image, bridged to the host LAN).
  Verified on the lab VM: ansible-lint passes (production profile); a fresh install, then a
  second run with `changed=0`; all services active; `/health` `ok`; SIP OPTIONS answered `503`
  (phase 1 placeholder); management IP seeded into the database reaches nftables through
  `qpbx-fwd`; everything recovers after a reboot; AppArmor profiles for FreeSWITCH,
  Kamailio, the app and `qpbx-fwd` loaded in complain mode.
- P1-10 Certificates: `certificates` role with acme.sh (pinned commit, daily renewal timer).
  Modes: `wildcard` (DNS-01 with any acme.sh DNS plugin, Cloudflare `dns_cf` by default;
  credentials in `qpbx_acme_dns_env`), `per_host` (HTTP-01 served by the app from its ACME
  webroot; platform names in one certificate, plus one per tenant SIP domain issued by a
  5-minute timer), `selfsigned` (labs). A reload hook makes the app (`:ssl.clear_pem_cache`) and
  Kamailio (`tls.reload`) use new certificates without restarting. Tested in the lab against
  a local Pebble ACME server with real validation: per_host (4 platform names plus one tenant
  domain), wildcard through DNS-01, a forced renewal picked up live on 443 and 5061, second run
  `changed=0`. App: `/.well-known/acme-challenge/:token` (strict token check, 3 tests),
  `QPBX.Release.list_sip_domains/0`.
- P1-11 CI (GitHub Actions): `.github/workflows/ci.yml` (Elixir format, compile with warnings
  as errors, Credo strict, boundary proof, tests on Postgres 16 as a non-superuser, Dialyzer,
  module README check on PRs; Go fmt/vet/tests and the real-nftables integration test;
  ansible-lint) and `.github/workflows/packages.yml` (app and `qpbx-fwd` `.deb` on every push
  to main, FreeSWITCH `.deb` when its packaging changes, on tags or by hand; uploaded as
  artifacts). First runs: Packages, Go and Ansible jobs passed; the Elixir job failed only on
  Dialyzer in the test environment (a test fake), fixed.
- P1-12 Lab bring-up and Done-when: see results below. Fixed on the way: the release CLI
  could not sign setup links (`plug_crypto` not started), SMTP without a login was rejected
  (now allowed, with TLS still required whenever a login is used), and two AppArmor profiles
  were widened for what complain mode logged (`nft` reading `/etc/iproute2`, `df` in the app).

- License: AGPL-3.0 kept, `CLA.md` and `CONTRIBUTING.md`
  added, copyright notice in `README.md`. Code pushed to `github.com/qfiber/q-pbx` (public).

## In progress

- The directory, step G-5 part 2 (#9, started 2026-12-29): resellers kept on the directory and copied to every cell; platform
  and reseller admins sign in on the directory and enter a cell with a one-time pass, their passwords and second factors
  staying there. Both parts built and reviewed, the reviews' findings fixed: a platform admin chooses the cells of each reseller, people removed
  on the directory leave the cells, a cell can remove its own admin of a copied reseller, a copy with days to be billed stays when the
  cell leaves, and the reseller sign-in says where admins of a reseller kept in one cell go. In the lab (2026-12-29, a directory and two cells, `lab/done-when/directory-passes.mjs`) everything held but three small faults, fixed since. A reseller's own address will lead to the directory, not to a cell (agreed 2026-12-29). G-6 built on it and reviewed, the reviews' findings fixed, checked in the lab on 2026-12-30 (`lab/done-when/directory-overview.mjs`: servers stopped and frozen, limits over two cells, ten minutes of open pages, 2,000 companies): read-only pages over all cells for platform admins and
  resellers' admins (companies, live calls, health; a silent or broken cell named), each row opening its page in the cell through a
  pass, a new company starting with its cell, and a reseller's limits on companies, extensions and numbers counted over the cells.
  G-7, first half built (2026-12-30, tested): a reseller's calls at once are one limit over all cells, given out in
  shares with the heartbeat and, when a share is nearly full, every few seconds; a test plays cells and directory with lost, late and
  repeated messages. Reviewed, the findings fixed: what nobody uses goes to the cells that ask (a full cell gets the limit less one for
  each other cell with companies, checked for limits 1 to 100 over 1 to 10 cells), a cell heard of late is told nothing until there is room, for
  five minutes at most, a number the directory never gave counts for nothing, one request per cell at a time, and answered Reach calls count towards the reseller's
  limit. Known limit: calls that go on through an app restart are not counted afterwards. Built on it (2026-12-30, tested): a cell not heard of is an alert on the directory, and a cell's alerts of no company are told there to every platform admin; serious ones
  never wait behind small ones, all open ones are counted, and the cell tells them itself while the directory is away.
  An alert that gets worse is told again, its rise and its telling in one transaction; alert emails are limited by severity and per organization, the platform's own people apart; alerts about blocked addresses end by themselves.
  G-7, second half (tested): the statements are made on the directory from the days its cells give, a month only once
  every cell gave all of it, and who bills the month a cell joins, leaves or is removed in is settled (`docs/BILLING.md`);
  and the alerts and the audit log of all cells are read on the directory. Reviewed twice, the findings fixed (2026-12-30, tested): companies on a cell's own plans or under its own resellers are billed
  by the cell for the whole month, every stay in a directory is remembered, a cell invited anew and a reseller deleted lose no days, a waiting month is asked for until it is settled, a removed cell's days can be dropped, an alert's row opens that alert.
  Checked again (2026-12-30, tested): companies that come after a customer's month was approved are on a further statement, dropped days are asked for again when the cell comes back,
  a deleted reseller's days are taken from the cells it was let into until they have heard of it, a price set after an approval brings no company onto a further statement; only whole months without approved statements, and not given under another name too, can be dropped of a removed cell, and months that only
  a cell's word puts on the directory wait for an admin; a random test of two cells against one installation is in the suite.
  G-7 is built, both halves together, and checked in the lab (2026-12-30, a directory and two cells): a reseller's calls, statements,
  alerts and audit log over all cells (`lab/done-when/directory-calls.mjs` 30/30, `directory-statements.mjs` 31/31,
  `directory-alerts.mjs` 34/34), the earlier directory checks and `billing.mjs` again; small faults in texts, fixed. Known: a cell
  removed in the middle of a month is still listed on Billing with that month to drop, though it bills it itself.
  G-8 is built and checked in the lab (2026-12-30): an existing installation becomes the first cell of a new directory and hands up its plans,
  settings and resellers when it joins, during a call and with the network cut halfway (`lab/done-when/directory-first-cell.mjs` 28/28); the
  done-when of #9 with two cells, the directory off for ten minutes while phones and calls go on (`lab/done-when/directory-done.mjs` 25/25);
  `directory.mjs` and `directory-calls.mjs` again; the standby (Done, above). #9 is done. Left: a solved human check counts once on each of two
  directory servers; API keys of resellers' admins in a cell; `install.sh` and `qpbx cluster` for a directory. Next: moving organizations between cells (#10).
- Cells step 1, measurements (#1, #2; 2026-12-05), results in `docs/CLUSTER.md` (Measurements).
  Transcoding (`lab/load/load.py --codec opus`): about 70 Opus-to-A-law calls per vCPU at MOS 4.5,
  against 500 or more passed through; with every call recorded about 55 and 200, after
  recordings moved to 16 kHz (2026-12-06: at an Opus phone's 48 kHz, 150 recorded calls broke
  up). SRTP not measured (the generator cannot do it). Edge
  (`lab/load/edge_load.py`): 20,000 TLS phones in 100 tenants registered on one 4 vCPU server, 50
  of 50 calls reached their phone; Kamailio about 54 KB of shared memory per TLS phone; REGISTER
  350-580 ms at 20,000 (6 ms at 2,000), Kamailio's workers waiting on the location write to
  PostgreSQL (16 workers instead of 4: 116-139 ms; the default stays 4, each worker holds
  database connections). Fixed on the way: Kamailio refused
  TCP and TLS phones past about 1,000 (open-file limit; `LimitNOFILE` now follows
  `qpbx_kamailio_max_connections`, default 4096; `qpbx_kamailio_connections_per_ip` 1024 and
  `qpbx_kamailio_tcp_children` 4 are settings; OpenSSL releases idle buffers, 85 to 54 KB a
  phone); every extension change republished every voicemail light of the tenant (2,000
  imported extensions: about 4 million requests to Kamailio), now one round per tenant after
  2 s. Found: one tenant of 20,000 extensions runs the app out of memory (#25). The lab VM now
  has 6 GB. Also found (2026-12-06, a reboot of the lab host): Kamailio started before
  PostgreSQL accepted connections, spent its five quick restarts and stayed down, so no phone
  could register after a reboot; it now starts after PostgreSQL and waits 5 s between restarts
  (lab: rebooted, Kamailio up on its first start).
- Cells step 2, install by role (#3, 2026-12-06): `qpbx_roles` (`edge`, `media`, `app`, `data`,
  `witness`; default the first four) picks the playbook's roles and the firewall's open ports;
  installer answer `QPBX_ROLES`. `ci/roles/test.sh`: a `media`, a `data` and a `witness` server
  each run only their own services. `edge`, `media` and `app` still share a server (they reach
  each other on 127.0.0.1) until steps 4 to 6.
- Cells step 3, the data layer (#4, 2026-12-06): two data servers and a witness give PostgreSQL
  under Patroni (etcd votes) and Valkey with Sentinel; the app and Kamailio find the primary
  themselves. `ci/cell/test.py`: 21 of 21 (failover about 30 s, the app writing at once; a cut-off
  primary steps down, never two). Backups in a cell (#27): run on
  the app server, pgBackRest reaching the primary over SSH. Found on the way: a restore from an
  SFTP target failed past 1,021 files (pgBackRest keeps each file it read open; the target's sshd
  allowed 1,024), single servers too; the backup target role raises the limit (production backs
  up to S3, not affected; the lab's target fixed). Not yet: TLS between the cell's servers
  and rebuilding a cell from its backups (step 7, #8). A single server installs as before (lab, 704 tests).
- Cells step 4, the edge (#5), in progress (2026-12-06). Done: several edges, each keeping its
  own phones; the app learns each phone's edge from its registration report and FreeSWITCH dials
  it through that edge; reloads, presence and ban lifts reach every edge; the edge, media and app
  servers talk on their cell addresses (the firewall drops forged cell addresses); bans, office
  alerts and failed-login counts shared between edges by DMQ (flood and rate counters stay per
  edge). `ci/cell/test.py`: 29 of 29 (a call between phones on two edges; failed logins split
  across the edges ban on both). A single server renders as before apart from the failed-login
  table (lab: protection 32 of 32, calls 30 of 30 with the new Kamailio and app; 707 tests).
  Found on the way: the app's HTTPS redirect answered the edges' reports with 307. Then: the app
  keeps the firewall sets of the servers without it (edge, data, witness) through their own
  qpbx-fwd over SSH (a key that runs only `qpbx-fwd -relay`); provisioned Grandstream phones get
  both edges (P48 outbound proxy site A, P20047 backup site B; the SIP server stays the tenant's
  domain). `ci/cell/test.py`: 32 of 32 (a block on the edge and witness in 4 s; the relay key
  refused anything else). Lab: whole playbook, protection 32 of 32; 710 tests. Then SRV records
  (`docs/CLUSTER.md` lists them): `sip.<base domain>` names every edge for TLS, TCP and UDP;
  Platform > Server health ("SIP DNS") checks them and names what is missing; a new device's
  password comes with that name as outbound proxy in a cell. `ci/cell/test.py`: 33 of 33; 714
  tests. Then HT8xx adapters: each port with a device gets both edges too (port 1 P48 and
  P2333, port 2 P748 and P2433, read from the HT802's settings pages); 715 tests. On the HT802:
  with P48 an address that does not answer, it reached the server set in P2333 (after a reboot;
  the adapter applies these only then). Edge load across two edges (`edge_load.py --edges
  --podman` on the `ci/cell` containers): 2,000 TLS phones from one address split between the
  app server's edge and site B's, all registered (REGISTER 7-8 ms at p50), 50 of 50 calls from
  the app reached their phone through the edge holding it (28 and 22), Kamailio about 10% of a
  core and 58 KB of shared memory per phone on each edge. Found: the test made the generator an
  office IP of each of its tenants, but an address exempts one tenant only, so the edge banned it
  for flooding; the generator now goes on the platform allowlist (the single-server run likely
  passed because the lab's allowlist covered it). On real devices against production: the
  GRP2612G with P48 an address that does not answer registered and called out through P20047
  (each new call about 4 s slower: it tries P48 first); the HT802 registered through a relay
  standing in for edge A and, when the relay stopped, through P2333 at its next refresh (45 s;
  it does not react to the closed connection).
- Cells step 5, media (#6), done (2026-12-07). The app drives every media server (one event
  socket each, commands routed by channel; files to and from another server over SFTP as
  `qpbx-files`; each server's CDR spool imported; `media_servers` table with drain,
  `QPBX.Release.media_drain/2`); Kamailio sends new calls by call load (dispatcher set 0,
  algorithm 10), tries the next server after 2 s without an answer and keeps every media server's
  address inside; Ansible puts the event socket and dialplan fetch on the cell network. Calls on
  a media server whose event socket drops now end when it stays down 30 s or comes back without
  them (before, their call processes never heard). `ci/cell/test.py` with site B also a media
  server: 44 of 44 (two calls from one edge on the two servers; a drained server kept its call
  and took no new ones; a voicemail on site B's, greeting there and message back; its call
  records imported; site B's FreeSWITCH killed: the call on the other server went on, a new call
  went through in 1.3 s, and the app ended the killed call's channels when it reconnected).
  Single server in the lab: call suite basic, outbound, inbound, features, recording, records and
  trace 30 of 30; 723 tests.
- Large tenants (#25), done (2026-12-07). Call control no longer copies a tenant's whole
  configuration on every lookup: the cache keeps each extension (with its devices and logins)
  and each DID as its own entry, found by id, number or login (`Cache.extension/3`, `did/3`),
  and the snapshot handed out holds a handle instead of the extension list. Lab
  (`large-tenant.py`): a tenant with 20,000 extensions, two of its phones registered, 6 of 6
  calls answered, the app 276 MB before and 401 MB after (cache 90 MB), the CDR importer under
  1 MB, no restart (before: over 1 GB in the importer alone, the app killed again and again);
  7 of 7. 729 tests.
- Cells step 6, app (#7), done (2026-12-07). A cell's app servers are one Erlang cluster
  (`QPBX.Core.Cluster`, distribution on the cell addresses, ports 9100-9105 and epmd open between
  app servers only); one of them, elected through `:global` (`QPBX.Core.Leader`), runs call
  control and the once-per-cell workers, and the others forward what reads live state to it
  (`Leader.run/4`). Files can go to S3 (`QPBX.Storage.S3`, required with several app servers).
  FreeSWITCH asks each app server in turn for the dialplan; Kamailio sends registration reports
  to the next app server when one does not answer. The fax queue runs on the leader only, and
  Oban's Lifeline (new) puts a job cut off with its server back after 30 minutes (it was stuck
  for good before). Found and fixed on the way: FreeSWITCH's event socket needs one named ACL
  list (`qpbx-apps`; one `apply-inbound-acl` per app server refused them all), a starting app
  server must join the others before its election (it took the leadership from the running
  one, restarting call control), the database seeding ran on both app servers at once, and
  round-robin turns were reset by every cache clear (the flaky ring-group test). `ci/cell/test.py`
  with site B also an app server and Garage as the S3 store: 54 of 54 (the leader stopped: the
  other took over in under a second, drove both media servers, took a call, a registration and a
  fax-queue job; the stopped server rejoined without taking the leadership back; a file stored
  by one app server read by the other). Not handed over to a new leader: calls in progress (their
  audio goes on, later features do not), HEP traces (first app server only). The call suite
  cannot target a cell yet (it sends to 127.0.0.1); single server in the lab: basic, outbound,
  inbound, features, recording, records and trace 30 of 30; 727 tests.
- 4-29 Go-live: production runs the release bundles (v0.1.0-pre.41 since 2026-12-06); watching
  it. A test fax in production is still to do (not possible yet).
- FreeSWITCH hardening (2026-12-05): a daily CI check for new FreeSWITCH releases and security
  advisories (`scripts/check_freeswitch.sh`; all 40 published are fixed in our 1.11.4), SIP
  MESSAGE refused at Kamailio (405, inside calls too; checked by the call suite), and
  mod_conference, mod_callcenter and mod_local_stream no longer built or loaded. Lab: the call
  suite 60/60 (with the MESSAGE check), the IPv6 check 17/17, the three modules gone from the
  server.
- The From towards carriers: a registration trunk's registrar, an IP trunk the service IPv4
  address (an IPv6 trunk unchanged: no brackets in a dial string), instead of FreeSWITCH's `127.0.0.1`; the dial no longer rebuilds a carrier's leg
  as if it were a phone's (it overwrote that From). Lab: call suite 59/59, IPv6 check 17/17.
  Production (pre.35): a call out through the carrier answered with the server's address in the
  From. Then the request line and To name the carrier too (`sip_route_uri` to Kamailio, as
  phones' legs); lab: call suite 59/59, IPv6 check 17/17. Production (pre.36): a call out
  through the IP carrier from an HT802 port, answered, with the carrier's address in the request
  line and To and the server's in the From; no 127.0.0.1 left but FreeSWITCH's Via. IPv6 trunks
  the same: FreeSWITCH sets the From and To URIs, Kamailio writes the request line from the
  address it picks. Lab: the IPv6 check 17/17 (the carrier got `INVITE sip:<number>@[its
  IPv6]:<port>`, To the same, From at the service IPv6), the call suite 59/59.
- 5-5 HT8xx: an adapter's ports are devices sharing its MAC (`port` 1 or 2), one config with
  each port's account and the fax-safe settings, a port without a device switched off; the
  portal asks for the port. P-values read from the owner's HT802 (firmware 1.0.43.11). In
  production (2026-12-05): an HT802 pointed at the server fetched its config, both ports
  registered over TLS, "Provision now" made it fetch again, and a call to port 1 was answered
  with SRTP and A-law (30 s, audio both ways, MOS 4.49). The adapter sends its fetch password
  only when asked, so the config now sets P20713 (send it always; seen working after a manual
  change and a restart). It restarts after a fetch that changes its settings. Port 2 answered
  the echo test too. The echo test now says what it is (FreeSWITCH's "After the tone, I will
  echo your audio back to you."), then one beep, instead of 6 s of beeps. Heard on port 1 with
  its first word cut, so it now starts 1 s after the answer instead of 0.3 s. After pre.37
  restarted Kamailio the adapter was unreachable until its next registration refresh (2.5
  minutes: it ignores the closed TLS connection), so Grandstream phones and adapters now
  register every 2 minutes instead of 5. In production after the change: each registers about
  once a minute, and after a Kamailio restart the adapter's ports and a GRP2612G were back in
  30, 45 and 50 s. Next: a fax through it (needs a fax machine on a port).

## Done recently (newest last)

- Code standard (done, 2026-12-03, roadmap items 1 to 9): `docs/CODING.md` (the guides we follow, our rules, where the
  shared pieces live, a cleanup roadmap). Item 1 done: Credo's copied-code check is on and
  finds nothing; the number format form (`NumberRuleFields`), the setup-link step
  (`LiveHelpers`) and the tests' sign-in (`ConnCase.signed_in/3`, `Fixtures.totp_enabled/1`)
  are one copy each. The platform's number format page now shows the tenant page's longer
  labels. Item 2 done: a signed-in tenant admin setup and API key fixtures in `test/support`;
  CI and `mix precommit` run the tests with warnings as errors. Item 3 done: signed-in pages
  render `<Layouts.app flash={@flash} {@shell}>`, one local-time and duration formatter, one
  empty-field rule and one import status chip (the FreePBX import's skipped rows now read "Not
  imported", like the CSV import's); checked in the lab with the portal screenshots. Item 4
  done: `Core.Owned` (ownership of typed ids), rules audited through `Core.Changes` (an update's
  entry now lists what changed), `Core.Formats` (email, short numbers; the email checks that
  accepted a trailing newline are gone, and the remaining forms say "must be a valid email").
  Item 5 done: `Core.IP` (one parser and range check), `Integrations.validate_destination/2`,
  shared API controller helpers, `Telephony.FaxVars`; lab: webhooks, fax both ways and admin
  pages pass. Item 6 done: the lab and CI scripts share `lab/lib/qpbx_lab.py`, `lib.mjs` and
  `lab/lib/lab.sh`; ruff and ShellCheck run in CI; a sample of lab scripts re-run and passing.
  Item 7 done: one `qpbx_package` role for our packages, ansible-lint's `production` profile
  required; the whole playbook run on the lab server. Item 8 done: nine large files split
  along their sections (the call process, the router, call records, alert sources and
  delivery, the layout, three portal pages), no behaviour change; lab: the whole call suite
  60/60 with fax both ways, alert sources 6/6. Item 9 (security audit, ASVS 5.0 level 2) in
  progress: an account with two-factor on now only verifies a code at login; enrolment and
  skipping are for accounts without it (`Core.enable_totp/3` refuses an enrolled account); rule
  names reach FreeSWITCH without expandable characters and FreeSWITCH's `api-expansion` is off
  (checked in the lab: `${uptime()}` ran before, refused after); special numbers are the
  platform's alone (deployed as v0.1.0-pre.12). Then the rest of the audit's list, checked in
  the lab (whole playbook; call suite 60/60, fax 9/9 through the converter sandbox, SIP
  protection 32/32, edge 24/24, API 47/47, CSV 12/12): sign-in limits per account and per IPv6
  /64, sign-ins audited, single-use codes atomic, salted recovery codes, encrypted session
  cookie, only the newest setup link works, API keys cannot outgrow their maker, role changes
  sign out; office IPs exempt only their own tenant, registration trunks answer only their
  registrar, carrier redirects ignored, names safe in dial strings, fax boxes per user, SRTP keys
  out of traces; fax converters in a stacked AppArmor sandbox, migrations' owner password in a
  root-only file, local ports per service account, nginx body limits and sign-in rate limits,
  one-time links out of the logs, ECDHE-only TLS 1.2, Erlang on loopback; sign-in limits as
  their own firewall scope, the human check for everyone. Breached-password checks are left to
  an outside provider later.
- Phone registrations kept across Kamailio restarts (2026-12-04): usrloc writes through to
  `kamailio.location` and loads it at start. Lab: a phone reached without registering again
  right after a restart (`phase2-calls.py` 30/30; before the change the same check got 480 and
  the rest of the run failed).
- Scans of the lab (2026-12-04, `lab/tools/security_scan.py`): ZAP's active scan of `/v1` with a
  tenant key found no injection, no cross-tenant access and no leaking errors; SIPVicious could
  not tell extensions from non-extensions (every REGISTER is challenged alike), found no password
  in its list, and the server names itself only "Q-PBX". ZAP's header findings fixed: every
  response (pages, static files, the API) now carries `nosniff`, same-origin
  `Cross-Origin-Resource-Policy` and `-Opener-Policy` and a `Permissions-Policy` without
  camera, microphone or location (an endpoint plug), and HSTS once (the app's; nginx's copy
  removed). Left on purpose: `style-src 'unsafe-inline'` (LiveView's transitions), no
  `Cross-Origin-Embedder-Policy` (it would block the outside human-check providers).
- Grandstream desk phone in production (D-1, 2026-12-04, GRP2612G on an extension with Meow on
  another): calls with clear audio both ways, hold, blind and attended transfer, the phone's
  3-way merge, a busy lamp key (BLF), the echo test, the mailbox. Found and fixed: the mailbox
  menu said "enter your password, followed by" without "pound" (the word is its own file), and
  answered prompts lost their first syllable (now a 1 s pause after answering, in one place,
  `Telephony.Answer`); and no greeting before a voicemail recording on any phone: the voicemail,
  mailbox menu and IVR steps were sent without FreeSWITCH's event lock, so each started inside
  the one before (the recording at once, the greeting cut). All flow steps now go with the lock;
  `phase2-voicemail.py` 19/19 (greeting, then the recording, the message, its email, the light,
  the PIN menu; the check also brought up to date: the email's other attachments, the hold
  music's cached copy). The voicemail light works once the phone subscribes ("Subscribe for
  MWI" on). D-1 done.
- Mailbox menu (2026-12-04, at the owner's request after D-1): the counts, a main menu (1 new,
  2 saved, 0 options, # goodbye), each message announced by number, date and caller, 7 delete,
  9 save, 5 repeat, # next, "no more messages" back to the menu; options to record the greeting
  and change the PIN by phone (`VoicemailMenu`). Numbers and dates were silent before: `say`
  had no language configured and FreeSWITCH no time zones (now a `languages` section, and
  `timezones.conf.xml` made from the system tzdata). Lab: `phase2-voicemail.py` 19/19; unit tests
  for every menu path; no `say` errors in FreeSWITCH's log.
- Calls cut at 30 s (2026-12-04, found in production on the mailbox menu: 7 pressed after 30 s
  hung up): the park loop checks the dialplan's `park_timeout` between steps, and since pre.16
  (event lock) it gets control back between them, so a menu, an IVR or voicemail after 30 s of
  ringing ended there. Now the dialplan schedules a hangup at 30 s and the call process cancels
  it when it takes the call (`Call.take/1`, again after a blind transfer). The lab check now
  stays on past 50 s (20/20).
- Office address changes (2026-12-04, after one in production: the office's public address
  changed, the Grandstream stayed registered at the old one for up to an hour, calls to it rang
  into nothing): Kamailio drops a phone behind NAT that stops answering its keep-alives after
  120 s (`qpbx_kamailio_keepalive_timeout`), so it reads as unregistered and calls take its
  no-answer steps at once; the registrations page shows such a phone "not reachable" (Kamailio's
  live table); a phone that never answers a call gets its own hint naming the address it was
  tried at; the `address_changed` alert names the phones left at an old address as soon as
  another phone of the company comes back from a new one, and resolves when they register
  again. Lab: `address-change.py` 8/8 (dropped after 166 s, a call to it ends in 4 s).
- Post-quantum key exchange (2026-12-04): TLS offers the hybrid X25519MLKEM768 first and falls
  back to X25519 and the NIST curves: the portal and API (nginx `ssl_ecdh_curve`), SIP over TLS
  (Kamailio's own OpenSSL config) and the app's own connections (mail, syslog, webhooks, the
  human check, KMS: `QPBX.Core.TLS`, which also replaced three copies of the verified-TLS
  options). Debian 13's OpenSSL 3.5 already did this for nginx and Kamailio by default; now it is
  set. OTP's default never reached ML-KEM. SSH (OpenSSH 10) uses mlkem768x25519 already; backups
  (restic, pgBackRest) and certificates (acme.sh) use their own TLS, already post-quantum. New
  call-suite section `tls`: 8/8 on the lab (both ways for each, by the peer's own trace).
- Every UDP phone pinged (2026-12-04): the keep-alive drop covered only phones behind NAT; a
  phone that puts its public address in its Contact (the Grandstream after a reboot) was never
  pinged. Now every UDP registration gets OPTIONS (TCP and TLS are not pinged: their connection
  tells). Lab: `address-change.py` 11/11 (a public-address phone dropped, one answering kept, a
  TLS phone kept past the timeout).
- `*97` without a mailbox (2026-12-04): answered with "this feature is not available" instead of
  refused as an unknown number (phones showed "404 Not Found").
- Phone alerts can be switched off (2026-12-04, notifications page, "Phones"): no notices about
  phones going offline or left at an old address for that person (a mobile app that registers
  only when open raised them all day); a mandatory category still reaches them.
- Arabic wording (2026-12-04): a tenant is مؤسسة (organization), not مستأجر (a renter), in all
  46 texts, with the feminine agreement.
- 5-1 Provisioning service (in progress, 2026-12-04): `QPBX.Provisioning` area and
  `GET <portal>/prov/cfg<mac>.xml` (the portal's own name and certificate, no new DNS record or
  certificate name: a simplification of the breakdown's `prov.<domain>`). Devices with a MAC keep
  their SIP password encrypted and get their own fetch password and a 7-day first-fetch window
  (`Core.Provisioned`); HTTP Basic over HTTPS; 30 fetches a minute per address, 6 per MAC; every
  fetch logged (`provisioning_logs`). Lab: through nginx, first fetch 200, with its password 200,
  afterwards without it 401, wrong password 401, unknown MAC 404, each logged.
- 5-2 GRP26xx template (in progress, 2026-12-04): account 1 over TLS with SRTP offered, keep-alive,
  voicemail code and MWI, the config server with the phone's password; P-values checked against
  the owner's exported GRP2612G configuration. Production test (2026-12-04): the owner's GRP2612G,
  factory reset, config server set by hand, fetched its config (first fetch) and registered on its
  own over TLS. It showed two bugs, fixed: over TLS with `sips:` URIs (Grandstream's default)
  FreeSWITCH answered with a TLS Contact and the ACK never reached it (calls dropped at 32 s, the
  "poor audio" alert, the voicemail static, *97 not hanging up); Kamailio now hands FreeSWITCH
  `sip:` and sends in-dialog requests to its plain loopback address. And a labelled device
  (`90002-office`) subscribed its voicemail light to its own login; Kamailio maps it to the
  extension. Lab: `phase2-voicemail.py` 27/27 with a labelled device's light and a `sips:` call
  (`lab/tools/sips_call.py`).
  Then (pre.23, pre.24): the template registers every 5 minutes (P32; a TLS phone did not
  notice Kamailio restarting and stayed unreachable until its hourly registration), and
  voicemail sends exact silence to the caller while it records (FreeSWITCH's record wrote faint
  noise, `record_waste_resources` 1400, which phones turned into static; 65535 makes it zeros).
  Confirmed on the phones by the owner: calls past 32 s, `*97`, the voicemail light, no static.
  The phone's own fetch password works: with its window closed it fetched with it (`ok`).
- 5-3 Portal (in progress, 2026-12-04): each device's provisioning status from its latest fetch
  (waiting until …, set up at … from …, refused: why) and a guide under the device form with this
  server's address (`<portal>/prov`, the Grandstream fields by name, DHCP option 66); MACs shown
  as `00:0B:82:12:34:56` and typed with colons. A password reset reopens the first-fetch window
  of a phone that never fetched with its own password. "Provision now" (portal and
  `POST /v1/devices/{id}/provision`): a SIP NOTIFY check-sync through Kamailio to the phone's
  registered address (`Edge.check_sync/2`); a lab phone receives it. The devices part of the
  extension page is its own LiveComponent (`ExtensionDevices`). Still to do: BLF keys and time
  zone (from a second exported configuration); "Provision now" on the real phone.
  Keys and time (2026-12-04, from the owner's GRP2612G exported before and after one change
  each): a provisioned phone's keys 1 to 16 in the portal ("Keys" on a device) and
  `PUT /v1/devices/{id}/keys`, BLF on an extension, key 1 the line; the organization's time zone
  as a POSIX rule (`Provisioning.PosixTz`, from tzdata: Israel's Thursday 26:00 written as Friday
  02:00:00, as the phone writes it); English organizations' language. Key labels on the phone
  (P1463+2n, from a third pair of exports); keys 7 to 16 (P23800 on, four per key) and Arabic
  organizations' language (`ar`), from a fourth.
  "Provision now" on the GRP2612G: the phone answered 401 (it authenticates NOTIFY by default,
  and that stays on). The app now answers the challenge with the device's SIP password and
  sends it again on the same call (`Edge.Digest`); checked on the lab through Kamailio against a
  challenging responder (401, then 200 for the answer).
  On the GRP2612G: Provision now answered and fetched, the busy-lamp keys showed. Fixed: saving
  keys a second time was refused ("one key per position" counted the keys being replaced).
- 5-4 Zero touch, moved to a later phase (D-13) on 2026-12-04, the owner's choice. Done before
  that: DHCP option 66 (`https://<portal>/prov`) in the portal's setup guide, and a device's new
  password always reopens its 7-day first-fetch window (a factory-reset phone has lost its fetch
  password; DECISIONS).

- Sizing (done, 2026-12-03, before 4-26): measured on 1 vCPU / 1 GB (Debian 13, no swap). The
  installer works (peak 742 MB), the call suite passes 52/53 (one recording check slower than
  its wait under load; passes alone), 5 five-page faxes each way all arrive (35 s in, 43 s out,
  289 MB still available), and 30, 60 and 100 concurrent calls are all answered with MOS 4.5 and
  no loss (CPU 73% idle at worst, 808 MB used at 100 calls). The README, the install guide and
  the spec state 1 vCPU / 1 GB at least and 2 vCPU / 2 GB for real use; the installer refuses
  under 1 GB and warns under 2 CPUs or 2 GB. The load script reads the server's core count and
  the lab's known_hosts.

- Install guide (2026-12-01, at the user's request): `docs/INSTALL.md` (a Debian 12 server
  with Ansible, from packages built here; marked pre-alpha) and an example inventory
  (`ansible/inventories/example/`); the README says pre-alpha and lists what is built.

- 4-20 Debian 13 (done, 2026-12-02): the platform runs on Debian 13. FreeSWITCH 1.11.4 (PCRE2;
  sofia-sip 1.13.19, spandsp 3.1.1; an important security release, and FreeSWITCH's own CI is on
  Debian 13) builds with no compiler workarounds; the app is built on Debian 13 with the same
  Erlang 28.4.1; Kamailio 6.0 and PostgreSQL 17 come from Debian itself (the two outside
  repositories are gone; the PostgreSQL version is one setting, `qpbx_pg_version`). The CI
  images, the qpbx-fwd test, the lab VM script, the install guide and the docs say Debian 13.
  Lab: a fresh Debian 13 VM installed by the playbook (backups included: pgBackRest with
  PostgreSQL 17), then the whole call suite passed (56 checks, then fax both ways and push after
  the workstation slept: 10 more; the fax peer stays on Debian 12 with FreeSWITCH 1.10.12, so
  faxes cross versions). Found on the way: `qpbx eval` crashed when run from a folder its user
  cannot read (Debian 13 home folders are private; the wrapper changes to the app's folder);
  AppArmor needed Debian 13's paths (`/usr/share/iproute2`, `/etc/paperspecs`) and fontconfig's
  lock links; after that, no refusal in a fax run. The Debian 12 lab server is kept shut off.

- 4-21 Call tests in CI (done, 2026-12-02): CI already ran the IVR, ring group, time condition,
  recording and the other sections; fax was the one it skipped. `ci/calls/test.sh` now starts a
  second container from the same image as the fax peer (`fax-peer.yml`, inventory group
  `qpbx_fax_peer` in `ansible/inventories/ci`), both on their own container network; SIP flows
  between the containers' addresses while SSH goes through mapped ports (`run.py` takes the
  peer's and the server's SIP addresses and the peer's SSH options apart:
  `QPBX_CALLS_FAX_PEER_IP`, `QPBX_CALLS_SERVER_IP`, `QPBX_CALLS_FAX_PEER_SSH`; the fax peer role
  `fax_peer_ip`). Local run of the CI script: 63 checks, none skipped, faxes both ways. Also: a
  push that changes only Markdown files no longer runs CI, the packages or the call tests (a plan
  edit had cost a full call-test run).

- 4-22 Installer (done, 2026-12-02): `packaging/release/install.sh` on a fresh Debian 13 server
  checks the machine (Debian 13, amd64, 1 GB of memory, 15 GB free, ports free), asks for the domain,
  administrator, management addresses (the SSH session's address suggested), certificate mode
  (and the DNS provider for wildcard), email and backups, or reads them from `--answers FILE`
  (`--yes` asks nothing); checks the answers (DNS of portal, sip and a wildcard name, the
  Cloudflare token, the mail server); downloads the release bundle and checks its signature with
  `gpgv`; runs the bundle's playbook against itself; creates the first administrator (or a new
  link for the existing one) and prints the setup link. Answers in `/etc/qpbx-install` (root
  only); a rerun repairs (lab: `changed=0`). Backups switch on once the backup server accepts
  the printed key. `packaging/release/build-bundle.sh` builds and signs the bundle; the Packages
  workflow publishes a release on a `v*` tag, signed with the release key (ed25519, fingerprint
  8DC6F48693964D8C14672784E5D8CE0F9410ABFA, expires 2029-12-01; public half
  `packaging/release/qpbx-release.asc`, private half in the secret `QPBX_RELEASE_SIGNING_KEY`). The
  firewall check takes `qpbx_controller_ip` (the installer passes the SSH session's address).
  Lab: a fresh VM installed by the script alone in 3 minutes, the setup link opened, a tampered
  bundle and a missing key refused, then the call suite: 53 checks passed (webhooks and push
  need a receiver the server trusts, fax a peer: covered by CI and the lab server).

- 4-23 Upgrades (done, 2026-12-02): `qpbx upgrade`, `qpbx rollback`, `qpbx status` (the app
  role's `/usr/local/sbin/qpbx-upgrade`, on servers set up by the installer). Guards: 3 GB free
  on the watched disks, the database, FreeSWITCH and Kamailio healthy, backups not failing, the
  signature against the key saved at install, `UPGRADE_FROM` (no skipping a release that needs
  a step in between). Then a `pg_dump` and `/etc/qpbx` saved, calls drained (`--drain`, 10
  minutes), the new release's playbook with the saved variables, health checks within 5
  minutes (services, the portal's health through nginx, SIP OPTIONS, FreeSWITCH, migrations).
  A failure rolls back: the dump restored into a new database and swapped in by name in one
  transaction only once it worked (the upgraded one kept as `qpbx_failed_<time>`), the previous
  release's playbook (downgrades allowed), an `upgrade_failed` alert; a later upgrade that
  passes resolves it. Automatic updates: an hourly timer, the mode (off, notify, security, all)
  and hour in the portal (Settings > Updates, also `PATCH /v1/platform-settings`) and asked by
  the installer. Releases: `[security]` in the tag message marks a security release;
  `packaging/release/upgrade-from`; published as normal releases (GitHub's latest skips
  pre-releases). Fixed on the way: the installer's Debian check replaced its `VERSION`
  (os-release sets one), so a download from GitHub would have asked for "13 (trixie)".
  Lab, a fresh VM installed by the installer at v0.1.0 from a local release source: upgrade
  to v0.1.1 in 40 s (a new app package); v0.1.2 built with an extra migration and a broken
  health check: failed, database restored (migration back, its table gone), v0.1.1 back and
  healthy, calls pass, the alert raised; automatic updates set to all: nothing outside the
  hour, v0.1.3 installed inside it, calls pass. The lab run also caught: `check_migrations`
  needing the owner role, the dump unreadable by postgres (the first version dropped the
  database before restoring it: now restore first, swap after), and systemd's start limit
  (5 in 5 minutes) hit by an upgrade and its rollback (cleared before each playbook run).

- 4-24 Leftovers (done, 2026-12-02), both items as agreed with the user:
  - Fax images: JPEG and PNG can be sent (portal: up to 20 images at once, one fax, a page
    each; API: a JPEG or PNG body is one page). Made one PDF at submit by Pillow
    (`priv/fax/images_to_pdf.py`, package `python3-pil`, in its own limited process under the
    app's AppArmor profile): upright by EXIF, landscape turned to portrait, transparency on
    white, grey, then Ghostscript dithers it like any PDF. A mix with a PDF or TIFF, more than
    20 images or an unreadable one is refused.
  - Calls and faxes together: `GET /app/history/export` (a button on the Calls page, with its
    days) and `GET /v1/history/export`: one CSV, oldest first, a row per call (its a-leg) and
    per fax received or sent (`time,type,direction,from,to,duration,pages,result,id`).
  - The known bug from 4-23 fixed: a health alert raised before an app restart now closes on
    the first good check after it (the health checker publishes its first "ok"), and a
    PostgreSQL restart (the install, backups switched on) is no longer a crash loop (pooled
    database connections are not counted; a database that stays down is still its own alert).
  Lab (the Debian 13 lab server, app deployed): the fax section 9/9 with a landscape JPEG sent
  through the API reaching the fax peer as one page, and the combined CSV holding today's calls
  and faxes in order; basic calls 7/7; a Kamailio `service_down` alert open since 2026-11-29
  closed by the first check after the deploy. Several images at once in the portal: tested
  against Sending and in a LiveView test with one image (LiveView's test upload client stops on
  a second file), not in a browser.

- 4-25 Done-when in the lab (done, 2026-12-03): `lab/done-when/phase4.py <vm> <backup-vm>` runs
  `phase4-path.py` (condition 1), `phase4-fax.py` (condition 2), the call-flow editor check and
  the whole call suite (its receiver now trusted by the lab server, so webhooks and push run).
  - Condition 1, met (13/13): a carrier's call to a number, an open time condition, an IVR,
    key 1, a ring group ringing 201 and 202 at once, 201 answers. Call records: the carrier's
    leg answered, 201's leg answered, 202's not answered; the recording (201's rule "always")
    linked to the call, MP3; a second call answered by 202 (rule "never") not recorded;
    webhooks `call.started`, `call.ringing`, `call.answered`, `call.ended`, signed, in order.
  - Condition 2, met: 20 consecutive 5-page faxes in (the peer to a fax box), 35 s each, and
    20 out (API to the peer), 43 s each, all on the first try.
  - Condition 3, met (2026-12-19): a Meow mobile app killed in the background rings within 3
    seconds, tested by the user on a real phone. Condition 4 (two weeks in production): at
    go-live (4-29), by the user's choice. Whole call suite in the same run: 65/65.
  - Bugs the run found and fixed: recording rules ignored for a ring group's calls (now the
    rule of the member who answered, read from its leg at the bridge; `*1` bound beforehand if
    any member is on demand); no `call.ringing` for a dial after the caller was answered (an
    IVR before it: no progress events from FreeSWITCH, so it is sent when the dial starts); a
    ring group phone that lost the race recorded as failed (`LOSE_RACE`, `PICKED_OFF` are now
    not answered); the API's fax, recording and voicemail lists, documented newest first, came
    in random order (pages sorted by UUID; now in the list's own order, the cursor the last
    item seen, an error if it is gone); TLS to every mail server that needs a login failed (no
    certificate authorities given to the SMTP client; now the system's, checked by name);
    alert emails, pushes and portal pages showed English titles to Arabic readers (alerts now
    keep their untranslated sentences, `QPBX.Notify.AlertText`; 49 translated); values in
    Arabic emails were reordered (now isolated, FSI/PDI); email times were ISO and UTC (now the
    tenant's zone, named: "2026-12-03 10:53 IST"); a phone-offline alert for a deleted tenant
    failed to save (skipped). Lab: the fax peer's address moved between .84 and .85 (DHCP), which
    lost faxes; the lab VMs now have fixed addresses (`lab/tools/static-ip.sh`); long runs hold
    off sleep (`systemd-inhibit`).
  - Real email through an outside mail service (lab only): every email kind in English and
    Arabic reached the user, checked by the user; the lab went back to its mail catcher after.

- 4-26 Bulk CSV import (done, 2026-12-03): extensions and numbers from CSV files people fill in
  (`QPBX.Migration.csv_*`, the FreePBX importer's report shape). Extensions (a tenant's): number,
  name, caller ID, SIP password (else made up, shown once), MAC, voicemail with PIN (else made
  up) and email, call waiting, DND, ring time, the three forwards, follow-me numbers, call type
  and fax box; one desk phone each, login = the extension number. Numbers: the platform's
  columns (number, trunk, company, destination) add them to a trunk and a company; a tenant's
  (number, destination) point its own. A template to download, a dry run row by row (every
  value checked with the same changesets, so the dry run and the import refuse the same rows,
  with the line and why), then the import; existing rows left as they are, duplicates and
  unknown columns reported. The reader takes quotes, CRLF, a byte-order mark and spreadsheets'
  semicolons; refuses files not in UTF-8 (saying how to save them), over 2 MB or 2,000 rows.
  Portal: one page (`CSVImportLive`) behind "Import from CSV" on Extensions, Numbers and the
  platform's Numbers; API `POST /v1/extensions/import`, `POST /v1/numbers/import` (the CSV as
  the body, `?apply=true` imports) and their `GET .../import-template`. Tests: the reader, both
  imports, the API, the page; Arabic done. Lab (`lab/done-when/phase4-csv.py <vm>`, 12/12): 100
  extensions from one CSV through the API (dry run writes nothing; import in 2.6 s; a second run
  leaves them), all 100 phones register with the imported passwords (given and made up) and the
  server sees 100; the platform imports 10 numbers pointed at extensions and a ring group, the
  tenant repoints 5 to voicemail.

- 4-27 Recording retention and search (done, 2026-12-03): the plan limit
  `recording_retention_days` (the most, overridable per tenant) and the tenant's own choice
  within it (`Core.RecordingRetention`; empty on both: no time limit, the plan's storage still
  applies); a daily prune at 02:53 (`Recordings.Prune`, Oban cron) removes older recordings,
  rows then files. Search on the server: from and to days in the tenant's time zone, a number
  (as typed or as the tenant dials it, finding the stored E.164), an extension, a direction;
  newest first, up to 1000 (the list was the newest 300 before, searched in the browser).
  Portal: a filter bar on Recordings and a "How long recordings are kept" section for admins;
  the plan form has the new limit. API: the filters on `GET /v1/recordings` (400 for one that
  does not fit), `GET`/`PUT /v1/recording-retention`. Tests: filters, retention, the prune, the
  API, the page; Arabic done. Lab (`lab/done-when/phase4-recordings.py <vm>`, 15/15): six
  recordings stored as call control stores them over 90 days; each filter through nginx; a
  retention past the plan's refused, 30 days set; the prune job (the cron entry checked) removes
  the three older ones, their files gone from storage, the rest kept. The call suite's
  recording section (real calls, MP3, on demand by `*1` and by the API) passes in the lab, now
  also alone (`--only recording`: it points the number at 102 itself; before, it relied on the
  features section having done it).

- 4-28 Backups to S3 and `qpbx restore` (done, 2026-12-03): `qpbx_backup_type: s3` beside
  `sftp` (pgBackRest `repo1-type=s3`, restic `s3:`; endpoint, port, bucket, region, keys, host or
  path style, an optional CA), the installer asks none/sftp/s3 (S3 starts at once, no key to
  authorize; the answer files from before keep SFTP). `install.sh --restore [--time T]` rebuilds
  a server on a fresh machine from its answers file; `qpbx restore [--time T]` puts a server's
  data back in place (typed confirmation). A point in time takes the newest file snapshot at or
  before it, so files match the database. Lab (Garage behind nginx on the backup VM,
  `lab/tools/s3-store.sh`): a fresh server installed with S3 backups in 4.6 min, first backups in
  the bucket; data, a files backup, more rows archived; the server destroyed; a fresh VM restored
  by `install.sh --restore` in 4.8 min with every row and healthy; then `qpbx restore --time`
  in 1 min, back at the time given (the later row gone). Found and fixed on the way: the time
  was cut at its space by `-e key=value`. The restored server's calls were not run this time
  (the 2-10 restore check covers calls after a restore); the full run is
  `lab/done-when/phase4-s3-restore.py`.

- Addresses (2026-12-03, during go-live): companies can sit directly under the base domain
  (`<company>.example.com`): platform names (www, portal, sip, mail...) are refused as company
  names, and the per_host certificate leaves out the base domain when it points elsewhere (a
  website). The installer asks for the management (portal) address and the phones' (SIP)
  address separately from the companies' base domain (default portal.<domain> and
  sip.<domain>); lab: a clone installed with both under another domain.

- 4-30 Call records to syslog (done, 2026-12-03): every stored call (`CallRecorded`, a new
  event from the CDR importer, its a-leg once) and every fax received or sent go as one RFC 5424
  line each (local0.info, app qpbx, message id call or fax, the record as JSON with the tenant)
  to the server in the platform settings: UDP, TCP (RFC 6587 framing) or TLS (the system's
  authorities), one connection kept, up to 1000 lines waiting while it is away, retried every
  10 s. Settings page section with a test line; `POST /v1/platform-settings/test-syslog`.
  Tests: the line, UDP from a real event, TCP framing and a refused connection, the settings,
  the page and the API, the event after a stored batch (and not for a re-import).

- 4-29 Go-live (in progress, 2026-12-03): the production server is a fresh Debian 13 VPS (2
  vCPU, 2 GB). The FreePBX backup served three companies; `only` on the FreePBX import takes
  each one's part (extensions, ring groups, numbers). Waiting on: the wildcard DNS record, the
  mail and backup settings, and the carrier accepting the new server's address. Installed on the
  server (`v0.1.0-pre.1`, signed with the release key, per-host Let's Encrypt certificates, mail
  by SMTP). Found there: the hardening turned off root's SSH login, and on providers
  whose only account is root that locked the owner out; now the deploy does not touch
  SSH at all; the installer advises keys only and an admin account instead of root. Also found: in per_host mode a company's
  portal address (e.g. qfiber.<domain>/login) showed the main certificate, so browsers warned;
  now each tenant domain with its own certificate gets its own nginx HTTPS server (written by
  qpbx-tls-reload, readable by nginx), checked valid for all three companies. First real calls:
  an outside call works after two fixes (the carrier leg offered the softphone's Opus and the
  carrier answered 488: now only the trunk's codecs; the route's strip count is digits after
  the +). Short service numbers (106 and the like) were "not found": now a numbering rule's
  special numbers (Israel: 1XX, *XXXX, 1599/1700/1800 numbers) go to the carrier as dialled. Lab: a template
  VM with Q-PBX installed (`lab/tools/vm-template.sh`), cloned in about 16 seconds instead of a
  fresh install per test.
  (Meow end to end) waits for call control (2-5).
- UFW on the server image (2026-12-03): a reboot brought back the image's UFW (on at boot,
  allowing SSH only), which shut out the portal, SIP and audio until its rules were opened by
  hand. The firewall role now opens Q-PBX's ports (80, 443, 5060, 5061/tcp, the audio range) in
  UFW whenever UFW is switched on, and reloads it; nftables still decides who may use them. The
  base ruleset no longer starts with "flush ruleset" (it wiped UFW's tables whenever ours loaded,
  so which firewall won depended on the order): it replaces only its own table. Lab: with UFW
  on, both survive an install, a reload of either and a reboot; the portal answers each time.

- Admin pages by address (done, 2026-12-03): the firewall lists take a scope "Admin pages"
  (allow or block). Once one address is allowed for it, `/platform` (its login too), any request
  of a signed-in platform admin, their live pages (the socket's own address) and platform API
  keys answer 404 from addresses not allowed for Admin pages or All; company portals and keys are
  untouched. A change on the firewall page or the platform API that would shut out its maker is
  refused. Enforced by the app (`QPBX.Firewall.AdminAccess`, `QPBX.Web.AdminIP`), never in
  nftables. Tests: the rule, the guard, the login, a copied cookie, platform and company keys,
  the page's refusal. Lab (`lab/done-when/admin-pages.mjs`, 11 checks pass): through nginx, from
  an address on no list the platform login, a signed-in admin's cookie and a platform key get
  404 and an entry leaving it out is refused, while the company login answers and live pages
  from the management network still connect; the entry removed, open again.
- Go-live gaps closed (2026-12-03): the syslog retry queue has its test (lines kept in order
  while the server is away, sent once it answers); the same lab check opens a company portal on
  its own address and its live page connects (the origin check that broke at go-live). The
  FreePBX importer brings the hold music (done by hand at go-live): the music class the
  company's numbers and ring groups use most (FreePBX's incoming routes name one per number),
  its first track uploaded and made the company's hold music; Asterisk's raw mu-law, A-law and
  16 kHz files decoded to 16-bit WAV. Tests: formats and decoding (G.711 reference values), the
  class chosen, a second run, a track too large. Checked on the production backup (on this
  machine): five tracks out as valid PCM WAV, each company's class as FreePBX played it.
- Spec additions from outside feedback (2026-12-03): admin pages by address (done, above),
  encrypted trunks (TLS and SRTP), agent and queue reports (phase 6), AI voice agents as
  a SIP destination (phase 12), Cisco multiplatform phones (phase 5); AWS-native deployment kept
  for later consideration.
- Backup page (2026-12-05): a failed backup showed only its last output line on the health
  page. Each run of `qpbx-backup` now also keeps the last 30 results (with how long each took),
  the output of the last run and of the last failed run, and the backups the repository holds
  (`pgbackrest info`, `restic snapshots`); a failure's summary is its first error line, not its
  last line. Platform > Server health > Backups, "Details and logs" (`/platform/health/backups`)
  shows them. Tests: the page (runs, the failure open, what is held, not set up); the script with
  stand-in tools.
- Database backups under a lock (2026-12-05): with the provider's lock on (R2 bucket locks),
  every nightly database backup failed at its end: pgBackRest rewrites the backup's manifest copy
  inside the locked set, and the lock refuses the second write (409
  `ObjectLockedByBucketPolicy`). The files backup (restic) was not affected, and WAL kept being
  archived. pgBackRest now runs with `resume=n` when `qpbx_backup_lock_days` is set, which writes
  the copy once (DECISIONS). The partial set a failed backup leaves inside the lock has to be
  removed with the lock lifted before the next backup can run.
- SRTP to phones on TLS (2026-12-05): calls to a phone were plain RTP even when it registered
  over TLS and the caller's side was encrypted (seen with Meow, IPv4 and IPv6 alike). Kamailio's
  registration report now carries the transport, and a call to a device registered over TLS
  offers SRTP (optional: a phone that answers without it gets plain RTP). Tests: the dial
  string for TLS, UDP and IPv6 devices; the report and the restart sync from `ul.dump`.
  First production test: Meow woken by push still got plain RTP, because the dial string was
  planned while it slept and the woken dial reused it (the same would have dialled a woken IPv6
  phone through the IPv4 profile). Every dial now rebuilds its device legs from the phones'
  current registrations, and the registration report updates them before waking the call.
- Installer run again (2026-12-05): it printed a working setup link for the first administrator
  on every run, an upgrade included. It now creates the administrator and prints the link only
  when no account has that address (`QPBX.Release.first_platform_admin/2`); otherwise it says
  the account is set up and how to get a new link.
- FreeSWITCH's address hidden (2026-12-05): phones and carriers no longer see
  `127.0.0.1:5080`/`:5082` in a Contact; Kamailio sends the service address with the profile in a
  parameter and puts it back on the way in. Call traces label TLS messages "tls" (they read
  "udp"). A phone rung by FreeSWITCH sees the caller's From with the company's SIP domain, not
  `127.0.0.1` (carrier legs unchanged). Lab: call suite 59/59, phaseD-ipv6 17/17 (the IPv6 carrier check passes again),
  click-to-call 12/12.
- Server facts in the portal (2026-12-05): Settings > Updates shows the installed release, the
  newest and the last upgrade with its result (`qpbx-upgrade publish` writes them for the app:
  hourly, after every upgrade or rollback, and at the end of an install); Server health shows
  the system (OS, uptime, load, memory), FreeSWITCH's, Kamailio's and PostgreSQL's versions,
  and the `/health/details` address with its token behind a button.
- Backup setup on the Backups page (2026-12-05): the target, the schedule, what is kept and
  the lock, from a file the backup role writes (no keys or passwords in it).
- Live calls in the portal (2026-12-05): companies' admins see their calls in progress (hang
  up, transfer; Team > Live calls); the platform's Calls page lists every company's (hang up,
  diagnosis, open by id), and platform keys can list and hang up through the API.
- A platform admin's Notifications sit next to My account, out of Administration (2026-12-05).
- Settings tidy (2026-12-05): the proof-of-work strength under Advanced; the push section
  names no gateway or app.
- API explorer per kind of key (2026-12-05): companies' links open it with only the operations
  a tenant key may call (`?for=tenant` on `/v1/docs` and `/v1/openapi.json`); platform keys get
  the platform's.
- Health checks for nginx and the firewall (2026-12-05): nginx accepts connections on 443;
  the firewall helper took the last reconcile (error on a refused set, warning when stale);
  both raise alerts like the other services.
- Back up now (2026-12-05): a button per kind on the Backups page and `POST
  /v1/backups/:kind/run`. The app (unprivileged) leaves a request file; a root path unit starts
  that backup (only the file's name is read). Running backups show as such; a second start is
  refused; audited.
- A deleted device that keeps registering (#26, 2026-12-08): failed logins for a login that
  does not exist, and any from an address on the platform SIP allowlist, never ban the whole
  address; past the address limit Kamailio bans the failing phone's port, so the other phones
  in the office go on. Allowlisted addresses' port bans are no longer lifted by the app (no ban
  churn). The brute-force alert names the login that failed (`EdgeBanned.login`), with a hint to
  remove the account from the device. Lab: `lab/done-when/deleted-device.py` 12/12 (it failed
  6/11 before the change).
- Calls in progress among the records (#30, 2026-12-08): the dashboard's latest calls and the
  call history's first page show a call as ringing, then in progress with its talk time
  counting, then its record, live from the call events (no reload). The live calls API gains
  `answered_at`. Lab: `lab/done-when/live-calls.mjs` 8/8 (a real call, both pages open in
  Chrome). The lab SIP agent can hold a call ringing and answer it on cue (`answer`).
  A user's dashboard shows calls from or ringing their extension however they were dialled
  (a number routed to them, a ring group): live calls carry `rung`, the extensions they rang.
- UnifiedPush wake-up (#28, 2026-12-08), server side: a Meow phone set to UnifiedPush gets its
  wake-ups and cancels straight from Q-PBX, encrypted for it (RFC 8291), besides the relay. Its
  address is pasted on the device (portal: the bell on a mobile or softphone device, whose kind can now be changed in place, or
  `PATCH /v1/devices/:id`, except an analog adapter's; API `PUT|DELETE
  /v1/devices/:id/push`), kept encrypted, and turns on the extension's wake-up; a push server
  that forgets it (404, 410) drops it. Done-when met on a real Android phone (Meow from its
  `unifiedpush` branch, ntfy.sh, UnifiedPush only): woken and ringing in 2.3 to 2.8 s, and a
  cancel sent before it woke cleared the incoming call by itself.
- A recording before connecting (#29, 2026-12-08): an extension can have one of the company's
  recordings played to whoever answers its outside calls, then they are connected (the caller
  hears ringing meanwhile). Set on the extension's page or with `announce_prompt_id` in the API;
  not played on its forwarded or follow-me calls. Lab (`lab/done-when/announce.py`) 7/7: the
  carrier's leg answered at once, the caller connected 4 s later after a 4-second recording, the
  call records keeping both answer times.
- A company's own email server (#17, D-12, 2026-12-08): see D-12 below.
- Alcatel SP2503G provisioning (2026-12-08): `/prov/<mac>.cfg` in the phone's own text format
  (account over TLS 1.2 with SRTP, voicemail, fetching with its own password, time zone), from
  the phone's exported configuration before and after each setting; keys 1 to 16 of its 28 (BLF
  as the phone exported one set by hand). Language not yet.
- CI's tests on 4 partitions showed three tests that depended on timing, fixed (2026-12-08): the
  leader takeover test (the application's leader, restarted by its supervisor, could win the
  election; now taken out with `terminate_child`) and two live-call pages expecting an exact
  "1:05" talk time. The call suite's one-way audio hint relied on a later section pointing the
  number back at 102; it now points it itself (it failed only in its CI shard).
- Fixed (2026-12-08, seen in production): a call to a mobile app extension whose app was asleep
  went straight to "not available": Kamailio's 477 for the app's dead connection reached the call
  process as `NORMAL_UNSPECIFIED`, which counted as "reached", so it neither waited for the woken
  app nor cancelled the push (the app kept ringing on its own). Now it waits, dials again or
  cancels. The caller of an unanswered extension without voicemail also got that 477 instead of
  480 after the message; the call's own cause wins now.
- Conference rooms 2 (#33, 2026-12-08): rooms in progress (`Telephony.Rooms`): who is in a room,
  mute, unmute, remove, lock, unlock and record, in the portal (a saved room's page, live from
  the new `ConferenceEvent`, also webhooks `conference.*`) and the API (`/v1/conferences/:id/live`,
  `/actions`, scope `calls`). A room's recording is stored with the call recordings (direction
  `conference`). In a cell a room stays on one media server: a caller landing on another is
  bridged there (FreeSWITCH now takes SIP from the cell's other media servers). Phones join under
  their extension's number and name, not their device login. Lab (`conference-live.mjs`, 7/7;
  `conference.py` 11/11); the cell's media check gets a room with callers on both servers.
- Shorter waits for tests and CI (2026-12-08): `scripts/test.sh` runs the suite in 4 partitions
  (74 s to 37 s; `mix precommit` uses it, 43 s in all); local package builds keep a cache volume
  (78 s to 35 s); CI's Dialyzer runs in its own job beside the tests; the call suite is built
  once and runs in three shards on their own servers (it was one job of about 18 minutes). Also
  the two-factor fixture now enables with the current window's code.
- Conference rooms 1 (#32, 2026-12-08): mod_conference back in our FreeSWITCH build, one
  static profile (`conference.conf`) and the Callie conference prompts in `qpbx-sounds`
  (1.0.53-2). Rooms in Core (`conferences`, RLS; plan limit `max_conferences`): a number, a
  participants' PIN and a moderator PIN (hashed, through the new shared `Core.Pin`, also used by
  voicemail), waiting for the moderator. A room is a destination everywhere (numbers, IVR
  options, time conditions, ring groups' no answer, incoming rules, the call-flow editor, the
  CSV number import) and phones dial its number; the call process asks for the PIN
  (`ConferenceFlow`). Portal Routing > Conference rooms, API `/v1/conferences`. Lab
  (`conference.py`, 11/11): the participants' PIN waiting for the moderator, the moderator PIN,
  audio reaching the room, three wrong PINs sent away, a room without PINs. Also: the flaky
  two-factor tests (a "previous window" code made just before a window ended) fixed in
  `totp_code/2`.
- Breached passwords refused (#18, 2026-12-08): a new password (setup link, changing one's
  own) that is in a known breach gets "has appeared in a data breach; choose another" (ASVS
  6.2.4, 6.2.12). Have I Been Pwned's range API: only the first 5 characters of the password's
  SHA-1 are sent, padding on; no answer within 3 s lets the password through and is logged.
  Lab: from the lab server, two common passwords found and a random one not (three lookups in
  0.56 s), the changeset refusing one. Sobelow's weak-hash finding on the SHA-1 skipped with its reason (it failed
  CI until the next commit); `mix precommit` now runs Sobelow too.
- CI green again (2026-12-08): Sobelow flagged `String.to_atom` in `Core.Cluster.connect/0`
  (cells step 6, 2026-12-07), failing every CI run since; the names come from the
  installation's configuration, never a request, so the finding is skipped with its reason.
- Sign-in proof of work (2026-12-08): the default strength is now 500,000 numbers (about 1 s on
  average on a computer; it was 60,000, near instant: a desktop Chrome measured 267,000 tries a
  second). The strengths offered are relabelled from that measurement (light 100,000, medium
  250,000, normal, strong 1,000,000, maximum 2,000,000). The browser solves only when the form
  is sent and shows a spinner with "Checking security, please wait…" meanwhile. Platform admins
  can ask for proof of work together with an outside captcha (Turnstile, Friendly Captcha,
  Captcha.eu): both must pass (`pow_with_captcha`, also in the API). On production (pre.45): the called party hanging up
  during the recording gives the caller busy (486; it was 503, then 500 from the called party's
  BYE). At most 30 seconds of a recording are played (a hint on the page says so), after a second
  of silence so a mobile hears its start; lab 10/10 (the lab carrier can now hang up by itself).
- Queues 1 (#34, 2026-12-08): call queues in Core (`queues`, `queue_calls`, RLS; plan limit
  `max_queues`): extensions as agents in order, which agent is offered a call (the one free the
  longest, each in turn, every free one at once, the fewest calls today), how long an offer
  rings, the longest wait and where callers go after it, the rest after a call. One process on
  the cell's leader (`Telephony.Queues`) holds every queue's callers and every agent's state, so
  an agent in two queues is never offered two calls; the caller's call process answers, plays
  the hold music and rings the agents it is offered (`QueueFlow`). An agent is offered calls
  when not on a call, not on do not disturb, not resting, and not unreachable in the last 30
  seconds; one not answering goes to the back. A queue is a destination everywhere (numbers,
  IVR options, time conditions, ring groups, incoming rules, the call-flow editor with the
  overflow as a branch, the CSV number import) and phones dial its number. Each wait is a
  `queue_calls` row and a `QueueEvent` (`queue.joined`, `.answered`, `.abandoned`, `.overflow`,
  also webhooks). Portal Routing > Queues, API `/v1/queues`. A phone talking on a call it placed
  now also counts as on a call (it was only the called one): with call waiting off it gets
  busy, and a queue does not offer it calls. Lab (`queue.py`, 13/13): a caller answered and
  waiting, 102 rung first and not answering, then 103 rung and answering, a caller hanging up
  while waiting, the overflow after the longest wait; the call suite's basic, features,
  parking, ring groups and hints 26/26. Found on the way: `endless_playback` starts its file
  again after a `uuid_break`, so the queue's music is `playback`, started again when it ends.
- Fixed (2026-12-08, seen in production): Kamailio's shared memory ran low (50 of 256 MB free
  after 15 upgrades in a day; the "Kamailio is not answering" alert, health `down`). Every
  upgrade runs `qpbx-tls-reload`, which sent `tls.reload` even with no certificate changed, and
  each reload keeps the old OpenSSL contexts (about 12 MB in production, 23 MB in the lab). It
  now reloads Kamailio only when the certificate files or its TLS profiles changed (a sum in
  `/run`). Production's Kamailio restarted at 0 calls (215 MB used, now 33 MB; its two phones
  back at once). Lab: unchanged runs and a touched file no reload, a changed file one.
  The alert for it is now titled "Kamailio is low on memory" (it said "not answering").
- Queues 2 (#35, 2026-12-09): queue agents log in, log out and pause with a reason (break,
  lunch, meeting, training, other), one status for all an agent's queues; an agent never changed
  is available, so existing queues work as before. From a phone: `*45` in or out, `*46` pause or
  go on, `*46` and a digit for the reason; both can be changed on the feature codes page. Lamps:
  `*45<own number>` (logged in) and `*46<own number>` (paused), which the same key dials; a
  provisioned phone's keys offer both. Portal: My extension (the user's own), the queue's page
  (its agents), API `/v1/agents`. Event and webhook `agent.status_changed`. Each status is a
  period in `agent_sessions` (RLS), for the reports (#37). Lab (`agents.py`,
  17/17): a phone pausing, going on, logging out and in, skipped or rung by the queue each time,
  its lamps following (also after a Kamailio restart), and not able to change another agent;
  `queue.py` again 13/13.
- Queues 3 (#36, 2026-12-09): the live wallboard. Each queue has a live page (Live on the list
  and on the queue's page): callers waiting with the wait of each, the longest wait, its agents by
  state (available, ringing, on a call, resting, paused, logged out, do not disturb, phone not
  reachable), read again every second; an agent's status is changed there too (moved from the
  queue's settings page). The same from `GET /v1/queues/:id/live`; the event stream carries the
  changes (`queue.*`, `agent.status_changed`, `call.*`). One rule in `Telephony.Queues` decides
  both the state shown and who is offered a call. Lab: `wallboard.mjs` 13/13 (a real call followed on the page, never
  reloaded).
- Fax queue not starting (2026-12-09): Oban starts a queue on a signal through PostgreSQL, lost
  when its listening connection was not up yet at the app's start; the `fax` queue then never ran
  until the next restart: sent faxes stayed queued, received ones were not stored (kept as jobs,
  so they arrive once it runs). It made the call tests' fax section fail now and then. `FaxQueue`
  now asks again until the queue runs.
- Queues 4 (#37, 2026-12-09): queue reports. Reports on the Queues page (`/app/queues/reports`):
  calls, answered in time, hung up waiting (and after how long), waits; charts by day (by week
  past two months) and by hour of the day; a row per queue and per agent (calls taken, talk and
  rest time, missed, pauses by reason); by dates (the tenant's days) and queue, each table as CSV;
  the same from `GET /v1/queues/report`. Each queue has an answer target (`target_seconds`, 20 s).
  An agent's talk time is its own leg's in the call records, so the two agree, also after a
  transfer. New on `queue_calls`: the agents who were rung and did not answer, and the rest after
  the call; calls from before this have neither. Shared pieces: `Core.LocalDay` (four copies of a
  day's start), `Web.CSV` (two), `Web.Chart`. The portal's top bar fits a phone again (the
  language's name hidden there). Lab: `queue-reports.py` 14/14 with real calls against their
  records.
- Queues 5 (#38, 2026-12-09): a waiting caller hears "You are number three in line. Your estimated
  hold time is five minutes", soon after joining and then every `announce_seconds` (per queue, 20
  to 600; off by default). The estimate: the callers up to them times the queue's average call and
  rest, shared by the agents working now; without one, the position only. Not while an agent's
  phone rings, and an offer waits for the sentence to end. English for every company until our own
  prompts are recorded (#12, whose code followed on 2026-12-10); the hold music starts over after it. Lab: `queue-announce.py` 13/13,
  the callers' audio recorded and transcribed.
- Paging and intercom (#39, 2026-12-09): paging groups (Routing > Paging groups and
  `/v1/paging-groups`): dialling a group's number speaks through the desk phones of its extensions
  (100 at most), one way. `*48` and an extension does the same to one; `*47` and an extension is a
  two-way intercom. Phones answer by themselves on a `Call-Info: ...;answer-after=0` header, which
  Grandstream's guide says its phones accept by default. Left out: do not disturb, a phone on a
  call, the caller's own, and (one way) everything but desk phones. A page is one call in the call
  records. New FreeSWITCH conference profile `page`, so a server needs the playbook or the
  installer, not only the app's package. Lab: `paging.py` 18/18 with simulated phones and audio
  both ways, conference rooms 11/11 and queues 13/13 again. Not tried on a real phone yet.
- A call's path (#21, 2026-12-09): a call's page and `GET /v1/calls/:id/trace` (`path`)
  show the steps it took above its SIP ladder: the number, the time condition and its branch, the
  menu and the key pressed, the ring group and who rang, forwards, transfers, parking, voicemail,
  the recording. Kept from the first call after the upgrade. Lab: `call-path.py` 8/8 with real calls.
- Call reports (#21, 2026-12-09): Calls > Reports, `GET /v1/calls/report` and CSV: the calls with
  the outside by day (by week past two months) and hour of the day, answered, missed and talk time,
  per number, ring group and extension, filtered by days, number and extension. 200,000 calls take
  about 3 s. Ring group figures start with the calls that have a path.
  Fixed on the way: a click-to-call call was stored as another call's leg, so it was missing from
  the call history, the daily totals and the `call.recorded` event (from now on; older ones stay
  as they are).

- Announcements (#48, done 2026-12-12): a company's recording played to the caller, then the
  next destination (any kind; none hangs up), optionally skipped with any key. A destination
  everywhere (numbers, IVR keys, time conditions, ring group and queue fallbacks, incoming rules,
  CSV numbers), a branch in the call-flow editor, a step on the call's path; `/app/announcements`
  and `/v1/announcements`. The FreePBX import takes them (FreePBX's "return to IVR", key to
  repeat and "don't answer" are noted). Lab, real calls: `announcements.py` 8/8 (the recording in
  the caller's audio, a key not cutting it short, skippable ending at the key, a removed
  recording going straight on); `voice-prompts.py ar` 9/9 after its audio matching moved to
  `lab/lib/qpbx_lab.py` (`audio_samples`, `find_clip`, `recorded_call`).

- Emergency calls, phase E (#55), E-1 started (#57): emergency routes belong to a country
  (`country_code`, the platform's for the routes there before), and a company dials those of its
  own country; an emergency call always shows the company's number (the extension's own, else
  the first), and through a carrier that allows only its own number it tries the company's and
  then, refused, its own at once. For an hour after an emergency call, a call from outside to
  the number it showed rings the extension that made it first (past do not disturb and
  forwarding), then the number's own route. Emergency calls go out while the app is down:
  FreeSWITCH's fallback dialplan bridges a dial string the app set beforehand on each media
  server as a global variable (the company's first number shown; none after a FreeSWITCH restart
  without the app). E-1 done 2026-12-13; lab: `phase2-calls.py` 33/33 with three new checks (the
  number shown, the call-back ringing the extension that called, 100 out with the app stopped).
- E-2 done 2026-12-13 (#58): a company's locations (Locations page, `/v1/locations`): a civic
  address in the RFC 4119/5139 fields, coordinates, a call-back number (one of its own), office
  networks, one default. A location on extensions and devices (the device's set by an admin, or
  by its user as "Where I am now" on My extension); a device registering from an office network
  is there while it stays. A call's location: the office network's, else the device's, else the
  extension's, else the default (`Core.device_location/1`, used by E-3 and E-4). Audited;
  `LocationChanged` and the webhook `location.changed`. Lab: `locations.py` 5/5 (office, home,
  branch with real registrations), `phase2-calls.py` 33/33.
- Phase E (emergency calls, #55) done 2026-12-14 with E-7 (#63): `lab/done-when/emergency.py`
  runs E-1 to E-6 with real calls in one go, 18/18 on the lab server: two companies in two
  countries (Israel's 100 through a carrier sending the location, the US's 911 through one keeping
  addresses by number), each showing its company's number, another country's emergency number
  not taken as one; the location found by the office network and carried as a PIDF-LO (HQ's,
  then Branch's from a phone on its network); 102 rung, `call.emergency` and the alert; the
  call-back ringing the caller; a call with the app stopped; the warnings.
- E-4 done 2026-12-14 (#62): each company number's carrier address for emergency calls (E911,
  E112): the location whose call-back number it is, else the company's default. The operator
  gets it from `GET /v1/numbers/locations` and `/v1/numbers/:id/location` (a platform key: every
  company's), as CSV from the numbers page (platform) and the Locations page (company), and
  `location.changed` now names the numbers whose address moved. The warnings E-6 left: a route
  whose trunk sends no location while companies of its country have some, numbers a by-number
  carrier has no address for (platform), numbers without a location (company). Lab
  `lab/done-when/number-addresses.py`, 6/6. No platform webhooks: an operator's script reads
  the list.
- E-3 done 2026-12-14 (#61): an emergency call carries the caller's location (NG911, NG112).
  Each trunk says how: not sent (the default), sent with the call, or kept by the carrier for
  each number (E-4). Sent with the call, the INVITE is multipart: the SDP and a PIDF-LO (the
  civic address and the point, the call-back number as the caller), pointed at by a
  `Geolocation` header with `Geolocation-Routing: yes`. Unit tests check it against the
  schemas (`test/support/pidf_lo/`); in the lab a test carrier got a real one, valid, and a
  trunk set to send none sent plain SDP (`lab/done-when/emergency-location.py`, 9/9). Not on
  the calls FreeSWITCH places while the app is down.
- E-6 done 2026-12-14 (#60): warnings for what could stop emergency calls. Platform admins see,
  on top of the dashboard and in the numbering page's emergency routes, a country companies are
  in with no emergency route and a route whose trunk is switched off, deleted or down (the trunk
  monitor); the health check `emergency` raises the critical alert `emergency_gap`. A fixed note
  on the emergency routes: check with each carrier how it takes emergency calls and locations,
  and that it takes the numbers as dialled. Companies see the extensions and devices an
  emergency call would carry no location for. The location warnings followed with E-4.
- The one-line install (#46, 2026-12-14): `curl -fsSL …/releases/latest/download/install.sh |
  sudo bash` on a fresh Debian 13 server installs everything from the signed release (no build,
  no containers). The installer now reads all of itself before running, so a command reading
  stdin cannot take the rest of a piped script; README and INSTALL show the one command. The
  first GitHub release is published (the voice prompts' licence, D-8, was what held it back).
- E-5 done 2026-12-13 (#59): the company is told of an emergency call. The event
  `call.emergency` (bus, webhooks, the stream) carries the phone's location and the call-back
  number; the alert `emergency_call` (critical, its own category "Emergency calls") reaches the
  company's admins by portal, email and push, and its shared recipients and alert webhooks; the
  extension or ring group the company picks (Locations page, `/v1/emergency-notify`) rings,
  showing "Emergency <extension> <location>", and whoever answers hears the call (listen, #51); removed 2026-12-19.
  Not done: a spoken message to whoever answers (it needs new recordings in the three voice
  languages; the phone's screen says it meanwhile). Lab: `emergency-notice.py`.
- An extension's page says whether each of its devices is online (#54, done 2026-12-13): the
  devices table had no such column, so a fax-only extension's analog adapter, registered the
  whole time, never showed as connected there (the extensions list did count it). From
  Kamailio's live table, as the extensions list and the dashboard. Both pages then follow
  registration events, so one opened before a device registered no longer stays at "0 online"
  until reloaded (the likely cause of the report: production's records show the adapter
  registered throughout).
- Wake-up calls (#52, done 2026-12-12): one per extension, set by `*68` (a time asked, or
  dialled after the code; `0` cancels), the portal's Wake-up calls page and `/v1/wakeups`, once or
  daily. A once-per-cell scheduler rings the phones from the company's first number; 1 confirms,
  5 snoozes 10 minutes; 4 missed tries raise `wakeup_failed` for the admins (DECISIONS
  2026-12-12). Events `wakeup.*`. Five new prompts in English, Arabic and Hebrew (`qpbx-sounds`
  2.1.0-2). Lab, real calls: `wakeup.py` 9/9. Not tried: a company with a number (the lab's
  throwaway company has none, so the wake-up rang from "wakeup"), a daily one on its second day.
  Fixed after the first production try (2026-12-12): a wake-up to a phone that wakes by push (the
  Meow app) was dialled without the push, so a sleeping app was never reached; each try now
  wakes the app first and dials again once it registers, as calls do (`Wakeups.Attempt`), and a
  failed dial is a missed try at once.
- Listen, whisper and barge-in (#51, done 2026-12-12): an extension marked "may listen" dials
  `*30`, `*31` or `*32` and an extension number to listen to that extension's call unheard,
  whisper to it alone or join both sides; keys switch while listening. Company admins do the
  same from the live calls page or a queue's live page (their own phone rings) and the API
  (`POST /v1/calls/listen`). Each listen and each refusal is audited and on both calls' paths.
  Lab, real calls with their audio: `listen.py` 16/16. Not tried: a call on another media server
  (the lab has one).
- The company phonebook (#50, done 2026-12-12): contacts (name, company, up to five numbers, a
  speed dial) on a portal page with search, CSV import and export, and `/v1/contacts`. A call
  from a carrier whose number is in the phonebook rings the phones with the contact's name, and
  the name is on the call's events, webhooks, push messages and record; a speed dial dialled from
  any extension calls the contact's main number. Grandstream desk phones download it over HTTPS
  with their own password every 30 minutes, the extensions as a second list (P-values from
  FreePBX's Grandstream templates, not yet checked on a phone; DECISIONS 2026-12-12). Lab, real
  calls: `phonebook.py`.
- Hold music per queue and per number (#49, done 2026-12-12): a number and a queue may each have
  one of the company's prompts as their own hold music (number page, queue form, the API); the
  queue's wins, then the number's, then the company's (DECISIONS 2026-12-12: no music classes).
  Lab, real calls: `hold-music.py`.
- Passkeys and security keys as a second factor (#64, the first of #22's later additions, done
  2026-12-14): after the password, a passkey (phone, computer) or a security key instead of the
  app's code; offered at the first setup instead of the app (it meets the admins' requirement,
  with recovery codes), added and removed on My account after the password (never an admin's
  last second factor), removed with everything else by "Reset 2FA". One passkey works on the
  portal and every company's own address (the base domain is the relying party; DECISIONS
  2026-12-14). Lab, Chrome with virtual authenticators through nginx: `passkeys.mjs` 7/7. Not
  tried: a real phone or USB key (Chrome's virtual authenticator speaks the same protocol);
  signing in with a passkey alone, without the password (later).
- Phones on TCP and TLS show offline once their connection closes (#56, 2026-12-15; on
  production since 2026-12-16): within seconds when it closes, after about 120 s when it is cut without a word,
  and not registered again by a Kamailio restart; a quiet phone's connection is kept for an hour
  (DECISIONS 2026-12-15). Lab, a simulated phone on TLS: `lost-connection.py` 14/14. Real phones
  watched on production before the change: an Alcatel and a Grandstream GRP keep their connection;
  Meow drops its own in the background and is woken by push whether still registered or not; a
  Grandstream HT802 was registered with no connection, which is the bug.
- The health checker survives a check that raises (2026-12-15; on production since
  2026-12-16): with
  PostgreSQL refusing connections it crashed at every restart, which could stop the whole app.
  Found by a test run whose app had stopped that way.
- AI voice agents as a destination (#68, spec phase 12 step 4, 2026-12-15; on production
  since 2026-12-16, not yet tried with a real service): a company sends a number, a menu key or any other
  destination to an outside AI service over SIP (TLS with SRTP by default, an optional login), with
  a fallback when it does not answer. Its address is checked as a webhook's and its certificate for
  its name; it may send the caller on to the company's extensions, ring groups and queues, never
  outside (DECISIONS 2026-12-15). Portal, `/v1/voice-agents`, the call-flow editor and a step on
  the call's path. Lab, a simulated agent and real calls: `voice-agents.py` 31/31, `phase2-calls.py`
  33/33. Found on the way: Kamailio knew no certificate authorities for the connections it opens,
  so every carrier set to TLS was refused; fixed (a carrier's certificate is still not checked for
  its name).
- Phone provisioning asked for by a user: Unify (Siemens) OpenStage and OpenScape Desk Phone IP
  (#67): built since (2026-12-18, below); open until checked on a real phone.
- MCP write tools (#66, spec phase 12 step 1, done 2026-12-14): a company key with `write` gives
  an agent tools that change things through `/v1`: a number's destination, an IVR, a time
  condition (and forcing it open or closed), holidays, a ring group, an extension, a mailbox at
  once; with `calls`, placing, transferring and hanging up calls. Dial rules and groups,
  incoming rules and recording rules wait for a company admin on the new portal page Agent
  changes (an alert tells the admins; the agent gets a change id and `check_change`); approved,
  the request runs as the key and the audit log names key, tool and admin. A company can make
  every agent change wait. New events `agent_change.proposed|applied|failed|rejected` (webhooks,
  stream). Lab: `mcp-writes.py` 16/16 with the MCP Python SDK through nginx and real calls
  (approval through the page's function; the button itself by the LiveView test).
- An MCP server for AI agents (#65, spec phase 12 step 1, done 2026-12-14): `/mcp` on the portal's
  and each company's address; an agent (Claude Code, Claude Desktop, Cursor) connects with a
  company key with `read` and gets read-only tools built around the call diagnosis: find calls,
  a call's diagnosis in plain words, live calls, extensions and why their phones register or
  not, numbers, routing objects, recordings and voicemails (details), the call report, alerts,
  the audit log. Each tool is the matching `/v1` request with the caller's key (DECISIONS
  2026-12-14). The API keys page shows the `claude mcp add` line. Lab, the official MCP Python SDK
  through nginx with real calls: `mcp-server.py` 10/10. Not done: audio (with transcription, step 2), OAuth for claude.ai's web connectors.
- `decimal` 3.2.1 and `hpax` 1.1.1 (2026-12-14): fixes for two medium advisories the package
  build's dependency audit reported (CVE-2026-137152, `Decimal.parse/1` on a long run of zeros;
  CVE-2026-129527, `hpax` (Bandit's HTTP/2 headers) leaking never-stored header values). Patch releases within the existing constraints.

- `qpbx upgrade` put a good release back (found and fixed 2026-12-16): its migrations check ran
  without the schema owner's password, which only `qpbx migrate` has since 2026-12-03, so every
  upgrade by command failed it (it only reads now, as the app's role); and its SIP check tested
  the server's main address, where Kamailio does not listen when `QPBX_SERVICE_IP` is set. Lab, a
  server with the public pre.80: to pre.81 rolled back, to the fixed build upgraded with pre.80's
  own tool, then upgraded again with a service address set.
- Install guide: a "Locked out" section (#69, 2026-12-16): SSH after the administrator's address
  changed, the admin pages, a blocked sign-in. The SSH command was run on the lab server.

- Provisioning: one module per brand (#81, 2026-12-18): `QPBX.Provisioning.Brand` (the files a
  brand's phones ask for, their User-Agent, the content type, the file) and
  `QPBX.Provisioning.Settings` (what every brand writes, built once per fetch); the brand is told
  by the file name and, for a name several brands ask for (`<mac>.cfg`), the phone's User-Agent.
  Grandstream's (phones and adapters) and Alcatel's files the same byte for byte before and after.
  Phone models stay free text: the User-Agent tells the brand, and a model list waits for the
  first brand whose models need different settings. `lab/create-vm.sh` makes Debian 12 VMs
  (`QPBX_LAB_DEBIAN=12`) for the FreePBX 17 and FusionPBX test servers (#74).
- FreePBX test server and sample company (#74, 2026-12-18): `lab/tools/freepbx_sample.py`
  fills a FreePBX 17.0.35 lab server through its own pages and takes a backup with its Backup
  module. The FreePBX import could not read it: FreePBX 17 keeps an IVR's keys under the IVR's id,
  and the made-up test sample (and the production backup's IVR, which had no keys) never showed
  it; fixed, the test sample now has the real shape. Its dry run then takes the extensions, ring
  groups, IVRs, announcements and time conditions; the queue, conference, paging, day/night,
  misc destination, blocked numbers, contacts, holiday dates and the caller-ID route are #75's.
  Endpoint Manager (phones and their keys) needs Sangoma's paid license, so the sample has no
  phones; #76 is closed for backups without them (`docs/DECISIONS.md`, 2026-12-18).
- FusionPBX test server and sample companies (#74, 2026-12-18):
  `lab/tools/fusionpbx_sample.py` fills a FusionPBX 5.5 lab server (two domains) through its own
  pages, phones with MACs and busy-lamp keys included (no license needed there), and keeps its
  database dump and files for the export (#78). FusionPBX only keeps an IVR key whose destination
  exists, keeps one destination row per number (a caller ID condition inside it), turns a time of
  day into minutes of the day (08:00 as 481), and ships with domain deletion switched off.
  `lab/lib/web_forms.py` is the shared browser-like client of both scripts. The fixtures and the
  rebuild script followed (below; the FreePBX 16 server came with #77).
- FreePBX import 2 (#75, 2026-12-18): the import also takes queues (strategy, times, static and
  logged-in agents, failover, the class's hold music), conference rooms (PINs Q-PBX refuses as too
  easy are replaced and reported), paging groups, day/night switches (a time condition always
  open, closed by `*28<code>`; FreePBX's `*280` cannot carry over, codes run from 1, so the report
  names the new one), holiday lists (the next two of each date as the company's holidays, the
  time condition turned around), misc destinations (their outside number), follow-me as it was,
  call forward and do not disturb, routes for some callers (an incoming call rule on the number;
  before, such a route overwrote the number's own destination), every music class a number or
  queue plays, blocked numbers, Contact Manager's external contacts and parking. The platform's
  import page and the API know every new kind. Not taken, and said why: FreePBX's route for any
  number, a queue's join announcement, trunks and outbound routes (the platform's here). Lab:
  `lab/done-when/freepbx-import.py` imports the FreePBX 17 lab backup (25/25: the phones register
  with their FreePBX passwords, a queue call answered by an agent, the conference with the
  reported PIN, a page that skips the phone in do not disturb, day/night by day and at night).
- FreePBX import 3 (#77, 2026-12-18): FreePBX 16 backups import with the same report as 17's,
  chan_sip extensions keep their passwords (their secret is in the same `sip` table as PJSIP's),
  and FreePBX 16's parking lot (not nested under `settings` as in 17) is read. FreePBX 13 and 14's
  Backup & Restore (`manifest`, `mysql-<n>.sql`) is refused with what to do: restore it on FreePBX
  15 or later and back it up there. The outbound routes are now the company's dial rules: each
  pattern allowed for the whole company (first with one rule blocking every other outside number,
  `+.`; dropped the same day when no rule came to mean blocked), as in FreePBX a number no route
  takes cannot be called (`docs/DECISIONS.md`, 2026-12-18); emergency
  routes take nothing; a prefix to strip ("9 for an outside line"), prepended digits, the route's
  caller ID, PIN and times are named in the report. Dial patterns read a bracket mixing ranges and
  digits (`0[2-489]XXXXXXX`), as FreePBX writes them. A FreePBX 16.0.52 lab server (Debian 11,
  Asterisk 18 with chan_sip; `lab/tools/freepbx16-install.sh`, `QPBX_LAB_DEBIAN=11`, and
  `lab/tools/static-ip.sh` for ifupdown) has the sample company plus a chan_sip extension. Lab:
  `lab/done-when/freepbx-import.py` passes with the FreePBX 17 backup (27/27) and the FreePBX 16 one
  (28/28, the chan_sip phone registering), the routes' rules checked by "try a number" (a mobile
  number through the route's rule, one abroad blocked by the imported rule).

- Dial rules and emergency numbers (2026-12-18, the user's decisions): an outside number goes out
  only when a dial rule allows it (no rule: blocked; incoming calls unchanged). A migration gave
  every existing company one rule allowing every outside number ("All outside numbers", `+.`), so
  nothing changes for them; a new company starts with nothing allowed out, the page says so, and
  a preset allows all in one click. No number inside a company (extension, ring group, room,
  queue, paging group, speed dial) may be an emergency number of its country: a phone's call is
  checked against emergency numbers first, so such an extension could never be reached and
  dialling it would call the emergency service. Company admins see their country's emergency
  numbers read-only on "Who can call what"; a number made before its emergency route is an
  emergency warning for platform admins (dashboard, numbering page, health alert). The platform's
  number rule is readable inside a company's transaction. The FreePBX import renumbers such a
  number (the first free one above it of the same length, reported; the phone's login with it)
  and reports a rule allowing everything (the routes' limits need it gone). Lab: the migration
  gave each of the lab server's 102 companies its rule; `phase2-calls.py` 33/33 (real outbound
  calls, failover, fallback) and `freepbx-import.py` 28/28 with the FreePBX 16 backup (a number
  abroad blocked as no rule allows it). The lab and call-suite scripts give their companies the same allow-all rule. Later, as issues:
  the outside-line prefix (dial 9, #87, done), dial rules by time (done, #88), PIN and caller with a route's
  prepended digits (#88).

- FusionPBX import 1 (#78, 2026-12-18): an export script we ship
  (`priv/migration/fusionpbx-export.sh`, run as root on the FusionPBX server, read-only) writes
  one domain as a `.tar.gz` (its rows of 41 tables as JSON, recordings, greetings, music on
  hold). `QPBX.Migration.fusionpbx_dry_run/import` read it in memory (`Migration.Archive`, now
  FreePBX's reader too) into the same model and through the same steps as FreePBX's (moved to
  `QPBX.Migration.Import`): extensions with forwards, follow-me and do not disturb, voicemail,
  phones with their MACs, models and busy-lamp keys, numbers and their caller ID rules, blocked
  numbers, contacts and hold music. Everything else in the export is named in the report as
  skipped (ring groups, IVRs, time conditions, the queue, conferences, paging, recordings: #79
  and #80). `lab/done-when/fusionpbx-import.py` 19/19 with the lab FusionPBX 5.6's sample domain:
  every phone registering with its FusionPBX password, a number ringing its extension, the phone
  in do not disturb not rung. The portal page and the API come with #80.
  The FreePBX report also names what the backup holds in modules the import does not carry
  (DISA, directories, PIN sets, dynamic routes, call recording rules, caller name lookup and
  more; its users as one line, users with fax on), so nothing in a backup goes unmentioned;
  `freepbx-import.py` 28/28 again with the FreePBX 17 backup.

- FusionPBX import 2 (#79, 2026-12-18): the call routing. Every recording and music category,
  ring groups (each strategy, outside members, timeout destination), IVR menus (greetings, keys,
  nested menus, exit), time conditions read from FusionPBX's dialplan details (holiday dates as
  the company's holidays; several hour groups with their own destinations as a chain of time
  conditions in FusionPBX's order) and call flows as day/night switches, all wired after
  everything exists through one destination map (`FusionPBX.Dest`). Left for #80 and named in
  the report: queues, conferences, paging. `fusionpbx-import.py` 30/30: the main number follows
  FusionPBX's path on a real call (call flow, time condition, main menu, key 1 to the ring group,
  nobody answering, 101's voicemail).

- FusionPBX import 3 (#80, 2026-12-18): call center queues (strategy, agents from the tiers,
  timeouts, hold music, timeout action), conferences (PINs, wait for the moderator) and paging
  groups with their members; `only` for one company's part of a domain (`Migration.Only`, now
  shared). One import page for FreePBX backups and FusionPBX exports (told apart by the file),
  `POST /v1/tenants/:id/fusionpbx-import`, and the guide `docs/MIGRATION.md` (getting the file,
  what comes over and what does not, the cutover). The export script now also takes rows FusionPBX
  saves without a domain inside another record (paging members were missing). Lab:
  `fusionpbx-portal.mjs` 8/8, both lab domains imported into two companies from the portal with
  nothing skipped that Q-PBX has; `fusionpbx-import.py` 32/32.

- Yealink provisioning (#82, 2026-12-18): `<mac>.cfg` for Yealink T3x, T4x and T5x phones and
  W60B and W70B DECT bases (told from Alcatel's file of the same name by the User-Agent): the
  account over TLS with SRTP, a cell's edges, voicemail, keys up to each model's count, the
  company phonebook as Yealink's remote phonebook (`/prov/pb/<mac>/yealink.xml`), time zone and
  summer time, a daily check. A DECT base's handsets are desk phones sharing its MAC,
  each with its handset number (a device's `port`, now also for them; the portal asks for it),
  account N being handset N's. The guide `docs/PHONES.md` (option 66, Yealink RPS). Settings
  from Yealink's administrator guides; not checked on a phone (none here). A fetch without a
  User-Agent no longer fails now that two brands ask for `<mac>.cfg`. Lab: `yealink.py` 11/11.

- Fanvil provisioning (#83, 2026-12-18): `<mac>.cfg` for Fanvil X series and V61 to V65 phones
  (told apart by the User-Agent) in Fanvil's text format, through the writer now shared with the
  Alcatel SP2503G (`Provisioning.VoipText`; Alcatel's file the same byte for byte): the account
  over TLS 1.2 with SRTP, keep-alive, a cell's edges, voicemail, keys up to each model's count,
  time zone and summer time, a daily check. Not yet: the phonebook (its names in this format
  are unknown), the V66 and V67 (another layout). Names from the Fanvil templates of
  NethVoice, Wazo and FusionPBX (Fanvil's documents were offline); not checked on a phone. The
  guide `docs/PHONES.md` covers FDPS. Lab: `phone-brands.py` (was `yealink.py`) 16/16.

- Poly provisioning (#84, 2026-12-18): VVX (UC Software 5 and 6) and Edge E phones get the master
  `<mac>.cfg` naming `<mac>-qpbx.cfg` (their settings: the account over TLS with SRTP, a cell's
  edges as servers 1 and 2, voicemail, keys by line key category up to each model's count, time
  zone and summer time, fetching here with the phone's own password, a daily check) and
  `<mac>-directory.xml` (the company phonebook). A brand's file is now told which name was asked
  for (`Brand.config/3`); a name only one brand asks for is served whatever the User-Agent. Not
  yet: Edge B (another format); unknown whether the phones trust the portal's
  certificate. Settings from Poly's guides; not checked on a phone. Lab: `phone-brands.py` 21/21.

- Phones' language no longer set (2026-12-18, the owner's call: Q-PBX sets up calling, not the
  screen): Grandstream's P1362, Yealink's `lang.*`, Fanvil's `Language` and Poly's `lcl.ml.lang`
  are gone, and the phonebook's group names are English only.

- Cisco provisioning (#85, 2026-12-18): phones on multiplatform firmware (6800, 7800, 8800 and
  9800 series) pointed at `<mac>.xml` (Profile Rule `https://<portal>/prov/$MA.xml`, by hand or
  DHCP option 66 or 160) get Cisco's flat profile: line 1 over TLS with SRTP, a cell's edges as
  outbound proxy and alternate, voicemail, keys as extended functions up to each model's count,
  the company phonebook as an XML directory (`/prov/pb/<mac>/cisco.xml`), time zone and summer
  time, a daily check with the phone's own password in its Profile Rule. Unknown: the 9800's
  User-Agent and directory, trust of the portal's certificate. Settings from Cisco's MPP guides;
  not checked on a phone. Lab: `phone-brands.py` 26/26.

- Snom provisioning (#86, 2026-12-18): D series desk phones and M series DECT bases pointed at
  `https://<portal>/prov/` get `snom<model>-<MAC>.htm` (and `<MAC>.xml`) in Snom's XML settings:
  identity 1 over TLS with SRTP, a cell's edges as a failover list, voicemail, function keys up
  to each model's count (busy lamps pick up with the company's pickup code, now part of a
  provisioned device), the company phonebook as remote directory in Snom's tbook
  (`/prov/pb/<mac>/snom.xml`), Snom's time zone code, a daily check with the phone's own
  password; a base's handsets each on their slot. A lower case `<mac>.xml` without a User-Agent
  is no longer served (Cisco's and Snom's). Not yet: a base's phonebook and second edge.
  Settings from Snom's documentation and other PBXs' templates; not checked on a phone. Lab:
  `phone-brands.py` 32/32.

- Unify provisioning (#67, 2026-12-18; open until checked on a phone): OpenStage and OpenScape
  Desk Phone IP phones on SIP firmware get their settings through Unify's WPI exchange at
  `/DeploymentService/LoginService` (their DLS address, port 443): their items asked for, then
  the account over TLS, voicemail, busy-lamp keys up to each model's count and the time zone,
  then the end. The phones send no password, so the SIP password goes once, in the first-fetch
  window, which that closes. Item names from Gemeinschaft 5 and Pentagrid's published messages
  (Unify's guide was not to be had). Unknown: TLS support of the phones' firmware, SRTP's item,
  TLS's transport value, the summer time items. Lab: `phone-brands.py` 38/38.

- Migration test servers rebuilt by one script, their fixtures in the tests (#74, 2026-12-18):
  `lab/tools/migration_lab.py freepbx17|freepbx16|fusionpbx [--fresh]` makes the VM, installs the
  PBX by its official script (skipped when installed), fills the sample company, takes the
  FreePBX backup or the FusionPBX domains' exports and trims them into `test/fixtures/migration/`
  (`lab/tools/migration_fixtures.py`: only what the importers read, recordings silent, no keys or
  certificates, user manager passwords blank, lab addresses and names replaced; 20 to 40 KB
  each). `test/qpbx/migration/fixtures_test.exs` imports all four (FreePBX 17 and 16, FusionPBX's
  two domains): what each report says by kind and outcome, and a second run adding nothing. The
  script ran on the three lab servers (fixtures unchanged in what they import) and rebuilt a
  FusionPBX from a new VM.
- Outside-line prefix (#87, 2026-12-18): a company's call settings take digits phones dial before
  an outside number (one or two, not starting with 0; portal Call settings, `/v1/call-settings`),
  and whether outside numbers need them. Call control takes them off before anything else (dial
  rules, routes, admission, the record, events and lamps see the number itself); after the prefix
  only an outside number; emergency numbers with and without it; refused without it when
  required. No extension, group, room, speed dial or parking number may start with it, and it is
  refused while one does. "Try a number" shows the number without it, or that it needs it. The
  FreePBX and FusionPBX imports set it, required, when every route strips the same digits (named
  and left out when a number of the backup starts with it). Lab: `outside-prefix.py` 10/10; `phase2-calls.py` 33/33.
- Media servers in the portal (#31, 2026-12-18): Platform > Server health lists a cell's media
  servers (taking calls, drained or not connected, channels in use) with Drain and Put back
  (`Telephony.drain_media/3`, also behind `QPBX.Release.media_drain/2` and `/v1/media-servers`
  for platform keys), audited
  (`media_server.drain`, `media_server.back`); the last server taking calls is never drained.
  Cell test (`ci/cell/test.py`, real calls on two media servers, drained through the same function): 59/59.
- Wake-up snooze (#71, last part, 2026-12-18): how long 5 puts a wake-up call off is the company's
  call setting `wakeup_snooze_minutes` (1 to 60, 10 by default), in the portal and `/v1`, used by
  the next call. The message no longer names the length ("press five to be called again later");
  after 5 the caller hears "we will call you again in" and the minutes, said by the code (new
  recordings in English, Arabic and Hebrew, `qpbx-sounds` 2.1.0-4). Lab: `wakeup.py` 10/10.
- Dial rules by time and PIN (#88, 2026-12-18): a rule may hold only while a time condition is
  open, and an allow rule may ask for PINs (each named, at most 20, Argon2, never shown); the
  phone dialling is asked once and the audit log names whose PIN was used; a wrong one refuses
  the call as the rule's block. Forwards, follow-me and calls without a phone are refused by a PIN
  rule. Portal ("When", PINs one per line) and `/v1/dial-rules`; "Try a number" says when a PIN
  is needed; a time condition used by a rule cannot be deleted. Imports: FreePBX routes' time
  groups (a time condition each), route passwords and PIN sets, caller ID matches (rules for the
  extensions matched) and prepended digits (on the company's route) are carried; FusionPBX's
  outbound routes now become dial rules (patterns from their expressions, prepended digits, PIN).
  Lab: `dial-rules-limits.py` 12/12; `phase2-calls.py` 33/33, `outside-prefix.py` 10/10, `freepbx-import.py` 28/28.
- Restart email easier to read (2026-12-18): "The Q-PBX server <name> finished installing updates
  that need a restart:", then what the restart puts in use one per line, then the advice in its own
  paragraph. An alert's message may now hold line breaks (a plain string among its sentences in
  `Notify.AlertText`); the portal's notifications keep them.
- Organization certificates wait for DNS (2026-12-18): `qpbx-acme-tenants` asks Let's Encrypt
  only once a name resolves to the portal's address (or the server's, behind NAT); until then
  `<domain>/waiting` says why, shown on the organization's platform page and in Server health
  (`QPBX.Web.Health.TenantCertificate`); a refusal (`failed`) waits an hour, so a missing record
  no longer spends Let's Encrypt's 5 failed validations an hour per name. Test:
  `scripts/test/acme_tenants_test.py`.
- Alert severity (2026-12-18, from the beta review): a ban that worked (`sip_attack`: scanners,
  floods, rate bans) is information, not critical; production had one open since 2026-12-17
  and about 170 bans a day, so "two weeks without a critical alert" could never pass. An office
  address spared is its own warning kind, `office_ip_limit`. A migration gives open alerts the
  new severity.
- #22 split (2026-12-18): single sign-on and SCIM (#92), OAuth for the MCP server so claude.ai
  connectors can sign in (#93), transcription by outside services only (#94, decided), live call
  audio (#95); #22 closed.
- Backups to S3 from the welcome page (2026-12-18, #89's last check): `welcome.mjs` with
  `QPBX_WELCOME_BACKUP=s3`, 18/18 on a template clone repaired with a bundle of main, against the
  lab's S3 store. Found on the way: a folder already holding another installation's backups (a
  server installed again under the same domain) failed with restic's raw "repository master key
  and config already initialized"; `qpbx-backup-config` now refuses it in words (restic's wrong
  password, pgBackRest's other database) and points at another target or `install.sh --restore`.
  Test: `scripts/test/backup_config_test.py`. #89 closed; #90 followed on 2026-12-26.
- Code scanning (2026-12-18): CodeQL's 15 open alerts were all in lab tools but one. The four
  lab TLS tools now require TLS 1.2 or newer; the rest dismissed with their reasons (SIP digest is
  MD5 by protocol, lab checks against the lab's own certificate, the backup tool's 0600 root-only
  secret files a false positive). README's features brought up to date (Hebrew prompts, the
  tested phones, key services, Reach, voice agents) and its after-1.0 list without what is done;
  next: 3CX import, #91 (done 2026-12-23).
- Install guide checked against the installer (2026-12-18): it no longer claimed a rerun prints a
  new setup link; a Common problems section (installer stops, certificates, phones, audio, email,
  the welcome page); `QPBX.Release.reset_two_factor/1` (the only admin who lost the authenticator
  app) and `unblock_sign_in/1` (a sign-in block lifted at once), both audited. The site's install
  page (q-pbx.org/install) rewritten to match: three questions, the welcome page, locked out,
  common problems.
- Releases have notes (2026-12-18): each tag's section of `CHANGELOG.md` becomes its GitHub
  release's notes (`packaging/release/changelog.sh`); the release job refuses a tag without one. pre.83 and pre.84 got their sections.
  Old releases pre.77 to pre.82 deleted from GitHub (servers keep the previous release locally
  for a rollback).
- Released in v0.1.0-pre.84 (2026-12-18); #89 closed after the S3 check (below); #90 closed on 2026-12-26:
  - Installer (#89): asks the domain, the first admin's email and where the master key is kept;
    the SSH addresses from the session (asked only when unseen); the rest defaults, still given
    with `--answers`; `--restore` unchanged. Checked in a Debian 13 container up to the DNS check.
  - Welcome page (#89, `/platform/welcome`): terms first (license, provided as is, fair use, the
    operator's responsibility), accepted by each platform admin and again when the text changes
    (`Core.accept_terms/1`, audited); then region and language, email, updates and security
    steps, reusing the settings page's forms (`Platform.SettingsForms`); the dashboard opens it
    until it is finished. Backups step (also on the Backups page while they are off): an S3 store
    or an SFTP server, a generated password shown with a tick that it is kept off the server;
    saved in the database (`Core.save_backup_settings/2`, `backup_settings` table, keys encrypted)
    and applied by root without Ansible (`qpbx-backup-config portal`, which checks every value
    again, writes pgBackRest's and restic's settings, creates the repositories, starts the timers
    and the first backups, and keeps the settings in the installer's answers); `GET` and
    `POST /v1/backups/setup`. The backup role is now that command plus the tools: its templates
    are gone, the inventory's settings go through `qpbx-backup-config apply`. The installer also
    keeps only the current and previous releases in `/opt/qpbx-install` (as `qpbx upgrade` does).
    Lab (`lab/done-when/welcome.mjs`, 18/18): the whole welcome page in Chrome on a repaired
    template clone, backups to SFTP from the page. Found and fixed on the way: the page showed
    the form again while the server was still applying (the request now stays until the result
    is written, and `setup.json` comes after the first backups); a failing restic crashed the
    command before it wrote a result; the S3 form had no field for a store's own certificate
    authority; package installs failed while a fresh server's unattended-upgrades held the dpkg
    lock (now retried); the Updates step said "not set up by the installer" on every installed
    server, production included (`qpbx-upgrade publish` made its folder root-only); the site key
    fields showed with the built-in check; the terms' headings were unstyled.
  - Master key in a key service (#90): AWS KMS, Google Cloud KMS, Azure Key Vault, Vault or
    OpenBao (Transit, AppRole), from the installer or the inventory; the wrap checks an unwrap.
    Tested against stand-ins of each API and a real OpenBao (TLS with its own CA, AppRole; a
    wrong secret and an unknown CA refused). Tried against the real AWS KMS on
    2026-12-26; not against the real Google and Azure services.
  - Code-quality sweep (2026-12-18), four reviews (telephony, web, core and the rest,
    migration and scripts), each finding checked in the code and each fix proven by a test that
    fails without it: a follow-me or ring group's outside member now reaches the carrier as a
    direct call does (`Router.Helpers.carrier_vars/4`); fax events reached webhooks and the stream
    twice (`Events.subscribe/1` subscribes a process to a topic once); a repeat alert's email said
    "0 more"; an acknowledge could reopen an alert resolved meanwhile; a refused fax left its
    converted file; the installer put the mail server's address inside a `bash -c` string; wake-up
    calls could show a backup number; the import commands reported success for an unknown company;
    one large recording stopped a whole import (`Migration.Archive.fits?/1`); a damaged wrapped
    key raised instead of reading as corrupt; the phonebook and number addresses CSVs could be
    cached (`CSV.send_rows/3`); a 204 had a body; deleting a company that could not be deleted
    crashed the page. Shared: `Core.LocalDay.local/2` (four copies),
    `Provisioning.Settings.xml_escape/1` (six that disagreed), `actor/1` in every API controller.
    Settings instead of fixed values: how long an outside number rings (`outside_ring_seconds`,
    a company's call settings; emergency calls keep a minute) and how many phone settings files one
    address may fetch a minute (`provisioning_requests_per_minute`, the platform's limits; an office
    past 30 phones was refused on a reboot); lab: `call-settings.py` 10/10 (a carrier that never
    answers given up on after 10, then 25 seconds), `platform-limits.py` 12/12 (one address's
    phone files refused after 10 a minute, then let through at 40); the splits on real calls in
    CI's call suite. Module READMEs corrected where they had drifted.
    Splits along their own sections, no behaviour change: `Router.Outbound` (515 to 274 lines),
    `Call.Steps.Dial` and `Steps.Say` (497 to 275), `Release.Import` (429 to 384), the device
    form and the once-shown login into `DeviceProvisioningParts` (495 to under 430). Merged: one
    trunk pick per route (`Router.Helpers.route_trunks/2`, also `DialCheck`'s), one signed webhook
    POST (`Webhooks.Signature.post/4`) for event and alert webhooks. Found on the way: the device
    form's MAC field never formatted as typed (its colocated hook was named for another module).
  - Security audit (2026-12-18) of the master key in a key service, two-factor sign-in and
    passkeys, read from scratch and each finding checked in the code, then fixed with a test that
    fails without it. Two-factor authentication is required for every account (company users too;
    their sessions without one ended by a migration), and a second factor is never removed as
    the last. A key service: a lost wrapped key stops the playbook instead of a new master key
    being made (every encrypted field and file would have been lost); AWS KMS without stored keys
    (the instance role, IMDSv2); a key service's address must be HTTPS; the playbook warns that
    older backups hold the plain key; `install.sh --yes` writes the key to a root-only file
    instead of the screen; no core or crash dumps of the app. Sign-in: wrong 2FA codes from an
    address exempt from the sign-in limits still count for the account; a right password alone no
    longer clears the address's failures (only a completed sign-in does). My account: changing
    a second factor (a new phone, the app off, new recovery codes, a passkey added or removed)
    asks for a current code as well as the password, and wrong ones count as failed sign-ins
    (`Core.confirm_identity/2`). API keys: no key makes a key, a platform admin or a tenant admin,
    or clears someone's 2FA (those are the portal's); making a key in the portal asks for a current
    code. Passkeys: each challenge is spent in the database (a copied cookie cannot bring it
    back), the origin must be the portal's address or a company's, and a signature count going
    back is audited. Found on the way: `/v1` could fail to encode an embedded schema not yet loaded
    (`Schemas.render/1`). Then TLS for the Erlang connections between a cell's app servers:
    mutual TLS 1.3 with the cell's own certificate (made once with the cell's secrets, its
    authority's key not kept); a plain connection with the cookie is refused (cell test).
  - Security sweep (2026-12-19) of what came after the 2026-12-03 audit: the MCP server, faxes by
    email, the FreePBX and FusionPBX imports, phone provisioning, root's helpers (backups from
    the portal, upgrades, the installer, the welcome page) and calls placed outward (Reach, AI
    voice agents, emergency calls, listen-in). Six reviews in parallel, each finding checked in
    the code, then fixed with a test. Fixed: root's jobs wrote into the app's data folder through
    links the app's user could leave there (overwriting or re-owning any file; now
    `qpbx-put-status`, which follows none); the portal's backup settings could name a cell's
    database servers and the cipher, and a store's certificate authority any text (it reaches the
    playbook's variables); `qpbx upgrade` ranked `v0.2.0-beta.1` above `v0.2.0`; the welcome
    page's steps ran before the terms; `install.sh --yes` printed the backup password. A phone's
    first-fetch window stayed open for 7 days whatever fetched it, handing out its fetch password
    each time (now 10 minutes after a fetch without it); an unknown MAC answered 404 and a known
    one 401, and IPv6 addresses were limited one by one (now per /64); WorkPoint answered any
    brand's MAC. An agent's change kept and showed dial rule and mailbox PINs, `check_change`
    needed no write scope, and the admin approved a summary cut at 2,000 characters while unknown
    fields pushed the real ones past it. Listen-in through the API needed only the `calls` scope.
    The fax converters
    and the mail check got the app's whole environment (the master key, the database password,
    the cookie), and the check's answer could name any file. A tar of millions of empty entries
    exhausted the node's memory while being listed; a backward class in a FreePBX route raised
    and left the uploaded copy; the FusionPBX export script wrote its archive before restricting
    it. Then, on the owner's decisions: a Reach test call
    rings extensions or the one `test_number` of the company's calling rules; an allowed single
    address needs SPF with the same envelope sender, or a signature (a provider that checks
    neither still cannot be told apart: module docs and the portal say so); which emails became
    faxes is kept as hashes for 11 days, whatever the box's retention (`Fax.MailSeen`); a message
    that times out or kills the mail check is counted against its address (not the server's own
    failures, nor DNS), one nested too deep or with over 500 parts is refused. Nobody listens to an
    emergency call any more (the owner's decision): the phone that rang and listened (#59) is gone
    with `/v1/emergency-notify`; listen, whisper and join find neither an emergency call nor any
    other call of an extension on one, and end when one starts. Nor may an admin (company or
    platform; portal, API or MCP) hang up or transfer those calls (`Call.Emergency`), and they are
    recorded only with the platform's `record_emergency_calls` (off; Administration > Settings and
    a step of the welcome page, with a warning about the law).
    Found on the way in the lab: `qpbx-backup` read the old history as root (a link the
    app left could copy a root-only file into it; now read as the app's user), and without its
    settings file it backed up nearly nothing and wrote its status under `/` (now refused). Lab:
    the whole playbook, real database and file backups through `qpbx-put-status`, phone brands
    38/38, MCP writes 16/16, listen-in 16/16, faxes by email 25/25, FreePBX import 28/28. After the
    follow-up: the Reach page 19/19, faxes by email 25/25.
  - v0.2.0-beta.2 (2026-12-19): the security sweep above, and Kamailio after a reboot: production's
    came up before the server's IPv6 address, failed to bind and started on systemd's retry 6
    seconds later. It now listens on an address that is not there yet (`ip_free_bind`). Lab: with
    the address taken away the old config fails to start and the new one starts, and answers over
    IPv6 (UDP, TCP, the TLS port) once the address is back.
  - v0.2.0-beta.3 (2026-12-22): the reseller tier (R-1 to R-8), own domains and brands, suspension,
    HubSpot (not yet checked with a real account) and the call cache fix. In production the same
    day; its first run dropped the certificates of names no longer used, one by one, and the reload
    the first one started ran in the middle: the companies' HTTPS servers were gone for 75 seconds
    (repaired by hand). `qpbx-tls-reload` now runs again when certificates changed meanwhile.
  - v0.2.0-beta.4 (2026-12-22): that fix, and an address nginx refuses is left out alone instead of
    every company's. Lab, six names dropped one by one under real nginx, Kamailio and systemd:
    beta.3's script failed as in production; the new one settled within 2 seconds with a kept
    address served in all 450 samples.
  - v0.2.0-beta.5 (2026-12-23): calls and records with callers' names that are not UTF-8, billing
    (B-1 to B-3, off until a currency and prices are set) and the 3CX import. In production the same
    day, no rollback.
  - v0.2.0-beta.6 (2026-12-23): billing counts from the call records (B-4). In
    production the same day, no rollback.
  - v0.2.0-beta.7 (2026-12-24): single sign-on, SCIM, disabled users, logs to an outside server, and
    ring groups ringing their phones when outside numbers are refused. In production the same day, no
    rollback.
  - v0.2.0-beta.8 (2026-12-28): recordings a company must keep and the notice inside the recording (#98, #99), cells from
    the installer (#8), the directory of several cells (#9), limits on users and API keys.
  - v0.2.0-beta.9 (2026-12-29): upgrades while the nightly file backup cleans up; a dead server's backup lock.
  - v0.2.0-beta.10 (2026-12-30): the portal's CSS and JavaScript, missing from beta.8's and beta.9's packages: Tailwind's
    installer refused GitHub's new certificate chain and the build went on (#100). The build now fetches it with curl,
    checks its SHA-256, and stops when a release lacks these files.
  - v0.2.0-beta.11 (2026-12-30): the directory of several cells whole (#9: resellers, statements, alerts and limits over the cells, a running
    server as the first cell, a standby), certificates got outside Q-PBX (#102), first steps on a new server (#101), nginx's warnings about the open file limit and `listen ... http2` gone, the browser tab's icon served (#100).
  - v0.2.0-beta.12 (2026-12-31): a single server behind NAT (#104), the "Who can call what" page says that no rules block outside numbers.
  - v0.2.0-beta.13 (2026-12-31): registration trunks with strict carriers, SRTP to carriers (#16, #106), spaces in a trunk's address (#108).
  - v0.2.0-beta.14 (2026-12-31): a trunk's codecs as checkboxes, all five in view (#106).
  - v0.2.0-beta.15 (2026-12-31): the platform admin's Usage page.
  - v0.2.0-beta.16 (2026-12-31): phones can renew their busy lamps and voicemail light.
  - v0.2.0-beta.17 (2027-01-01): an Opus app reaches phones without Opus (#113).
  - v0.2.0-beta.18 (2027-01-01): registration trunks with a login name and SIP domain of their own (#116); an update restarts the app on a directory.
  - v0.2.0-beta.19 (2027-01-01): the audio ports as installer answers (#119); no false critical alert when an upgrade restarts the firewall helper.
  - v1.0.0 (2027-01-01): the same program as beta.19 with the version number 1.0.0; README, install guide and guide no longer say beta, and name what was only simulated (registration carriers) or tried once (fax through an adapter).
  - v1.1.0 (2027-01-02): a company moved from one cell to another (#10); a woken app rings beside a ringing desk phone (#124).
  - v1.2.0 (2027-01-02): any 1.x upgrades straight to any later 1.x, tested in CI; `qpbx upgrade` names the phones that are not back.
  - v1.3.0 (2027-01-02): our address for a carrier on a private line, behind NAT (#128).

- HubSpot, the first CRM adapter, slice 1 (2026-12-22, spec phase 8; DECISIONS 2026-12-22):
  a company with the plan's `crm` feature pastes a HubSpot service key (Integrations > HubSpot,
  `/v1/crm/hubspot`); it is checked with HubSpot, stored encrypted, never shown or audited.
  Each outside call's record is logged in HubSpot on the caller's contact (found by HubSpot's
  calculated phone and mobile properties, national number), with direction, result, duration,
  both numbers and a link to the call's page in the portal; a number HubSpot does not know is
  logged without a contact. Jobs on the new `crm` queue, tried 10 times; a refused key or a call
  failing every try pauses the connection with an alert ("CRM connection paused",
  `CrmStatusChanged`), saving it again resumes it. The page lists the latest calls and their
  result. Written from HubSpot's API documentation and tested against a fake HubSpot server
  (`crm_test.exs`, `crm_live_test.exs`); **not yet tried with a real HubSpot account**, no lab
  check: the requests (paths, the search on calculated phone properties, association type 194, the
  key's scopes) need confirming on one. Shared for tests: `QPBX.HttpsReceiver` (the webhooks
  tests' HTTPS receiver).

- Resellers, R-1 (2026-12-22, `docs/RESELLERS.md`): platform admins make resellers (Customers >
  Resellers, `/v1/resellers`): name, slug (its default address; companies and resellers share
  the names under the base domain), the platform's plans it may use, limits over all its
  companies (organizations, extensions, numbers, calls at once; enforced from R-2, when the
  reseller acts). A company is put under a reseller on its page (or `reseller_id` on
  `PATCH /v1/tenants/:id`), and must then be on one of the reseller's plans; a plan one of its
  companies is on cannot be taken from the reseller, nor a reseller with companies deleted. All
  audited. Tests: `resellers_test.exs`, `resellers_live_test.exs`. No lab check: nothing reaches
  SIP or the servers yet.

- Resellers, R-1b (2026-12-22): the platform suspends a company or a whole reseller (Suspend on
  its page; `POST /v1/tenants/:id/suspend` and `/resume`, the same under `/v1/resellers`),
  audited. A company is suspended by itself or with its reseller (`Core.suspended?/1`): its users'
  sessions end and sign-in is refused with the reason, its API keys get 403 `suspended` (event
  streams close at their next check, within a minute), call admission refuses its calls (phones:
  `OUTGOING_CALL_BARRED`; its numbers: `UNALLOCATED_NUMBER`; faxes and Reach calls with them)
  except emergency calls, which go on. Data and registrations stay. Tests:
  `suspension_test.exs`, `resellers_live_test.exs`; real calls: `lab/done-when/resellers.mjs`.

- Resellers, R-2a (2026-12-22): reseller admins (`reseller_admins`, accounts as platform admins:
  password, two-factor, passkeys, recovery codes, setup links), invited on the platform's reseller
  page or `POST /v1/resellers/:id/admins` (emailed a setup link), removed there. They sign in at
  `/reseller/login` and see `/reseller` (their organizations against the limit) and My account;
  platform and company pages and logins refuse them. A suspended reseller's admins are signed
  out and refused. Scope kind `:reseller`: its transactions hide every tenant table's rows (a
  tenant id no row has) until the company pages run in each company's scope. Tests:
  `reseller_admins_test.exs`.

- Resellers, onboarding wizard (2026-12-22, `docs/RESELLERS.md`): a reseller admin's first sign-in
  opens `/reseller/welcome`: product name and support contacts, light and dark logos (PNG or WebP,
  512 KB; stored through `Notify.put_brand_logo/4`, served at `/brand/:id/:theme`), a portal
  domain of its own (CNAME instructions, a DNS check, its certificate from the per-host timer, the
  live socket's origin check by `QPBX.Web.Origin`), and the mail server its companies' emails
  leave through (`Notify.Mail`: the company's, else the reseller's, else the platform's with the
  reseller's product name). Each step has "Use the platform's". The platform sets the same through
  `/v1/resellers/:id/brand` and `/logos/:theme`. Tests: `brand_test.exs`,
  `reseller_welcome_test.exs`, `origin_test.exs`. Checked in the lab with
  R-6.
- Resellers, R-5 (2026-12-22): the brand shown: on the sign-in, two-factor and setup pages by the
  address visited, in the portal and in every email (`{product}` in the templates), field by field
  the company's, its reseller's, the platform's. A company's own at `/app/brand` or `/v1/brand` with
  the plan's `branding` feature. A test email in the wizard. Checked in the lab with R-6.
- Brands and audit (2026-12-22): a brand with a name and no logo shows its name in the portal and in
  emails (no Q-PBX logo or icon); a company's audit log, page and `/v1/audit`, no longer names the
  platform's or its reseller's admins. `resellers-done.mjs` 19/19 again on this build.
- Resellers, R-8 (2026-12-22): the five done-when conditions of `docs/RESELLERS.md` met on the lab
  server, `lab/done-when/resellers-done.mjs` 19/19 (Chrome, real emails to the mail catcher, real
  calls, a second reseller in the portal and with an API key). The parts' checks again on the same
  build: `resellers.mjs` 21/21, `reseller-api.py` 9/9, `reseller-brand.mjs` 15/15, `domains.mjs` 13/13
  (self-signed certificates this time).
- The call cache (2026-12-22): a change during a load could leave a snapshot without its extensions,
  or old settings, until the next change; its keys now carry a generation (`cache_test.exs` reproduces
  it). Found through a call-report test failing at random in CI. The report also read the cache inside
  a tenant's transaction, which could have cached the tenant without the platform's trunks.
- Resellers, R-7 (2026-12-22): a reseller's API keys (`/reseller/api-keys`): by themselves its
  organizations, numbers, plans, log and keys; with `X-Tenant` every company endpoint and the MCP
  server, in one of its companies. A company's alerts also reach its reseller's admins (bell,
  `/reseller/notifications`, email by category). Not there: the live event stream (company keys
  only), shared recipients and alert webhooks of a reseller. Lab:
  `lab/done-when/reseller-api.py` 9/9 (a key through nginx, the MCP server, another reseller refused).
- Resellers, R-6 (2026-12-22): an own domain for each company (`/app/domain`, the platform's company
  page, `/v1/domain`, `/v1/tenants`) as resellers have: one owner each, its certificate from the
  timer in `per_host` and now `wildcard` mode (dropped when the domain is taken off or the company
  deleted), links in emails and webhooks on it once issued, phones registering to it kept under the
  default domain. Reseller and platform pages 404 on others' addresses. Lab, with a test ACME server
  in wildcard mode: `domains.mjs` 13/13 (the certificate on 443 and 5061, a phone on it called,
  calling and watching a lamp), `reseller-brand.mjs` 15/15 (the wizard, logos, the brand on its own
  domain and its company's, another reseller refused). Found and fixed: the page said "points
  elsewhere" when the server cannot resolve its own portal name; AppArmor kept the app from reading
  why a certificate waits. `phase2-protect.py` 31/32: its office-address alert was replaced by port
  bans in #26, the check corrected since. Known limits: the first to add a domain has it (no proof of
  ownership); not tried with Let's Encrypt itself or over IPv6 (A records only).
- Resellers, R-4 (2026-12-22): numbers given to a reseller (page, CSV, `/v1/numbers`) and on to its
  organizations (`/reseller/numbers`), the number limit (backup numbers counted), row-level security
  on `dids` for the reseller scope. Lab check of R-2 to R-4, `lab/done-when/resellers.mjs`: 21/21 (the
  pages in Chrome, a carrier's call to a reseller's number, the call limit, a suspension with its
  emergency call, a second reseller seeing nothing). Found and fixed: a reseller's call limit did not
  count calls begun before it was set; `qpbx eval` `setup_link` and `reset_two_factor` did not find
  reseller admins; the delete warning named the wrong owner of the numbers; "0 of 2" on dashboard
  tiles in Arabic.
- Resellers, R-3 (2026-12-22): "Open portal as admin" on an organization's page: the reseller admin's
  own session works in `/app` as that company's admin (audited as `tenant.open`), one company at a
  time in all tabs; live calls of all its companies and usage by month with a CSV. Known limit: a
  deleted company's usage goes with it (take the month's CSV first).
- Resellers, R-2 (2026-12-22): a reseller admin's Organizations (create with a first admin, change,
  limits below the plan's, suspend, delete), Admins and Audit log pages; its limits of companies,
  extensions and calls at once enforced; row-level security for the reseller scope. An emergency call
  no longer counts against any concurrent-call limit.
- First steps on the platform dashboard (#101, 2026-12-30): a plan, an organization, an extension in its own portal, each with its
  link, shown until any extension exists; `docs/INSTALL.md`'s first steps say which portal each is in and that a carrier is not needed for them.
  A device's UnifiedPush form names NovaDialer's steps beside Meow's.
- `docs/INSTALL.md` lists every port with what it is for, and says that a server behind NAT is not enough for calls with the outside (#102).
- 2026-12-31: the platform admin's Usage page (`/platform/usage`, `Account.UsageLive`, shared with the resellers'): every organization's extensions, numbers, calls and minutes in a month, also as CSV; not on a directory, whose cells hold the calls.
- 2026-12-31: four tests that failed now and then in CI. `reseller_use_test.exs` ("Unknown CA"): the partitions of
  `scripts/test.sh` shared `/tmp` and named their files alike; each has its own folder now. `sharing_test.exs` "a full cell beside idle ones" (past 60 s on
  a slow machine): no calls tried again after a refusal, the idle start run once per setup, 5 minutes allowed.
  `cells_history_test.exs` "paging fast": a question given up in the middle of a query took the test's database
  connection with it; it now waits long enough (`:cells_wait_ms`, set by that test only). The call suite's `tls` check: its
  test servers take free ports and are waited for, and a failure says what the connection said (why it failed once is
  not known: that run's logs did not have the traces).
- 2026-12-31: subscriptions (busy lamps, presence, voicemail light) can be renewed. Found on production: an HT802 opened TLS
  to port 5060 every 90 s. Kamailio gave every phone one fixed Contact (`presence` `server_address`, port 5060), and
  `route[SUBSCRIBE]` refused a renewal sent to it (403: not the company's domain). Now the Contact is where the phone
  subscribed, and a renewal is checked by its To. Lab: `subscription-renewal.py` 39/39 (UDP, TCP, TLS, IPv4 and IPv6; 14 of
  its checks failed before), `behind-nat.py` 29/29, the call suite's hints 10/10. `phase2-voicemail.py` 26/27, the same with
  the old settings: its message was recorded 2 s long, not 5.
- 2026-12-31: that short message was the script's own fault: it talked after 9 s, into the greeting (10.2 s with our prompts,
  after a 1 s pause). Now after 12.5 s: 27/27. Messages lose nothing: a phone that talked 40 ms after it heard the tone end
  has its first 20 ms and its last in the stored message.
- 2027-01-01: #113: a phone called by another is offered the caller's codec first and then all of ours (`media_mix_inbound_outbound_codecs`), so an Opus app reaches phones without
  Opus; a call's page speaks of the next trunk only when another trunk took the call. Lab: the failed call reproduced, then `lab/done-when/phase2-calls.py`
  37/37 with the fix, the audio converted between Opus and PCMU. Not tried with the Yealink itself, nor ring groups, queues and paging, which dial phones the same way.
- 2027-01-01: an update restarts the app on a server that is only a directory. It installed the package and left the old app running: the Kamailio and FreeSWITCH roles imported the app
  role for its secrets, and its handler `Restart qpbx` came along with their `when`. The secrets are a role of their own (`secrets`), without handlers. Lab: a directory with a new package, its app restarted.
- 2027-01-01: registration trunks may have a login name (`auth_username`) and a SIP domain (`domain`) of their own (#116, a FusionPBX gateway with `auth-username` and `from-domain`).
  The domain goes into the registration, From and P-Asserted-Identity; calls still go to the address. A "+" in the account stays as it is in From. Lab: `carrier-registration.py` 46/46, with a third simulated carrier that wants both (before the change it refused the registration and the calls). Not tried with a real carrier of this kind.
- 2027-01-01: the UDP ports of calls' audio are two optional installer answers (#119, `QPBX_RTP_PORT_MIN`, `QPBX_RTP_PORT_MAX`), for a server sharing its public address with other
  services. A change is applied by running the installer again, like the other answers; `qpbx upgrade` keeps it. Server health shows the range. Lab: a range too small refused,
  23000-32768 set on an installed server in FreeSWITCH, nftables and the app, `call-settings.py` 10/10 with every audio port inside it, the playbook run again with the saved settings changing nothing. Not tried in a cell or with UFW.
- 2027-01-01: fax through an HT802 port (#13) works, and the issue is closed. 2026-12-31, in production: a page sent to an HP LaserJet Pro MFP M426fdn on a provisioned HT802 printed (T.38,
  14,400 bit/s, ECM, 28 s). The earlier hang-ups after 2 s were the phone cable in the machine's TELEPHONE socket instead of LINE.
- 2027-01-01: #16 (a registration-based carrier) closed. A real carrier (voip.ms, v0.2.0-beta.12) refused calls out; fixed in v0.2.0-beta.13 and passed against a simulated carrier as strict.
  The fix has not been confirmed with the real carrier; the issue is opened again if it fails there.
- 2027-01-01: go-live (4-29) done: no critical alert from the service itself since the last earlier ones were resolved on 2026-12-17 (the last service fault: Kamailio short of shared memory, 2026-12-08).
  Three came from upgrades and do not count: two rolled back by themselves (2026-12-16, 2026-12-29), and "The firewall is not taking changes" for a minute (2027-01-01). The last was a false alarm,
  fixed: the upgrade restarted `qpbx-fwd` in the middle of a sync, and the next try came only a minute later; now after 5 seconds. Lab: the helper away for
  3 s during a sync raised the alert before and no longer does; a helper that stays down still raises it.
- 2026-12-31: #10, moving a company to another cell: the design approved (`docs/MOVES.md`) and M-1 built, `lib/qpbx/moves/`: 69 tables
  read out of a cell and written into another in one transaction, secrets encrypted again with that cell's key, files kept under
  their keys; tests fill every column of every table and compare. Not on a server yet.
- 2026-12-31: #10, M-2: the new cell fetches a company while it works in the old one, directly, compares, goes on after a cut and follows what changes or is
  deleted (`Directory.start_move/3`, `/directory/moves`, `/move/*`; pace `move_mbit_per_second`). Tested against a simulated old cell over HTTPS that cuts the
  line and lies; nginx's rules and pace in a container; 300,000 calls compared in 3 seconds. Not between two servers yet (lab from M-4).
- 2026-12-31: #10, M-3: the switch (`Directory.switch_move/3`): what stands in the way, the pause in the old cell once its calls ended (or were ended), the last copy, and
  the company written in the new cell together with its names on the directory, or not at all; any failure or too long a pause ends the try and the old cell goes on. All
  tables are now compared with one question. Tested in one installation that is directory and cell, with a simulated old cell; not between servers yet.
- 2027-01-01: #10, M-4: the company's certificate is in the new cell before the switch (asked through the old one), phones register every minute while it is prepared and are refused
  by the old cell once it is gone, provisioned ones get the new portal, passkeys go on, records written late are fetched, and the old copy is removed after `move_keep_days` (7) or when asked
  (`Directory.remove_move_copy/2`), never before the new cell fetched what was written late. Lab, a directory and two cells (`lab/done-when/directory-move.mjs`): 27/27, the company paused 3 seconds, a phone that follows the name 2 seconds without a cell. It found what the unit tests could not:
  the trunks of the old cell were never listed (hidden by the company's row-level security), two cells on one release could take each other for different ones after a restart,
  nginx kept the other cell's certificate back from the question for late records, and the old copy could go before they were fetched. Next: M-5 (pages in English and Arabic, billing of the month, the guide).
- 2027-01-01: moving a company between cells (#10), M-5, first part: the month's statement of a company that moved. The directory takes its days from every cell it was in, the day of the
  switch from the new one, also when a cell had given its month whole (they were refused before, and not billed); the old cell stops counting it once it is gone; its discount goes along.
  Tests only. Next: the pages, a paused company shown as moving, the guide.
- 2027-01-01: moving a company between cells (#10), M-5 done: the directory's pages (English, Arabic) list, start, switch, cancel and follow a move, with what stands in the way, the DNS
  records and the phones and carriers to change by hand. In a cell a company that moves says so (not "suspended") to admins, its people and its keys, and nothing of it is changed there. Found on the way:
  the copy left behind counted toward its reseller's limits and in the directory's lists; a cell that left the directory could never remove one (a platform admin can now). Guide page, no `/v1` for moves.
  Lab (`directory-move.mjs`, now through the pages in Chrome): 39 passed; paused 3 s, a phone without a cell for 2 s. Not seen in the lab: a switch planned for later, and deleting a copy after leaving the
  directory (tests only). Next: M-6, main merged in, one bug and one security review of the whole, the done-when.
- 2027-01-01: moving a company between cells (#10), M-6, first part: one bug and one security review of the whole, and their findings fixed with tests. The new cell checks every
  row it is handed (`QPBX.Moves.Accept`), the directory only hands over names that were the company's; a copy goes before the next move to a third cell, and stays when the new cell lost the
  company again; an interrupted removal goes on; messages stored during the pause follow; a cancelled move's files go beside the other moves; the old cell tells the company nothing more. Next: the lab check with faults.
- 2027-01-01: moving a company between cells (#10), M-6, second part: the fixes looked at once more, and what that found fixed with tests: a company with two ports of one adapter, or an alert
  sent to the platform's own recipients, could not move; every text that reaches a FreeSWITCH command is checked in the new cell, late records too, and a line break cannot begin another command;
  late records go on after a cell joined again, after a fetch that was cut off, and for a company deleted meanwhile. New lab check `lab/done-when/directory-move-faults.mjs` (line cut, each cell
  and the directory stopped or killed at each step, there and back) 22 of 22, and `directory-move.mjs` 39 of 39, both on the build
  with these fixes. By tests only: the two ports of one adapter, the alert to the platform's recipients, a cell that joined again. M-6 is done; merged after v1.0.0, for the release after it.
- #124 (2027-01-02): a mobile app woken while a desk phone of its extension already rings is rung too
  (`Telephony.PushJoin`: a leg of its own, its answer moves the caller to it), told when the desk phone
  took the call first, and no longer confused with a desk phone that renews its registration. Checked in the
  lab with real calls (`lab/done-when/push-join.py`, UDP phones): the record, the recording, transfers, a dead
  old connection, the desk phone declining, both answering at once five times. Not tried with a real app on a phone. Limit: in a ring group, an app
  that registers after the group started ringing does not join.
- Upgrades that skip versions (2027-01-02; DECISIONS the same day): any 1.x goes straight to any later 1.x, said in
  the install guide and held by `ci/upgrade/test.sh` in CI (from v1.0.0 and from the newest release). `qpbx upgrade` and
  `qpbx rollback` name the phones that are not registered again after 5 minutes. Found on production at v1.1.0: a desk phone that
  registers hourly was unreachable for 7 minutes after Kamailio's restart. Not covered: cells (#11), and tables that the call suite leaves empty.

## Next

Open work is tracked on GitHub: issues, milestones and the project board
(https://github.com/qfiber/q-pbx/milestones). This file keeps the current state and the history.

- First (2026-12-18), ahead of the other open milestones: "Adoption: migration and provisioning"
  (#74 to #86, #15, #67): the FreePBX import's gaps (queues, conferences, paging, day/night,
  phones from Endpoint Manager, FreePBX 15 and 16), a FusionPBX import, and provisioning for
  Yealink, Fanvil, Poly, Cisco multiplatform and Snom phones, on test servers in the lab (#74).

- For businesses and resellers (planned 2026-12-22): the HubSpot adapter first (spec phase 8's
  first CRM adapter; DECISIONS 2026-12-22): slice 1 (calls logged) done 2026-12-22, **needs
  verification with a real HubSpot account** (none yet: HubSpot asks for identity verification);
  slice 2 names callers from HubSpot; click-to-call from HubSpot later. Then the reseller
  tier with white-label branding and custom domains, its design approved (`docs/RESELLERS.md`,
  tasks R-1 to R-8): R-1, R-1b, R-2a and the onboarding wizard done 2026-12-22; R-5 done 2026-12-22; R-2, R-3, R-4
  R-6, R-7 and R-8 done 2026-12-22: the reseller tier is complete. Then billing (`docs/BILLING.md`,
  tasks B-1 to B-4): B-1 and B-2 done 2026-12-23; next B-3, the statements page,
  approval, CSV, API and the reseller's view.

- Cells for 100,000 devices (`docs/CLUSTER.md`): milestones "Cells 1" to "Cells 4", issues #1 to
  #11; Cells 1 to 3 done (2026-12-07); Cells 4 open (#8 to #11, #31).
- Version 1.0 (released 2027-01-01): our own voice prompts (#12), the first public release on GitHub; fax
  through an HT802 (#13) and registration trunks with strict carriers (#16) done.
- Done 2026-12-09: queues and conference rooms (#19), planned 2026-12-08 as milestone "Queues and conference
  rooms": conference rooms (#32 and #33 done), then queues run by Elixir (#34 queues, #35 agents, #36
  wallboard, #37 reports and #38 announcements done); paging and intercom (#39) done.
- Security: a company admin could change the country of its number format, so calls to that country
  counted as calls at home, past a plan without international calls and fraud protection
  (2026-12-16). Now only the platform sets it (the company's page, "Number format";
  `/v1/tenants/:tenant_id/number-format`). After an upgrade, look at each company whose country is
  not the platform's: the old setting stays until the platform changes it.
- Reach, calls placed for a company (#40): the call and its result (#43, 2026-12-16).
  `POST /v1/reach/calls` (scope `calls`, plan feature `reach`, off by default): a number and one of
  the company's menus, optionally which of its numbers is shown, a recording for this call only,
  how long it rings and the company's own reference. Placed by its dial rules, routes, plan and
  fraud protection; answered, the menu with everything it leads to; each step a webhook and stream
  event `reach.*`, the keys pressed and the outcome at the end. Found with real calls: FreeSWITCH
  copies the caller leg's `sip_h_*` headers to the phones it rings, so calls put through went back
  to the carrier; the carrier's header is now removed once answered. Lab: `reach.py` 20/20, the
  call suite's `reach` section.
  Rules (#44, 2026-12-16; `/app/reach/settings`, `/v1/reach/settings`), each the company's: calling
  hours and holidays on the clock of the person called, waiting for them or refused, the longest
  wait, tries to one number in a period, how many at once and a minute, retries, ring time and
  number shown. Numbers not to call again (a menu key, the portal, the API). The plan's Reach calls
  a month, with its usage alerts. Waiting calls are in the database and survive a restart. Lab:
  `reach-rules.py` 12/12.
  The list (#45, 2026-12-16; `/app/reach`, `GET /v1/reach/calls`): the calls, live, searched by day,
  number, menu, state, result and the company's reference; each one's tries with how they ended, its
  keys and its call record; a waiting one cancelled (`POST /v1/reach/calls/:id/cancel`, outcome
  `cancelled`). A test call from the page (or `test: true`) rings a number or an extension at once,
  whatever the calling hours. Kept as call records are: nothing prunes either. Known limit: a test
  call does not wake a sleeping mobile app. Lab: `reach-list.mjs` 19/19 in Chrome with real calls.
  Queue callback (#53, 2026-12-16): a caller waiting in a queue presses a key, confirms their number
  (or types another, when allowed), hangs up and is called back in their turn, the agent kept for
  them. Set per queue (off by default): when it is offered, the key, ring time, tries, gap, and when
  it is given up. For every company, without the Reach feature. Waiting ones are on the queue's live
  page and in `GET /v1/queues/:id/live`, counted in the reports, told by webhook
  (`queue.callback_*`), and survive a restart. Known limit: an answering machine that picks up the
  call back is put through to the agent. Eight prompts in
  the system's voice, in English, Arabic and Hebrew (`qpbx-sounds` 2.1.0-3). Lab: `callback.py` 21/21 (English).
- Platform limits (#71, third of three parts, 2026-12-17): what was fixed in code for the whole
  platform is on Platform > Limits and in `/v1/platform-limits`: failed sign-ins before a block and
  its lengths, session lengths (12 hours and 15 minutes stay the most), when poor calls, crashes and
  a phone offline raise an alert, how often one is repeated, emails an hour, platform keys' requests,
  webhook retries, the largest fax and recording. The fraud spike's minutes are with its other
  values; the shortest and longest phone registration, and the largest fax email, on the protection
  page. The largest CSV file (2 MB) and its rows (2,000), and the largest FreePBX backup
  (200 MB), are there too. All used at once, without a restart. Lab: `platform-limits.py` 8/8. Left of #71 then: the wake-up snooze's 10 minutes (done
  since, 2026-12-18).
- Faxes by email, refusals (2026-12-17): a proven sender whose message cannot be faxed gets an
  email in the platform's layout saying why (seven, one for each reason, each reworded per language
  on the Emails page), where their own mail server used to show our one-line refusal. At most 5 a
  day to one sender (strangers: to one domain), none to a machine or to an address nothing proves:
  those are refused while connected, as before. An address refused 20 times in an hour is blocked
  for an hour by the firewall on the mail port only, unless it brought a fax that day; more than 30
  new connections a minute from one address are dropped (the installer's `QPBX_FAX_MAIL_PER_MINUTE`). The other numbers are on Platform > SIP
  and fax email protection and in `/v1/fax-mail`. The report of a sent fax says its result in words.
  Known limits: a message over the size set, and a relay attempt, are refused while sent, before the app
  sees them, so without an email of ours. Lab: `fax-email.py` 25/25.
- Dates and times (#73, 2026-12-17): every page, email and alert writes them one way,
  day/month/year on a 24-hour clock by default (`12/12/2026 04:19:06`). Platform > Settings changes
  it (month/day/year, year-month-day; 12-hour), a company can have its own, also in `/v1`. Platform
  pages use the platform's time zone, or say UTC. The API, webhooks and CSV files keep ISO 8601; the
  browser's own date pickers follow the browser.
- Pause reasons and fax by email limits (#71, second of three parts, 2026-12-17): the reasons a queue
  agent can pause for are the company's own list (9 at most, the digit after the pause code picks
  one), and how many faxes by email are taken in an hour from one sender (30) and one box (100) are
  settings, both with the call settings. A pause keeps the reason it had when the list changes; the
  report's CSV has a column for each reason in the list or used in its days. In the API an agent's
  `reason` is now any of `pause_reasons`, no longer five fixed values. Next: the platform's own. Lab: `agents.py` 19/19, `queue-reports.py`
  14/14, `fax-email.py` 19/19.
- Call settings (#71, first of three parts, 2026-12-17): the times and tries of a company's calls
  that were fixed in code are settings, on one page (`/app/call-settings`) and in
  `/v1/call-settings`, today's values as defaults: voicemail (longest message, the silence that ends
  one, PIN tries), wake-up calls (tries, minutes between them, ringing), click-to-call, paging,
  intercom, the recording before connecting, a menu's wait for another digit, conference PIN tries, a
  queue's two waits, how long calls back after an emergency call reach who made it. Used by the next
  call. Still fixed: the wake-up snooze of 10 minutes, which the recordings say. Lab: `call-settings.py` 8/8, and the checks of
  each feature again.
- Operating system updates (#72, 2026-12-17): every server checks once a day by default which
  updates wait, which are for security and whether it needs a restart (a newer kernel installed, or
  services still running replaced libraries). Every platform page shows a message while anything
  waits; the platform's admins are notified weekly, and at once for a security update or a restart.
  Platform > Server health has the details and "Check for updates", Settings the checks a week and
  the notifications on or off; also `/v1/server-updates`. Nothing is installed or restarted from
  the portal. Lab: `lab/done-when/os-updates.py`.
- Fixed (2026-12-17): installing a new cell with two app servers could fail, both creating the
  migrations table at once; the playbook starts and restarts them one at a time.
- Fixed (2026-12-17), cells only, on main since the platform limits (#71), in no release: Kamailio
  crashed and restarted soon after a start or a change of how long phones may stay registered.
  Its DMQ module's own processes are not counted among the readers of such a change, which was
  freed too early; DMQ now runs without processes of its own. `ci/cell/test.py` fails on any
  Kamailio crash, checks the operating system updates of all four servers, and its simulated phone
  no longer misses the call when a keep-alive ping comes first.
- The installer goes on without a wildcard DNS record (2026-12-17), for providers that have none:
  it lists the portal's, the SIP and the `provisioning` name with which are missing (and stops then),
  and warns that each company needs its own record.
- The installer shows what it is doing (2026-12-17): ten numbered parts, and on a terminal a moving line
  with the step and the time; a failure with its reason, expected ones left out. It refuses a list of SSH
  addresses that leaves out the one you are connected from (a warning when Q-PBX is installed already).
  Lab: a repair run with the new installer; the address question in eight cases; a new server's first
  install with it not run yet.
- The next release's upgrade checked in the lab (2026-12-17): v0.1.0-pre.82 to a build of `main` by
  `qpbx upgrade`, back by `qpbx rollback`, and again: the same company, phones, numbers and rules,
  calls 7/7 each time. A plan with no kinds of number ticked comes out with local, mobile
  and international ticked, what it allowed before. Next: release v0.1.0-pre.83.
- Fixed (2026-12-17), the portal in Arabic: a call's diagnosis said "answered" in English, and the big
  numbers on the dashboards, reports and a queue's live page sat at the left of their tiles, away from
  their labels.
- Fixed (2026-12-17, seen in production): a ban's reload of Kamailio's allow lists seconds before
  the minute's own made that one fail, logged as an error about once an hour. It is tried again.
- Fixed (2026-12-16): removing the last open hours of a time condition, or the last key of an IVR
  menu, in the portal said saved and kept it.
- Destination classes are a list the platform edits (#70, 2026-12-16): Numbering, "Kinds of
  numbers", and `/v1/destination-classes`. The four there were (local, mobile, international,
  premium) are its starting content; each says whether fraud protection watches it, whether new
  plans allow it, and which one a number matching no prefix is, at home and abroad. A plan's
  minutes per class are one map (`class_minutes` in the API; the old `minutes_<class>_per_<period>`
  fields are still accepted when written, and are no longer fields when read). A plan with nothing
  ticked allowed local, mobile and international; the migration wrote those three into such plans
  and nothing ticked now allows nothing. Numbering warns while there are no prefixes. "Only
  <class>" dial presets for every class with prefixes at home.
  Lab: `destination-classes.py` 9/9 (a class added, refused, allowed, counted, capped),
  `phase2-admission.py` 21/21. Special numbers per country (Numbering, `/v1/special-numbers`):
  a company whose number format is another country's got the platform country's short numbers;
  now the list the platform sets for its country, or none. The upgrade keeps what such companies
  had. Lab: `country.py` 11/11, also on a server installed from nothing as a British one (the
  installer's country and time zone answers, its number format and ring tone in force at once).
  #70 done.
- No country built in (#70, first part, 2026-12-16): the platform's country, its ring tone and the
  new company form's time zone are settings (a country picker on Numbering, questions in the
  installer, `qpbx_country` and `qpbx_timezone`); the push gateway has no default address; the
  migration stores what a server in use ran on. Found and fixed with it: calls of companies
  without their own number format used Israel's rules, not the platform's. Lab: `country.py`
  9/9 on an upgraded server (dialling, the ring tone heard, a company refused without a format); a
  new server set by `qpbx_country` is what CI's call tests start from.
- No fixed settings (planned 2026-12-16, milestone "No fixed settings"): nothing about a country,
  a company or a preference stays fixed in code. A scan of the whole code found the cases:
  countries, numbers and destination classes (#70), and call behaviour (#71).
- Reach (planned 2026-12-08, changed 2026-12-16, milestone "Reach", overview #40): calls placed by
  the system from an API request, for any company; whoever answers gets one of the company's own
  IVR menus with its own recordings (no text to speech, no templates: #41 and #42 closed), and the
  result goes out by webhook. A new area (`QPBX.Reach`) behind a plan feature; steps #43 the call,
  #44 calling rules, #45 the calls in the portal and API, #53 queue callback.
- Calling features (planned 2026-12-12, milestone "Calling features", before Reach): announcements
  (#48, done 2026-12-12), hold music per queue and per number (#49, done 2026-12-12), a company phonebook with caller names on the
  phones (#50, done 2026-12-12), listen, whisper and barge-in (#51, done 2026-12-12), wake-up calls (#52, done 2026-12-12). Queue callback is Reach
  step 4 (#53, done 2026-12-16): it places calls with Reach's code, without the plan feature.
- Our own voice prompts, in English and Arabic (#12, 2026-12-11): 160 English and 265 Arabic
  recordings in `packaging/sounds/files/`, one AI voice (DECISIONS 2026-12-10), replace FreeSWITCH's
  "Callie" in `qpbx-sounds` 2.0.0. Every prompt, number and date a caller hears follows the company's
  language (`Telephony.Voice`); Arabic is on (`config :qpbx, :voice_languages`). Lab, real calls:
  `voice-prompts.py` (then `arabic-prompts.py`) 9/9, `queue-announce.py` (English) 13/13.
- NovaDialer woken through UnifiedPush (#47, 2026-12-12): pull request noizemind/NovaDialer#21
  (encrypted Web Push option, UnifiedPush's raise-to-foreground service, a Q-PBX provider preset),
  merged 2026-12-12; tested on a real phone against production, from a stopped app too.
  No Q-PBX change; the push format for app developers is in `docs/PUSH.md`.
- Hebrew voice prompts (2026-12-11): a company's callers can hear another language than
  its portal's (`tenants.voice_language`, on the platform's tenant page and in the API; empty: the
  same), and `Telephony.Voice` has Hebrew's numbers, dates and conference profile. The 268
  recordings (VoxCPM2) are in `packaging/sounds/files/he/`, each understood by speech recognition
  on its own; the Arabic ones were made again with VoxCPM2 (a livelier voice; "اضغط أي رقم",
  "زر المربع", hundreds in two words). The owner approved both. Lab, real calls: `voice-prompts.py` 9/9 in Hebrew (four runs) and
  in Arabic; it now matches a prompt after a key press by its last fifth and leaves out the last
  0.1 s of the others (the new prompts start and end tight; known: the conference's wait message
  was missed in 2 of about 10 runs, not reproduced).
- FreeSWITCH 1.11.5 with sofia-sip 1.13.20 (2026-12-11), a security release; SRTP now comes from
  Debian's libsrtp2. The fixes that reach us are sofia-sip's reading of multipart SIP bodies and calls whose memory grew until
  they ended. Lab: the whole call suite 67/67 with faxes, encrypted audio both ways
  (`sips_call.py --srtp`).
- The call suite's check of the calls and faxes CSV asks for the tenant's days (2026-12-11): it took
  the runner's UTC date, so it failed between midnight and 02:00 in Israel.
- Israel's default numbering rule knows 016 and 017 (2026-12-10): a short foreign number dialled
  that way was taken for a national one and went out as a local call. A numbering rule saved
  before in the portal keeps its own list.
- Email to fax (#20, done 2026-12-10): a PDF, TIFF or images mailed to
  `<number>@fax.<company>.<base domain>` by a sender a fax box allows goes out as a fax from that
  box, the report to the sender. Postfix on port 25 in front of the app, which proves the sender
  (SPF or DKIM) and answers while their mail server is connected (DECISIONS 2026-12-10). A forged
  allowed sender raises a security alert. Lab: `fax-email.py` with real mail, DNS and fax calls.
  A box also sends from a number that reaches it through a fax extension (2026-12-10; before,
  such a fax went out without a caller ID). First real mail on production came from Gmail, proven.
  Not done, on purpose: a cover page from the email's text, Word documents, an address that always
  faxes one fixed number (spec, phase 7).
- The container build scripts say so when neither podman nor docker is installed (#46; they
  stopped without a word); the source install guide lists every tool it needs.
- Later: the DHCP option 66 test of zero touch (#15, by someone with a router that sends it), the spec's later additions (#22: passkeys done as #64, the MCP server as #65 and #66; OIDC sign-in, OAuth for claude.ai connectors and AI voice agents to plan).

## Phase E task breakdown: emergency calls (approved 2026-12-13, done 2026-12-14)

From #55, milestone "Emergency calls" (DECISIONS 2026-12-13). Order: E-1, E-2, E-5, E-6, E-3,
E-4, E-7. Each issue says what done means. Done: `lab/done-when/emergency.py` 18/18 on the lab
server (two countries, the caller ID, the call-back, the app stopped, locations by network, the
notification, the PIDF-LO captured, the warnings).

| # | Task | Issue |
| --- | --- | --- |
| E-1 | Emergency routes per country, a real caller ID, call-back to the caller, emergency calls with the app down | #57 |
| E-2 | Locations (civic address, coordinates, call-back number) for devices, extensions and the company; by office network; "where I am now" | #58 |
| E-5 | The company told of an emergency call (alert, push, webhook, a phone rung that may listen); done 2026-12-13 | #59 |
| E-6 | Warnings for platform and company admins; done 2026-12-14 (the location ones with E-3, E-4) | #60 |
| E-3 | The location sent with the call (PIDF-LO, NG911, NG112), per trunk; done 2026-12-14 | #61 |
| E-4 | Addresses the carrier keeps by number (E911, E112): CSV, API, `location.changed`; done 2026-12-14 | #62 |
| E-7 | Lab check `emergency.py`; done 2026-12-14, 18/18 | #63 |

## Phase 5 task breakdown (approved 2026-12-04)

From `docs/SPEC.md`, phase 5 (Grandstream provisioning). Done when a factory-reset Grandstream
phone provisions itself with no manual steps. Decided 2026-12-04: a device with a MAC keeps its
SIP password encrypted (the config must carry it; others stay hash-only); zero touch through
DHCP option 66 (GDMS redirect dropped 2026-12-08).

| # | Task | Tests / done when |
| --- | --- | --- |
| 5-1 | Provisioning area and service: `https://prov.<domain>/cfg<mac>.xml` built from the database per request; only registered MACs; a new MAC may fetch without a password for 7 days, the first config sets the phone's own fetch password and every later fetch needs it; rate limit; every fetch logged (`provisioning_logs`) | Unit and endpoint tests; a fetch in the lab |
| 5-2 | Grandstream template, GRP26xx first (then GXP21xx, WP8xx): the account over TLS 5061 with SRTP, display name, the organization's time zone and language, keep-alive on, random ports, STUN off, voicemail `*97`, MWI | The GRP2612G configured by the template alone |
| 5-3 | Portal: MAC and model on a device (adding a MAC sets a new password), BLF and line keys per phone, "Provision now" (SIP NOTIFY check-sync), the fetch log | LiveView tests; a key change reaching the phone |
| 5-4 | ~~Zero touch~~ | Moved to D-13 (2026-12-04) |
| 5-5 | HT8xx ATAs with fax-safe settings (T.38, jitter buffer off, G.711 fallback). Design agreed 2026-12-04 (DECISIONS): a port is a device with a port number, sharing the MAC; fax-safe settings on every port. Template and ports done 2026-12-05 (P-values read from the HT802's own settings pages, firmware 1.0.43.11). Fax test (#13) done 2026-12-31 on a real fax machine | With an HT8xx |
| 5-6 | ~~QR code for third-party apps~~ | Dropped 2026-12-08 (#14): no app in use reads one but Meow, which has its own setup code |

## Phase 4 task breakdown (approved 2026-11-28)

From `docs/SPEC.md`, phase 4: IVR, time conditions, holidays, ring groups, feature codes,
parking, recording policies and file storage; the visual call-flow editor; fax boxes,
fax-to-email, sending from the portal and API, T.38 modes per trunk; Meow QR login and mobile
wake-up through the push gateway adapter; the FreePBX 17 importer; AppArmor in enforce mode;
a load test.

**Done when:** a full call path (DID, time condition, IVR, ring group, recording) works and
appears correctly in CDRs and webhooks, 20 consecutive 5-page faxes each way succeed, a Meow
mobile app killed in the background rings within 3 seconds, and one real tenant imported from
FreePBX has run in production for two weeks without a critical alert.

| # | Task | Scope | Proof |
| --- | --- | --- | --- |
| 4-1 | Destinations and prompts | One destination kind used wherever a call can go (extension, ring group, IVR, time condition, voicemail, fax box, outside number, hang up): numbers, IVR options and timeouts point at one; a prompt library per tenant (WAV or MP3 uploaded, converted, stored encrypted) plus the English system prompts | Unit tests; a number pointed at each kind |
| 4-2 | Ring groups | Ring all, one after another, round robin; time per member; outside numbers as members; where the call goes when nobody answers | ESL tests; SIPp |
| 4-3 | Time conditions and holidays | Weekly schedules in the tenant's time zone, holiday calendars, an "office closed now" switch (portal, API, feature code) | Unit tests across zones and daylight saving; SIPp |
| 4-4 | IVR | Prompt, digit options, timeout and invalid-entry handling, direct dial to extensions, nested menus | ESL tests; SIPp with DTMF |
| 4-5 | Feature codes | The default set, editable per tenant: voicemail, do not disturb, forwarding, pickup, park and retrieve, recording on demand, the office-closed switch, the `*43` echo test | A test per code; SIPp |
| 4-6 | Call parking | Park slots, a busy lamp per slot, back to whoever parked after a timeout | Lab with the Grandstream phone and Meow |
| 4-7 | Recording | Always, never or on demand per tenant, extension or route; Opus or MP3, encrypted, kept as the plan says; played and downloaded in the portal and API, linked from the CDR; `recording.ready` webhook | Tests; a real call recorded in the lab |
| 4-8 | Visual call-flow editor | Each number's routing as a diagram, edited by drag and drop next to the forms (the canvas phase 8's flow builder extends) | LiveView tests; review in the browser |
| 4-9 | Dial rules | "Who can call what": patterns as people dial them (`052XXXXXXX`), allow or block for everyone, a permission group or one extension, most specific wins; presets; a "try a number" box using the routing code itself; blocked callers hear a message, the call record names the rule; portal and API | Unit tests (patterns, precedence, local and E.164 forms); SIPp: allowed and blocked calls |
| 4-10 | SIP capture and ladder | Kamailio `siptrace` over HEP to an Elixir listener on the loopback; messages stored per call with secrets removed, kept per the plan's retention; FreeSWITCH media facts per leg at hangup; the call's diagnosis page with the ladder and the audio summary; text and pcap export | Tests (HEP parsing, redaction, retention, isolation); lab: a real call's ladder |
| 4-11 | Hints and registrations | The plain-language hint rules (one-way audio, no ACK, carrier refusals, codec mismatch, media timeout, NAT corrected); registration history per device with reasons; the "calls with problems" filter | A test per hint; lab: each case produced with SIPp shows its hint |
| 4-12 | Fax receiving | Fax boxes; `rxfax` to PDF, stored and logged; fax-to-email; a fax inbox in the portal and API; `fax.received` | Tests; lab fax |
| 4-13 | Fax sending | PDF or TIFF uploaded (portal, API, explorer), converted in a separate limited OS process, sent with `txfax`, retries, a report; `fax.sent` and `fax.failed`; pages against the plan; T.38 modes per trunk and ECM | Tests; lab faxes both ways |
| 4-14 | Extension call types | An extension is audio only, fax only (every call received as a fax, no detection: a number dedicated to fax) or mixed (answered as voice, a fax tone detected switches to fax) | Tests; lab: a fax-only extension and a mixed one receive the fax peer's fax |
| 4-15 | Incoming call rules | Who may call in: allow, block or send elsewhere (voicemail, an IVR, any destination) by the caller, for the whole company or one number; patterns as in dial rules plus private/anonymous and no caller ID; "allow only these"; a "try a caller" check; blocked calls in the call history with the rule; portal and API | Tests; SIPp: allowed, blocked, anonymous |
| 4-16 | Push | The `Push` behaviour with the push gateway adapter (from Meow's existing integration), notification pushes, its setting on the settings page | Tests with a fake gateway |
| 4-17 | Meow | Mobile wake-up as the FreePBX Meow Push module does it (each tenant's relay token, the wake-up, the wait for the app to register, `X-Meow-Push`, the cancel); no QR login or RFC 8599 (user, 2026-12-01) | Tests; SIPp as the app with a stand-in gateway; a real phone with the user |
| 4-18 | FreePBX 17 importer | Extensions, DIDs, ring groups, IVRs, voicemail boxes and greetings; a dry run that reports what carries over, then the import | Tests against a sample FreePBX backup |
| 4-19 | Hardening and capacity | AppArmor in enforce mode; a load test that confirms the sizing (100+ concurrent calls); call quality alerts from RTCP if cheap | Lab numbers recorded |
| 4-20 | Debian 13 | Move the platform from Debian 12 to Debian 13 before go-live: a newer FreeSWITCH that uses PCRE2 (Debian 13 has no PCRE 1; the user's choice over bundling PCRE 1), built with GCC 14; Kamailio 6.0's config; PostgreSQL 17; the app built on Debian 13; Ansible (the release check, AppArmor profiles, roles), the CI container, the lab VM image, the install guide | Full call suite on a Debian 13 lab server; CI green |
| 4-21 | Call tests in CI | SIPp for IVR digits, ring groups, time conditions, recording, and fax both ways (FreeSWITCH to FreeSWITCH) | CI green |
| 4-22 | Installer | Releases published with signed packages and the Ansible roles; one command on a fresh server that checks the machine, asks for the domain, administrator, certificates, email and backups (or reads them from a file), checks the answers, installs everything (the Ansible roles against itself), creates the first administrator and prints the setup link; can be run again after an interruption (SPEC, "Installer and upgrades") | A fresh Debian 13 VM installed by the script alone, then the call suite |
| 4-23 | Upgrades | `qpbx upgrade` (latest or a given release): guards (disk, health, backups, signature, compatible version), a backup right before, drain or a maintenance window, health checks after; automatic rollback (packages and, if migrations ran, the database) with an alert; `qpbx rollback`, `qpbx status`; optional automatic updates (off, notify, security only, all; a maintenance window) set in the installer and the portal | Lab: an upgrade that passes, one made to fail after migrations (rolled back, calls work, alert raised), an automatic update in its window |
| 4-24 | Leftovers | Whatever phase 4 turns up; JPEG and PNG documents for fax sending (to discuss with the user first); one export of calls and faxes together (sent faxes have no call record; to discuss first) | — |
| 4-25 | Done-when in the lab | The full call path, 20 faxes each way, the Meow wake-up timed | Results recorded here |
| 4-26 | Bulk CSV import | Extensions (with their phones and voicemail) and numbers from CSV: a template to download, a dry run that lists every row's result, then the import; portal and API | Tests; lab: 100 extensions imported, phones register |
| 4-27 | Recordings: retention and search | Retention days per tenant (and plan maximum), a daily prune; search by date, number, extension and direction in the portal and API | Tests; lab |
| 4-28 | Backups to S3 and `qpbx restore` | S3-compatible storage as a backup target beside SFTP (pgBackRest and restic both speak S3), asked by the installer; `qpbx restore` rebuilds a fresh server from its backups (latest or a point in time) | Lab: back up to an S3-compatible store, restore onto a fresh VM, calls work |
| 4-29 | Go-live | The first real tenant moved over and run in production for two weeks | Two weeks without a critical alert: met 2026-12-31, upgrades' own alerts not counted (DECISIONS 2027-01-01) |
| 4-30 | Call records to syslog | Each finished call (and fax) as one structured line to a remote syslog server (RFC 5424 over UDP, TCP or TLS; JSON in the message), set in the platform settings, with a test button; the same through the API; for incident response and SIEMs (asked in the replies to the announcement) | Tests; lab: a call's record arrives at a syslog receiver |

Decisions with the approval (2026-11-28): no text-to-speech (uploaded prompts and the system
prompts only; spec changed); order: calls (4-1 to 4-8), then dial rules and troubleshooting (4-9 to 4-11, added
2026-11-30), then fax, then push and Meow, then the
importer and go-live. Lab: the Grandstream phone and Meow on a real phone are available; no fax
machine, so the 20 faxes run FreeSWITCH to FreeSWITCH in the lab and with a real fax machine
or carrier on the cloud server; no real carrier until the cloud server (carriers lock by IP).
Later, on the cloud server: the push gateway keys (from the Meow production server, or new
ones; the adapter is built and tested against a fake gateway first), the real carrier, the
first tenant and its FreePBX backup (4-18's real run, 4-26).

Added 2026-12-01 at the user's request: 4-14 extension call types and 4-15 incoming call rules
(the later tasks moved by two).

Added 2026-12-03 at the user's request, from the Reddit replies: 4-26 bulk CSV import, 4-27
recording retention and search, 4-28 backups to S3 and `qpbx restore` (go-live moved to 4-29);
after 1.0: call paths and reports (phase 14), white-label branding (with the reseller tier),
MCP safety rules (phase 12), high availability across two sites instead of a floating IP
(phase 9), Alcatel and Yealink provisioning after Grandstream (phase 5); siphon-pbx to look at.

## Phase 3 task breakdown (approved 2026-11-27)

From `docs/SPEC.md`, phase 3: `/v1` REST with OpenAPI, API keys, event bus, signed webhooks
with retries and outbound request safety, WebSocket event stream, click-to-call; notification
service (email, generic alert webhook, in-portal; push joins in phase 4), preferences and
throttling; usage threshold, security and health alerts.

**Done when:** every resource so far is manageable through the API, `call.*` webhooks arrive
signed within 1 second, a tenant crossing 80% of its minutes gets the email and the alert
webhook with minutes remaining, and a webhook aimed at an internal address is refused.

| # | Task | Scope | Proof |
| --- | --- | --- | --- |
| 3-1 | API foundation | API keys per tenant and for the platform (scopes read, write, calls, fax, admin; expiry; hashed, shown once; portal pages to create and revoke); `/v1` pipeline: key auth, per-key rate limit (the plan's `api_rate_limit_per_minute`), one error format, cursor pagination, idempotency keys on POST; OpenAPI 3 document generated from the code, with an explorer served by the app itself (no outside scripts, CSP intact) | Unit and request tests: scopes, expiry, rate limit, idempotent replays, another tenant's key gets nothing |
| 3-2 | API resources | Everything built so far, through the same Core and Telephony functions the portal uses: tenants, plans, trunks, numbers (DIDs), number classes, emergency routes, number format (platform); users, extensions, devices, routes, office IPs, mailboxes, greetings, voicemails (audio by a signed short-lived URL), CDRs (and CSV), daily usage, audit log (tenant) | A request test per resource and action; a check that every portal action has an API route |
| 3-3 | Call events | The call process publishes `call.started`, `call.ringing`, `call.answered`, `call.ended`, `call.missed`, `call.transferred` (typed, versioned); Kamailio reports registrations so `extension.registered` and `extension.unregistered` exist; with the existing `voicemail.received` and `limit.reached` | ESL fake-FreeSWITCH tests; lab: events for real calls in order |
| 3-4 | Outbound request safety | One HTTP client for every address a tenant chooses: HTTPS only by default, no private, loopback, link-local or mapped addresses (checked after DNS resolution, the connection pinned to the checked address, and again on every redirect), size and time limits | Tests against local servers, DNS names pointing inside, redirect chains, IPv6 and IPv4-mapped tricks |
| 3-5 | Webhooks | Endpoints per tenant (URL, event types, secret shown once); delivery through Oban at once: HMAC-SHA256 signature with timestamp and event ID, exponential backoff for 24 hours, then dead-letter; delivery log with request, response and retries, and resend, in the portal and the API | Signature verification test vectors; retry and dead-letter tests; lab: delivery time measured |
| 3-6 | WebSocket event stream | Phoenix channel authenticated by API key, tenant-scoped, filtered by event type | Channel tests: own tenant's events only |
| 3-7 | Click-to-call and call control | Originate (ring the user's extension, then dial the target; call admission applies), hang up, blind transfer, through the API and a Call button in the portal; hold, park, recording and barge come with their features (phases 4 and 6) | ESL tests; lab: click-to-call with a real phone answering |
| 3-8 | Notification service | `alerts` with state (open, acknowledged, resolved), deduplication and grouping ("37 more since 14:02"), per-recipient rate caps; rules with default subscriptions per role, mandatory alerts set by platform admins, preferences per user (channels per category), shared recipients, quiet hours that critical alerts bypass; channels: email (English and Arabic templates), alert webhooks (signed like 3-5; a platform-level one compatible with Alertmanager-style receivers), in-portal bell with unread count; acknowledge by email link, portal or API; "back to normal" when resolved; delivery log with resend | Unit tests for rules, dedup, throttling and quiet hours; LiveView tests for the bell |
| 3-9 | Alert sources | Security: SIP attacks (edge alerts), brute force on extensions and portal accounts, failed 2FA and logins from a new IP, fraud alerts and blocks. Health: FreeSWITCH and Kamailio heartbeat lost, process crash loops, trunk down or registration failed, disk, backup failed, certificate expiring. Usage: thresholds per plan (50/80/90/100%) with tenant overrides, once per period, with minutes used and remaining, period end and projected run-out; limit reached; monthly summary. Operations: phone or trunk offline longer than a set time, webhook dead-lettered. Personal: missed call, voicemail | A test per alert; lab: real trunk down, a stopped FreeSWITCH, a threshold crossed by real calls |
| 3-10 | Call tests in CI | The SIPp suite extended: call webhooks delivered and signed, an API-driven change applied, a threshold alert | CI green |
| 3-11 | Leftovers | Whatever phase 3 turns up; the API explorer sends binary bodies (greeting uploads now, fax documents later) from a file input | — |
| 3-12 | Done-when verification | The four conditions in the lab, with the webhook latency measured | Results recorded here |
| 3-13 | Portal design pass (was D-2) | A visual and usability pass over every portal page, done once phase 3's pages exist and before phase 4 | Review in the browser |

Decisions with the approval (2026-11-27): the portal design pass runs right after
phase 3 (3-13); email: hard bounces caught at send time in phase 3, delayed bounces in phase 7
(it builds the inbound mail server), per-tenant SMTP in Phase D (D-12); webhooks to plain HTTP
are refused (2026-11-28: HTTPS only, always, no setting; this replaced "a platform
admin can allow them").

Not in phase 3 (spec): OAuth 2 for CRM apps, chat formats, digests and escalation (phase 8),
mobile push (phase 4, with Meow), call quality alerts from RTCP (with recording in phase 4 if
cheap, else Phase D), queue alerts (phase 6), failover alerts (phase 9).

## Phase D: deferred fixes (scheduled later, added 2026-11-27)

Known limits found in phases 1 and 2, kept here so they are fixed rather than forgotten. Not
part of the spec's numbered phases; it runs when scheduled.

| # | Item | Notes |
| --- | --- | --- |
| D-1 | ~~Real Grandstream phone test~~ | Done 2026-12-04 in production (GRP2612G): calls with clear audio, hold, blind and attended transfer, 3-way merge, a busy lamp key, the voicemail light, the mailbox menu |
| D-2 | ~~Portal design pass~~ | Moved to 3-13 (after phase 3) |
| D-3 | ~~Real carrier~~ | Done 2026-12-03 at go-live: an IP-authenticated carrier in production, calls both ways (two fixes found: the trunk's codecs only, the route's strip count). A registration-based carrier is still untested with a real one |
| D-4 | ~~IPv6 end to end~~ | Done 2026-12-03 in the lab (`lab/tools/ipv6-net.sh`, a private IPv6 network to the lab VM): the playbook takes its IPv6 as the service IPv6; Kamailio, nginx and the firewall already handled it, but FreeSWITCH offered IPv4 audio to IPv6 phones (one media address per profile; it switches family only for ICE). Now a second profile `qpbx6` (media on the IPv6) takes calls that arrive over IPv6, and call control dials phones registered over IPv6 through it (`QPBX.Telephony.DeviceFamilies`, from Kamailio's registration reports and, after a restart, its location table). `phaseD-ipv6.py` 7/7: the portal over IPv6, registration over IPv6, the right profile also after a restart, calls IPv4 to IPv6 and back answered with audio on the wire over IPv6, the call records; the call suite's basic, outbound, inbound and ring group sections 18/18 on the same server. Then (same day) TCP and TLS over IPv6 and IPv6 carriers: a trunk is one address family (mixing IPv6 and IPv4 addresses refused); an IPv6 IP carrier is called through `qpbx6` (its calls in reach it already), a registration trunk at an IPv6 registrar registers from the service IPv6 (Kamailio's per-record socket and contact). The scenarios' contacts now name their transport (a TCP or TLS phone is reached on its connection); `lab/tools/sip_tls_phone.py` because SIPp's TLS client fails on Debian 13. `phaseD-ipv6.py` 15/15: also TCP and TLS phones on IPv6 registered and called on their connection, a TCP phone calling out, an IPv6 carrier out and in with audio on the wire, the IPv6 registration trunk's REGISTER from the IPv6 address with that contact, no registration churn. In production since 2026-12-05: phones over IPv6 and TLS, calls IPv6 to IPv4 with SRTP, the TLS key exchange X25519MLKEM768 seen on the wire for the Meow apps |
| D-5 | ~~S3 backup targets~~ | Done in 4-28 (2026-12-03) |
| D-6 | ~~Append-only backup target~~ | Done (2026-12-04). 2026-12-03, for S3 targets: the provider's lock rules (Cloudflare R2 bucket locks) keep the backup data from deletion for N days whatever key asks; `qpbx_backup_lock_days` (installer: `QPBX_BACKUP_LOCK_DAYS`, default 14 with S3) makes the nightly cleanup never touch anything younger (restic keeps every snapshot of the period and removes only unused data, never repacks; pgBackRest only expires backups older than the full backups kept, checked) and the installer prints the prefixes to lock (backup sets, WAL, restic data, snapshots and keys; not the info and index files rewritten each run). restic's options checked on the lab's repository. Lock rules in force in production (2026-12-04): restic's delete of a throwaway snapshot was refused by the bucket ("The object is locked by the bucket policy") and the snapshot stayed (the restic snapshots prefix tested; the other four have the same rule). SFTP targets done 2026-12-04: the backup server copies every installation's backups daily outside the SFTP chroot, 14 days kept (unchanged files hard-linked to the previous copy). Lab: a server that overwrote one backup file and deleted another through its own SFTP account left yesterday's copy whole; it cannot see the copies; copies past 14 days removed |
| D-7 | ~~Deleting a tenant~~ | Done 2026-12-03: the company page (its slug typed) and `DELETE /v1/tenants/:id?confirm=<slug>`; `QPBX.Telephony.delete_tenant/2` reads the stored files' keys (prompts, voicemail, greetings, recordings, faxes), deletes the tenant (rows cascade, numbers back to the platform unassigned, audited), then the files; Kamailio drops its domain and logins at once. Tests: rows, files, the number, Kamailio's view, the audit, the API and page confirmations. Lab (`phaseD-delete.py`, 7/7): the files gone from disk, the phone's REGISTER refused (403) right after, the number unassigned, the audit entry |
| D-8 | Voice prompt license (#12) | The "Callie" English prompts are listed as MPL by packagers; confirm before a public release, or record our own. Checked 2026-12-03: the release archive (`freeswitch-sounds-en-us-callie-8000-1.0.53`) carries no license file; packagers say MPL, "Distributable" or unknown; the voice was recorded by GM Voices for the FreeSWITCH project. Still open. Decided 2026-12-04: our own prompts, recorded by a person in English and Arabic (AI voices were considered; OpenAI's terms require telling every caller the voice is AI-generated and passing that rule to everyone who installs Q-PBX, so not for files we redistribute). Changed 2026-12-10: both languages with SILMA TTS, whose licence allows redistribution (DECISIONS); done 2026-12-11: those files replaced Callie in `qpbx-sounds` 2.0.0. Arabic numbers and dates are put together in our own code since 2026-12-10 (`Telephony.Voice`; FreeSWITCH reads them in English only) |
| D-9 | ~~Voicemail email delivery~~ | Done 2026-12-03: one voicemail email (with its audio attached) sent from the lab server through a real SMTP relay to the owner's address: the job completed (the relay accepted it); the lab's mail settings put back after. The owner confirmed it arrived |
| D-10 | ~~Runtime validation messages~~ | Done 2026-12-03: the plan and tenant messages built at runtime ("unknown feature x", "unknown limit x", "x must be true or false", "x must be a non-negative integer or null") use bindings and are translated (a test reads one in Arabic). Messages that only the API, health checks and CSV reports show stay English |
| D-11 | ~~Unused SIP credential API~~ | Done 2026-12-03: `list_sip_credentials`, `create_sip_credential`, `reset_sip_password` and `delete_sip_credential` removed; their tests (hash only, two tenants, reset and delete, Kamailio's views) now go through devices |
| D-12 | ~~Per-tenant SMTP (#17)~~ | Done 2026-12-08: a plan feature (`smtp`); the company admin sets the server, port, login and sender (Integrations > Email server, `GET/PATCH /v1/mail-settings`, a test email); all its mail goes through it from its own sender (voicemail, faxes, fax reports, alerts, its users' setup links), the platform's mail stays on the platform's server. The server must be a public address (checked at each send, as webhooks). Lab (`tenant-smtp.py`, 6/6) with the lab mail catcher as the company's server |
| D-13 | Zero touch provisioning (#15) | From 5-4 (moved 2026-12-04). GDMS redirect dropped (2026-12-08). Left, for later and for someone with a router that sends DHCP option 66: a factory-reset GRP2612G coming up through it (the office router, a Cudy WR3000, has no field for it on its stock firmware). Already done: option 66 in the setup guide, a new password reopening the first-fetch window |

## Phase 2 task breakdown (proposed 2026-11-27)

Answers (2026-11-27): tests use a real Grandstream phone and Meow on the lab
while the server logs are watched; carriers are simulated in the lab (two test carriers
standing in for Partner and Cellcom), and a real carrier is tested later on a public server;
Kamailio 6.0 from the Kamailio project's repository; voicemail encrypted from the start (the
storage layer gets per-file encryption now); backups go to a second local VM, and the timed
restore runs onto a third, fresh VM.

From `docs/SPEC.md` phase 2, plus the phase 2 items in "Planned features" and the security
plan. New areas start here: `QPBX.Telephony` (FreeSWITCH, call control, admission),
`QPBX.Edge` (Kamailio) and `QPBX.Storage` (files).

**Done when (spec):** two tenants with the same extension numbers call internally and
externally with no crossover, changes apply without a reload, a simulated fraud burst is
blocked automatically, busy lamps and voicemail lights work, and the restore succeeds within
a measured time.

| # | Task | Scope |
| --- | --- | --- |
| 2-0 | Busy lamps, presence and voicemail-light spike (2-0a now: Kamailio presence server fed through `pua_json`, checked with scripted subscribers; 2-0b once calls work: Meow's live engine test end to end on the lab) | Kamailio's presence server answers phone subscriptions (Event: dialog, presence and message-summary); Elixir publishes call state and message counts into it. Proven with Meow (desktop, scripted where possible) and a scripted SIP client on the lab; the Grandstream check follows when a phone is available. Design written into the spec before the rest builds on it |
| 2-1 | Kamailio upgrade and database view | Kamailio 6.0 from the project's signed repository; read-only database role with a narrow view (credentials by SIP domain, domains, trunk addresses, bans) |
| 2-2 | Telephony data and portal pages | Extensions (credentials shown once, caller IDs, multiple devices, DND, call waiting, follow-me, forwarding), devices, trunks with several addresses and per-trunk caller ID rules, DIDs with backup numbers, number normalization per tenant (Israeli local formats by default), outbound routes with ordered failover, emergency routes, destination classes and the high-cost prefix list; tenant pages (extensions, devices, office IPs) and platform pages (carriers, trunks, DIDs, prefixes); limits enforced on create |
| 2-3 | Kamailio edge | Tenant from domain or trunk address; digest auth of REGISTER and INVITE; TLS 5061 (default) with per-tenant certificates by SNI and SRTP passed through, UDP/TCP 5060 kept; NAT handling (nathelper, keepalives); registration-based trunks registered by Kamailio; OPTIONS health checks and failover across a trunk's addresses; in-memory caches refreshed on change (no reload); firewall lists and tenant office IPs in Kamailio |
| 2-4 | Edge protection | pike flood detection, per-IP rate limits on REGISTER and INVITE, automatic bans after repeated auth failures shared to nftables with a TTL (`qpbx-fwd` gains element timeouts), scanner user agents blocked, allowlist always wins, a whole office IP never banned without an alert |
| 2-5 | Call control | `mod_xml_curl` handler parks every call; event socket client; one Elixir process per call; ETS configuration cache invalidated on change; static fallback dialplan ("temporarily unavailable" or the DID's carrier failover); routing: extension to extension (all devices), inbound DID, outbound with trunk failover and caller ID rules, emergency routes; extension features (DND, forwarding, follow-me, call waiting) |
| 2-6 | Call admission and fraud protection | Concurrent call caps per extension and tenant (inbound, outbound, total); destination class check; minute caps per class per hour, day and month; high-cost prefixes as premium; velocity rules (international spikes, odd hours) that alert and can block; emergency calls exempt but logged; `limit.reached` event |
| 2-7 | Voicemail | Storage area (local backend, per-file encryption: a data key per file wrapped by the master key); mailboxes with PIN, greetings, recording, voicemail-to-email with audio, web playback; message-waiting lights through the 2-0 mechanism |
| 2-8 | CDRs | One row per call leg from event-socket events, written in batches; import of the FreeSWITCH JSON spool (no CDR lost while the app is down); search and CSV export; daily usage roll-up |
| 2-9 | Automated call tests | SIPp scenarios in CI against real Kamailio and FreeSWITCH (containers in CI only): register, internal call, inbound DID, outbound with limits and failover, voicemail, two tenants with the same extension numbers |
| 2-10 | Backups and restore | pgBackRest (encrypted, point-in-time) and restic (files and the secrets file, separate password) to an off-server target (lab: a second VM), on timers, with backup status in health; a restore playbook; one timed restore onto a fresh VM |
| 2-11 | Leftovers | Trim FreeSWITCH image dependencies; watch tenant certificate renewals; secrets file in the encrypted backup; edit form for plans (today plans can only be created); tenant users linked to their own extension |
| 2-12 | Done-when verification | Lab and CI: the spec's checks, measured restore time |

## Phase 1b task breakdown

Approved 2026-11-27. Covers every "1b" item in the security plan below. Blocks are per IP
only; accounts are never locked (they get a challenge and an alert instead).

| # | Task | Security plan |
| --- | --- | --- |
| 1b-1 | Server-side sessions: `user_sessions` table (token hash, account, IP, user agent, created, last seen); checked on every request and LiveView event; 15 min idle and 12 h maximum; a sweeper ends idle sessions and disconnects their live pages; revocation on password or 2FA change; "sign out everywhere" and a session list on an account page; idle warning in the browser; CLI `revoke_sessions` | S7, S8 |
| 1b-2 | 2FA mandatory for tenant admins (existing ones enrol at next login) | S4 |
| 1b-3 | Login protection: per-IP failure counter in the database (5 failures: blocked 1 h; 5 more: 24 h; HTTP 429) on login, 2FA and setup pages; IPs on the platform HTTPS/all allowlist are exempt; per-account failures raise an alert entry; `Captcha` behaviour with built-in proof of work (default), Friendly Captcha, Cloudflare Turnstile, Captcha.eu, none | S5 |
| 1b-4 | Row-level security in force: `QPBX.Core.Scope`; tenant-facing Core functions run in the tenant's scope; RLS on `tenants` and `user_sessions`; test that a tenant scope cannot read another tenant's rows even with a missing filter | S1 |
| 1b-5 | Database roles: `qpbx_owner` owns the schema and runs migrations; the app's `qpbx` role has data rights only; `audit_logs` insert/select only; `pg_hba` limited to scram on localhost | S2 |
| 1b-6 | `KeyProvider` for the Cloak master key: local file (default) or AWS KMS (key stored wrapped, unwrapped at start-up); CLI to wrap the current key with KMS without re-encrypting data | S9 |
| 1b-7 | Temporary data in memory: app `TMPDIR`/uploads in `/run/qpbx/tmp` (0700); nginx request and proxy buffers in `/run/nginx` instead of disk | S11 |
| 1b-8 | Least privilege: hardening drop-ins for Kamailio and PostgreSQL; acme.sh as its own user with a root-owned path unit doing the reloads; a lab check that only allowed processes run as root | S12 |
| 1b-9 | Sobelow security scan in CI | S3 |
| 1b-10 | Lab verification: Done-when checks plus revocation, idle timeout, rate limits, DB roles, root processes | — |

## Security plan

Requirements: `docs/SPEC.md`, "Security baseline". Audit of phase 1 on 2026-11-27 (code and the
lab server). "1b" = before phase 2 starts.

| # | Requirement | Today | Work to do | When |
| --- | --- | --- | --- | --- |
| S1 | Row-level security on every tenant request | Policies exist on `users`, `user_roles`, `audit_logs`, `firewall_entries`, but **no request path runs inside `with_tenant`, so they never filter anything** | Tenant-scoped requests (portal, later API and jobs) run their queries in a tenant scope; a test proves a tenant page cannot read another tenant's rows; RLS on every new tenant table | 1b |
| S2 | DB access: least privilege | App connects as non-superuser `qpbx` on localhost; it owns the schema | Separate owner role for migrations; runtime role with only data rights; `audit_logs` insert/select only (no update/delete); `pg_hba` scram on localhost only; Kamailio read-only role on a view (phase 2) | 1b (Kamailio role: 2) |
| S3 | Validation and sanitization | Changesets validate every input; Ecto parameterizes all queries; HEEx escapes output; the only raw HTML is the server-generated QR SVG; strict token checks on setup and ACME paths | Add a CI scan (Sobelow) for unsafe patterns; keep `raw/1` only for generated SVG | 1b |
| S4 | 2FA for admins | Mandatory for platform admins; optional for tenant admins | Make it mandatory for tenant admins (enrolment cannot be skipped) | 1b |
| S5 | Login brute-force protection, CAPTCHA, proof of work | Real client IP already correct (nginx `X-Real-IP`, CDN header only from CDN ranges); no limits yet | Per client IP on login, 2FA and setup pages: 5 failures block for 1 hour, 5 more for 24 hours (HTTP 429, counters survive restarts); per account: after 5 failures, always challenge and alert rather than lock (so nobody can lock an admin out on purpose); `Captcha` behaviour with a built-in self-hosted proof of work (default), Friendly Captcha, Cloudflare Turnstile, Captcha.eu and "none", configured per installation, on login, 2FA, setup and password pages; failed logins feed the brute-force alert (phase 3) | 1b |
| S6 | TLS everywhere | HTTPS with HSTS on 443 (TLS 1.2+); HTTP only redirects and serves ACME; SIP TLS on 5061 available; SMTP requires TLS when a login is used; localhost-only plain links (Postgres, event socket, Kamailio to FreeSWITCH, JSON-RPC) | SIP TLS 5061 with SRTP as the default and in provisioning; 5060 stays open for phones and trunks that need it (phase 2); HTTPS-only webhooks and CRM calls (phase 3); TLS or WireGuard between servers (phase 9) | 2, 3, 9 |
| S7 | Token validation on every action, instant revocation | CSRF tokens on every form; LiveView signs its session; but sessions are signed cookies that cannot be revoked before they expire | Server-side session table (token hash, user, created, last seen, IP, user agent); every request and LiveView event checks it; revocation deletes the rows and disconnects live sockets (PubSub); password, 2FA or role changes revoke all of a user's sessions; "sign out everywhere" in the portal | 1b |
| S8 | 15-minute idle timeout | 12 h absolute expiry only | Idle timeout 15 min (configurable lower, not higher) plus 12 h absolute; LiveView pages warn before expiry and redirect to login | 1b |
| S9 | Encryption at rest, external key store | Cloak encrypts TOTP secrets; key in a root-only file on the server | `KeyProvider` behaviour: local file (default) and AWS KMS (the master key stays in KMS; Q-PBX unwraps its data key at start-up); full-disk encryption (LUKS) later, as an option; rotate keys with Cloak's key tags; encrypt carrier passwords and CRM tokens as they arrive; encrypted backups (pgBackRest cipher, restic) | Provider: 1b; backups: 2 |
| S10 | Call recordings encrypted | Recording not built yet | Envelope encryption: a data key per file (AES-256-GCM) wrapped by the master key; voicemail and faxes too; decrypt only while streaming to an authorized user; plaintext never written to persistent disk | 2 (storage layer and voicemail), 4 (recordings, faxes) |
| S11 | Safe temp location | Every Q-PBX service has `PrivateTmp`; uploads would still use the app's (private) `/tmp` on disk | Uploads and conversions in a per-service tmpfs (`/run/qpbx/tmp`, 0700); FreeSWITCH records into its own tmpfs, then the app encrypts and deletes the plaintext; document converters get a scratch tmpfs per job | 1b (uploads), 4 (media) |
| S12 | systemd and AppArmor, root as little as possible | No Q-PBX service runs as root; ours score 2.2 to 4.2 in `systemd-analyze security`; AppArmor profiles in complain mode; **Debian's Kamailio (9.2) and PostgreSQL (9.6) units are unhardened**; acme.sh runs as root | Hardening drop-ins for Kamailio and PostgreSQL; acme.sh as its own user (reload through a narrow systemd unit); AppArmor in enforce mode (phase 4, as the spec says); a CI check that fails on new root services | 1b (enforce: 4) |

Answered 2026-11-27: 5060 stays open next to TLS 5061 (the default); AWS KMS first; built-in
proof of work as the default challenge; full-disk encryption later.

## Planned features from the phase 1 review

| Feature | Phase | Why there |
| --- | --- | --- |
| Tenant portal page for office IPs (tenant firewall entries; API already exists) | 2 | Phase 2 brings the tenant portal's telephony pages and Kamailio's per-tenant use of these IPs |
| Login rate limits and lockout (S5) | 1b | Security plan |
| Trim FreeSWITCH image dependencies (cairo, X11 came in with the recording codecs' build packages) | 2 | With the FreeSWITCH config work |
| Several addresses per trunk with OPTIONS health checks and failover between them | 2 | Part of trunks (Kamailio dispatcher) |
| Failover between carriers for outbound calls, with caller ID rules per trunk | 2 | Part of outbound routes |
| Backup (alias) numbers for incoming calls, and per-DID guidance on carrier-side forwarding | 2 | Part of DIDs |
| Visual drag-and-drop call-flow editor for IVRs, time conditions and ring groups | 4 | Approved for 1.0; needs those objects |

**Spend caps (approved 2026-11-27):** phase 2 uses minute caps per destination
class (local, mobile, international, premium) per hour, day and month, which need no prices;
plus a platform-managed list of high-cost prefixes (satellite, premium-rate, known fraud
ranges) that count as "premium", blocked unless a plan allows them; plus the velocity alerts.
Money-based caps (with a rate table per prefix) only later, if operators ask.

## Blockers / open questions for phase 1

None. Answers are recorded in `docs/DECISIONS.md` (2026-11-27).

## Open questions for later phases

- Added 2026-12-01 at the user's request: 4-20 Debian 13 (the later tasks moved by one); 4-22
  installer and 4-23 upgrades with automatic rollback and optional automatic updates (the later
  tasks moved by two more).
- Enterprise identity (decided 2026-12-02, after 1.0): single sign-on (OpenID Connect, per tenant)
  and SCIM provisioning; phase 13 in the spec.
- AI integrations (decided 2026-12-01, after 1.0): an MCP server over the API, then transcription,
  then live audio; phase 12 in the spec.

- Push relay (meow-ui): a `notification` request (`lib/qpbx/notify/README.md`, "Push gateway
  protocol") and the app showing it, before notification pushes are switched on. Wake-ups need
  no relay change (each tenant's own token, as on FreePBX; decided 2026-12-01).

- ~~Voice prompts: the licence of FreeSWITCH's "Callie" set~~ Answered: replaced by our own (D-8).

- ~~Phase 2, spend caps~~ Answered: minute caps per destination class plus a high-cost
  prefix list (see "Planned features").

## Known bugs

Tracked as GitHub issues with the `bug` label; none open (2026-12-09).

## Done-when results (phase 3)

Run on 2026-11-28 against the lab VM (`lab/done-when/phase3.py 192.168.10.25 192.168.10.84`,
the HTTPS receiver and SMTP catcher on the backup VM), 13 minutes in all; every phase 3
check passed: api 47/47, webhooks 10/10, usage 5/5, outbound 16/16, alerts 14/14, explorer
7/7, events 14/14, stream 9/9, click 12/12, sources 6/6, SIPp 14/14 (its webhook checks run
in CI only).

| Condition | Result | Proof |
| --- | --- | --- |
| Every resource so far is manageable through the API | Met | `phase3-api.py` 47/47 (every resource kind through nginx, a device added through the API registering over SIP); the parity test maps every portal action to an API route |
| `call.*` webhooks arrive signed within 1 second | Met | `phase3-webhooks.py` 10/10 for real calls: signatures valid, in order; **24 to 56 ms** from event to receiver over 6 deliveries |
| A tenant crossing 80% of its minutes gets the email and the alert webhook with minutes remaining | Met | `phase3-usage.py` 5/5: a real 52-second call on a 1-minute plan; the email "[Info] 80% of outbound minutes used" to the tenant admin ("0.1 minutes are left until 2026-11-30"), the signed alert webhook 0.1 s after the call ended, the signed `usage.threshold_reached` webhook |
| A webhook aimed at an internal address is refused | Met | `phase3-outbound.py` 16/16 (inside names, addresses, IPv4-mapped and redirects refused), `phase3-alerts.py` (an alert webhook at 127.0.0.1 refused) |

## Done-when results (phase 2)

Real audio, checked by hand (2026-11-27): Meow on a desktop registered to the demo tenant
(`demo.pbx.lab.test`, device `101-meow`) and called `*43`; the echo came back clearly.

Run on 2026-11-27 against the lab VM (`lab/done-when/phase2.py 192.168.10.25 192.168.10.236`
with the Meow client's live test), 15 minutes in all; CI runs the SIPp suite on every push.

| Condition | Result | Proof |
| --- | --- | --- |
| Two tenants with the same extension numbers call internally and externally with no crossover | Met | `phase2-tenants.py` 14/14 (each tenant's 102 rings only for its own 101 and its own number; outbound calls carry each tenant's own number), SIPp 11/11 |
| Changes apply without a reload | Met | `phase2-tenants.py`: a new forwarding and a new extension with a device work on the very next call and registration; Kamailio's and FreeSWITCH's start times unchanged |
| A simulated fraud burst is blocked automatically | Met | `phase2-admission.py` 21/21 (the 4th international call in 10 minutes blocked, one alert, local and emergency still work, lifting restores) |
| Busy lamps and voicemail lights work | Met | `phase2-calls.py` 29/29 (BLF ringing, on a call, idle), `phase2-voicemail.py` 19/19 (light on with a message, off after delete), Meow live test 94/94 |
| The restore succeeds within a measured time | Met | `phase2-restore.py` 8/8: **3.0 minutes** for `restore.yml` onto a fresh VM (2.5 in the first run), data up to the last archived change, voicemail decrypted byte for byte, phones register with their old passwords |

The rest of phase 2 in the same run: config 15/15, edge 23/23, protection 31/31, CDRs 16/16.

## Lab results (phase 1b)

Run on 2026-11-27 on the lab VM (`lab/done-when/phase1b.mjs`, idle timeout set to 60 s for
the run, then back to 15 minutes; phase 1 checks rerun afterwards: 8/8 pass).

| Check | Result |
| --- | --- |
| Setup page carries a proof-of-work challenge for a non-allowlisted client | PASS |
| The real browser solves it; account set up with 2FA | PASS |
| Second login with proof of work and 2FA | PASS |
| "Sign out everywhere else" sends the other browser's open page to login at once | PASS |
| CLI revocation ends an open page within 40 s | PASS |
| Idle warning shown; the idle session ends and its page goes to login | PASS |
| No Content-Security-Policy violations in the browser | PASS |
| 5 failed logins from one IP block it (HTTP 429); a missing proof of work counts as a failure | PASS |
| App database role cannot update or delete audit entries or change the schema | PASS |
| Only base system daemons run as root | PASS |
| No AppArmor complaints during the run | PASS |
| Every Q-PBX-related unit rates "OK" in `systemd-analyze security` | PASS |
| Secrets file is root-only (600) | PASS |

Not covered: real AWS KMS (tested against `local-kms`), the three outside CAPTCHA services
(tested against stubbed APIs; they need accounts), and IPv6.

## Done-when results (phase 1)

Run on 2026-11-27 against the local Debian 12 lab VM (libvirt, bridged to the host LAN), with
packages built from the repo, installed by `ansible/site.yml`, through a real headless Chrome
(`lab/done-when/phase1.mjs`). Certificate from a local Pebble test CA (wildcard mode).
Rerun after the phase 1 review changes (nginx in front, new FreeSWITCH modules): all pass.

| Check | Result |
| --- | --- |
| Platform admin (created with the CLI) sets a password and enrols 2FA in the portal | PASS |
| Platform admin creates a plan, then a tenant with that plan and its first tenant admin | PASS |
| Tenant admin opens the setup link, sets a password, enrols 2FA | PASS |
| Tenant admin logs in with password + TOTP in Arabic (`lang=ar`, `dir=rtl`, Arabic text) | PASS |
| Tenant admin logs in with password + TOTP in English | PASS |
| Allowlist entry added in the portal appears in nftables set `allow_ssh_v4`, applied by `qpbx-fwd` | PASS |
| The firewall form is empty again after the add (browser check) | PASS |
| Removing it in the portal removes it from nftables | PASS |

Also verified in the lab: playbook second run `changed=0`; `/health` `ok` with every component
checked; SIP OPTIONS answered `503` by Kamailio; recovery after reboot; certificates issued in
per_host and wildcard modes and hot-reloaded on renewal; setup emails accepted by an SMTP
server; no AppArmor complaints during the Done-when run.

Not covered by this run: IPv6 (the lab LAN has none), delivery of email to a real mailbox,
Let's Encrypt itself (Pebble stands in), and the spec's full lab hardware (phones, ATA,
carrier), which phase 1 does not need.

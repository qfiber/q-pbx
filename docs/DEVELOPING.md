# Developing Q-PBX

API-first, multi-tenant cloud PBX with first-class fax. FreeSWITCH (media, fax) and
Kamailio (SIP edge) are driven by an Elixir/Phoenix control plane with PostgreSQL.
Replaces FreePBX for qFiber's Cloud PBX. License: AGPL-3.0. Repo: `qfiber/q-pbx`.

The full product spec is `docs/SPEC.md`. It is the source of truth. If something is unclear,
missing or looks wrong, stop and ask. Do not guess and do not change the architecture.

## Rules

- Before starting a task, read this file, `docs/STATUS.md` and the `README.md` of the module
  you will touch. Open work is tracked in GitHub issues, milestones and the project board;
  `docs/STATUS.md` holds the current state and the history. A commit that finishes an issue
  says `Fixes #<n>`.
- A task is done when `docs/STATUS.md`, any affected module `README.md`, and
  `docs/DECISIONS.md` (if a decision was made) are updated in the same commit as the code.
- A change to what people see or do also changes its page in `docs/guide/` (q-pbx.org/docs; the menu is its `README.md`).
- Never leave a stale statement: if code contradicts a doc, fix the doc in the same change.
- A user-visible change adds a line under Unreleased in `CHANGELOG.md`. A release renames that
  section to its tag (`## [v0.1.0-pre.85] - <date>`) before tagging: the section becomes the
  release's notes on GitHub and q-pbx.org, and a tag without one is not released.
- Work one module at a time through its public API; never reach into another module's internals.
- Every new feature lands with tests and its events documented.
- Tenant-facing code passes the request's `QPBX.Core.Scope` to Core; Core runs tenant scopes
  under row-level security (`Scope.run/2`) and still filters by tenant explicitly.

CI flags a public API change to a module that arrives without a change to that module's
`README.md`.

## Architecture summary

- All SIP enters through Kamailio (service IP, 5060 UDP/TCP, 5061 TLS). Kamailio finds the
  tenant (domain or trunk IP), checks bans and rate limits, authenticates phones against
  credential hashes in Postgres (read-only view), and forwards to the active FreeSWITCH.
- FreeSWITCH listens for SIP on 127.0.0.1 only, keeps no tenant config, and asks Elixir via
  `mod_xml_curl` for dialplan and configuration. Elixir answers from an ETS cache.
- Every call is parked and driven by an Elixir call process over the event socket. Features
  are written once, in Elixir. The only XML dialplan is the static fallback for when Elixir is down.
- Elixir stores state in Postgres and files through the `Storage` behaviour (local disk, or S3;
  S3 when a cell has more than one app server).
- Events go on one internal bus (Phoenix.PubSub) and feed webhooks, notifications, flows and the portal.
- Fault isolation: separate systemd services; one supervisor per module; one process per
  call/flow run/fax job; Oban queues per module (`calls`, `fax`, `reach`, `webhooks`, `notify`, `crm`,
  `provisioning`); timeouts and circuit breakers on every outside call; document converters
  run as separate OS processes with limits.
- Multi-tenancy: every non-platform row has `tenant_id`; UUID primary keys; isolation at
  Kamailio, FreeSWITCH contexts and Postgres (tenant-scoped queries plus RLS as safety net).
- Deployment: Debian 13, native install with Ansible and systemd. No Docker in production
  (Docker only in CI and a later demo). Single server first, active/standby later with no
  phone, trunk or customer config changes.

## Module map

One Mix project. One top-level area per folder under `lib/qpbx/`, public API module
`QPBX.<Area>`, boundaries enforced by the `boundary` library. A module is used only through
its public API module or its events. No module touches another module's tables or internals.

| Spec label | Folder | Public API | Owns |
| --- | --- | --- | --- |
| `qpbx_core` | `lib/qpbx/core/` | `QPBX.Core` | Tenants, users, plans, limits, extensions, routing objects, Ecto schemas |
| `qpbx_events` | `lib/qpbx/events/` | `QPBX.Events` | Event bus: typed, versioned event structs on Phoenix.PubSub |
| `qpbx_telephony` | `lib/qpbx/telephony/` | `QPBX.Telephony` | `mod_xml_curl` handler, event socket, call processes, call admission |
| `qpbx_edge` | `lib/qpbx/edge/` | `QPBX.Edge` | Kamailio integration: domains, credentials, bans, push wake-up, NAT state (started in phase 2) |
| `qpbx_fax` | `lib/qpbx/fax/` | `QPBX.Fax` | Faxes received and sent, their jobs, document conversion (fax boxes are Core routing objects) |
| `qpbx_reach` | `lib/qpbx/reach/` | `QPBX.Reach` | Calls placed for a company through the API, answered by its menu, and their results (Telephony places them) |
| `qpbx_billing` | `lib/qpbx/billing/` | `QPBX.Billing` | Plan prices, discounts and what each customer owes a month (`docs/BILLING.md`) |
| `qpbx_directory` | `lib/qpbx/directory/` | `QPBX.Directory` | The directory's cells, their invitations and certificates; a cell's membership and heartbeat (`docs/DIRECTORY.md`) |
| `qpbx_moves` | `lib/qpbx/moves/` | `QPBX.Moves` | A company moved from one cell to another: what came of it so far; it copies every area's tables (`docs/MOVES.md`) |
| `qpbx_storage` | `lib/qpbx/storage/` | `QPBX.Storage` | `Storage` behaviour, local and S3 backends |
| `qpbx_notify` | `lib/qpbx/notify/` | `QPBX.Notify` | Alerts, notifications, preferences, email, push |
| `qpbx_integrations` | `lib/qpbx/integrations/` | `QPBX.Integrations` | Webhooks, flows, CRM adapters |
| `qpbx_provisioning` | `lib/qpbx/provisioning/` | `QPBX.Provisioning` | Device templates, HTTPS provisioning |
| `qpbx_firewall` | `lib/qpbx/firewall/` | `QPBX.Firewall` | Allow/block lists, nftables and Kamailio sync |
| `qpbx_migration` | `lib/qpbx/migration/` | `QPBX.Migration` | Importing a tenant from another PBX (FreePBX 15-17 and 3CX 20 backups, FusionPBX exports) through Core's and Telephony's public functions |
| `qpbx_web` | `lib/qpbx/web/` | `QPBX.Web` | Phoenix: LiveView portal, REST API, health endpoint |

The firewall helper `qpbx-fwd` is a separate Go program in `fwd/` (see `fwd/README.md`).

Each module folder has its own `README.md`: purpose, public API, events emitted and consumed, gotchas.

## Commands

Toolchain: see `.tool-versions` (Elixir 1.18.4 / OTP 28). Dev Postgres 17:
`podman run -d --name qpbx-pg -e POSTGRES_PASSWORD=postgres -p 5432:5432 docker.io/library/postgres:17`,
then `podman exec qpbx-pg psql -U postgres -c "create role qpbx login password 'qpbx' createdb"`
(the app's DB user must not be a superuser, or row-level security is bypassed). Production
uses two roles (`qpbx_owner` for migrations, `qpbx` for the app); development uses one.

| Command | Does |
| --- | --- |
| `mix setup` | Deps, database, assets |
| `mix phx.server` | Run the app on localhost:4000 |
| `scripts/test.sh` | Test suite in 4 partitions side by side, each with its own database (about 40 s; `mix precommit` uses it); `mix test` runs it in one (about 75 s), and for one file |
| `mix precommit` | Compile with warnings as errors, format, Credo strict, Sobelow, tests |
| `mix run -e 'QPBX.Release.create_platform_admin("you@example.com", "You")'` | Dev: first platform admin; prints its setup link (prod: `bin/qpbx eval '...'`) |
| `qpbx eval 'QPBX.Release.setup_link("you@example.com")'` / `reset_two_factor("you@example.com")` / `unblock_sign_in("203.0.113.4")` (on a server) | Locked out: a new setup link (password), two-factor removed (set up again at the next sign-in), an address's sign-in block lifted (`docs/INSTALL.md`, Locked out) |
| `mix dialyzer` | Dialyzer (PLT cached in `priv/plts/`); CI runs it with `MIX_ENV=test`, which also checks `test/support` |
| `qpbx rpc 'QPBX.Release.media_servers()'` / `qpbx rpc 'QPBX.Release.media_drain("<host>", true)'` (on an app server) | A cell's media servers (drained, connected); drain one before maintenance (its calls go on, new ones go elsewhere), `false` to put it back; also on Platform > Server health |
| `qpbx rpc 'QPBX.Release.directory_invite("<name>", "https://<cell>")'` / `directory_cells()` / `directory_remove("<name>")` / `directory_release("<name>")` (on the directory), `directory_join("https://<directory>")` / `directory_status()` / `directory_leave()` (on a cell) | The directory of several cells (`lib/qpbx/directory/README.md`): a cell invited (prints its one-time token), listed, removed (its names stay taken, and are its own again once invited with `:same_cell` as third argument and joined, or an existing installation as the first cell of a new directory with `:first_cell`, which hands up its plans, settings and resellers), the names of a removed one freed; the cell joining (asks for the token, or reads it from standard input; a first cell shows what goes up and asks for a yes, `:yes` as second argument in a script), how its heartbeats go and why it refuses the directory's settings, and the cell leaving, also when the directory is lost or removed it (what was copied is its own again, no name is freed). |
| `bin/qpbx rpc 'QPBX.Release.freepbx_import("slug", "/path/backup.tar.gz")'` (on a server; `threecx_import` with a 3CX 20 `.zip`) | Dry run of a FreePBX or 3CX backup into a tenant; add `, true` to import (also on the tenant's platform page) |
| `scripts/check_boundary_enforced.sh` | Proves a cross-boundary reference fails the build |
| `cd fwd && go test ./...` | `qpbx-fwd` unit tests |
| `fwd/integration_test.sh` | `qpbx-fwd` against real nftables in a Debian 13 container |
| `packaging/app/build-in-container.sh` | App, `qpbx-fwd` and `qpbx-sounds` (voice prompts in English, Arabic and Hebrew) `.deb` packages into `out/` (Debian 13 image; downloads and compiled dependencies kept in the podman volume `qpbx-build-cache`, about 35 s warm; `QPBX_BUILD_CACHE=0` builds from nothing) |
| `packaging/release/changelog.sh <tag>` | The tag's section of `CHANGELOG.md` (the release's notes); fails when there is none |
| `packaging/release/build-bundle.sh <version> [gpg key]` | The release bundle from `out/` (packages, playbook, collections), signed, and `install.sh` with the release key, into `out/release/` |
| `sudo bash install.sh [--answers FILE] [--yes] [--bundle FILE --key FILE] [--source URL] [--restore [--time T]]` (on a server) | Installs Q-PBX on a fresh Debian 13 server from a release; run again to repair; `--restore` rebuilds a server from its backups instead |
| `sudo qpbx upgrade [--version TAG] [--drain MIN]` / `qpbx rollback` / `qpbx status` / `qpbx restore [--time T]` (on a server set up by the installer) | Upgrade with guards, a snapshot, health checks and automatic rollback; back by hand; version and newest release; the data back from the backups (latest or a point in time) |
| `sudo qpbx cluster invite ADDRESS --roles full\|witness\|…` / `qpbx cluster status` / `qpbx cluster apply` / `qpbx cluster remove NAME [--lost]` (on a server set up by the installer) | More servers in the installation: prints the `install.sh --join` command for the new one; takes one out (`docs/CLUSTER.md`, Installer) |
| `lab/done-when/cluster.py <first-ip> <second-ip> <witness-ip>` | #8 lab check: a single server grows into a three-machine cell with the installer alone (what each needs first is at its top; about 6 minutes) |
| `lab/done-when/cluster-remove.py <first-ip> <second-ip> <witness-ip> <second-vm> <witness-vm>` | #8 lab check, on the cell the one above leaves: the second server leaves during two calls and a fresh one takes its place, a witness lost for good is replaced (needs a VM snapshot `fresh` of both; about 13 minutes) |
| `lab/done-when/cluster-faults.py <first-ip> <second-ip> <witness-ip>` | #8 lab check: a cell when things go wrong (S3 keys refused, a first installation stopped halfway and run again, a link among the certificates, a certificate missed by a server that was off, which accounts reach etcd and Patroni, a removal stopped halfway); same machines as `cluster.py` (about 15 minutes) |
| `lab/done-when/cluster-restore.py <first-ip> <second-ip> <witness-ip> <spare-ip> <first-vm> <second-vm> <witness-vm>` | #8 lab check: a cell with backups to S3 is lost whole and rebuilt from them on a fourth machine, then grows into a cell again (what it needs first is at its top; about 12 minutes) |
| `lab/done-when/cluster-key-service.py <first-ip> <second-ip> <witness-ip> <first-vm> <second-vm> <witness-vm>` | #8 lab check: a cell whose master key is in AWS KMS: installed as a single server, grown, its second server lost and replaced, the whole cell lost and rebuilt from its backups; the plain key on no server (the login of an IAM user in `~/.local/share/qpbx-lab/aws-kms.env`, or `KEY_ENV=openbao.env` after `lab/tools/openbao.sh <backup-ip>`; about 35 minutes) |
| `sudo qpbx certificate FULLCHAIN KEY` (on a server in `external` certificate mode) | Checks a certificate got outside Q-PBX and puts it in use; run after every renewal (`docs/INSTALL.md`) |
| `scripts/test/certificate_test.py` | Tests for `qpbx certificate` |
| `scripts/test/cluster_test.py` | Tests for `qpbx cluster`'s rules and inventory |
| `packaging/freeswitch/build-in-container.sh` | FreeSWITCH `.deb` into `out/` (Debian 13, FreeSWITCH 1.11, about 10 minutes) |
| `lab/create-vm.sh` | Local Debian 13 lab VM (libvirt, bridged to `br0`; `QPBX_LAB_NET=network=default` for NAT) |
| `cd ansible && ansible-playbook site.yml` | Install or update the server in the inventory (lab by default) |
| `cd ansible && ansible-playbook site.yml --tags app` | Update only the app (its package and settings); also `kamailio`, `freeswitch` |
| `lab/acme/pebble.sh <vm-ip>` | Local test ACME server (Pebble) with DNS, to test the certificate modes |
| `node lab/done-when/phase1b.mjs <vm-ip>` | Phase 1b security checks in the lab (needs `qpbx_session_idle_timeout=60`) |
| `node lab/done-when/phase2-config.mjs <vm-ip>` | 2-2 lab check: telephony pages end to end, device registration |
| `lab/done-when/phase2-admission.py <vm-ip>` | 2-6 lab check: call admission and fraud protection with real calls |
| `ci/calls/test.sh` | Call tests: a fresh Debian 13 systemd container (podman), the playbook into it (`ansible/inventories/ci`), a second container as the fax peer (`fax-peer.yml`) on the same container network, then the whole SIPp suite, fax both ways included; needs the packages in `out/` (about 15 minutes) |
| `ci/upgrade/test.sh <tag\|latest>` | The upgrade test: that published release installed by its own installer into a fresh container and filled by its own call suite, then `qpbx upgrade` to this commit, `qpbx rollback` and the upgrade again; no table loses a row, a phone keeps its password (needs the packages in `out/`; about 20 minutes, `KEEP=1` keeps the container) |
| `python3 scripts/test/upgrade_phones_test.py` | Tests for the phones `qpbx upgrade` waits for |
| `ci/roles/test.sh` | Install by role: the playbook into a fresh container once each as a `media`, `data`, `witness` and `directory` server (or those named as arguments), checking each runs only its own services; on the directory also cells joining through nginx and heartbeats with and without their certificate, and requests passed to the cell (key, WebSocket, upload, provisioning) with the client's address and without the visitor's cookie (needs the packages in `out/`; about 4 minutes for the directory) |
| `ci/cell/test.py` | A cell in four containers (`ansible/inventories/cell`): app, a data server per site (site B's also an edge, a media and a second app server), the witness; a call between phones on the two edges (SIPp on the witness), a ban shared by DMQ, a firewall block reaching the servers without the app; two media servers (`media.py`); two app servers with one leader and files in S3 (Garage on the backup container), the leader stopped (`apps.py`); failover of PostgreSQL and Valkey, a cut-off primary stepping down and backups to an SFTP target (fifth container) before and after a failover, restored (about 15 minutes; `KEEP=1` keeps them; output in `ci/cell/work/`) |
| `ci/cell/directory.py` | A directory with a standby and one cell in five containers: a directory alone that a cell joined grows into two servers and a witness (no cell joins again), after wrong inventories were refused and a run was stopped halfway; the standby stopped, the primary stopped hard, back, cut off from the votes, its app stopped, then witness, standby and first server each lost and replaced, while the sign-in page, a key's request, the heartbeat, new names and shares of calls are asked for all the time; prints how long each was away and that no answered change is lost (about 40 minutes; `MEMORY=1g` per container, `KEEP=1` keeps them; not beside `ci/cell/test.py`, whose network and ports it uses) |
| `cd ansible && ansible-playbook fax-peer.yml` | Lab only: the fax peer, a second FreeSWITCH on the backup VM that sends and receives test faxes (group `qpbx_fax_peer`) |
| `ci/calls/run.py debian@<vm-ip> -i <key>` | The SIPp suite alone against any installed server (needs `sip-tester` there); `--only hints,trace` runs those sections (and what they need); `QPBX_CALLS_FAX_PEER=debian@<backup-ip>` adds the fax section. Its SIPp phones register and exit, so nothing answers Kamailio's keep-alive pings: against a server that drops silent phones (the lab), deploy Kamailio with `-e qpbx_kamailio_keepalive_timeout=0` first and again without after (CI's inventory sets 0) |
| `QPBX_LAB_NAME=qpbx-backup lab/create-vm.sh` | The lab's backup target (a second VM; group `qpbx_backup` in the lab inventory) |
| `cd ansible && ansible-playbook restore.yml -e qpbx_restore_confirm=yes` | Rebuild the inventory's server from its backups (a fresh machine; `-e qpbx_restore_target_time=...` for a point in time) |
| `lab/done-when/phase2.py <vm-ip> <host-ip>` | Phase 2 done-when: every phase 2 lab check, then the spec's five conditions (add `MEOW_TEST=… MEOW_HOME=…` for the Meow client) |
| `lab/done-when/phase3-api.py <vm-ip>` | 3-1 and 3-2 lab check: the `/v1` API through nginx (keys, scopes, isolation, idempotency, pages, rate limit, OpenAPI, explorer; every resource kind, a device added through the API registering over SIP) |
| `lab/done-when/phase3-events.py <vm-ip>` | 3-3 lab check: call and registration events for real SIP traffic (`--skip-expiry` saves the two-minute wait) |
| `lab/done-when/phase3-outbound.py <vm-ip> <receiver-ip>` | 3-4 lab check: the outbound client from the server (real DNS and certificates; inside names, addresses and redirects refused); the HTTPS receiver (`lab/tools/http_receiver.py`, certificate from `lab/tools/lab-ca.sh`) runs on the backup VM |
| `lab/done-when/phase3-webhooks.py <vm-ip> <receiver-ip>` | 3-5 lab check: webhooks for real calls and registrations to the HTTPS receiver on the backup VM (signatures, order, delivery time, retries) |
| `node lab/done-when/phase3-stream.mjs <vm-ip>` | 3-6 lab check: the live event stream through nginx (two tenants, a real call, a type filter, revocation) |
| `lab/done-when/phase3-click.py <vm-ip>` | 3-7 lab check: click-to-call, transfer and hang up through the API with real phones; an outside number; admission refusing a forbidden class |
| `lab/done-when/phase3-alerts.py <vm-ip> <receiver-ip>` | 3-8 lab check: alerts end to end (real email to the catcher `lab/tools/smtp_sink.py` and a bounce, signed alert webhooks generic and Alertmanager, acknowledge from the email link, resolved) |
| `lab/done-when/phase3.py <vm-ip> <receiver-ip>` | Phase 3 done-when: every phase 3 lab check, then the spec's four conditions (about 20 minutes) |
| `lab/done-when/phase3-usage.py <vm-ip> <receiver-ip>` | 3-12 lab check: a real call crosses 80% of a tenant's minutes; the email, the alert webhook and the usage webhook, with the minutes left |
| `lab/done-when/phase3-sources.py <vm-ip>` | 3-9 lab check: alert sources with real failures (a trunk's carrier stops answering, FreeSWITCH stopped, a usage threshold crossed by real calls, a phone banned for wrong passwords), each raised and resolved |
| `node lab/done-when/phase3-explorer.mjs <vm-ip>` | 3-1 lab check: the API explorer in Chrome (sends requests with a typed key, uploads a greeting from a file, no CSP violations) |
| `lab/done-when/phase2-tenants.py <vm-ip>` | Two tenants with the same numbers, no crossover in or out; changes apply without restarting Kamailio or FreeSWITCH |
| `lab/done-when/phase2-restore.py <vm-ip>` | 2-10 lab check: timed restore of the lab server onto a fresh VM |
| `sudo qpbx-backup db\|files` (on a server) | One backup now (the timers run them nightly) |
| `lab/done-when/phase2-cdrs.py <vm-ip>` | 2-8 lab check: call records of real calls, including one made while the app is stopped |
| `lab/done-when/phase2-voicemail.py <vm-ip>` | 2-7 lab check: voicemail with real calls (message, encryption, email, lights, *97) |
| `lab/done-when/phase2-calls.py <vm-ip>` | 2-5 lab check: real calls (extensions, features, outbound, failover, inbound, fallback) |
| `lab/done-when/phase2-protect.py <vm-ip>` | 2-4 lab check: floods, scanners, failed logins, rate limits, office IPs |
| `lab/done-when/phase2-edge.py <vm-ip> <host-ip>` | 2-3 lab check: Kamailio edge with simulated carriers on this host |
| `systemd-inhibit --what=sleep python3 lab/done-when/phase4.py <vm-ip> <backup-ip>` | Phase 4 done-when: the full call path, 20 faxes each way, the flow editor and the whole call suite (about 55 minutes; the inhibit keeps the workstation awake) |
| `lab/done-when/phase4-path.py <vm-ip> <backup-ip>` / `phase4-fax.py <vm-ip> <backup-ip> [count]` | Phase 4 conditions 1 and 2 alone (`KEEP=1` leaves the path's tenant; `IN_ONLY=1` faxes in only) |
| `lab/done-when/freepbx-import.py <vm-ip> [backup.tar.gz]` | #75 and #77 lab check: a FreePBX 16 or 17 lab backup (default: the newest in `~/.local/share/qpbx-lab/mig/`) imported into a throwaway company: only what has no equivalent left out, the routes' patterns as dial rules (a number no route took blocked), phones registering with their FreePBX passwords (16's chan_sip one too), a queue call, the conference with the reported PIN, a page skipping the phone in do not disturb, the main number through day/night by day and after its code |
| `sudo bash fusionpbx-export.sh <domain>` (on a FusionPBX server; the script is `priv/migration/fusionpbx-export.sh`), then `bin/qpbx rpc 'QPBX.Release.fusionpbx_import("slug", "/path/export.tar.gz")'` (on a Q-PBX server) | One FusionPBX domain exported (read-only) and its dry run into a company; add `, true` to import (or use the company's import page; `docs/MIGRATION.md`) |
| `node lab/done-when/fusionpbx-portal.mjs <vm-ip>` | #80 lab check: both lab FusionPBX domains' exports (`~/.local/share/qpbx-lab/mig/fusionpbx-{dental,law}-export.tar.gz`) imported into two throwaway companies on the platform's import page in Chrome: dry run, import, nothing skipped that Q-PBX has, what each company then holds |
| `lab/done-when/fusionpbx-import.py <vm-ip> [export.tar.gz]` | #78 to #80 lab check: the lab FusionPBX's sample domain exported by our script (default `~/.local/share/qpbx-lab/mig/fusionpbx-dental-export.tar.gz`) imported into a throwaway company: what is carried over, what is left for later named, phones registering with their FusionPBX passwords (MACs, models and busy-lamp keys kept), a number ringing its extension, do not disturb kept, the main number's path as in FusionPBX (call flow, time condition open or closed by the clock, menu, ring group, voicemail) |
| `lab/done-when/threecx-import.py <vm-ip>` | #91 lab check: the sample 3CX 20 backup posted to the API into a throwaway company: only the trunk skipped, phones registering with their 3CX passwords, a number ringing its ring group, the menu's number following its hours (menu and queue, or voicemail) |
| `QPBX_LAB_DEBIAN=12 QPBX_LAB_NAME=qpbx-freepbx lab/create-vm.sh`, then FreePBX's own install script (FreePBX 16: `QPBX_LAB_DEBIAN=11` and `lab/tools/freepbx16-install.sh` on the VM as root); `lab/tools/freepbx_sample.py <vm-ip>` | #74 lab only: a FreePBX 17 test server and its made-up sample company, made through FreePBX's own pages (extensions, voicemail, follow-me, ring groups of each strategy, IVRs, time groups with holidays, time conditions, day/night, a queue, a conference, paging, blocked numbers, contacts, a trunk and routes, numbers by caller ID); ends with a backup by FreePBX's Backup module in `~/.local/share/qpbx-lab/mig/` |
| `QPBX_LAB_DEBIAN=12 QPBX_LAB_NAME=qpbx-fusion lab/create-vm.sh`, then FusionPBX's own install script; `lab/tools/fusionpbx_sample.py <vm-ip>` | #74 lab only: a FusionPBX test server with two made-up companies (domains), made through FusionPBX's own pages (extensions, voicemail, phones with MACs and busy-lamp keys, forwarding and follow-me, recordings, hold music, ring groups of each strategy, IVRs, a time condition with holidays, day/night, a call center queue, a conference room, paging, numbers with a caller ID condition, call block, contacts, a gateway and route); ends with its database dump and files in `~/.local/share/qpbx-lab/mig/` |
| `systemd-inhibit --what=sleep lab/tools/migration_lab.py freepbx17\|freepbx16\|fusionpbx [--fresh] [--name VM]` | #74 lab only: rebuilds a migration test server (the VM, the PBX by its official install script, the sample company), its backup or exports in `~/.local/share/qpbx-lab/mig/`, and its fixtures trimmed into `test/fixtures/migration/` (`lab/tools/migration_fixtures.py <source> <fixture>` alone trims one; the only way for 3CX's) |
| `lab/tools/static-ip.sh <current-ip> <fixed-ip>` | Pins a lab VM to a fixed address (the LAN's DHCP moves them); `lab/create-vm.sh` takes `QPBX_LAB_VCPUS` and `QPBX_LAB_MEMORY` |
| `lab/tools/vm-template.sh make` / `clone NAME` / `drop NAME` | Lab only: a template VM with Q-PBX installed by the installer at a fixed address; a clone is a healthy installed server in about 16 seconds (one at a time) |
| `lab/tools/s3-store.sh <backup-ip>` | Lab only: an S3-compatible store (Garage under podman, HTTPS by nginx with the lab CA) on the backup VM, a bucket and a key; settings in `~/.local/share/qpbx-lab/s3.env` |
| `systemd-inhibit --what=sleep lab/done-when/phase4-s3-restore.py <backup-ip> out/release <public.asc>` | 4-28 lab check: a fresh server installed with S3 backups, destroyed; another rebuilt by `install.sh --restore`, its data, phone and calls checked; then `qpbx restore --time` in place (needs a bundle signed with a lab key) |
| `lab/done-when/phase4-recordings.py <vm-ip>` | 4-27 lab check: recording search (days, number, extension, direction) through the API, retention set within the plan's most, the daily prune removing old recordings and their files; recordings kept at least some days (#98): refused by hand, not removed by a full storage, the alert |
| `lab/done-when/phase4-csv.py <vm-ip>` | 4-26 lab check: 100 extensions from one CSV through the API (dry run, import, a second run), every phone registering with its imported password; numbers imported by the platform and repointed by the tenant |
| `node lab/done-when/phase4-flow.mjs <vm-ip>` | 4-8 lab check: the call-flow editor in Chrome (the tree, drag and drop, click to place, clearing a branch, Arabic, no CSP violations; screenshots into `~/.local/share/qpbx-lab/work/flow`) |
| `lab/tools/ipv6-net.sh up\|down <vm-name> <vm-ip>` | Lab only: a private IPv6 network between this machine and a lab VM (`fd51:7b0::<last part of its IPv4>`, a default IPv6 route through this machine); rerun the playbook after `up` so the server takes it as its service IPv6 |
| `lab/done-when/phaseD-ipv6.py <vm-ip> <vm-ipv6>` | D-4 lab check: the portal over IPv6, phones over IPv6 on UDP, TCP and TLS (registered, called on their own connection, calling out), dialled through FreeSWITCH's IPv6 profile (also after an app restart), calls IPv4 to IPv6 and back with audio seen on the wire, an IPv6 carrier both ways and an IPv6 registration trunk (needs `sip-tester` and `tcpdump` on the server) |
| `lab/tools/sips_call.py <ip> <user> <domain> <password> [--srtp]` | Lab only: a phone over TLS with `sips:` URIs (as Grandstream phones): registers, calls `*43`, checks the ACK reached FreeSWITCH (the 200 OK comes once) and the hang-up; with `--srtp` also encrypted audio both ways through the echo test |
| `lab/tools/sip_tls_phone.py <ip> <user> <domain> <password> [seconds]` | Lab only: a phone over SIP TLS (IPv4 or IPv6) that registers and answers one call on its connection (SIPp's TLS client fails on Debian 13) |
| `lab/done-when/address-change.py <vm-ip>` | An office's internet address changes under its phones: the "address changed" alert at once, the silent phone dropped after the keep-alive timeout, calls to it ending at once, the alert resolved when it registers again (about 4 minutes) |
| `lab/done-when/behind-nat.py <vm-ip>` | #104, #128 lab check: the server behind NAT (network namespaces: a router forwarding ports, an outside phone and carrier, a phone on a private network, two carriers on a private line whose trunks have our address there): which address each is told, audio both ways, hang-ups, TLS, lamps, a trunk's registration, changes during a call, no private address outside (about two minutes; deploy with `-e qpbx_public_ipv4=203.0.113.1` first and without after, as its top says) |
| `lab/done-when/carrier-registration.py <vm-ip>` | #16, #106, #116 lab check: carriers Q-PBX registers with, simulated as strict as voip.ms (`lab/tools/strict_carrier.py`), over UDP, over TLS with SRTP, and with a login and a SIP domain of their own: the CSeq, From and P-Asserted-Identity of calls out, audio, hang-ups, a busy and a cancelled call, calls in (about a minute) |
| `lab/done-when/subscription-renewal.py <vm-ip> [<vm-ipv6>]` | Lab check: phones renew their voicemail light and busy lamp at the address the server gave them, on a new connection over UDP, TCP and TLS; another company's login refused (about a minute) |
| `lab/done-when/lost-connection.py <vm-ip>` | #56 lab check: phones on TLS whose connection closes or is cut without a word go offline, a quiet one stays and is called, and what a Kamailio restart leaves registered (about 5 minutes; restarts Kamailio) |
| `lab/done-when/large-tenant.py <vm-ip> [extensions]` | #25 lab check: a throwaway tenant with 20,000 extensions, two of its phones calling each other, the app's memory, cache and CDR importer before and after (about 6 minutes; the tenant is removed) |
| `lab/done-when/queue.py <vm-ip>` | #34 lab check: a call queue with real phones (the caller answered and waiting, the first agent rung and not answering, the next rung and answering, a caller hanging up while waiting, the overflow after the longest wait) |
| `lab/done-when/voice-prompts.py <vm-ip> [ar\|he]` | #12 lab check: what the callers of a company hear in Arabic or Hebrew on real calls (echo test, a mailbox's greeting and menu with a message's date, a blocked number, a queue, a conference room), each recording found in the call's audio; the server needs the `qpbx-sounds` package with that language (and `sox` and numpy here) |
| `lab/done-when/announcements.py <vm-ip>` | #48 lab check: a number to an announcement with real calls (the recording found in what the caller hears, a key not cutting it short, then the next extension; skippable with hang up after it; its recording removed) |
| `lab/done-when/country.py <vm-ip>` | #70 lab check: the platform put in another country for the check (and back): a company without its own number format dials that country's way, hears its ring tone while waiting, then another one chosen; a company in a second country has that country's special numbers once the platform sets them; no company without a number format |
| `lab/done-when/outside-prefix.py <vm-ip> [freepbx-backup.tar.gz]` | #87 lab check: a company with outside-line prefix 9 with real calls (9 and a mobile number reaching the carrier as the number, refused without 9, 100 and 9100 both to the emergency route, the record without 9, an extension starting with 9 refused); the lab FreePBX 17 backup changed to strip 9 on every route imports with the prefix set |
| `lab/done-when/dial-rules-limits.py <vm-ip> [freepbx-backup.tar.gz]` | #88 lab check: dial rules by time and PIN with real calls (abroad refused outside its time condition's hours and allowed within them; the right PIN letting a call reach the carrier and named in the audit log, a wrong one refused); the lab FreePBX 17 backup with a route given a PIN, a time group and prepended digits imports each |
| `lab/done-when/destination-classes.py <vm-ip>` | #70 lab check: a kind of number added by the platform, with real calls: refused until the plan ticks it, its minutes counted and capped, a plan with nothing ticked letting nothing out, not deletable while in use |
| `lab/done-when/voice-agents.py <vm-ip>` | #68 lab check: AI voice agents with real calls to a simulated one (`lab/tools/voice_agent.py`, TLS with the lab CA's certificates, SRTP): a number and a menu key, its login, audio both ways, transfers (an extension; an outside number and an attended one refused), refusing, redirecting, silent or down, a wrong certificate, an inside address, its password in no log; a carrier over TLS (about 2 minutes; restarts Kamailio) |
| `lab/done-when/phone-brands.py <vm-ip>` | #82 to #86 and #67 lab check: Yealink, Fanvil, Poly, Cisco, Snom and Unify provisioning through nginx in a throwaway company (an OpenStage 60's WPI exchange: its items asked for, its settings with the password once and keys, the end, a later exchange without the password; a Snom D717's settings: identity 1 over TLS with SRTP, keys with the pickup code, fetching `<MAC>.xml` with its password, the directory in Snom's tbook; a Cisco 8851's flat profile: line 1 over TLS with SRTP, keys, fetching itself with its password, the directory in Cisco's format; a Poly VVX 450's master file, its settings and directory; a Fanvil X4U's file in Fanvil's text format: account over TLS 1.2 with SRTP, keys, fetching; a T46U's file asked for with a Yealink User-Agent: account over TLS with SRTP, keys, fetching and the phonebook with its own password, time zone; the same name without one Alcatel's; a W70B base's accounts per handset; the phonebook in Yealink's format, 401 without the password; the accounts from the files registering over SIP) |
| `lab/done-when/phonebook.py <vm-ip>` | #50 lab check: the company phonebook with real calls (a carrier calling from a contact's number rings the phone with its name, another number without, one with a name that is not UTF-8 too; the call's record names the caller; a speed dial reaching the carrier as the contact's number; a desk phone's config pointing at its phonebook, 401 without its password, the contacts and extensions with it) |
| `lab/done-when/locations.py <vm-ip>` | #58 lab check: a phone registering from an office network is at that location, unregistered at the default, from another office's network at that one; each move audited |
| `lab/done-when/emergency-notice.py <vm-ip> <backup-ip>` | #59 lab check: an emergency call from a real phone; a listener on the caller's other call cut off, nobody able to listen to it (feature code, portal) nor to a colleague the caller adds, nor hang up or transfer these calls; none recorded until the platform turns it on; the alert by email (mail catcher), push (receiver as the gateway), the portal and an alert webhook, and `call.emergency` to an event webhook (both on the backup VM) |
| `lab/done-when/emergency-warnings.py <vm-ip>` | #60 lab check: a company in a country with no emergency route warned; its route's trunk switched off (warned, the health check's critical alert), switched on and not answering (down warning), then answering (no warning, the alert resolved) |
| `lab/done-when/emergency-location.py <vm-ip>` | #61 lab check: an emergency call through a trunk set to send the location: the test carrier gets a multipart INVITE with a PIDF-LO (address, point, call-back number; valid against `test/support/pidf_lo/` when `xmllint` is here) and the `Geolocation` headers; set to send none, plain SDP |
| `lab/done-when/number-addresses.py <vm-ip> <backup-ip>` | #62 lab check: each number's carrier address through the API (HTTPS through nginx): none, then a default and a location calling back from one number, each bringing `location.changed` naming the numbers it moved to the HTTPS receiver on the backup VM; the company's CSV |
| `lab/done-when/emergency.py <vm-ip> <backup-ip>` | #63, phase E done-when: emergency calls end to end with real calls: two companies in two countries (each carrier rung for its own country only, each company's number shown), locations by office network carried as a PIDF-LO, a carrier keeping addresses by number, the company told (webhook, alert), the call-back, a call with the app stopped, the warnings |
| `lab/done-when/log-export.py <vm-ip> <backup-ip>` | Lab check: the audit log and the server's own logs on an outside log server over TLS (`lab/tools/syslog_sink.py` on the backup VM): an unknown certificate refused, lines waiting while it is away and through an app restart, turning it off sent as the last line (about 3 minutes; restarts the app) |
| `lab/tools/keycloak.sh <backup-ip> [stop]`, then `node lab/done-when/sso.mjs <vm-ip> <backup-ip>` | #92 lab check: single sign-on with a real Keycloak on the backup VM, in Chrome (the settings page, roles by group, refusals, ES256, someone disabled at the provider), and SCIM (an account found, disabled: signed out at once; a person added) (about 1 minute) |
| `node lab/done-when/passkeys.mjs <vm-ip>` | #64 lab check: passkeys in Chrome with its virtual authenticators, through nginx (a company admin set up with a passkey instead of the app on the company's address, signing in with it on the portal's; a second added and the first removed on My account, the removed one refused, the other signing in; no CSP violations) |
| `node lab/done-when/directory-passes.mjs <directory-ip> <cell-a-ip> <cell-b-ip>` | #9 (G-5, G-6) lab check, on the same servers: a pass from the directory into a cell and its misuse, resellers copied and their password only in the chosen cell, people and cells removed, the directory's questions to its cells, phones calling throughout (about 15 minutes) |
| `node lab/done-when/directory-overview.mjs <directory-ip> <cell-a-ip> <cell-b-ip>` | #9 (G-6) lab check, on the same servers: the directory's pages over all cells for the platform and a reseller, in Chrome with real calls (also with a cell's nginx or app stopped), each row opening its page in its cell, a reseller's limits counted over both cells, nothing made on the directory, a cell in no directory; screenshots into `~/.local/share/qpbx-lab/work/overview` (about 19 minutes) |
| `node lab/done-when/directory-calls.mjs <directory-ip> <cell-a-ip> <cell-b-ip>` | #9 (G-7) lab check, on the same servers: a reseller's calls at once as one limit over both cells, with real calls (one cell busy, both busy, emergency and Reach calls, a cell's app restarted, the directory stopped, a cell cut off, the limit lowered to 2 and 1 during calls), held against the call records in the end (about 25 minutes) |
| `node lab/done-when/directory-statements.mjs <directory-ip> <cell-a-ip> <cell-b-ip>` | #9 (G-7) lab check, on the same servers: the monthly statements against sums worked out by hand, from real calls whose day is copied by SQL onto the last four months (a cell stopped, a month worked out without it, the further statement, approval, CSV, the reseller's view, a cell that left, one invited anew under another name accepted and refused); every company's month on one statement only (about 6 minutes; removes every statement and day of billing on the three servers) |
| `node lab/done-when/directory-alerts.mjs <directory-ip> <cell-a-ip> <cell-b-ip>` | #9 (G-7) lab check, on the same servers: alerts by email (a mail catcher on each server) of cells and their services stopped, also with the directory down, after 25 blocked addresses and for a disk that fills up, acknowledged in the cell from the email and the row, Arabic emails; the pages of all cells' alerts and audit log for both roles (about 45 minutes) |
| `node lab/done-when/directory.mjs <directory-ip> <cell-a-ip> <cell-b-ip>` | #9 (G-4, G-5) lab check: a directory and two cells in Chrome: joining, a name in one cell only, an email leading to its cell and signing in there, settings refused and then copied and read-only, the directory down, a cell leaving (what the servers need first is at its top; about 4 minutes) |
| `node lab/done-when/directory-first-cell.mjs <directory-ip> <cell-a-ip> <cell-b-ip>` | #9 (G-8) lab check: an installation with resellers becomes the first cell of a new, empty directory during a call (refused, answered no, the network cut twice), what moved, a reseller admin's account before and after, who bills the month (about 4 minutes; the directory must be a fresh installation each run) |
| `node lab/done-when/directory-move.mjs <directory-ip> <cell-a-ip> <cell-b-ip>` | #10 (M-4, M-5) lab check, on the same servers, cell b in `per_host` certificate mode with `lab/acme/pebble.sh`: a company with real phones moves from one cell to the other by the directory's pages in Chrome (its certificate before the switch, the outage timed, calls, voicemail and a passkey in the new cell, a call that still came to the old one, the old copy removed) (about 8 minutes) |
| `systemd-inhibit --what=sleep node lab/done-when/directory-move-faults.mjs <directory-ip> <cell-a-ip> <cell-b-ip>` | #10 (M-6) lab check, on the same servers, without Pebble: a company with 300 recordings moves there and back while the line is cut and each cell and the directory are stopped or killed at every step; every row and file compared, calls in each cell, never at work in both (about 30 minutes) |
| `DIRECTORY_VM=<name> node lab/done-when/directory-done.mjs <directory-ip> <cell-a-ip> <cell-b-ip>` | #9 done-when: a second cell joins, one portal for both, then the directory's VM switched off for ten minutes while phones, calls, voicemail and sign-in go on; back by itself (run where the VM is; cell a in the directory already; about 16 minutes) |
| `node lab/done-when/resellers.mjs <vm-ip>` | R-2 to R-4 lab check: a reseller in Chrome and on real calls (an organization made, given a number and its portal opened; a carrier's call to the number live and in the usage; the reseller's call limit and a suspension refusing calls but not emergency calls; another reseller seeing nothing) (about 3 minutes) |
| `node lab/done-when/resellers-done.mjs <vm-ip> <backup-ip>` | R-8, resellers done-when: the five conditions of `docs/RESELLERS.md` in Chrome, by email (the mail catcher on the backup VM) and on real calls, with a second reseller (about 2 minutes) |
| `node lab/done-when/billing.mjs <vm-ip>` | B-4, billing done-when: the statements of a direct company and a reseller (API, page, CSV, approval) against the call records of real calls to the second: several classes, a ring group answered by a phone and by a mobile, a call through an app restart, free calls (about 3 minutes; restarts the app) |
| `lab/done-when/reseller-api.py <vm-ip>` | R-7 lab check: a reseller's API key through nginx (makes a company, gives it a number, works inside it with `X-Tenant`, also over MCP; refused elsewhere and once suspended), another reseller's reaching none of it, a company's alert on its reseller admin's list |
| `node lab/done-when/domains.mjs <vm-ip>` / `reseller-brand.mjs <vm-ip>` | R-6 and R-5 lab checks: a company's own domain (certificate, portal, a phone on it), and a reseller's wizard, brand and own domain, in Chrome; the certificate is self-signed unless the server is in `per_host` or `wildcard` mode with `lab/acme/pebble.sh` (about 1 minute each) |
| `<venv>/bin/python lab/done-when/mcp-server.py <vm-ip>` | #65 lab check: the MCP server with the official MCP Python SDK through nginx (a venv: `python3 -m venv v && v/bin/pip install mcp`): a call refused busy found by number and explained by `diagnose_call`, a phone's wrong password from `extension_status`, another company's key seeing nothing, a platform key refused |
| `<venv>/bin/python lab/done-when/mcp-writes.py <vm-ip>` | #66 lab check: the MCP write tools with the MCP Python SDK through nginx: a number moved by an agent and a real call following it, a dial rule waiting for approval and in effect only after it (the diagnosis names it), a call placed, seen live and hung up, the audit log naming key, tool and approving admin |
| `lab/done-when/reach.py <vm-ip> <backup-ip>` | #43 lab check: Reach calls asked for through the API with real calls (the menu's uploaded recording heard, then one given for a single call; a key ringing a ring group, a key ending the call; no answer, busy, no plan feature, the plan's minutes ending a call; every step as a webhook on the backup VM; the call record) |
| `lab/done-when/reach-rules.py <vm-ip>` | #44 lab check: the rules of Reach calls with real calls (one asked for outside the hours waits, also through an app restart, and goes when they open; a burst paced; one over the number's limit refused; busy tried again; a menu key taking the person called, and a caller, off for good) (about 5 minutes; restarts the app) |
| `node lab/done-when/reach-list.mjs <vm-ip>` | #45 lab check: the Reach calls page in Chrome with real calls, never reloaded (one asked for through the API appears, rings, is answered, its key and result; a busy one cancelled before its next try; a test call to an extension outside the calling hours; the details and the call record) |
| `lab/done-when/call-settings.py <vm-ip>` | #71 lab check: a company's call settings on real calls, each used by the next call (the recording before connecting cut at 10 and heard whole at 60 seconds, a message cut at its longest and ended by silence, a menu key taken after 1 and after 7 seconds, one wrong PIN ending `*97`) |
| `lab/done-when/os-updates.py <vm-ip> <backup-ip>` | #72 lab check: operating system updates on a real server (an older package put back shows as waiting on every platform page and is told once by email; one marked as a security update at once; notifications off; a service on a replaced library needs a restart; a company's admin sees nothing; gone once installed) |
| `lab/done-when/platform-limits.py <vm-ip>` | #71 lab check: the platform's limits used at once (a phone's registration made shorter and longer, also after a Kamailio restart; a recording and a fax above the old sizes through nginx; the largest email) (restarts Kamailio) |
| `lab/done-when/wakeup.py <vm-ip>` | #52 lab check: wake-up calls with real phones (`*68` and a time typed, the phone rung at that time from the company's number, the message heard, 1 confirming, the call record; a phone that never answers tried 4 times, then failed with an alert; `*680` cancelling) |
| `lab/done-when/listen.py <vm-ip>` | #51 lab check: listen, whisper and barge-in with real calls and their audio (heard both sides and not heard, a whisper heard by one side only, joined by both, keys switching, the portal's call, an extension without permission refused, audited and on the calls' paths) |
| `lab/done-when/hold-music.py <vm-ip>` | #49 lab check: hold music per number and per queue with real calls (callers waiting in queues hear the company's, a number's own, then a queue's own over the number's; each recording found in the call's audio, the others not) |
| `lab/done-when/callback.py <vm-ip>` | #53 lab check: queue callback with real calls (a caller asks with a key, confirms their number, hangs up; the app restarted; called back before a later caller and put through to the agent; another number typed, one refused; never answered: tried again, given up; every prompt found in what the callers heard) |
| `lab/done-when/queue-announce.py <vm-ip>` | #38 lab check: what waiting callers hear (their calls recorded and transcribed here, `pipx install whisper-ctranslate2`): position and estimated wait, every 20 seconds; an offer in the middle of a sentence |
| `lab/done-when/fax-email.py <vm-ip> <backup-ip>` | #20 lab check: faxes by email with real mail (the backup VM is the sender's mail server, its DNS and the fax peer): signed and SPF-proven PDFs faxed and reported, a forged sender, a signed message sent on to another number, someone not allowed, a relay attempt and a large message refused while connected, a stranger and a Word file answered by email with the reason, an abuser blocked by the firewall for mail only, the app stopped, nothing left on disk |
| `scripts/test/mail_check_test.py` | Tests for the check of mailed faxes' senders (`priv/fax/mail_check.py`); needs Debian's DKIM and SPF libraries: the command for a container is at its top |
| `lab/done-when/call-path.py <vm-ip>` | #21 lab check: the path on a real call's record (the number, a time condition, a menu with a wrong key and a right one, a ring group's phones, the recording, a transfer, voicemail; a caller who presses nothing) |
| `lab/done-when/paging.py <vm-ip>` | #39 lab check: paging and intercom with simulated phones that answer only when asked to (a group heard by every desk phone and nobody heard back, a phone that only rings, one phone by `*48`, both ways by `*47`, do not disturb, one call in the records) |
| `lab/done-when/queue-reports.py <vm-ip>` | #37 lab check: the queue reports of real calls (one answered after another agent missed it, one hung up waiting, a pause) against the same calls' records |
| `node lab/done-when/wallboard.mjs <vm-ip>` | #36 lab check: a queue's live page in Chrome, never reloaded, during a real call (waiting, ringing, on a call, resting, paused from the phone), the same from the API, the events on the stream |
| `lab/done-when/agents.py <vm-ip>` | #35 lab check: queue agents with real phones (pause with a reason, go on, log out and in by feature code, each skipped or rung by the queue, their lamps, also after a Kamailio restart) |
| `lab/done-when/conference.py <vm-ip>` | #32 lab check: conference rooms with real phones (the participants' PIN waiting for the moderator, the moderator PIN, audio reaching the room, three wrong PINs sent away, a room without PINs) |
| `node lab/done-when/conference-live.mjs <vm-ip>` | #33 lab check: a live conference room from the portal in Chrome (three phones appear as they join, one muted, one removed, the room locked and recorded; the recording stored) |
| `lab/done-when/tenant-smtp.py <vm-ip> <backup-ip>` | #17 lab check: a company's emails through its own mail server (the lab mail catcher on the backup VM): a test email and a setup link from its own sender, a private address refused, a plan without the feature |
| `lab/done-when/announce.py <vm-ip>` | #29 lab check: an extension's recording played to the called party of an outside call before connecting (a test carrier answering at once, the caller connected after the recording, the call records' answer times, a long one cut at 30 seconds, the called party hanging up during it giving the caller busy, a deleted recording no longer played) |
| `lab/done-when/recording-notice.py <vm-ip>` | #99 lab check: the recording notice found in the stored recordings of real calls (in, out, forwarded, follow-me, answered late, transferred outside), then the call; none kept when the notice was cut off, no notice on a forwarded call that is not recorded (`ffmpeg`, `sox` and numpy here) |
| `lab/done-when/unifiedpush.py <vm-ip> <backup-ip>` | #28 lab check: UnifiedPush wake-ups to the HTTPS receiver on the backup VM standing in for ntfy (the push decrypts with the phone's keys, the woken phone rings with its token, a cancel when it never registers) |
| `lab/done-when/push-join.py <vm-ip> <backup-ip>` | #124 lab check: an app woken while its extension's desk phone rings, with real calls (rings too, takes the call, its record and recording; the desk phone answering, nobody, both at once; an open app not rung twice; a transfer) (about a minute) |
| `node lab/done-when/live-calls.mjs <vm-ip>` | #30 lab check: a real call on the dashboard and the call history in Chrome, never reloaded (ringing, talk time counting, then its record) |
| `lab/done-when/deleted-device.py <vm-ip>` | #26 lab check: a deleted device that keeps registering (its ports banned, not its office's address; the alert names the login) and a failing phone on an allowlisted address (its port banned and kept) |
| `lab/done-when/phaseD-delete.py <vm-ip>` | D-7 lab check: a company deleted on a real server (its files gone from disk, its phone refused at once, its number back with the platform, audited) |
| `node lab/done-when/welcome.mjs <vm-ip> <backup-ip> <domain>` | #89 lab check: the welcome page in Chrome on a server whose welcome is not finished (a template clone repaired with a new bundle): terms refused without the tick, a test email caught on the backup VM, backups to SFTP refused until the shown key is authorized there and then on with their first runs (`QPBX_WELCOME_BACKUP=s3`: to the lab S3 store instead, refused while its folder holds another installation's backups), finish opening the dashboard; screenshots into `~/.local/share/qpbx-lab/work/welcome` |
| `node lab/done-when/admin-pages.mjs <vm-ip>` | Admin pages by address through nginx (an entry refused for shutting its maker out; the platform login, a platform admin's cookie and a platform key get 404 from an address not allowed; company portals unaffected) and a company portal's live page on its own address |
| `node lab/done-when/portal-shots.mjs <vm-ip>` | Portal screenshots for design review (desktop and phone, light and dark, English and Arabic) into `~/.local/share/qpbx-lab/work/shots` |
| `lab/tools/sip_register.py <ip> <user> <domain> <password>` | Test a SIP registration against the lab |
| `lab/tools/security_scan.py <vm-ip> [--skip-zap] [--skip-sip]` | Lab only, never production: ZAP (portal baseline, active scan of `/v1` from its OpenAPI with a throwaway tenant's key; `podman pull ghcr.io/zaproxy/zaproxy:stable`) and SIPVicious (`svmap`, `svwar`, `svcrack`; `pipx install sipvicious`); reports in `~/.local/share/qpbx-lab/work/scan/` |
| `lab/load/load.py <vm-ip> <backup-ip> [--calls 120] [--rate 4] [--seconds 90] [--codec pcma\|opus] [--record] [--phones [--plain]]` | Load test: that many concurrent bridged calls with two-way audio from SIPp on the backup VM (a throwaway tenant, removed after); `--codec opus` makes FreeSWITCH transcode every call (Opus to A-law), `--record` records them; `--phones`: pairs of phones on TLS with SRTP instead of SIPp (`srtp_phones.py`; `--plain` leaves the audio unencrypted, to compare); CPU, memory, call quality, and the audio as it comes back to the far end (loss, jitter) |
| `lab/load/edge_load.py <vm-ip> <backup-ip> [--phones 20000] [--per-tenant 200]` | Edge load test: that many phones on TLS from the backup VM (`tls_phones.py`), registered and pinged, calls reaching them; Kamailio's CPU and memory. `--edges <a>,<b>` splits the phones between a cell's edges (each sampled; the server is then the app server) and `--podman` runs against the `ci/cell/test.py` containers (`KEEP=1`; host names such as `cell-app`). Deploy Kamailio first with `-e qpbx_kamailio_max_connections=25000 -e qpbx_kamailio_shm_mb=1536 -e qpbx_kamailio_connections_per_ip=25000` (and back after); the backup VM needs about 70 KB per phone |
| `cd ansible && ansible-lint` | Lint the playbook and roles |
| `scripts/check_module_docs.sh <base>` | Fails if an area's public API module changed without its `README.md` |
| `mix sobelow --config` | Security scan (CI fails on any finding) |
| `scripts/check_translations.sh` | Fails on fuzzy or missing translations |
| `pipx run ruff check .` / `pipx run --spec shellcheck-py shellcheck -x $(git ls-files '*.sh')` | Lint the Python and shell scripts (CI runs both); lab scripts share `lab/lib/qpbx_lab.py`, `lab/done-when/lib.mjs` and `lab/lib/lab.sh` |
| `scripts/test/module_docs_test.sh` | Tests for the module-doc check |
| `scripts/check_freeswitch.sh` | Fails on a FreeSWITCH release newer than ours or a security advisory our version does not fix (CI runs it daily) |


Each area's public API module lives inside its folder (`lib/qpbx/core/core.ex` defines
`QPBX.Core`) and declares its boundary with `use Boundary, deps: [...], exports: [...]`.
`QPBX.Repo` is its own boundary; each area queries only its own tables through it.

In the lab, a task runs the suite sections it touches (`--only`) after a deploy limited to what
changed (`--tags`); the whole suite runs at the end of each phase, and CI runs it on every push.

## Coding rules

The full standard, the list of shared pieces to reuse and the cleanup roadmap are in
`docs/CODING.md`. Read it before writing code.

- `mix format`, Credo (strict) and Dialyzer run in CI; boundary violations fail the build.
- External systems sit behind behaviours (storage, CRM, push, email) so adapters can be swapped and tested alone.
- Every module has its own tests and telemetry events.
- Small files and functions: a module file past roughly 400 lines is a signal to split it.
- Numbers stored in E.164. Secrets encrypted with Cloak, key outside the database.
- Outbound requests to tenant-chosen addresses: HTTPS only by default, no private, loopback or
  link-local targets (checked after DNS resolution and on every redirect), size and time limits.
- Target Debian 13. No Docker in production.

## CI

GitHub Actions: `.github/workflows/ci.yml` runs every check above on pushes and pull requests;
`.github/workflows/packages.yml` builds the `.deb` packages as downloadable artifacts;
`.github/workflows/calls.yml` builds the packages from the commit once (FreeSWITCH from a cache
keyed on `packaging/freeswitch/`), then runs the call tests (`ci/calls/test.sh`) in three shards
side by side, each against its own fresh server (`QPBX_CALLS_ONLY`, a section's needs included;
only the fax shard sets up the fax peer), and the upgrade test (`ci/upgrade/test.sh`) from v1.0.0 and from
the newest release. Dialyzer runs in its own job beside the tests. A push
that changes only Markdown files (plan, spec, status, READMEs) runs none of them. The call tests
are also skipped when a change touches only the portal's pages
(`lib/qpbx/web/live/`, `lib/qpbx/web/components/`), assets, translations, unit tests, lab
scripts or docs; the API stays in, since the suite sets everything up through `/v1`.

## Server install (Ansible)

`ansible/site.yml` builds a whole server from the packages in `out/`. Set the inventory
(`ansible/inventories/<env>/`): `qpbx_domain`, `qpbx_public_ipv4` (behind NAT only: the public IPv4 address), `qpbx_management_ips` (allowed SSH, seeded as
firewall entries with scope `ssh`; must include the machine running Ansible, or the run stops
before touching the firewall), `qpbx_cert_mode` (`external`: also `qpbx_cert_file` and `qpbx_cert_key_file`, paths on the server), SMTP
settings, `qpbx_country` and `qpbx_timezone` (what a new server starts with: its number format and
the new company form; used once, then the portal's), the human check (`qpbx_captcha_provider`: `pow`, `turnstile`, `friendly_captcha`,
`captcha_eu` or `none`, with site key and secret for the outside services; email and the
human check can also be changed later in the portal, Administration > Settings, which then
wins over these), and for `wildcard` mode `qpbx_acme_dns_provider` and `qpbx_acme_dns_env` (keep these in
Ansible Vault). Files (voicemail, recordings, faxes, prompts) stay in the data folder (`qpbx_storage_type: local`)
or go to an S3-compatible store (`s3`, with `qpbx_storage_s3_endpoint`, `_port`, `_bucket`,
`_prefix`, `_region`, `_uri_style`, `_access_key`, `_secret_key`, `_ca_pem`; keys in Vault),
which a cell with more than one app server needs. They are encrypted before they leave the
server; the store keeps them (version or back up the bucket there: restic backs up the data
folder only). Requests to tenant-chosen addresses (webhooks) are HTTPS only:
`qpbx_outbound_allow_cidrs` (inside networks you trust; default none) and
`qpbx_outbound_ca_pem` (extra certificate authorities, PEM; default none). Collections: `ansible-galaxy collection install -r ansible/requirements.yml`.
Faxes by email (`<number>@fax.<company>.<base domain>`): role `fax_mail` puts Postfix on port 25
for those names only (`qpbx_fax_mail: false` leaves it out). They must lead to the server in DNS:
the wildcard record of the base domain does (no MX needed), else add an MX per company; the
hosting provider must let port 25 in. `qpbx_fax_mail_connections_per_minute` (30): new connections
one address may open in a minute before the firewall drops them.
A directory of several cells (`docs/DIRECTORY.md`): a server of its own with
`qpbx_roles: [directory]`, alone in its inventory, or two of them and a witness (its standby; needs S3 and an encrypted
network); the playbook makes its authority and gives nginx the certificate (`QPBX.Release.directory_authority()`).
On the server, `qpbx eval '...'` runs release commands (for example
`QPBX.Release.create_platform_admin("you@example.com", "You")`).

## Languages

The portal and emails use Gettext. Each language has its own files:
`priv/gettext/<code>/LC_MESSAGES/*.po` (portal) and `priv/gettext_notify/<code>/LC_MESSAGES/*.po`
(emails). To add one: `mix gettext.merge priv/gettext --locale <code>` and the same for
`priv/gettext_notify`, translate, then add `%{code: ..., name: ..., dir: "ltr" | "rtl"}` to
`config :qpbx, :locales` in `config/config.exs`. After changing texts in code, run
`mix gettext.extract --merge` and fill in every language's new entries.

## Backups

A single server can turn them on from the portal (the welcome page's Backups step, or
Platform > Server health > Backups, while they are off): the settings go to the database, and
root's `qpbx-backup-config portal` (started by a path unit when the app leaves a request) reads
them through `QPBX.Release.backup_settings/0`, checks them again, writes the configuration,
creates the repositories, starts the timers and the first backups, and keeps them in the
installer's answers. The playbook passes the inventory's settings to the same command
(`qpbx-backup-config apply`). Or set in the inventory: `qpbx_backup_enabled: true`,
`qpbx_backup_password` (restic, 16 characters or more; in Ansible Vault) and the target. S3-compatible storage: `qpbx_backup_type: s3`, `qpbx_backup_s3_endpoint`
(host), `_port` (443), `_bucket` (it must exist; this installation writes under
`<bucket>/<qpbx_backup_name>/`), `_region`, `_access_key` and `_secret_key` (Vault),
`_uri_style` (`host`, or `path` for MinIO, Garage or an address) and `_ca_pem` (a store with its
own certificate authority). Backups the server cannot delete: set lock rules at the provider
(Cloudflare R2 bucket locks, or S3 Object Lock) and `qpbx_backup_lock_days` to their length (at
most `(qpbx_backup_keep_full - 1) * 7`); the nightly cleanup then never deletes anything younger,
and pgBackRest runs without resume (it would rewrite a file inside the lock).
Lock these prefixes under `<bucket>/<qpbx_backup_name>/`: `pgbackrest/backup/qpbx/2` (backup
sets), `pgbackrest/archive/qpbx/1` (WAL), `restic/data/`, `restic/snapshots/`, `restic/keys/`;
not the info and index files the tools rewrite on every run. The installer asks for it with S3
and prints these. SFTP (`qpbx_backup_type: sftp`, the default): `qpbx_backup_host`;
when it is in group `qpbx_backup`, the `backup_target` role sets up a chrooted SFTP-only account
and authorizes the server's key, otherwise authorize `/etc/qpbx-backup/id_ed25519.pub` there by
hand, and raise the SSH server's open-file limit there (`LimitNOFILE=262144` in a drop-in for
`ssh.service`; the role does it): pgBackRest's SFTP restore keeps every file it has read open, so
at the default 1,024 a database with more files cannot be restored. That role also copies every installation's backups daily (`qpbx_backup_snapshot_time`,
05:00) to `/srv/qpbx-backup-snapshots/<installation>/<date>/`, outside the SFTP chroot, and
keeps `qpbx_backup_snapshot_days` (14) of them: a server can delete or rewrite its live backups,
never the copies (unchanged files are hard links to the previous copy). To restore from a copy,
put it back in place of `/srv/qpbx-backup/data/<installation>` on the backup server first. Keep that password somewhere off
the server as well: a restore needs it to get the secrets file back, and the database backups'
cipher is in that file. In a cell the backups run on the app server, whose pgBackRest backs up whichever data
server is primary over SSH. Every night pgBackRest backs up the database (WAL is archived all the
time, so a restore reaches the latest state or any point in between) and restic backs up
`/etc/qpbx` and the data folder; `/health/details` shows how old the last backups are, and
Platform > Server health > Backups each run's result and output, the backups held, and a
"Back up now" for either. To
rebuild a server: point the inventory at a fresh Debian 13 machine and run `restore.yml` (see
Commands). The lab keeps its backup password in `~/.local/share/qpbx-lab/backup-password`
(create it with a random value before the first run).

## nginx

nginx (`ansible/roles/nginx`) terminates TLS and proxies to the app on 127.0.0.1:4000. Behind a
CDN set `qpbx_cdn` (`cloudflare`, `imperva` with `qpbx_cdn_ranges`, or `custom` with
`qpbx_cdn_ip_header` and `qpbx_cdn_ranges`). `qpbx_nginx_modsecurity: true` loads ModSecurity
in detection-only mode; put rules in `/etc/nginx/qpbx-modsecurity.d/*.conf` and other nginx
additions in `/etc/nginx/qpbx.d/*.conf`. Request bodies are 1 MB at most, except the API's
uploads (`/v1/faxes` 21 MB, prompts and greetings 6 MB, CSV imports 3 MB, a FreePBX, FusionPBX or 3CX file
201 MB passed straight to the app); portal uploads go over the WebSocket. Bodies that do not fit
in memory are buffered under `/var/lib/nginx`. Clients get 15 s for headers and between body
reads, at most 100 connections from one address, and the sign-in forms (`/login`,
`/platform/login`, `/reseller/login`, `/2fa`, `/setup/`) 10 POST or PUT a minute after a burst of 10 (429 past
that). The access log has the `qpbx` format: one-time links (`/setup/`, `/alerts/ack/`,
`/v1/voicemail-audio/`) without their token, in the request and the referrer. TLS 1.2 uses
ECDHE with AES-GCM or ChaCha20 only (Kamailio's server side too). The key exchange is
post-quantum first, the hybrid X25519MLKEM768, then X25519 and the NIST curves for clients
without it (`qpbx_tls_groups`, nginx and Kamailio; the app's own connections the same through
`QPBX.Core.TLS`); the call suite's `tls` section checks all three.

## Operating system updates and restarts

Debian's own updates, security ones included, install themselves once a day
(`unattended-upgrades`); Q-PBX's releases do not (`qpbx upgrade`). Role `os_updates` puts a check on
every server (`qpbx-os-updates.service`, root): it runs when the app asks (the platform's checks a
week, or "Check for updates"), after the nightly installs and after a start, and writes
`/var/lib/qpbx-os-updates/status.json`. The server never restarts by itself. To restart one:

- A single server: calls end with it. Wait until Platform > Calls shows none, then `sudo reboot`.
- A cell, one server at a time, the next when `/health` is ok again. A media server: first
  `qpbx rpc 'QPBX.Release.media_drain("<host>", true)'`, wait for its calls to end, restart,
  then `false`. Calls through an edge, or run by the leading app server, end with it: at a quiet
  hour. The data servers: the replica first, then the primary (its replica takes over).

## Local services

The app (4000, and 2525 for Postfix's fax mail), Kamailio's JSON-RPC (5071), FreeSWITCH's SIP (5080, 5082) and event socket
(8021), PostgreSQL (5432) and the app's HEP port listen on localhost only, and the firewall's
`output` chain (`nftables` role) lets only the accounts that use each one connect: root, `qpbx`,
`www-data`, `kamailio`, `freeswitch`, `postgres`, `postfix`. On the server, call them as root (`sudo curl
http://127.0.0.1:4000/health`). The app's database migrations run before it starts as
`qpbx migrate` (root, `ExecStartPre=+`), the only command that reads the schema owner's password
(`/etc/qpbx/migrate.env`, root-only); the running app never has it. The fax converters run in
the AppArmor profile `qpbx-convert` stacked on the app's (`lib/qpbx/fax/README.md`). Erlang
distribution (`qpbx rpc`) and epmd listen on 127.0.0.1 only (node `qpbx@127.0.0.1`,
`rel/env.sh.eex`).

## Master key in a key service

The installer asks where the master key is kept (`QPBX_KEY_STORE`: `aws`, `google`, `azure`,
`vault`, `none`). With Ansible:

1. Back up the `cloak_key` value from `/etc/qpbx/secrets.json` somewhere safe off the server.
2. Make the key and an identity allowed to encrypt and decrypt with it: an AWS KMS symmetric key
   and the server's instance role (leave `qpbx_aws_access_key_id` empty: no key is stored on the
   server or in its backups) or an IAM user (`kms:Encrypt`, `kms:Decrypt`; limit the key policy
   to the server's address and the encryption context `app=q-pbx`, `purpose=cloak-master-key`);
   a Google Cloud KMS key and a service account
   (Cloud KMS CryptoKey Encrypter/Decrypter) with a JSON key; an Azure Key Vault RSA key and an
   app with wrap key and unwrap key; a Vault or OpenBao Transit key and an AppRole whose policy
   allows `update` on `transit/encrypt/<key>` and `transit/decrypt/<key>`.
3. Set in the inventory (credentials in Ansible Vault) `qpbx_key_provider` (`aws_kms`, `gcp_kms`,
   `azure_key_vault`, `vault`), its settings (`group_vars/all/main.yml`: `qpbx_kms_*` and
   `qpbx_aws_*`, `qpbx_gcp_*`, `qpbx_azure_*`, `qpbx_vault_*`) and `qpbx_key_backed_up: true`,
   then run the playbook. It wraps the key, checks it unwraps, starts the app with the service,
   and only then removes the plain key from the server. Backups taken before still hold the
   plain key (the playbook says so): treat it as known to whoever reads them, or forget those
   snapshots once newer ones exist. If `/etc/qpbx/master-key.kms` is lost, the playbook and
   installer stop rather than make a new key: put it back, or the backed-up key as `cloak_key`.

In a cell the first server hands the wrapped key to every app server, so each must be let in by the key's
policy (an instance role on each when no access key is set).

Going back to a local key: put the backed-up value back as `cloak_key` in
`/etc/qpbx/secrets.json` (mode 0600; in a cell on the first server), delete `/etc/qpbx/master-key.kms`
(in a cell on every server that has one; also when moving to another key or service), set
`qpbx_key_provider: local` and run the playbook.

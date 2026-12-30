# Scaling to 100,000 devices: cells (draft for review)

Status: agreed 2026-12-05 (the owner's decisions are marked **decided**). `SPEC.md` points here
for high availability and scale. Step 1's measurements are below; steps 2 (install by role, `qpbx_roles`) and 3 (the data layer,
`ci/cell/test.py`) are done; the steps are
GitHub issues (#1 to #11).

## Targets (decided)

- 100,000 devices; 20,000 or more calls at the same time at peak.
- When a server fails, its calls in progress may drop; new calls work within seconds.
- One product for every size: a single server, and a cluster, from the same release.

## Shape: cells (decided)

A **cell** is a complete Q-PBX that serves a set of tenants: its own SIP edge, media servers, app
servers, database and Valkey. 100,000 devices are several cells, and every tenant lives in
exactly one cell. **A cell holds 1,000 devices (decided)**, about 200 calls at the 20% peak; the
size is a setting, so cells can grow later to what the load tests show one cell carries (at
1,000 devices, 100,000 is 100 cells). A failure or a bad upgrade reaches
one cell, never every customer, and each cell stays small enough to reason about.

- **Two sites per cell, active and standby (decided):** a cell's servers sit in two data
  centres, with a small witness in a third. Site A serves the cell's phones, carriers and portal;
  site B holds a live copy (asynchronous replication) and takes over when A fails. The sites may
  be 100 ms apart: the standby only trails, and a failover may lose the last fraction of a
  second of writes. Both sites serving at once would put that 100 ms on every query, so they
  do not. (The spec's two-site design, 2026-12-03, becomes the shape of every cell.)
- **Smallest cell, 3 machines (decided):** two full servers (all roles) in two sites plus the
  witness. A cell grows by adding edge or media servers; the standby site needs enough to carry
  the cell when it takes over.
- **A single server is a cell of one**, and grows into a real cell without reinstalling (decided):
  `qpbx cluster init` turns it into the cell's first server, and others join it.
- **One portal and API for every tenant (decided):** a small global **directory** knows each
  tenant's cell. It passes API requests on to that cell, and sends a person who signs in to the cell's own
  address; phones get their cell's SIP names through provisioning and DNS.
- **Tenants can move between cells with a short outage (decided):** the tenant's rows and files
  are copied to the new cell, its DNS and phones repointed; its calls pause for a minute or two.

## Roles

Every server installs the same release; the installer turns roles on.

| Role | Runs | Grows with |
| --- | --- | --- |
| `edge` | Kamailio: phone connections, TLS, registrations, bans and rate limits, carrier traffic | devices (20,000 TLS phones on 4 vCPU measured; see Measurements) |
| `media` | FreeSWITCH: calls, voicemail, fax, recording, conferences | concurrent calls (and transcoding) |
| `app` | Elixir: portal, API, call control of every media server, jobs | portal and API load, calls per second |
| `data` | PostgreSQL (Patroni), Valkey | writes; two per cell (one per site) |
| `witness` | etcd and Valkey Sentinel votes only | never; one small VM in a third place, which can vote for several cells |
| `directory` | PostgreSQL and the app as the directory of several cells, nginx; no telephony ([DIRECTORY.md](DIRECTORY.md)) | never; a server of its own, in no cell: with no other role, and in its inventory alone or two of them and a witness |

A single server has every role but `witness` and `directory`.

## How each part works in a cell

**Phones and the edge**
- Each phone keeps a TLS connection to one edge server. Provisioning gives every phone two
  servers, site A's edge first and site B's second, so it fails over by itself without a DNS change
  (measured 2026-12-07: an HT802 whose edge stopped registered through the other at its next
  refresh, 45 s, at most about a minute with the 2-minute registration we provision; a GRP2612G
  whose first edge does not answer calls out through the second, each new call about 4 s
  slower); `sip.<cell domain>` SRV records do the same for phones we
  do not provision. **DNS (decided); anycast stays an option for later.** The company's domain
  stays the phone's SIP domain (it tells the edge the company); the edges are its outbound proxy
  (provisioned: P48 and P20047; by hand: `sip.<cell domain>`, shown with the device's password).
  A wildcard SRV record cannot do this: it would give every service the same port. The records,
  for `pbx.example.com` with the edges named in `qpbx_edge_public`:

  ```
  sip-a.pbx.example.com.             A    <site A edge's address>
  sip-b.pbx.example.com.             A    <site B edge's address>
  sip.pbx.example.com.               A    <site A edge's address>
  _sips._tcp.sip.pbx.example.com.    SRV  10 0 5061 sip-a.pbx.example.com.
  _sips._tcp.sip.pbx.example.com.    SRV  20 0 5061 sip-b.pbx.example.com.
  _sip._tcp.sip.pbx.example.com.     SRV  10 0 5060 sip-a.pbx.example.com.
  _sip._tcp.sip.pbx.example.com.     SRV  20 0 5060 sip-b.pbx.example.com.
  _sip._udp.sip.pbx.example.com.     SRV  10 0 5060 sip-a.pbx.example.com.
  _sip._udp.sip.pbx.example.com.     SRV  20 0 5060 sip-b.pbx.example.com.
  ```

  Platform > Server health ("SIP DNS") checks them and names any that are missing.
- Each edge keeps the registrations of its own phones (**decided 2026-12-06**, replacing
  registrations in Valkey: Kamailio's `db_redis` cannot follow Sentinel to a new Valkey primary).
  A phone behind NAT can only be reached over its own connection, so a call to it must go
  through the edge that holds it: every registration report tells the app which edge sent it,
  and FreeSWITCH dials the phone through that edge (one hop, as on a single server). A phone that
  moves to the other edge is found there from its next registration.
- Bans and rate limits are shared between edges by Kamailio's DMQ (htable replication;
  **decided 2026-12-06**), so an attacker banned on one edge is banned on all, and every check
  stays in the edge's memory. The app sends presence (busy lamps, voicemail lights) to every
  edge; each holds its own phones' subscriptions.
- In a cell the edge, media and app servers talk on their cell addresses: FreeSWITCH's SIP takes
  only the edges, Kamailio's JSON-RPC only the app servers, the app the edges' registration
  reports and SIP traces. The edge trusts FreeSWITCH by address, so the firewall drops a packet
  that claims a cell address on an interface that address is not routed through.
- The app keeps the firewall sets (allow and block lists, bans) of every server without the app
  (edge, data, witness) as it does its own, through each server's `qpbx-fwd`: over SSH, with a
  key that may only pass one request to that helper (decided 2026-12-06).
- Carriers get site A's edge as primary and site B's as secondary.

**Media**
- Edges send new calls to the media servers by load (Kamailio's dispatcher, the calls each edge
  sent to each server); any media server can take any tenant's call, because its config comes
  from the app. A media server that fails drops its calls; an edge whose INVITE gets no answer
  within 2 s marks it down and tries the next (a new call took 1.3 s in `ci/cell/test.py`). A
  drained server (`QPBX.Release.media_drain/2`) finishes its calls and takes no new ones.
- The app drives every media server over its event socket and moves the files a call plays or
  records over SFTP (decided 2026-12-07).
- How many media servers 20,000 calls need depends on transcoding (measured, see Measurements):
  G.711 passed through costs about an eighth of what Opus to G.711 does.

**App**
- The app servers of a cell form one Elixir cluster. Each keeps its config caches (ETS) and
  refreshes them on change over PubSub, and serves the portal, the API, FreeSWITCH's dialplan
  requests and Kamailio's reports. One of them, the leader, drives every media server and runs
  what must run once; when it stops another takes over at once (decided 2026-12-07). Oban jobs
  live in PostgreSQL; one cut off with its server runs again elsewhere. Files are in S3.

**Data**
- PostgreSQL with Patroni and etcd: the primary in one site, a replica in the other, the
  witness as third vote; failover in about 30 seconds. The witness exists for a broken link
  between the sites: each site then sees the other vanish, and without a third vote both could
  promote their own database and take changes that cannot be merged. The side that still
  reaches the witness keeps 2 of 3 votes; the cut-off side steps down.
- **The sites' link: at least 100 Mbps, up to 100 ms apart (decided).** A cell of 1,000 devices
  replicates little, and calls run in the active site.
- Valkey with a replica in each site and Sentinel (three votes, the witness one of them).
- How servers find the primary (built in step 3): no proxy and no shared address. The app lists
  every data server and its driver connects only to the one taking writes (Postgrex `endpoints`
  with `target_server_type: :primary`); Kamailio does the same through libpq (a host list and
  `PGTARGETSESSIONATTRS=read-write`). Measured in containers: the new primary 35 s after the old
  one stopped hard, the app and Kamailio writing to it at once; a primary cut off from the votes
  stepped down in 21 s, the other side promoted at 32 s, never two at once.
- Files (recordings, voicemail, faxes, prompts) in any **S3-compatible store (decided)**, asked
  for by the installer; a single server keeps the local folder as today.

**The directory and the front door** (the design: [DIRECTORY.md](DIRECTORY.md))
- The directory holds only what spans cells: tenants and their cell, platform admins, plans,
  and the cells themselves. It is small and changes rarely. An API request it passes on to
  the tenant's cell; someone who signs in at the shared portal gives their email there and goes on to their
  cell's own address.
- If it is down, phones, calls and the portal on a cell's or company's own address keep working (cells never
  depend on it), signing in there included; the shared sign-in page, the API through the directory and new tenants
  wait for it.
- **It runs on its own server (decided)**, not inside a cell, so a problem in one cell never takes
  the portal away from the others' customers; with a standby copy in a second site like a cell,
  so one failed machine does not close the shared sign-in page and API to every customer. Built (2026-12-30):
  the same database failover, app cluster and backups as a cell's, without Valkey, which only edges need; both
  servers answer at the directory's one name ([DIRECTORY.md](DIRECTORY.md), The standby).

## Installer

Every installation starts as a single server, a cell of one. Its first invitation makes it a cell
(built 2026-12-25; how to use it: `INSTALL.md`, More than one server).

- **The first server installs the others.** It keeps the list of servers
  (`/etc/qpbx-install/cluster.json`) and runs the release's own playbook on all of them.
- `qpbx cluster invite <address> --roles full|witness|edge,media,…` prints `install.sh --join <token>`
  (**join token: decided**). The token holds the first server's address, its SSH host key (so the new
  server knows it reached the real one) and a one-time SSH key that works from that address only,
  for 24 hours, and can only join.
- `install.sh --join` checks the machine, exchanges WireGuard keys, lets the first server's key in
  as root from its inside address, and shows the installation as the first server runs it.
- Two servers with the database and any other server wait until the cell has its two databases and
  the witness, whichever order they join in. A second app
  server needs S3: asked at its invitation; the first server's files are moved there and each is
  removed locally once read back.
- Certificates: the first server gets them and copies them to the others after every renewal.
- `qpbx cluster status` shows every server, its roles and health; `qpbx cluster apply` runs the
  installation again.
- `qpbx cluster remove <server>`: no new calls there, its calls waited for (`--drain`, 10 minutes),
  the database and Valkey moved off it, its services stopped, its vote taken out of etcd and
  Sentinel, the playbook on the rest. `--lost` for one that is gone. Refused: the first server, the
  last one with a role, and a second vote of the three. A cell with two votes works on but nothing
  takes over (`qpbx cluster status` says so) until an invited server takes the place: etcd learns it
  as a new member, the database is copied to it. An inside address is never given twice (the others
  know a server's SSH host key by it).
- Backups: the first server makes them, of whichever database server is primary (pgBackRest over
  SSH); every data server archives its own WAL. The other app servers ask that one for their state
  (`QPBX_BACKUP_NODE`), so the portal and the alerts are right on all.
- A cell lost as a whole comes back as a single server (`install.sh --restore` on a fresh machine: the
  database, `/etc/qpbx`, the data folder; the files are still in S3, whose settings come from the
  backup) and grows again by invitations.
- Who reaches what: etcd, Patroni and Sentinel ask nobody who they are, so the firewall lets only their own
  accounts (and root) connect to them, on every server. A server's `secrets.json` holds only what its
  roles use (the witness: Valkey's password), and PostgreSQL answers only app and edge servers.
- The first server checks the cell daily (`qpbx-cluster-daily.timer`): certificates to a server that was
  off when they changed, expired invitations withdrawn. Certificates are copied as the certificates'
  account, never as root.
- An inventory of your own: the first server gives the others its secrets, and the first with the data role its database, so a server of
  the running installation goes first. The playbook (`ansible/checks.yml`) stops every server, with nothing written, when the first has no installation and another has,
  when two are of different installations, or when a database would be copied over by an empty one. A wrapped
  key that a copy replaces is kept beside it (root only); a secrets file is not, it may hold the plain master key.
- An S3 store is used only after a test file was written, read back and deleted there.
- A master key in a key service: the first server hands its wrapped copy to every app server (they hold the same
  one); the plain key is on none. The witness, edges and media servers get neither it nor the service's login.
- A new server at the inside address of one that was taken out joins etcd as a new member: the role asks the running members whether they know it.
- Not built yet: running the cell from another server when the first is lost for good (until then: a
  copy of its `/etc/qpbx-install`), and going back from a cell to a single server.
- Traffic between a cell's servers (PostgreSQL, Valkey, the event socket, Erlang distribution,
  SIP between edge and media) goes over WireGuard (role `cell_net`, 10.213.x.0/24), or a private
  network in an inventory of your own, never in the clear.
  Erlang distribution between app servers is also mutual TLS 1.3 with the cell's own
  certificate (`/etc/qpbx/dist`): the cookie alone does not let anyone in.

## Upgrades (decided: canary cell first)

A release goes to one small cell first (qFiber's own), then to the other cells one at a time.
Inside a cell, servers upgrade one by one: an edge or media server is drained (no new calls,
wait for calls to end, up to a limit) before it restarts; the upgrade stops on the first failed
health check and rolls that server back. Database migrations stay backwards compatible for one
release, so old and new app servers run side by side during the upgrade.

## Build order (proposed)

Each step lands with tests and a lab check, and keeps the single server working as it is.

1. **Measure:** transcoding load test (Opus to G.711); registration load on one edge (SIPp, TLS,
   20,000 phones); this sets the cell size.
2. **Roles:** the playbook and installer install by role; a single server is every role.
3. **Data:** Patroni and etcd, Valkey with Sentinel, the witness role; failover tests.
4. **Edge:** several edges, each with its own phones; calls to a phone through the edge holding
   its connection, bans shared by DMQ, the firewall helper on every server, phones provisioned
   with two servers, SRV records checked (done 2026-12-06); load across two edges and failover
   on real devices measured (2026-12-07).
5. **Media:** several media servers, load-based dispatch, drain (done 2026-12-07).
6. **App:** the Elixir cluster, one leader driving every media server, another taking over;
   files on S3 (done 2026-12-07).
7. **Installer:** new cell, join tokens, `qpbx cluster`; a single server growing into a cell.
8. **Directory:** the global portal and API, tenants placed in cells.
9. **Tenant moves** between cells.
10. **Canary upgrades** across cells.

## Measurements (step 1, 2026-12-05)

Lab server: 4 vCPU, 6 GB, Debian 13; load from a second VM (`lab/load/`).

**Media** (`load.py`, 60-second calls, two legs each through Kamailio and FreeSWITCH; MOS as
FreeSWITCH measured it):

| Calls at once | Audio | Server idle | FreeSWITCH | MOS, loss |
| --- | --- | --- | --- | --- |
| 281 | G.711 passed through | 83-90% | half a core | 4.5, none |
| 100 | Opus to A-law | 61-71% | 1.3 cores | 4.5 |
| 200 | Opus to A-law | 25-53% | 2.9 cores | 4.5 |
| 281 | Opus to A-law | 5-29% | 3.5 cores | 4.44, up to 3.3% |
| 281 | G.711, recorded | 50-66% | 1.3 cores | 4.5, none |
| 100 | Opus to A-law, recorded at 48 kHz (before) | 32-46% | 2.5 cores | 4.5 |
| 150 | Opus to A-law, recorded at 48 kHz (before) | 2-24% | 3.9 cores | 4.4, worst 2.26, up to 8.5% |
| 150 | Opus to A-law, recorded | 28-47% | 2.6 cores | 4.5, 0.1% |

About 70 transcoded calls per vCPU at full quality, against 500 or more passed through; with
every call recorded, about 55 and 200. 20,000 calls all transcoded would need about 280 vCPU of
media servers; carriers and phones sharing G.711 need a fraction of that. Recordings (MP3,
encoded live) are made at 16 kHz (decided): at an Opus phone's own 48 kHz, 150 recorded calls
broke up; 8 kHz would cost about a fifth less again but drop HD audio between phones. SRTP
was measured on 2026-12-19, on a smaller server (`STATUS.md`, Benchmarks).

**Edge** (`edge_load.py`, `tls_phones.py`): 20,000 phones, each on its own TLS connection,
registering every 2 minutes and answering Kamailio's keep-alive every 30 s, in 100 tenants of
200: all 20,000 registered and held 10 minutes, 50 of 50 calls reached their phone over its
connection. Kamailio under 60% of one core, about 54 KB of shared memory per TLS phone (1.1 GB);
PostgreSQL under 20%. The app about one core, mostly the SIP capture (it parses every message
Kamailio mirrors to it). REGISTER answered in 6 ms at 2,000 phones but 350-580 ms (p99 about
1 s) at 20,000: Kamailio's workers wait on the location written to PostgreSQL on every
registration. Step 4 kept that write on each edge (registrations are not shared, see above), so
a cell spreads it over its edges instead: two edges with 1,000 phones each answered REGISTER in
7-8 ms (`edge_load.py --edges`, 2026-12-07). With 16 TCP workers instead of 4
(`qpbx_kamailio_tcp_children`): 116-139 ms, p99 about 500 ms, PostgreSQL up to 31%. The default
stays 4: each worker holds its own database connections (23 for Kamailio with 4; 16 would come
near PostgreSQL's 100).

Found and fixed on the way: Kamailio refused TCP and TLS phones past about 1,000 (its open-file
limit), and every extension change republished every voicemail light of the tenant (an import
of 2,000 extensions: about 4 million requests). Found, not fixed yet: a tenant's call settings
are one snapshot copied on every lookup, so one tenant of 20,000 extensions runs the app out of
memory (issue #25).

So one edge server carries 20,000 TLS phones; the registration write, not CPU or memory, is its
limit today.

## Open questions

- Whether cells grow past 1,000 devices: the edge carries 20 cells' worth of phones; the media
  servers follow the transcoding share.
- Anycast for the edges, later and optional: both sites announce the edges' address over BGP;
  a failed site stops announcing and traffic moves to the other within seconds to a minute, with
  no DNS change. Needs an AS number, at least a /24 and BGP with each data centre; TLS phones
  still reconnect.

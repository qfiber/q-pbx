# Directory (`QPBX.Directory`)

**Purpose:** the small server in front of several cells that knows which they are (#9,
`docs/DIRECTORY.md`), and a cell's membership of one. So far steps G-1 to G-4: cells are
invited, join with a certificate, and send a heartbeat; the server it runs on (role `directory`);
the index: a name is reserved there before a cell uses it; the front door: its nginx passes the
API, MCP, the event stream, SCIM and phone provisioning to the right cell; and signing in: the email here, the
rest on the cell's own address.
An installation is neither the directory nor in one unless told so: then no process, no route (404) and no page.

**Setting:** `QPBX_DIRECTORY=true` in the app's environment makes this installation the directory
(`enabled?/0`), without FreeSWITCH and Kamailio: no call control, neither in `/health`. Set by Ansible
on a server whose `qpbx_roles` is `[directory]`, alone in its inventory; never by hand. A cell needs none; it trusts the
directory's web certificate by the system's authorities and those of `QPBX_OUTBOUND_CA_FILE`.

**Public API, on the directory** (changes audited):
- `invite_cell(attrs, actor)` (`name`: lower-case letters, digits and dashes; `address`: `https://` and a
  host): `{:ok, cell, token}`, the token shown once, valid once and for a day (`directory.cell_invited`).
- `list_cells/0` (each with `entries`, how many names it holds); `remove_cell(name, actor)`
  (`directory.cell_removed`): the certificate, or the unused token, stops at once. The cell keeps its row
  (`removed_at`) and its names, taken for the others; `invite_cell/3` with the same name, only with
  `same_cell?` true (else `{:error, {:removed, names}}`, how many it holds), gives them back when it joins. `release_cell(name, actor)` (`directory.cell_released`) frees the names of a removed one and
  forgets it; `{:error, :not_removed}` for any other.
- `lookup(kind, value)`: the cell a name is in, or nil, also when that cell is removed. A kind is a namespace: `slug` (companies and
  resellers), `domain` (SIP domains and own domains of both), `number`, `mac`, `user_email`,
  `reseller_admin_email`, `api_key` and `scim_token` (SHA-256 in lower-case hex, never the key itself).
  An email is one cell's in both of its kinds; within that cell both may be in use.
- `login_cell(kind, email)` (`user_email` or `reseller_admin_email`): the cell where that person signs in. For an
  email no joined cell has (unknown, or in a removed cell) one of the joined cells all the same, the same one while the cells stay the same: the highest
  keyed hash (`:token_secret`) of cell, kind and email, so a new cell moves only the emails it wins. nil: no cell
  has joined. A page must not tell the two apart.
- `key_cell(kind, key, organization)`: the cell of an API key or SCIM token (`api_key`, `scim_token`; the key
  itself, never logged or kept), or nil. With an `organization` (`X-Tenant`) the one cell that holds it; the
  key's own when it has any name of that organization, or when none or several others do, since a cell may claim
  any id: a key goes to another cell only when nobody disputes whose the organization is.
- `reserve_names(cell, entries, ticket)`: all or none, `{:ok, %{taken: [], new: names}}` (`new`: the ones it
  did not have) or the `taken` ones; an entry the cell has keeps its organization. `release_names/3`: only
  the cell's own. `replace_names(cell, entries, ticket, last)`: a page of its whole list, which corrects
  organizations, the last one removing what was on none: `{:ok, %{taken: names, full: boolean}}`. At most
  500 entries each, `{:error, :invalid_request}` otherwise.
- **Limits** (`Core.PlatformLimits`, shown on Platform > Limits and in `/v1/platform-limits` of a directory only):
  `directory_names_per_cell` (200,000): past it a reservation is `{:error, :too_many_names}`, a page takes what
  fits (`full`); a warning in the log at nine tenths. `directory_taken_per_hour` (1,000): how many names an
  hour a cell is told are taken, by both calls, counted in its row; past it both answer
  `{:error, :too_many_taken}` until the hour ends, for free names too, with one audit entry
  (`directory.taken_limit`). A cell with more lasting conflicts than that cannot compare its list: raise it.
- `accept_cell(token, request)`: the certificate for a cell's request, and the authority's (all DER)
  (`directory.cell_joined`). `{:error, :invalid_token}` for an unknown, used or expired one, or
  `:invalid_request` (the token stays usable).
- `cell_seen(escaped_pem)`: notes a sign of life from the cell with this certificate: `{:ok, cell}`, or
  `{:error, :unknown_cell}`: not signed by the directory's authority, removed, unreadable, over 8 KB.
- `authority_certificate/0`: the authority's certificate (PEM), made when there is none; for nginx.
- `front_certificate/0`: a new certificate and key (PEM) under the name `Q-PBX directory front`, by which the
  cells' nginx knows the directory's. No cell can have that name; it is kept nowhere else.

**Public API, on a cell:**
- `join(address, token, actor)` (`directory.joined`): in the running app; starts the heartbeat. Joining
  again (after a removal, with a new token) replaces the membership. When the leader cannot start the
  heartbeat (none, or one of an older release), the cell has joined all the same and the next leader
  starts it.
- `membership/0`: the directory's address, `last_success_at`, `last_error_at`, `last_error`, and of the last
  comparison of names `reconciled_at`, `conflict_count`, `conflicts` (the first 1,000); or nil.
- `QPBX.Directory.Reservations`: what Core asks (`QPBX.Core.Reservations`). `reserve/3` gives up after a few
  seconds, asking again meanwhile while the index is busy with another request of the cell; `member?/0` reads the database once per start, then memory.

- `directory_taken_per_organization` (100, `Core.PlatformLimits`, shown on a cell only): once the directory told
  one organization (a company, or a reseller in any of its companies) so many times within an hour that a name
  is taken, the cell refuses its new names itself, so it cannot use up the cell's own
  `directory_taken_per_hour`. Counted for all app servers in `directory_refusals`; the platform's admins, keys and
  commands count against nobody. Keep it well below the directory's limit.
- How many users and API keys one company makes, and so how many of its cell's names it takes, its plan limits
  (`max_users`, `max_api_keys`).

**Commands** (`bin/qpbx rpc`): `QPBX.Release.directory_invite/2` (a removed cell's name: `:same_cell` third), `directory_cells/0`,
`directory_remove/1`, `directory_release/1` on the directory, `directory_authority/0` there too (`bin/qpbx eval`; what Ansible
gives nginx) and `directory_front_certificate/0` (its key too: Ansible runs it when nginx has none of the present authority); `directory_join/1` (asks for the token, or reads it from standard input: arguments show in
the process list and in sudo's log), `directory_status/0` on a cell.

**HTTP** (`QPBX.Web.DirectoryController`): `POST /directory/join` (`token`, `request`: base64 DER; answers
`certificate`, `authority`). With the cell's certificate: `POST /directory/heartbeat` (answers `time`), and
`/directory/index/reserve`, `/release` and `/replace` (`entries` of `kind`, `value`, `organization`;
`ticket`; `last` with replace; the first answers `taken` and `new`, the last `taken` and
`full`; 401 `unknown_cell`, 409 `too_many_names`, 422 `invalid_request`, 429 `too_many_taken`, 429 `busy`: another request of this cell is
at the index, ask again).
`GET /internal/directory/cell` (nginx's `auth_request` only): always 200, the cell's host and port in `X-QPBX-Cell`,
or no such header.

**The front door** (role `nginx`):
- **Which cell:** `/v1` and `/mcp` by the API key (and `X-Tenant`), `/v1/socket` by the key in
  `Sec-WebSocket-Protocol`, `/scim/v2` by its token, `/prov` by the MAC in the file's name or the phonebook's path. nginx
  asks for each request. No cell known: the directory's own app answers, as to any unknown key or phone.
- **To the cell:** TLS 1.2 or newer, its web certificate checked by name against the system's authorities and
  `qpbx_outbound_ca_pem`, the name found through the server's own nameservers as they were when the playbook
  ran (never `/etc/hosts`). A request that came from a directory's nginx is never passed on again. The cell gets
  no cookie, referrer or cell certificate of the visitor's: the session here is the directory's only.
- **A cell's answer** sets no cookie, runs as no page of the directory's portal (`Content-Security-Policy: sandbox`),
  and none of its headers that act on the whole site arrive (`Clear-Site-Data`, `Alt-Svc`, `NEL`, `Report-To`,
  `Reporting-Endpoints`; HSTS is nginx's own). The directory's own answers there have the same headers, or they
  would tell a known MAC from an unknown one; only `/v1/docs`, a page, has no sandbox.
- **The client's address on a cell:** its nginx takes `X-Real-IP` for the app, its limits and its log only with a
  certificate that its directory's authority signed under the front's exact name, and only a real address that is
  not this server's own. For everyone else the connection's.
- **The authority reaches a cell's nginx without the playbook:** after a join, once per start and every hour each app
  server of the cell (told by the heartbeat, within a minute) leaves it in `QPBX_DIRECTORY_AUTHORITY_DIR`; root's
  `qpbx-directory-authority` checks it, tests nginx's configuration and reloads it, or takes it back
  (`journalctl -u qpbx-directory-authority`); one nginx has already costs no reload. Until then the cell sees the directory's address for every client.
- **Not through the directory:** Unify phones (`/DeploymentService` names the MAC only in the body): give them the
  cell's own address. Nor any page of a cell's portal: they would share the web origin of the platform's pages here.
- **Signing in** (`QPBX.Web.SessionController`): `/login` and `/reseller/login` ask for the email only, and the page
  after leads to the same path on `login_cell/2`'s address, the email in the fragment, where the cell's page takes it
  from. That page, on the cell's shared address, links back here ("Use another email") for one mistyped. `/platform/login` signs in here. The links a cell makes (setup, voicemail audio, alerts, single sign-on) are
  on the company's own address or the cell's.

**Tables:** `directory_refusals` (on a cell, below), `directory_entries` (the index: a kind and value once, its cell, the organization's id there),
`directory_cells`, `directory_authority` (one row: the directory's own certificate authority,
made when first asked for: by Ansible, before nginx), `directory_membership` (one row, on a cell). Private keys are encrypted with the
vault; they stay in the database of the installation that made them.

**Events:** none emitted or consumed.

**Gotchas:**
- A company's user or reseller's admin whose account is on the directory itself (an installation that was one
  before) does not sign in at `/login` or `/reseller/login` any more: their email leads to a cell like any other. A
  session already open lasts until it ends. Moving them into a cell is step G-8.
- Accepted: when a cell joins, some of the emails nobody has move to it, and whoever asked for them before and after
  knows that they have no account (one that a cell has never moves for that). An email added to a cell or taken out may
  change its answer too.
- A cell under the same parent domain as the directory could, broken into, set cookies there (never read any), but not
  the session's: browsers refuse a `__Host-` name from another host.
- Upgrade the directory before its cells: a cell asks for what its own release knows, and an older directory
  may not answer it; until then the cell adds no names.
- nginx in front of the directory (role `nginx`) checks client certificates against the directory's
  authority (`ssl_verify_client optional_no_ca`: a phone may show its factory's certificate and still get its settings) and always
  overwrites `X-Cell-Certificate` with `$ssl_client_escaped_cert`, empty unless `$ssl_client_verify` is `SUCCESS`:
  never set it, or trust a subject, without that. A location that sets a
  `proxy_set_header` of its own loses all of the site's: repeat this one there. A certificate is public:
  only nginx saw that the client holds its key. The app takes the header from loopback only, but cannot tell nginx's from one nginx
  passed on. A CDN in front would end TLS and lose the certificates.
- Once nginx asks for client certificates (on the directory, and on a cell that has joined), a client that shows
  an expired or too weak one gets 400 on every page and API of that server; only `GET /prov/` answers it as if
  it showed none. That is nginx's own check, before any location. It includes a Unify phone's
  `POST /DeploymentService` and a browser whose user picks such a certificate.
- With `qpbx_outbound_ca_pem` the directory's nginx checks the cells against a copy of the system's authorities
  made by the playbook: run it again after Debian's `ca-certificates` changes. Without it nginx reads the
  system's own file, at each reload.
- The front is known by its certificate's subject. Its key cannot be revoked at the cells: whoever has it can name any client address there (not sign in).
  Taken from the server, it is worthless only once the directory has a new authority and every cell joined again.
- A CDN in front of a cell loses the front's certificate too: the directory must reach the cell itself.
- Joining shares the sign-in forms' limit in nginx: 10 a minute from one address after a burst of 10.
- The app checks again that its own authority signed the certificate, and knows a cell by the SHA-256 of
  the whole certificate.
- A join cut off after the directory signed (its answer lost) has used the token up: remove the cell on
  the directory and invite it again.
- Certificates last a hundred years, as the cell's own between its servers: removing the cell ends one.
- **Tickets:** every reservation and release carries the cell's clock in microseconds, read before its write.
  A release leaves a name reserved again since; the comparison leaves what was reserved in the ten
  minutes before it began, which may still be on its way into the database. App servers of one cell need
  the same time (NTP).
- **Reconciliation:** the leader sends the whole list after a join and then every hour, beside the
  heartbeat. A change that fails gives its new names up at once; one stays taken for the other cells until the
  next comparison only when its release was lost, the change was cut off (it may have been written), or the
  directory's answer to the reservation did not arrive. A comparison that failed is tried again after 5
  minutes, then 10, 20, 40, then every hour. A name another cell has is kept on both sides and
  shown by `directory_status()`.
- Within a cell its own database decides who has a name; a number moved between two of its companies is
  corrected in the index by the next reconciliation.
- A cell removed on the directory goes on as it is, but can add no names until it joins again. Invite its name
  again (`:same_cell`) only for that cell (or its rebuilt server): the first comparison after the join frees every name
  that is not on the joining cell's list.
- Changes of the index run one at a time over all cells (an advisory lock), so that the limits and the two
  kinds of email hold for requests at the same moment.
- The heartbeat runs on the cell's leader, last among its children, and nothing waits for it. It is
  killed at once on shutdown so a slow directory cannot hold up a hand-over.

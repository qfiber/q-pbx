# Directory (`QPBX.Directory`)

**Purpose:** the small server in front of several cells that knows which they are (#9,
`docs/DIRECTORY.md`), and a cell's membership of one. So far step G-1, the app's part: cells are
invited, join with a certificate, and send a heartbeat; and the server it runs on (role `directory`).
An installation is neither the directory nor in one unless told so: then no process, no route (404) and no page.

**Setting:** `QPBX_DIRECTORY=true` in the app's environment makes this installation the directory
(`enabled?/0`), without FreeSWITCH and Kamailio: no call control, neither in `/health`. Set by Ansible
on a server whose `qpbx_roles` is `[directory]`, alone in its inventory; never by hand. A cell needs none; it trusts the
directory's web certificate by the system's authorities and those of `QPBX_OUTBOUND_CA_FILE`.

**Public API, on the directory** (changes audited):
- `invite_cell(attrs, actor)` (`name`: lower-case letters, digits and dashes; `address`: `https://` and a
  host): `{:ok, cell, token}`, the token shown once, valid once and for a day (`directory.cell_invited`).
- `list_cells/0`; `remove_cell(name, actor)` (`directory.cell_removed`): the certificate, or the unused
  token, stops at once.
- `accept_cell(token, request)`: the certificate for a cell's request, and the authority's (all DER)
  (`directory.cell_joined`). `{:error, :invalid_token}` for an unknown, used or expired one, or
  `:invalid_request` (the token stays usable).
- `cell_seen(escaped_pem)`: notes a sign of life from the cell with this certificate, or
  `{:error, :unknown_cell}`: not signed by the directory's authority, removed, unreadable, over 8 KB.
- `authority_certificate/0`: the authority's certificate (PEM), made when there is none; for nginx.

**Public API, on a cell:**
- `join(address, token, actor)` (`directory.joined`): in the running app; starts the heartbeat. Joining
  again (after a removal, with a new token) replaces the membership. When the leader cannot start the
  heartbeat (none, or one of an older release), the cell has joined all the same and the next leader
  starts it.
- `membership/0`: the directory's address, `last_success_at`, `last_error_at`, `last_error`; or nil.

**Commands** (`bin/qpbx rpc`): `QPBX.Release.directory_invite/2`, `directory_cells/0`,
`directory_remove/1` on the directory, `directory_authority/0` there too (`bin/qpbx eval`; what Ansible
gives nginx); `directory_join/1` (asks for the token, or reads it from standard input: arguments show in
the process list and in sudo's log), `directory_status/0` on a cell.

**HTTP** (`QPBX.Web.DirectoryController`): `POST /directory/join` (`token`, `request`: base64 DER; answers
`certificate`, `authority`) and `POST /directory/heartbeat` (the cell's certificate; answers `time`).

**Tables:** `directory_cells`, `directory_authority` (one row: the directory's own certificate authority,
made when first asked for: by Ansible, before nginx), `directory_membership` (one row, on a cell). Private keys are encrypted with the
vault; they stay in the database of the installation that made them.

**Events:** none emitted or consumed.

**Gotchas:**
- nginx in front of the directory (role `nginx`) checks client certificates against the directory's
  authority (`ssl_verify_client optional`, never `optional_no_ca`; one it did not sign gets 400) and always
  overwrites `X-Cell-Certificate` with `$ssl_client_escaped_cert`, empty without one. A location that sets a
  `proxy_set_header` of its own loses all of the site's: repeat this one there. A certificate is public:
  only nginx saw that the client holds its key. The app takes the header from loopback only, but cannot tell nginx's from one nginx
  passed on. A CDN in front would end TLS and lose the certificates.
- Joining shares the sign-in forms' limit in nginx: 10 a minute from one address after a burst of 10.
- The app checks again that its own authority signed the certificate, and knows a cell by the SHA-256 of
  the whole certificate.
- A join cut off after the directory signed (its answer lost) has used the token up: remove the cell on
  the directory and invite it again.
- Certificates last a hundred years, as the cell's own between its servers: removing the cell ends one.
- The heartbeat runs on the cell's leader, last among its children, and nothing waits for it. It is
  killed at once on shutdown so a slow directory cannot hold up a hand-over.

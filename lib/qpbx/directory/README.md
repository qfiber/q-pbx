# Directory (`QPBX.Directory`)

**Purpose:** the small server in front of several cells that knows which they are (#9,
`docs/DIRECTORY.md`), and a cell's membership of one. Steps G-1 to G-8: cells are
invited, join with a certificate, and send a heartbeat; the server it runs on (role `directory`);
the index: a name is reserved there before a cell uses it; the front door: its nginx passes the
API, MCP, the event stream, SCIM and phone provisioning to the right cell; signing in: the email here, the
rest on the cell's own address; the platform's settings and resellers, changed on the directory only and copied to every cell; and its admins and
resellers' admins, who sign in here and enter a cell with a one-time pass; its pages over all cells, a reseller's limits, calls at once included,
over them, the statements made from their days, and the alerts about them.
An installation is neither the directory nor in one unless told so: then no process, no route (404) and no page.

**Setting:** `QPBX_DIRECTORY=true` in the app's environment makes this installation the directory
(`enabled?/0`), without FreeSWITCH and Kamailio: no call control, neither in `/health`. Set by Ansible
on a server whose `qpbx_roles` is `[directory]`, alone in its inventory; never by hand. A cell needs none; it trusts the
directory's web certificate by the system's authorities and those of `QPBX_OUTBOUND_CA_FILE`.

**Public API, on the directory** (changes audited):
- `invite_cell(attrs, actor)` (`name`: lower-case letters, digits and dashes; `address`: `https://` and a
  host): `{:ok, cell, token}`, the token shown once, valid once and for a day (`directory.cell_invited`).
- `invite_cell(attrs, actor, :first_cell)`: an existing installation that hands up its settings (below); `{:error, {:not_new, there}}` unless `there/0` is empty:
  no other cell but one still to hand up, no plan, reseller, prefix, nor a class but the four a new installation has, unchanged. `there_words/1`. `take_hand_up(cell, said)`: a part of it.
- `not_the_directory/0`: why this installation cannot be set up as one (not told to be, or it has companies), or nil.
- `joined_cells/0`: those that can be entered; `reseller_cells(reseller_id)`: those a reseller may be in, none until a platform admin
  chooses them (`put_reseller_cells(reseller, names, actor)`, on its page; audited as `reseller.update`). `issue_pass(cell_name, account, session, page)` (`directory.pass_issued`, with the
  cell's name and the `page` it opens, nil for the first): `{:ok, address, token}` for a platform admin or a reseller's admin in their session here; `redeem_pass(cell,
  token)`: who they are, or `{:error, :invalid_pass}`; `ended_sessions(cell, sessions)` and
  `gone_accounts(cell, accounts)` (Entering a cell, below), `finished_accounts(cell, accounts)` (A first cell, below).
- `all_companies(scope, by)`, `all_calls(scope, by)` (G-6, `Overview`): `%{rows, answered: names, silent: [{name, text}]}` of all cells for a
  platform admin's scope; for a reseller's its own, asked only of the cells it may be in. `cells_health(by)`: by cell name
  `{:ok, %{status, failing, release, calls}}` or `{:error, text}`. A cell is not trusted: one odd row, or another reseller's
  company, and the whole cell counts as silent ("unexpected answer"); its texts are cut to 255 characters on one line (`Cells.line/2`).
- `all_history(question, scope, params, own, by)` (G-7, `History`): a page of 100 `"alerts"` (the open ones first) or `"audit"` entries of
  all cells and, by `own`, of the directory itself, newest first: `%{rows, older, answered, silent}`. Every cell is asked for its newest rows
  after the same place (time and id of the last row shown, and whether it was open), so none is lost or repeated;
  `older` is that place for the next page, `history_place/1` reads it. A row from before the place, outside the filters, of another
  reseller or dated more than five minutes ahead, and the whole cell counts as silent. `params.cell`: only that one's, `:directory`: only
  the directory's own; `cells_of(scope)`: the names to choose from. `line(text, most)`: how both sides cut a text, `texts(texts)` an alert's. The texts of an alert come in every language the cell has.
- `reseller_counts(cell, counts)` and, on every installation, `reseller_use(resellers)` (Limits over the cells, below).
- `share_calls(cell, reports)`: a cell's reports of its resellers' calls, answered with its shares; `reseller_calls(reseller_id)`:
  `[%{cell: name, used, share}]`, as each cell said last (Calls at once, below).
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
  To each a name of one of the directory's own resellers or their admins is taken. They are not in the index: a cell's request
  looks at them, and `Core.Reservations.write/3` on the directory at the index (`beside_cells/2`), both under the index's lock.
  One a cell had before the directory did stays the cell's.
- `reseller_part(cell, id, part)`: a reseller's `password` (of its mail server), `logo_light` or `logo_dark`, for a cell it may
  be in: `{:ok, %{mark, value}}`, the value in base64 or nil. For any other `{:error, :invalid_request}`, as for a reseller
  nobody knows. A password given is audited (`directory.reseller_password`, with the cell's name).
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
- `ask_cells(question, params, by)` (G-6): every joined cell asked the same at once, `[{cell, {:ok, rows or health} | {:error, text}}]` by
  name within about 5 seconds. Only reads (`QPBX.Web.CellAnswersController`: `companies`, `calls`, `health`, `alerts`, `audit`, `days`;
  `reseller`: one reseller's companies only, asked of the cells it may be in and of no other).
  Each answer is fetched and checked (`Answer`) in a process of its own with at most 128 MB, whose end is that cell's silence alone: 64 KB
  for `health`, 5 MB and 10,000 rows for `companies` and `calls` (a cell is made for 1,000 devices, `docs/CLUSTER.md`; ten times that, 500
  bytes a row), 2 MB for `alerts`, 1 MB for `audit`, 10 MB for `days`. Who asks the same of the same cells within 2.5 seconds shares one answer (`Answers`, with `children/0` started on a
  directory only); the reseller and its cells are part of what is the same. `by` (above too): the id of the account that asks. It has one
  question running at a time and its newest one waiting, which takes the place of an older one (that page asks again a second
  later); 10 of resellers' admins, three of them of one reseller, and 20 of the platform's run at once, the others wait their turn. Billing's questions do not wait for them. The certificate it asks with is kept in memory, one per
  authority and at most a year old: Req keeps a connection pool for each one it has seen.
- **No companies or numbers of its own:** `Core.Reservations` refuses a new one on a directory that is no cell; those there from before
  stay readable, changeable and deletable.
- `settings_version(cell)` (nil for a first cell that has not handed up yet), `settings_part(n)`: the settings its cells copy (below).
- `authority_certificate/0`: the authority's certificate (PEM), made when there is none; for nginx.
- `front_certificate/0`: a new certificate and key (PEM) under the name `Q-PBX directory front`, by which the
  cells' nginx knows the directory's. No cell can have that name; it is kept nowhere else.

**Public API, on a cell:**
- `join(address, token, actor)` (`directory.joined`): in the running app; starts the heartbeat. Joining
  again (after a removal, with a new token) replaces the membership. When the leader cannot start the
  heartbeat (none, or one of an older release), the cell has joined all the same and the next leader
  starts it.
- `first_cell?(token)`, `to_hand_up/0` (counts by kind, the resellers' names), `hand_up_state(address)` and `hand_up(actor)` (`{:ok, :moved | :already}`, may be
  repeated after any failure): a first cell's side (below).
- `membership/0`: the directory's address, `last_success_at`, `last_error_at`, `last_error`, and of the last
  comparison of names `reconciled_at`, `conflict_count`, `conflicts` (the first 1,000); of the copied settings
  `settings_version`, `settings_at`, `settings_error`, `settings_error_at`; or nil.
- `asked_by_directory?(escaped_pem)`: whether a certificate is its directory's own, asking (`POST /cell/<question>`, 404 for
  everyone else): signed by its authority under the name `Q-PBX directory questions`, which no cell has and the front's nginx
  does not use either, since that passes on the requests of others. The app checks it, not only nginx.
- `managed_by/0`: the address of the directory that decides the platform's settings here, or nil: before the first copy, and on the
  directory itself, a cell of its own or not.
- `leave/1`: out of the directory, whether it answers or not (`{:ok, address}`); `settings_refused/2`: keeps a cell's error
  beside it, on the directory (`settings_error` of the cell).
- `QPBX.Directory.Reservations`: what Core asks (`QPBX.Core.Reservations`). `reserve/3` gives up after a few
  seconds, asking again meanwhile while the index is busy with another request of the cell; `member?/0` reads the database once per start, then memory.

- `directory_taken_per_organization` (100, `Core.PlatformLimits`, the directory's as every limit, shown there and on its cells): once the directory told
  one organization (a company, or a reseller in any of its companies) so many times within an hour that a name
  is taken, the cell refuses its new names itself, so it cannot use up the cell's own
  `directory_taken_per_hour`. Counted for all app servers in `directory_refusals`; the platform's admins, keys and
  commands count against nobody. Keep it well below the directory's limit.
- How many users and API keys one company makes, and so how many of its cell's names it takes, its plan limits
  (`max_users`, `max_api_keys`).

**Commands** (`bin/qpbx rpc`): `QPBX.Release.directory_invite/2` (a removed cell's name: `:same_cell` third; an existing installation: `:first_cell`), `directory_cells/0`,
`directory_remove/1`, `directory_release/1` on the directory, `directory_authority/0` there too (`bin/qpbx eval`; what Ansible
gives nginx) and `directory_front_certificate/0` (its key too: Ansible runs it when nginx has none of the present authority); `directory_join/1` (asks for the token, or reads it from standard input: arguments show in
the process list and in sudo's log; for a first cell the yes too, or `:yes` as second argument), `directory_status/0` and `directory_leave/0` on a cell.

**HTTP** (`QPBX.Web.DirectoryController`): `POST /directory/join` (`token`, `request`: base64 DER; answers
`certificate`, `authority`). With the cell's certificate: `POST /directory/heartbeat` (`settings_error`, `sessions`, `accounts`, `resellers`, `alerts`, `open_alerts`; answers `time`, `database` (its history: another one after a failover or a restore),
`settings`, their version, `ended`, `gone`, `finished`, `resellers` and `alerts` (true: taken); 422 `invalid_request`),
`/directory/settings` (`part`, from 0: answers `version`, `parts` and the `part` in base64; 422 `invalid_request`),
`/directory/reseller` (`id`, `part`: answers `mark` and `value`; 422 `invalid_request`),
`/directory/hand_up` (`part`, `parts`, `hash`, `data`, or nothing to ask only: answers `state` and maybe `refused`; 422 `invalid_request`),
`/directory/shares` (`shares`: `id`, `calls`, `share`, `grant`, `asking`, `proof`, 500 at most; answers `shares`: `id`, `share`, `grant`, `proof`;
422 `invalid_request`), `/directory/moves` (`moves`, by `id`: `ready` (the try it did its part of) and `trunks` (`id`, `name`); of those into this cell `rows_total`, `rows_done`, `files_total`, `files_done`,
`files_missing`, `prepared_at`, `error`, `stands`, `arrived`, `certificate`, `dns` (`name`, `here`, `addresses`), `phones` (`online`, `away`), of the others `phones`, `carriers`, `online`, and once switched `calls`, `last_call`, `removed`;
answers `moves`: `id`, `organization`, `role`, `peer`, `state`, `try`, `hold`, and `address`, `trunks` or `certificate`, `end_calls`, `remove`; 422 `invalid_request`), `/directory/moves/switch` (`move`,
`try`, or with a `problem` to give up; `done`: false when the try is over), and
`/directory/index/reserve`, `/release` and `/replace` (`entries` of `kind`, `value`, `organization`;
`ticket`; `last` with replace; the first answers `taken` and `new`, the last `taken` and
`full`; 401 `unknown_cell`, 409 `too_many_names`, 422 `invalid_request`, 429 `too_many_taken`, 429 `busy`: another request of this cell is
at the directory, ask again; the heartbeat's counts and the shares too).
`GET /internal/directory/cell` (nginx's `auth_request` only): always 200, the cell's host and port in `X-QPBX-Cell`,
or no such header.

**Moves** (`Moves`, table `directory_moves`; `docs/MOVES.md`): `start_move(organization_id, cell_name, actor)`, `cancel_move(id, actor)`, `list_moves()`,
audited (`directory.move_started`, `directory.move_cancelled`); `remove_move_copy(id, actor)` has the old cell remove its copy at once
(`directory.move_copy_removal`, then `directory.move_copy_removed`), as does starting a move back there, while one to a third cell is refused until that copy is gone (`:old_copy`); one company at a time between two cells; a cell's removal ends its moves that are not switched.
`switch_move(id, attrs, actor)` asks for the switch, now or at `begin_at` (`MoveSwitch`, which has the order of it; `directory.move_asked`, `move_began`, `move_not_switched`, `moved`);
`move_blocked(move)`: what stands in the way. In the new cell `ask_switch(id, try, names_or_problem)`: the digests of the names it wrote, each of which must be the company's in the old cell, or why it cannot take it. The switch gives the company's index entries to the new cell
(`Index.hand_over/4`), whose next whole list does not free them before it said that the company `arrived`. Said not to be there any more (restored from a backup), the old copy stays; an old cell that was removed is named to the new one only until the company is there. `moves_of(cell, said)` answers a cell,
which asks with `ask_moves(said)`, and another cell with `ask_other_cell(address, path, body, opts)`; `signed_fingerprint(escaped_pem)` tells who asks it. The company's data never comes here.

**Alerts** (`Watch`, on the directory's leader, every 30 seconds; the alerts themselves: `QPBX.Notify.CellAlerts`):
- **A silent cell:** one that joined and was not heard of for `directory_silent_minutes` (10, from 3; `Core.PlatformLimits`, the directory's own, not copied)
  is an alert there, over when it was heard again or is removed. The minutes count from the directory's own start, and again from when it could look again
  after more than 90 seconds without its database. A fault of the directory's own nginx or network looks the same as every cell's silence.
- **A cell's alerts of no company** come with each heartbeat (`alerts`: `id`, `key`, `kind`, `category`, `severity`, `open`, `notice`, `count`,
  `raised_at`, `texts`, each language's written by the cell itself; the first 20; `open_alerts`: the ids of all that are open, read before the list, the first 2,000) and are kept beside
  the cell. One of another shape is left out, never the heartbeat refused; texts are cut (title 150, message 1,000 characters), on one line, the characters around their values closed, as `all_history`'s (`texts/1`), and without links:
  addresses with `//` or `http:`, `mailto:`, `www.` and a name with a path (`example.com/x`), also in full-width letters. A bare name (`example.com`, an email
  address) stays, since alerts name servers and certificates; a mail program may make a link of it. Without
  `alerts` (an older release) nothing is known: what it said last stays, also of a cell set back to an older release. A silent cell's stay open.
- **One at a time:** what a heartbeat brings is written as one request of the cell's (`heartbeat/2`; else `busy`).
- **Who tells whom:** the directory answers `alerts: true`, and the cell then sends the accounts copied from it no email about the 20 it tells in full;
  about others, and to its own admins and recipients, as before. With an older directory, or without a good heartbeat for 3 minutes, the cell tells them
  itself, first with the next heartbeat that fails what was raised since the last good one and is still open. What it told and is still open when the directory is back,
  the directory tells a second time.
- An address that is a shared recipient in the cell and on the directory gets both.

**The platform's settings** (`QPBX.Directory.Settings`, G-5 part 1):
- **What:** plans and their prices, destination classes, prefixes, the number format, special numbers by country,
  platform limits (not `directory_names_per_cell`, `directory_taken_per_hour` and `directory_silent_minutes`, the directory's own), reworded
  emails, and of the platform's settings the billing currency, date format and clock. No secret, nothing of a company. Each
  area gives and takes its part (`Core.SharedSettings`, `Billing`, `Notify`); this module moves it.
- **When:** the heartbeat's answer has the SHA-256 of the whole as JSON. A cell with another one asks for it, in parts of
  600 kB (an answer holds 1 MB; thousands of prefixes or long emails in every language are more), 30 MB at most;
  also once per start, since a newer release may know fields the one before ignored.
- **How:** one transaction with the membership's row locked, so several app servers write it once; the same changesets as a
  change typed here; one audit entry (`directory.settings_applied`: the kinds `changed`, and in `old_<kind>` what is no
  more: removed or changed prefixes, special numbers, plans, prices and emails, the limits, date format and clock as they
  were; 50 of a kind, then the count); then `ConfigChanged` as for any change, and after each start for every kind, since
  the last leader may have ended before it told call control. Anything invalid refuses the whole: `settings_error`, the old
  copy goes on, and the next heartbeat tries again. What the cell's release does not know is ignored (fields, features,
  emails, languages); a kind the directory does not send stays; a value it does not know (a new date format) refuses
  the whole until it is upgraded. The directory makes the JSON once for 5 seconds, anew after a change on that server.
- **A copy never silently makes a refused call allowed, an expensive number cheap, a risky class not risky, or a billed
  company unbilled.** When it would, all of it is refused, and `settings_error` says what to add or change on the
  directory. Refused is, against what the cell decided itself (`Core.SharedCheck`, `Billing`):
  - a prefix of the cell's that would be of another class; a prefix only the directory has whose numbers would be of a cheaper class
    (by the classes' order), of one no longer risky, or of one a company's plan allows while it did not allow the last;
  - another class for the numbers at home or abroad that match no prefix, a class that loses its risky mark;
  - another order of two classes the cell had, unless both came from the directory (numbers rung at once are admitted on
    the costliest: by position, then key);
  - special numbers of a country that differ, where the cell has a list or a company (they skip a plan's classes);
  - another billing currency while a plan of the cell's own has a price, also before the directory has one;
  - a plan of the same id that companies are on and that differs, in what it allows or costs (after leaving a directory).
  There is no merging and no confirming. What once came from the directory is its admin's to change: later changes are taken.
- **Where it shows:** the cell's platform dashboard, `directory_status()`, and on the directory `directory_cells()`
  (each heartbeat carries the last error).
- **Read-only in the cell** from the first copy on: `{:error, :directory}`, 409 `set_by_directory` in `/v1`, no save
  buttons in the portal. Until then, and whenever the last copy was refused for one of the reasons above (not after a network
  or any other error), its admin can change everything (the pages say why), and so put right what was refused. The next
  copy taken replaces it.
- **Email texts:** one with its one-time link inside another address (`https://evil.example/?{url}`) is copied but never
  sent; the built-in text is, and the audit entry of the copy names it (`emails_built_in`). It stops nothing else.
- **What the cell had when it joined:** the directory's wins with the same id or key. A row only the cell has goes unless
  something uses it (a plan: a company, a reseller, or days not billed yet; a class: a prefix, route or plan; special
  numbers: a company's country); then it stays as the cell's own, read-only too, and is not offered for new companies. Its plan
  gets " (this cell)" after a name the directory has as well.
- **An empty kind on the directory empties nothing:** without any plan, prefix, special number or email there, the cell's
  own stay. No number format there: the cell's goes on. Another one: companies that followed the cell's get
  it as their own. The currency comes with the directory's first price.
- **Set on the directory before a cell joins**, since the cell's own are replaced without asking: the platform limits, the
  date format and clock, reworded emails; and what would refuse the copy (above): classes, prefixes, special numbers, currency.
- **Leaving** (`directory_leave()` on the cell, also when the directory is lost or has removed it): every copied row and value
  becomes the cell's own, as it was last copied, and can be changed there again. Joining another directory, also one made
  anew at the same address (another authority), does the same with what the last one decided. No name is freed or changed; the directory keeps them for the cell until it removes and
  releases it. The nginx of each app server stops trusting the directory by itself (below).
- A directory that is its own cell copies nothing from itself.

**A first cell hands its settings up** (`QPBX.Directory.HandUp`, `Core.HandedUp`, G-8; the steps for an admin and the way out of each cut: `docs/DIRECTORY.md`):
- **What:** the settings below and above as the cell's own export has them, and of each reseller also its domain, mail password, logos, onboarding, discount, and its
  counts of companies, extensions and numbers (its first share of the calls goes by them) and its
  admins' id, name, email, language and notification choices. Never a password, second factor, passkey or API key.
- **How:** the token begins its secret with `first.`, so the cell asks its admin before it joins. `hand_up` of the cell's row is `awaited` until everything is
  written, then `done`: while `awaited` the heartbeat names no settings, so the cell never copies an empty directory. The body goes in parts of 600 kB, kept in
  memory (`children/0`) until the last; then one transaction with the cell's row locked: `there/1` again, every row through its changeset, then this
  directory's export must be the same as the one received, else nothing is written and the kinds are named. The resellers are let into that cell; their slugs,
  domains and admins' emails leave its part of the index. Audited on both sides (`directory.cell_handed_up`, `directory.handed_up`).
- **After it** the usual copy brings the same back. A reseller copied that was the cell's own is `moved` there: it keeps its addresses, its own domain until this directory
  has a certificate for it, and stays when the cell leaves.
- **Its admins** keep their account in the cell, with password and second factor, beside the one here with the same id (`handed_up` on both sides). Entering with a
  pass opens that account. The heartbeat lists them with `own`: removed here, or their reseller taken out of the cell by an admin (`resellers_out` of the cell's row), they go there too, but not for another
  email, nor since a cell removed and back has none of its resellers, nor when the directory refuses the cell. Its answer's `finished` (`id`, `email`) are those with a password and a second factor here: the cell's lose theirs
  and are copies from then on, under that email. Leaving makes them the cell's own again, without a password. A pass says `handed_up` too, so that one made again there is one of them. Their emails count here only, and
  not against users of that cell. An admin the cell gave the reseller while it was out of the directory is not listed: they stay its own, as below.
- **Restored to before it** (`hand_up` is `awaited` again), the directory names nobody as `gone` and no settings: the cell keeps what it has.

**Resellers** (`Core.SharedResellers`, `QPBX.Directory.Resellers`, G-5): made and changed on the directory only, a kind of the
settings above.
- **What:** name, short name, plans, limits, suspension, product name, support contacts, mail server and sender. Not its own domain,
  onboarding or admins. The mail server's password and the logos are not in the settings, only a mark (keyed with
  `:token_secret`) that is another with each of them. A cell asks for them one by one (a logo has 512 KB, an answer 1 MB),
  for resellers with a company in it whose mark is not the one it took last: after each heartbeat, so also within a minute
  of a first company, and again until all came (a warning in the log names the reseller). Between a new mail server and its password
  the cell uses the old password.
- **Its cells** (`directory_reseller_cells`): only a cell chosen on the reseller's page here gets them, and only those are on its admins'
  home page. The list is not in the settings. A cell refused keeps what it has, and asks again with each heartbeat (the warning
  in its log): choose the cell before the reseller has a company there. Removing a cell takes it off every reseller's list, so
  invited again it is chosen anew.
- **A change acts as one typed in the cell** (`Core.Suspension.follow/1`): a suspension ends sessions, refuses keys and
  calls; a calls limit reaches call control. A plan taken from it while a company here is on it: the company keeps it.
- **In the cell** a copy cannot be changed, suspended, branded, given admins or deleted, nor a new reseller made. An admin the cell
  itself had for it can still be removed there. Companies
  under it, its numbers and API keys are the cell's. A reseller the cell had before stays its own and changeable, unless it was handed up (above).
- **Refused** is a copy with a name or short name that a reseller or company of the cell's own has (the text says which), and one
  of the same id as the cell's own with companies whose limits or suspension differ (after leaving a directory).
- **Removed there:** the copy stays as last copied, shown as removed, until it has no company, number or day to be billed here;
  it goes with the next heartbeat. The directory refuses deleting one only for companies in its own
  database, not by the cells' counts.
- **Limits over the cells** (`ResellerUse`, G-6): each heartbeat gives the companies, extensions and numbers of each copied reseller
  (`resellers`: `id`, `tenants`, `extensions`, `numbers`; 500 at most, more in further heartbeats; 429 `busy` while another request
  of the cell is at the directory: the cell sends it again, for 15 seconds). The directory keeps them in
  `directory_reseller_cells`, only for a reseller that may be in that cell, and answers for each of those what it has elsewhere, the
  directory's own included. The cell keeps that on its copy (`elsewhere_*`) and adds it where Core checks the limit, under the same
  lock. Accepted: two cells may together go over within about two minutes (a count goes with one heartbeat of a cell and comes with the next of the other); a silent cell counts with its last numbers; with the
  directory down the last totals hold; a cell can overstate its counts, for resellers let into it only. Counts go with a removed cell
  or one the reseller is taken out of; leaving the directory sets the totals to 0, and so do an answer that does not name the reseller (it
  may not be in this cell) and its removal there. An answer without the field (an older release), of another shape or about others
  changes nothing. On the directory itself its own limit check sees only its own companies (those from before it became one): moving
  one under a reseller there does not look at the cells' totals.
- **Calls at once** (`CallShares`, its rules in `Sharing`, G-7) are one limit over all cells, given out in shares that never add up to
  more than it. A cell's call admission goes by its own share, in memory, and asks nobody.
  - **The directory's rows** (`directory_call_shares`: reseller, cell): `share`, the most the cell may believe it has; `grant`, the
    number of the last raise (`raised_at`); `used`, its calls, and `asking`, whether it needs more, as it said last (`heard_at`). One cell at
    a time for a reseller, all resellers of a report in one transaction.
  - **What each cell should have** is worked out at each report, not kept: (1) one for each cell with calls, that asks, or with companies of
    the reseller (`tenants` of its last count), in this order while the limit has not one for each; (2) its calls in progress; (3) what is
    free, evenly to those that ask; (4) what nobody asks for, evenly to those with companies. So a full cell beside idle ones has
    the limit less one for each other cell with companies, within two minutes. When more cells need calls than the limit has, the
    one that waits longest is next and the one that had its turn longest gives way: its calls go on, no new one starts there.
  - **The exchange:** `POST /directory/shares` beside each heartbeat for every copied reseller, and every 5 seconds at most for
    those whose share is nearly full, or that refused a call or held back a Reach call. The cell sends `calls`, `share` (at least its calls),
    `grant`, `asking` and `proof`, and is told `share`, `grant` and `proof`. A raise is written here first, with the next number; the cell takes
    more only with a number it has not had. Told less, it starts no call over it from then on, and reports again; the
    row here goes down only on a report with the row's own number. So a message lost, late or repeated gives no call twice.
    429 `busy` while another request of the cell is at the directory: sent again, for 15 seconds.
  - **`proof`:** the row's share and a keyed hash (`:token_secret`) of reseller, cell, the certificate it joined with, share and number, kept
    by the cell and sent back. A directory restored from a backup believes a number higher than its own only with it, and at most that
    share; any other is ignored, with one warning in the log per report (the cell's name and how many). Joining (also again) starts the cell's numbers over. With another
    `:token_secret` it believes none: its cells leave and join again.
  - **In the cell** the share is on its copy of the reseller (`calls_share`, `calls_grant`, `calls_proof`), for the next leader or app server.
    Emergency calls always pass, and count. A refusal is `reseller_max_concurrent_calls` with `cell_share` as its detail. A cell restored from
    a backup, with an older number, holds what it is told, not what it believes, apart from its calls in progress; until the
    first answer it goes by what it had.
  - **A cell never told a share** (let in late, just upgraded, or the first minutes after the directory is) goes by the whole limit, and
    is told nothing until there is room for its calls and one more, or for all it should have: a minute or two as a rule. After five minutes
    it is told what it really has, also when that is none (another cell holds the whole limit). Until then the reseller may pass its limit
    by that cell's calls. When the other cell is cut off or broken, removing it frees its calls. For a cell not heard of yet the
    others keep nothing free.
  - **A cell without companies or calls of the reseller** has no share. Its first company's first call can be refused for up to about two minutes
    (measured: 24 to 113 seconds), until another cell has given one up; a refused call asks for one within 5 seconds.
  - **The limit** should be at least the number of cells with companies of the reseller. With fewer, a call can be refused in one cell
    while others have calls free; the reseller's page says so when it is lower than the number of cells the reseller may be in.
  - **A cell cut off** keeps its share, and the others cannot have it until the cell is back or removed. After 150 seconds without a report
    the others share all the rest: nothing more is kept for it.
  - **A cell that always says it is full**, broken or not, keeps what the others do not use, and leaves each of them one: so that an
    honest reseller can use its whole limit in one cell. That ends when the cell is removed. It touches only resellers that may be in it
    or have a share there.
  - **A lower limit** ends no call: the shares come down as the cells give up, nobody gets more meanwhile. No limit: no shares; the
    last ones stay for when one is set again.
  - **A cell the reseller is taken out of** keeps its share until another cell asks for what it does not use, then its calls and one, and gets no
    more; also when it only says it has calls: removing the cell ends that. One without a share here (never told, or removed and
    not chosen again) is told nothing and not counted: it goes on with what it has.
  - **A removed cell's** share is free at once; invited and joined again, it starts from nothing. Its companies can still call with it until the cell leaves the directory (then the
    whole limit is the cell's alone), so together they may pass the limit by that share.
  - **A reseller removed on the directory:** its copy's share goes with it, the companies left have its last limit whole.
  - **Known limit:** calls that go on through a restart of the app are not counted afterwards (nor by any other limit on calls at once):
    the cell reports none of them, so its share can go to another cell while they last.
  - **Over the limit for a while:** a cell never told a share uses the whole limit: before its first exchange (seconds after the
    copy of a new reseller, or after an upgrade), or for as long as it or the directory is of an older release. After the
    directory's database is restored from a backup, until every cell has reported (about a minute): it believes a cell with a higher number,
    and gives nobody more until the sum fits. After a cell's is, until its first exchange. As with every
    limit, two calls starting in the same instant may both take the last place.
- **Addresses:** a reseller's own domain and default address lead to the directory, where its admins sign in with its brand on the
  page. So in a cell links of its companies use their own address, and no certificate is asked for the reseller's.
- **Leaving:** those with a company or days to be billed become the cell's own, password and logos as last copied; the others go, and numbers in
  their pool are the platform's again.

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
  In no directory the app leaves the word `none` instead, at leaving, once per start and every hour (so also on a server that was off
  then): root's job removes both files and reloads nginx, and does nothing when there are none.
- **Not through the directory:** Unify phones (`/DeploymentService` names the MAC only in the body): give them the
  cell's own address. Nor any page of a cell's portal: they would share the web origin of the platform's pages here.
- **Signing in** (`QPBX.Web.SessionController`): `/login` asks for the email only, and the page
  after leads to the same path on `login_cell/2`'s address, the email in the fragment, where the cell's page takes it
  from. That page, on the cell's shared address, links back here ("Use another email") for one mistyped. `/platform/login`
  and `/reseller/login` sign in here, with password and second factor (the reseller page says that admins of a reseller kept in one
  cell sign in at that cell's own address, to everyone, so it shows nothing about an email); a cell's link here ("Sign in on the directory"). The links a cell makes (setup, voicemail audio, alerts, single sign-on) are
  on the company's own address or the cell's.

**Entering a cell** (`QPBX.Directory.Passes`): platform admins and resellers' admins have their password and second factor
on the directory only, so a cell broken into gives nobody else's login.
- **The pass:** 32 random bytes, kept as a SHA-256; for one cell, good once and for 30 seconds, only while the session it was
  asked in is live, the reseller not suspended and one that may be in that cell (looked at when it is given and when it is used). "Open" on Platform > Cells or a reseller's home page leads to the cell's
  `/enter` with the pass in the fragment; a click there sends it, and the cell asks `POST /directory/pass` with its
  certificate. The answer: pass id, kind, id, email, name, locale, reseller id, the version of the terms they accepted, page. Every refusal is the same 422 `invalid_pass`.
- **In the cell:** `take_pass(token)` (`{:error, :invalid_pass | :unavailable}`), then `enter(person, meta)`
  (`Core.enter/2`): the account row with the directory's id and `from_directory`, without password or second factor, and a
  session marked with the pass. The cell's own list of admin addresses still applies, and it asks for no second factor. An email
  one of the cell's own admins has: two accounts, each its own.
- **The page:** the directory builds it from a fixed list of kinds and an id (`QPBX.Web.CellPage`), and the cell takes only a path on
  its own such list, else its first page.
- **The end:** each heartbeat lists the sessions begun with a pass (`sessions`: pass `id`, `used` in the last minute; 500 at
  most, more in further heartbeats); the answer's `ended` are over here (signed out, run out, account removed, reseller suspended,
  or no pass of that cell) and end in the cell; those in use keep the session here in use. Up to a minute late. With the
  directory out of reach they go on under the cell's own idle and longest time.
- **People no more there:** each heartbeat also lists the accounts made this way (`accounts`: `id`, `kind`, `email`; 500 at most); those in
  the answer's `gone` were removed on the directory, have another email there, or are of a reseller that may not be in this cell. The
  cell deletes them with their sessions (audit `directory.account_removed`), so they get no more alerts; they are made
  again when they enter, and keep their notification choices. Nobody is removed when the directory is down, does not answer
  the field (an older release) or names an account it was not asked about, nor who entered while it was asked.
- **Leaving** removes these accounts and ends their sessions in the cell. The audit log keeps their names, their API keys go on.
- Passes are deleted a day after they expire (`Passes.Prune`, nightly): no session lasts longer than 12 hours.

**The cells' days for billing** (`BillingDays`, G-7; `docs/BILLING.md`, Over several cells): on the directory `BillingDays.Collect` (Oban
cron, hourly, queue `calls`) asks one cell after the other `POST /cell/days` (`from`, `to`; a week and 10,000 rows at most, whole
days, none that is not two days over) for what it has not given yet, by `Questions.ask_cell/3`.
- The answer: `since` (the first month the directory bills it), `through`, `days`, `own` (the companies the cell bills itself in that
  month), `approved` (month and company of the cell's own approved statements) and `discounts` (of companies without a reseller, now). `DayAnswer` reads it whole or not at all: ranges, dates within those asked for, a percentage by its text.
- A company is left out, and its month waits, when its days came from another cell the directory still knows or the directory itself, when the index has
  it elsewhere (before any of its days are here), when its reseller may not be in that cell (nor could at any time in that month or the one before:
  `directory_reseller_months`, noted every hour and with each choice of a reseller's cells; one deleted since is taken for any month from those it was let into, and from a later one of the same name: the cell sends
  its companies until it has heard of it), or when the directory does not have its
  plan. Its reseller's name is the directory's. The month is asked for again for as long as it waits: this one and last every hour, older ones once a day. One round
  runs at a time and begins no further month of a cell after five minutes; the next goes on from there. Nothing is kept of a cell removed meanwhile.
- A cell that is silent, broken or older keeps its months open, with the reason; the others go on.
- `cells_left_over/0`: removed cells with days that can be dropped, by whole months (`QPBX.Billing.LeftOver`); `drop_days(cell_id, actor)` drops them.
- After an admin refused months a cell claims, the first question of each round has `own_before`, the month before which the cell bills itself; it answers a later `since` from then on.

**Tables:** `directory_passes` and `directory_reseller_cells` (which cells, and the last counts; above), `directory_reseller_months` (which could be in a cell in a month), `directory_call_shares` (Calls at once, above), `directory_refusals` (on a cell, below), `directory_entries` (the index: a kind and value once, its cell, the organization's id there),
`directory_cells`, `directory_authority` (one row: the directory's own certificate authority,
made when first asked for: by Ansible, before nginx), `directory_membership` (one row, on a cell). Private keys are encrypted with the
vault; they stay in the database of the installation that made them.

**Events:** none emitted. Consumed: `LimitReached`, in a cell (a call refused for its share: ask for more).

**Gotchas:**
- An installation with companies never becomes the directory (`directory_authority()` refuses, and with it the playbook): it becomes the first cell of a new one.
- Accepted: when a cell joins, some of the emails nobody has move to it, and whoever asked for them before and after
  knows that they have no account (one that a cell has never moves for that). An email added to a cell or taken out may
  change its answer too.
- A cell under the same parent domain as the directory could, broken into, set cookies there (never read any), but not
  the session's: browsers refuse a `__Host-` name from another host.
- Set plans, prefixes, currency and prices on the directory before a cell with companies joins it, unless it is the first cell and hands up its own: until they are
  like the cell's own where it matters, the cell refuses the copy and says what differs.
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
- **A directory with a standby** has two addresses under one name (`docs/DIRECTORY.md`, The standby); more are not asked. `Client` asks the one that answered
  last, then the other when it does not answer in its part of the time (connected in 2 seconds, half of the request's limit) or
  answers with a 5xx: so a request may arrive twice, and everything a cell asks must bear that. The certificate is checked by the name at both.
- Joining shares the sign-in forms' limit in nginx: 10 a minute from one address after a burst of 10.
- The app checks again that its own authority signed the certificate, and knows a cell by the SHA-256 of
  the whole certificate.
- A join cut off after the directory signed (its answer lost) has used the token up: remove the cell on
  the directory and invite it again.
- A cell the directory removed gets no more answers to its heartbeats: sessions begun with a pass end at the first one refused,
  and the accounts from the directory go (made again when it joins again and they enter). A cell still needs an admin of its own (`create_platform_admin`) for when the directory is down.
- A directory's person cannot make an API key in a cell: that asks for the password, which the cell does not have.
- Certificates last a hundred years, as the cell's own between its servers: removing the cell ends one.
- **Tickets:** every reservation and release carries the cell's clock in microseconds, read before its write.
  A release leaves a name reserved again since; the comparison leaves what was reserved in the ten
  minutes before it began, which may still be on its way into the database. App servers of one cell need
  the same time (NTP).
- **Reconciliation:** the leader sends the whole list after a join, with the first heartbeat that brings another `database` than
  the last (names may be lost there; each cell beats at its own second of the minute) and then every hour, beside the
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

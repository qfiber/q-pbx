# Moves (`QPBX.Moves`)

**Purpose:** a company moved from one cell of a directory to another (#10, `docs/MOVES.md`). The new cell
fetches a company while it goes on working in the old one, which then pauses it, and it is switched; its address, certificate and phones follow, and the old cell's
copy goes. The directory's pages do it (`web/live/cells/`), through `start_move/3`, `switch_move/3` and `remove_move_copy/2` of `QPBX.Directory`.

**How it goes:**
- `Follow` (on each cell's leader, once a minute, every two seconds during a switch) asks the directory which moves the cell takes part in, tells how far they are (`Check`: what stands in the way, trunks to choose, phones set up by hand), and
  keeps them in `moves`: `out` in the old cell, `in` in the new one. What the directory names no more is over (`gone`): what came is removed. While
  the directory does not answer, a move goes on.
- `Prepare` (one process per move in the cell) goes round: it compares every table with the old cell's, fetches what differs, then the files it lacks.
  Cut off anywhere, the next round (a minute later) goes on with what is missing. Once all is here, a round every 15 minutes brings it up to date.
- `Company` reads in the old cell, `Arrival` keeps in the new one: rows in `move_rows`, not in the areas' tables, so that nothing here
  serves a company that is still elsewhere; secrets under this cell's key at once; files in the storage, under the keys they had.
- `Switch`, in the old cell: when the directory says `hold`, it waits until no call or fax goes on (`Telephony.at_work/1`), pauses the company (`Core.hold_tenant/1`), and says so 10 seconds later.
  It resumes every paused company that no try names, whatever ended it, and marks one that is `moved` as gone.
- `Switch`, in the new cell: once it is held, rounds until both cells compare equal (3 at most), then in one transaction the company, what it still has to send, and as the last thing before the commit the question to
  the directory. Refused by this database: the try is given up. The answer lost: at the next look the directory says `moved`, and it is written without asking. A cell restored from
  an older backup (`copied_try`) copies again first.
- `Arrival.write/2` makes the company of the rows, all or nothing, in one transaction. `trunks`: the old cell's own trunks to the ones
  here. `{:error, {why, what}}`: `:not_this_company`, `:no_trunk`, `:refused` (table and the database's code, never the row), `:not_accepted` (table and column).
- `Accept`, in the same transaction: a broken or hostile old cell harms only the company it hands over. Every foreign key leads to the company's own rows (found in the catalog, so a
  new table is covered); no passkey, key or discount of an admin or reseller; its address, domain, trunks, AI voice agents and firewall entries as the forms take them, and so every number, login, file format and time zone that call control puts into a FreeSWITCH command, since all companies share the media servers (a new such column: a row in `Core.ArrivalCheck`). What was sent about the company to the platform's own recipients and webhooks does not go along. The directory then hands over only
  while every name written (`Core.tenant_name_digests/1`) was the company's in the old cell.

**What is outside its rows:**
- *Certificate, before the switch:* the company's address still leads to the old cell, so the authority asks there. That cell's nginx hands a question it has no answer to on to the app, which sends it to
  the new cell (`challenge_url/2`); `qpbx-acme-tenants` there gets the address from `coming_domains/0` with the old cell's host beside it, and accepts an address that leads to either. Until the certificate
  is there `certificate` stands in the way, unless the cell makes its own (`Core.TenantCertificate.issues?/0`).
- *Phones:* the view `kamailio.domains` has `moving:<address>` in the old cell: `out` while it is prepared (phones are told to register every minute), `gone` once it is switched (503, and their
  connections close). Those that fetch their settings are told to do so, and get the new cell's portal in them from the old one (`tenants.moved_address`).
- *Trunks:* the old cell no longer registers those of a company that is gone.
- *Late records* (`Late`): what the old cell wrote after the last copy (an emergency call in the pause, a call that still came there). The new cell asks once a minute for calls, their paths, recordings, voicemails and
  SIP messages since `moves.late_until`; each comes once, and one deleted here since does not come back. Once the whole company is deleted here nothing is taken, but the old cell hears that it may remove its copy.
- *Removal:* the directory says `remove` once the company arrived, and `move_keep_days` (`Core.PlatformLimits`) have passed or an admin asked, and it heard from the new cell in the last 10 minutes. The old
  cell does it when it wrote no call for 30 minutes (`Check.quiet?/1`) and the new one has fetched all late records older than that (`Late.fetched?/1`): rows, files and numbers go, its names are not released (they are the new cell's).
  The files are noted in `move_files` before the rows go, so that a restart in between leaves none; `removed` is said when the last is gone, and until then the company does not come back.

**Comparing:** each row is in one of 4,096 buckets by the MD5 of its JSON text, and a bucket has a count and a digest. Equal
digests, equal rows; so the same comparison serves the first copy, what follows it and the proof before the switch. One question brings the digests of all tables: during the pause each costs a round trip. A secret is in no digest
(each cell encrypts it differently), so the tables that have one, all small, come whole each round.

**Public API:** `challenge_url/2`, `coming_domains/0` (above); `answer(fingerprint, question, params)`, in the old cell: `"buckets"`, `"rows"`, `"files"` or, once it is switched, `"late"` of the company of `params["move"]`, only for the cell
with that certificate. **Rows come with their secrets opened, files decrypted:** for the other cell over TLS, never stored or logged.

**HTTP** (`QPBX.Web.MoveController`): `POST /move/buckets`, `/move/rows` (`table`, `buckets`), `/move/files` (`keys`; answers some of them,
4 MB or one larger, and the `missing`), `/move/late` (`since`), each with `move` and `shape` (`Company.shape/0`). 404 for anyone but the cell of that move, 409
`other_release`, 422 `invalid_request`, 503 `storage`. nginx passes another cell's certificate on for these paths only, sends at the pace
the app names (`move_mbit_per_second`, `Core.PlatformLimits`; `X-Accel-Limit-Rate`) and keeps no part of an answer in a file.

**Tables:** its own: `moves`, `move_rows`, `move_files` (every file key that came or is coming, so that a move that ends leaves none). And the one place that reads
and writes other areas' tables (DECISIONS 2026-12-31). `Tables` lists each table with a `tenant_id` as copied (with its secrets, files, trunk and
numbers the cell gives out) or left out with the reason. A new table, secret or file of a company fails
`tables_test.exs` until it is decided there. In `test/support`: `QPBX.FullCompany` makes a company with a value in every column, `QPBX.OldCell` answers
as the old cell from a copy of it.

**Events:** none. Audited in both cells: `move.started`, `move.ended`, and Core's `move.paused`, `move.resumed`, `move.gone`, `move.arrived`, `move.removed`.

**Gotchas:**
- A company goes on to a third cell only once the one before has removed its copy (`:old_copy`); back to that one it may go at once.
- `move_files` of a move that is over are removed only while the company is not in this cell.
- Both cells need the same tables and columns (`shape`), else a column the new cell does not know would be dropped in silence: 409 until both are upgraded.
- A file whose key is here already, though it did not come with this move, is another company's: the round fails and touches nothing.
- A file that the old cell cannot read either counts as `files_missing` and holds nothing up.
- One answer holds 560 MB at most, in memory on both sides: a file over about 400 MB cannot come.
- 300,000 calls (250 MB) take PostgreSQL 3 seconds to compare, on each side, and as long again for every 32 MB fetched.
- A cell that the directory removed keeps what came until it leaves the directory or joins again; the old cell gives it nothing more.
- During a pause a cell that cannot reach the directory leaves the company paused: it cannot know which side has it.
- An address needs a DNS record of its own before the certificate can be asked for, and faxes by email one more for `fax.<address>`: any record for the address ends the old cell's wildcard for the names below it.
- A phone that registered for an hour before the preparation began notices only when it registers again: begin at least that long before the switch.
- A phone that was off all the time until the copy is gone does not learn of the new cell: give it the new portal's address by hand.
- `leads_here` asks the cell's name server, which may keep the old answer for the record's lifetime.
- A cell that left the directory hears no `remove`: a gone company's copy stays there until a platform admin deletes it on its page (`LiveHelpers.left_copy?/1`).
- A paused company's people, keys and SCIM are refused as `:moving`, not `:suspended` (`Core.Suspension.let_in/1`); the copy left behind counts toward no limit and no list of the directory.
- `QPBX.Core.delete_tenant/2` leaves a company's numbers to the platform and releases its names: the old cell removes its copy with `Telephony.remove_moved_tenant/1`.
- The audit log cannot be changed by the app: the old cell's entries stay there without the company, and get new ids in the new one.

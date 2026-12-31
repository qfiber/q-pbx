# Moves (`QPBX.Moves`)

**Purpose:** a company moved from one cell of a directory to another (#10, `docs/MOVES.md`). Built so far (M-1, M-2): the new cell
fetches a company while it goes on working in the old one, and could write it. Nothing switches it yet, and no page starts a move:
`QPBX.Directory.start_move/3` on the directory does.

**How it goes:**
- `Follow` (once a minute on each cell's leader) asks the directory which moves the cell takes part in, tells how far those into it are, and
  keeps them in `moves`: `out` in the old cell, `in` in the new one. What the directory names no more is over (`gone`): what came is removed. While
  the directory does not answer, a move goes on.
- `Prepare` (one process per move in the cell) goes round: it compares every table with the old cell's, fetches what differs, then the files it lacks.
  Cut off anywhere, the next round (a minute later) goes on with what is missing. Once all is here, a round every 15 minutes brings it up to date.
- `Company` reads in the old cell, `Arrival` keeps in the new one: rows in `move_rows`, not in the areas' tables, so that nothing here
  serves a company that is still elsewhere; secrets under this cell's key at once; files in the storage, under the keys they had.
- `Arrival.write/2` makes the company of the rows, all or nothing, in one transaction (for M-3). `trunks`: the old cell's own trunks to the ones
  here. `{:error, {why, what}}`: `:not_this_company`, `:no_trunk`, `:refused` (table and the database's code, never the row).

**Comparing:** each row is in one of 4,096 buckets by the MD5 of its JSON text, and a bucket has a count and a digest. Equal
digests, equal rows; so the same comparison serves the first copy, what follows it and, later, the proof before the switch. A secret is in no digest
(each cell encrypts it differently), so the tables that have one, all small, come whole each round.

**Public API:** `answer(fingerprint, question, params)`, in the old cell: `"buckets"`, `"rows"` or `"files"` of the company of `params["move"]`, only for the cell
with that certificate. **Rows come with their secrets opened, files decrypted:** for the other cell over TLS, never stored or logged.

**HTTP** (`QPBX.Web.MoveController`): `POST /move/buckets` (`table`), `/move/rows` (`table`, `buckets`), `/move/files` (`keys`; answers some of them,
4 MB or one larger, and the `missing`), each with `move` and `shape` (`Company.shape/0`). 404 for anyone but the cell of that move, 409
`other_release`, 422 `invalid_request`, 503 `storage`. nginx passes another cell's certificate on for these paths only, sends at the pace
the app names (`move_mbit_per_second`, `Core.PlatformLimits`; `X-Accel-Limit-Rate`) and keeps no part of an answer in a file.

**Tables:** its own: `moves`, `move_rows`, `move_files` (every file key that came or is coming, so that a move that ends leaves none). And the one place that reads
and writes other areas' tables (DECISIONS 2026-12-31). `Tables` lists each table with a `tenant_id` as copied (with its secrets, files, trunk and
numbers the cell gives out) or left out with the reason. A new table, secret or file of a company fails
`tables_test.exs` until it is decided there. In `test/support`: `QPBX.FullCompany` makes a company with a value in every column, `QPBX.OldCell` answers
as the old cell from a copy of it.

**Events:** none. Audited in both cells: `move.started`, `move.ended`.

**Gotchas:**
- Both cells need the same tables and columns (`shape`), else a column the new cell does not know would be dropped in silence: 409 until both are upgraded.
- A file whose key is here already, though it did not come with this move, is another company's: the round fails and touches nothing.
- A file that the old cell cannot read either counts as `files_missing` and holds nothing up.
- One answer holds 560 MB at most, in memory on both sides: a file over about 400 MB cannot come.
- 300,000 calls (250 MB) take PostgreSQL 3 seconds to compare, on each side, and as long again for every 32 MB fetched.
- A cell that the directory removed keeps what came until it leaves the directory or joins again; the old cell gives it nothing more.
- `Arrival.write/2` reserves no name in the directory: the switch does (M-3).
- `QPBX.Core.delete_tenant/2` leaves a company's numbers to the platform and its audit entries without it: not what
  the old cell needs after a move (M-4).

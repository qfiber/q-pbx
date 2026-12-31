# Moves (`QPBX.Moves`)

**Purpose:** a company moved from one cell of a directory to another (#10, `docs/MOVES.md`). Built so far (M-1): a company's rows
read out of a cell and written into another. Nothing calls it yet.

**Public API:**
- `read(tenant_id, each)`: calls `each.(table, lines)` for every table that is copied, 500 rows at a time, in the order they are
  to be written. **A line holds the row's secrets opened** (`"secrets"`): only for the other cell, over TLS, never stored or logged.
- `write(tenant_id, parts, trunks)`: writes a company that is not here, all or nothing, in one transaction. `trunks`: the old
  cell's own trunks to the ones here. `{:error, {why, what}}`: `:unknown_table`, `:not_this_company` (a row of another one),
  `:no_trunk` (one of the old cell's own trunks without a counterpart), `:refused` (table and the database's code, never the row).
- `file_keys(tenant_id)`: its files, to be read with `Storage.get/1` and written there with `Storage.put_as/2` under the same key.

**Tables:** the one place that reads and writes other areas' tables (DECISIONS 2026-12-31). `Tables` lists each table with a `tenant_id` as copied (with its secrets, files, trunk and
numbers the cell gives out) or left out with the reason. A new table, secret or file of a company fails
`tables_test.exs` until it is decided there. `QPBX.FullCompany` (`test/support`) makes a company with a value in every column.

**Events:** none yet: the cell's caches, Kamailio and the firewall do not know of a company written here until M-3 announces it.

**Gotchas:**
- Both cells must run the same release: a column the writing side does not know would be dropped in silence (checked from M-2 on).
- `write/3` reserves no name in the directory: the switch does (M-3).
- `QPBX.Core.delete_tenant/2` leaves a company's numbers to the platform and its audit entries without it: not what
  the old cell needs after a move (M-4).

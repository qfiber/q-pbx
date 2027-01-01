# Billing (`QPBX.Billing`)

**Purpose:** what each reseller and each company without one owes a month, for an accounting system
to invoice (`docs/BILLING.md`). The plans' prices, the discounts, the companies' days, the
monthly drafts and their approval.

**Public API** (platform only; every change audited):
- `list_prices/0`, `prices(plan)` (new ones when it has none), `change_prices/2`,
  `put_prices(plan, attrs, actor)` (`billing.prices`; refused until `billing_currency` is set in the
  platform settings), `delete_prices(plan, actor)` (`billing.prices_removed`; the plan is not billed).
- In a cell of a directory the prices and the currency are the directory's (`{:error, :directory}`). `shared_settings/0`, `apply_shared_settings(content, own_plan_ids, currency_before)` (refused when a plan
  of the cell's own would be in another currency or lose its price) , `billed_plans/0` and `billed_resellers/0` are for `QPBX.Directory`.
- `list_discounts/0`, `put_discount(tenant_or_reseller, percent, actor)` (`billing.discount`; nil:
  none; `{:error, :has_reseller}` for a reseller's company). In a cell a reseller's is off what the cell bills itself only.
- `list_statements(scope, opts)` (`month`, `status`, `limit`, `before`; newest first),
  `get_statement(scope, id)`: the platform's all, a reseller's own approved ones.
- `draft_statements(month)`: works the month out from today's prices, replacing its drafts, never an
  approved one (`{:error, :no_currency}`, or `:month_not_over` before the 2nd of the next month). With several cells also `:directory` and,
  unless who wants it all the same is given as second argument, `:was_in_directory` or `{:cells_missing, names}` (below; the
  names audited as `billing.drafted_incomplete`). The days are read some companies at a time: a month may have hundreds of thousands.
  In a directory, or a cell that is or was in one, what came after a customer's approved statements of the month becomes a further draft (`further`); a statement keeps the companies that had nothing to charge (`free`), for whom a price set later makes none.
- `approve_statement(statement, actor)` (`billing.approved`): the next number, final;
  `{:error, :changed}` when the row is no longer the one given, `:approved` when it already was.
- `Statement` has a
  `Section` per company with its `Line`s; `Charges.lines/3` is the calculation (pure).

**Over several cells** (`docs/BILLING.md` has who bills which month):
- **In a cell** (`Handover`, a row per stay in a directory): `joined_directory(authority)` and `left_directory/0`, called in the
  transactions of `QPBX.Directory.Membership`, keep the first month its directory bills and the first one billed here again;
  `whose_month/1`, `directory_since/0`. `billed_here_before(month)`: the directory refused the months before, which are then `:left`. Of a month of the directory only the companies that were on a plan or under a reseller of the
  cell's own on any day of it are drafted and approved here (`Day.own`, recorded with each day; `billed_here?/1`).
  `days_for_directory(from, to)`: the answer to the directory's question, with the ids of those companies, the companies on this
  cell's own approved statements and the discounts of those without a reseller.
- **On the directory** (`Source`, a row per cell and month): `QPBX.Directory.BillingDays` brings the days with `open_cell_months/3`,
  `cell_billed_since/3`, `wanted_days/3` (an older month once a day), `take_days/4` (in place of what was given of those days; at most 10,000 companies a cell and month; of companies that moved, `yielding` are days that another cell's take the place of),
  `approved_in_cell/2`, `cell_discounts/3` (a company that moved has the one of the cell it is in now for its days in the others too), `cell_gave_none/2`, `cell_gone/1` (removed), `cells_of_days/1` and `billable_plans/0`. `over_cells?/0`: whether this is, or was, a directory with days of a cell or a cell of one.
  `days_left_over(joined)` and `drop_days(cell, actor)` (`LeftOver`; `billing.days_dropped`) are behind `Directory.cells_left_over/0` and `drop_days/2`: whole months only, none with a
  company of the cell on an approved statement; drafts with its companies are removed until they are made again. A month the cell also gave under another name (`behind`) stays too. Months a cell claims from before it was known here (`Claims`, `claimed`): `claimed_months/0`,
  `accept_months(cell_id, from, actor)` and `refuse_months/3` (`billing.months_accepted`, `billing.months_refused`; `from`: the first one the admin saw, else `:changed`),
  `cell_own_before/1`: what a cell is told after a refusal. `month_cells(month)` and `cell_missing?/1` are for the page. A month's drafts are made
  from its own days and those of cells that gave all of it, without the days a cell billed itself.

**Tables:** `billing_prices` (by plan), `billing_discounts`, `billing_statements` (names and prices
copied, no foreign keys; a reseller scope sees its own), `billing_days` (`Billing.Day`: a company's
day in its time zone; no foreign keys, so it outlives the company; on a directory also the cells', with the cell each came from), `billing_sources` and `billing_cell_discounts` (on a directory), `billing_handover` (in a cell).

**Jobs:** `Billing.Recorder` (Oban cron, hourly, queue `calls`) writes today's row of every company
and refreshes yesterday's talk time. `Billing.Drafter` (daily, 12:30 UTC) makes last month's drafts
once, from the 2nd to the 8th; on a directory each month once its cells gave all of it, and again when that changed.

**Events:** none emitted or consumed.

**Gotchas:**
- Days before the first record are never made up: billing counts from the day it is installed.
- Talk time comes from the call records (`Telephony.outbound_seconds/3`), not from `call_usage`, which the
  minute caps use: that one is counted while calls run, so it misses a call an app restart cuts loose
  and counts a group's call that a phone answered. Records from before v0.2.0-beta.6 have no class.
- A day the server was off all day has no record and is not charged.
- A company made and deleted within the same hour leaves no day.

# Billing (`QPBX.Billing`)

**Purpose:** what each reseller and each company without one owes a month, for an accounting system
to invoice (`docs/BILLING.md`). The plans' prices, the discounts, the companies' days, the
monthly drafts and their approval.

**Public API** (platform only; every change audited):
- `list_prices/0`, `prices(plan)` (new ones when it has none), `change_prices/2`,
  `put_prices(plan, attrs, actor)` (`billing.prices`; refused until `billing_currency` is set in the
  platform settings), `delete_prices(plan, actor)` (`billing.prices_removed`; the plan is not billed).
- In a cell of a directory the prices and the currency are the directory's (`{:error, :directory}`); discounts and
  statements stay the cell's. `shared_settings/0`, `apply_shared_settings(content, own_plan_ids, currency_before)` (refused when a plan
  of the cell's own would be in another currency or lose its price) , `billed_plans/0` and `billed_resellers/0` are for `QPBX.Directory`.
- `list_discounts/0`, `put_discount(tenant_or_reseller, percent, actor)` (`billing.discount`; nil:
  none; `{:error, :has_reseller}` for a reseller's company).
- `list_statements(scope, opts)` (`month`, `status`, `limit`, `before`; newest first),
  `get_statement(scope, id)`: the platform's all, a reseller's own approved ones.
- `draft_statements(month)`: works the month out from today's prices, replacing its drafts, never an
  approved one (`{:error, :no_currency}`, or `:month_not_over` before the 2nd of the next month).
- `approve_statement(statement, actor)` (`billing.approved`): the next number, final;
  `{:error, :changed}` when the row is no longer the one given, `:approved` when it already was.
- `Statement` has a
  `Section` per company with its `Line`s; `Charges.lines/3` is the calculation (pure).

**Tables:** `billing_prices` (by plan), `billing_discounts`, `billing_statements` (names and prices
copied, no foreign keys; a reseller scope sees its own), `billing_days` (`Billing.Day`: a company's
day in its time zone; no foreign keys, so it outlives the company).

**Jobs:** `Billing.Recorder` (Oban cron, hourly, queue `calls`) writes today's row of every company
and refreshes yesterday's talk time. `Billing.Drafter` (daily, 12:30 UTC) makes last month's drafts
once, from the 2nd to the 8th.

**Events:** none emitted or consumed.

**Gotchas:**
- Days before the first record are never made up: billing counts from the day it is installed.
- Talk time comes from the call records (`Telephony.outbound_seconds/3`), not from `call_usage`, which the
  minute caps use: that one is counted while calls run, so it misses a call an app restart cuts loose
  and counts a group's call that a phone answered. Records from before v0.2.0-beta.6 have no class.
- A day the server was off all day has no record and is not charged.
- A company made and deleted within the same hour leaves no day.

# Billing (`QPBX.Billing`)

**Purpose:** what each reseller and each company without one owes a month, for an accounting system
to invoice (`docs/BILLING.md`). So far (B-1, B-2): the plans' prices, the discounts, the companies' days and
the monthly drafts; approving and passing them on is B-3.

**Public API** (platform only; every change audited):
- `list_prices/0`, `prices(plan)` (new ones when it has none), `change_prices/2`,
  `put_prices(plan, attrs, actor)` (`billing.prices`; refused until `billing_currency` is set in the
  platform settings), `delete_prices(plan, actor)` (`billing.prices_removed`; the plan is not billed).
- `list_discounts/0`, `put_discount(tenant_or_reseller, percent, actor)` (`billing.discount`; nil:
  none; `{:error, :has_reseller}` for a reseller's company).
- `list_statements(month \\ nil)`, `draft_statements(month)`: works the month out from today's
  prices, replacing its drafts, never an approved one (`{:error, :no_currency}`). `Statement` has a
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
- Talk time comes from Telephony's `call_usage`, in whole UTC hours: in a time zone on the half hour,
  the hour of midnight belongs to the day before. Emergency calls have their own class, never priced.
- A day the server was off all day has no record and is not charged.
- A company made and deleted within the same hour leaves no day.

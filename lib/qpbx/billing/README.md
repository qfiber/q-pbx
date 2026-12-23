# Billing (`QPBX.Billing`)

**Purpose:** what each reseller and each company without one owes a month, for an accounting system
to invoice (`docs/BILLING.md`). So far (B-1): the plans' prices, the discounts and the companies' days.

**Public API** (platform only; every change audited):
- `list_prices/0`, `prices(plan)` (new ones when it has none), `change_prices/2`,
  `put_prices(plan, attrs, actor)` (`billing.prices`; refused until `billing_currency` is set in the
  platform settings), `delete_prices(plan, actor)` (`billing.prices_removed`; the plan is not billed).
- `list_discounts/0`, `put_discount(tenant_or_reseller, percent, actor)` (`billing.discount`; nil:
  none; `{:error, :has_reseller}` for a reseller's company).

**Tables:** `billing_prices` (by plan), `billing_discounts`, `billing_days` (`Billing.Day`: a company's
day in its time zone; no foreign keys, so it outlives the company).

**Jobs:** `Billing.Recorder` (Oban cron, hourly, queue `calls`) writes today's row of every company
and refreshes yesterday's talk time.

**Events:** none emitted or consumed.

**Gotchas:**
- Days before the first record are never made up: billing counts from the day it is installed.
- Talk time comes from Telephony's `call_usage`, in whole UTC hours: in a time zone on the half hour,
  the hour of midnight belongs to the day before. Emergency calls have their own class, never priced.
- A company made and deleted within the same hour leaves no day.

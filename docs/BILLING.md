# Billing (design approved 2026-12-23)

Q-PBX works out what each customer owes a month: each reseller, and each company without one. It
takes no payments, adds no tax and issues no invoices: an accounting system does, from the
statements' CSV or API.

## Prices

- One currency for the platform. Each plan: a price a month, extensions included and the price of
  each more, outbound minutes included, and a price a minute per destination class. The classes
  ticked use the included minutes first; the others are charged from the first minute.
- What a plan includes is apart from its limits: a limit blocks, going over what is included costs.
- A reseller pays the plan's price for each of its companies.
- A discount is a percentage off a reseller's or a direct company's whole statement, on its own line.
- A plan without prices is not billed.

## How a month is counted

- A record per company and day (its time zone): plan, extensions, suspended or not, talk time per
  class. It is refreshed every hour, so the day keeps its last state; a deleted company keeps its days.
- The month's price is charged by the day: a start, another plan, a suspension or a deletion in the
  middle counts from or to that day. Suspended days (the company's or its reseller's) are free.
- Extensions over the included: the highest day of the month, suspended days left out.
- The included minutes are by the day too. They go to the dearest ticked class first, the order that
  costs the customer least.
- Another plan in the middle: each plan for its own days, its extensions at their highest on them. A
  company moved between customers is on both statements, each for its own days.
- An amount is rounded per line to the currency's smallest unit (two decimals, or none or three
  where the currency has them).
- Minutes: the answered seconds of the call records' legs to carriers (`destination_class` in
  `/v1/calls` with `leg=all`), added up per class, then rounded up to a whole minute; also those before a
  suspension. A call counts on the day it started. Incoming, internal and emergency calls are free,
  and so is a ring group's or follow-me's call that a phone answers.

## Statements

- On the 2nd of each month (to the 8th, should the server have been off) a draft per customer; a
  reseller's has a section per company. A draft can be worked out again from today's prices and
  discounts. A customer with nothing to charge gets none.
- A platform admin approves it (Billing > Statements); approved, it has a number, one after the
  other, and never changes (prices, discounts or companies may). A month is worked out only once it
  is over: from the 2nd of the next. A draft worked out again while an admin was reading it is not
  approved until read again.
- The month's CSV holds the approved ones: a row per charge and one for the discount (negative), so
  a statement's rows add up to its total. `/v1/billing/statements` lists, works out and approves
  (platform keys). A reseller reads its own approved ones: its Statements page, CSV and API key.

## Tasks

| Task | What |
| --- | --- |
| B-1 | The currency, plan prices and discounts (portal and API), the companies' days (done 2026-12-23) |
| B-2 | The calculation and the monthly drafts (done 2026-12-23) |
| B-3 | The statements page, approval, CSV, API, the reseller's view (done 2026-12-23) |
| B-4 | Lab check: a statement matches the call records of real calls exactly (`lab/done-when/billing.mjs`; done 2026-12-23) |

Left out: payments, tax, invoices, charges per number, prices per customer, suspending for unpaid
bills, a webhook for approved statements (maybe later).

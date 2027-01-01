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

## Over several cells

In a directory of cells (`DIRECTORY.md`) the statements are made on the directory: a customer, also a reseller with companies
in several cells, gets one a month, and a further one for companies that come after it was approved.

- Each cell counts its companies' days as above. The directory asks every cell for them each hour, a day once it is over in
  every time zone and its calls are counted (two days after), and works the month out with its own prices, currency and
  its resellers' discounts. A company without a reseller has its discount in its cell, which says it with every answer: a draft
  worked out again uses the one of now.
- **Complete or not at all:** a month is drafted by itself once every cell gave all of its days, also after the 8th. Until
  then Billing > Statements names the cells that are missing and why. An admin may work it out anyway, without them (in the audit log with their names); what
  a cell gives later is added to the drafts, never to an approved statement.
- **A further statement:** when a customer's statement of a month is approved already, working the month out (also by itself) makes a new draft with
  the companies that have charges and came after its approved statements of that month, with their discount. One that was there then with nothing to
  charge stays off it, also when its plan is given a price later. It is approved and
  numbered like any other; the page, the CSV and the API (`further`) say what it is. So in a directory, and in a cell
  that is or was in one; an installation in no directory has one statement a customer and month.
- **A cell bills its own companies only.** One whose days came from another cell, or that another cell has reserved, one of
  a reseller that may not be in that cell, or on a plan the directory does not have, is left out and the month waits;
  the page says which. The cell is asked for that month again until it is settled, however late: this month and last every hour, older ones once a day. What it gives then takes the place of
  what it gave before, and a month it once gave whole stays whole meanwhile.
- **A company on a plan of the cell's own, or under a reseller of the cell's own, on any day of a month** (one the directory did not
  make) **is billed by the cell for that whole month**, as in an installation without a directory: the cell drafts those by itself
  from the 2nd, with its own price for the plan and its own discount, and names them to the directory, which drops the days it had of
  them and waits for nothing. Each day keeps whether it was such a one, so the answer never changes afterwards. A reseller of the directory with
  such a company has a statement in that cell beside the one on the directory. Billing > Statements says so in both places.
- At most 10,000 companies of one cell a month; an answer that goes over it is not taken, and the page says so. After five minutes with one
  cell the round goes on to the next, and that one's other months follow an hour later. A cell may say that it is billed here from the month before it was
  invited or joined, or from the first month a cell of its name was billed here.
- **Months from before that** (a cell removed, released and invited anew under another name says so) rest on the cell's word
  alone, so a platform admin decides: Billing > Statements names the cell and the months, 24 back at most. Accepted, they are asked for and billed
  here like any other. Refused, the cell is told with the next question that they are its own; an admin works them out there, after confirming that
  they were not billed on the directory (a cell on a release from before this has to be updated first). Until then nobody bills them, they are
  not asked for and hold up nothing. Both are in the audit log, and in the API (`/v1/billing/claimed-months`).

Who bills which month (UTC):

| What happens | Who bills |
| --- | --- |
| A cell joins | The directory from the month it joined in, all of that month; earlier ones the cell, as before |
| An existing installation becomes the first cell (`DIRECTORY.md`) | The cell for the whole month of the move, with the discounts it had: its plans were its own on a day of it; the directory from the next. On the 1st, a company with no day recorded before the move: the directory. Earlier drafts and approved statements stay the cell's |
| The cell already approved a statement for a month | The cell: the companies on it are on no statement of the directory |
| A company was on a plan or under a reseller of the cell's own on any day of the month | The cell, all of that month |
| A plan is deleted on the directory while a company in a cell is on it | The cell, from the month it hears of it (the plan is its own from then on); earlier ones the directory |
| A reseller is deleted on the directory, or taken out of a cell, while it has companies there | Deleted: the directory, from the cells it was let into, until the cell has heard of it, the cell from the month after. Taken out: the directory for that month and the next; then the month waits |
| A company moves from one cell to another (`MOVES.md`) | The directory, on one statement as if it had not moved: each cell's days, the day of the switch from the new cell, which has that day's earlier calls too; with the discount it has in the cell it is in now |
| A cell leaves | The cell from the month it left in; earlier ones the directory if it had all their days |
| A cell is removed on the directory | The months it did not give all days of: the cell, once it has left the directory too (`directory_leave`) |
| The same cell joins again in the month it left in | The directory, as if it had never left; companies recorded in between are the cell's (its plans were its own then) |
| A cell leaves and joins again later, or joins another directory | Each stay is remembered: the months of every one of them are worked out in the cell only when an admin confirms it |
| A cell is removed, released and invited anew | The directory: months it had given whole stay as they are, the others are asked for again. Under another name: those from before the month before the invitation once an admin accepts them, else the cell |
| A customer's month is approved, then more of its companies' days come, on the directory or in a cell that has left | A further statement, where they came |
| A removed cell's days are dropped (Billing, Removed cells) | The cell, once it has left the directory too; or the directory, which asks for them again, if it comes back. A month with a company of the cell on an approved statement cannot be dropped: the directory has all of it and bills the rest too. The confirmation and the result name both kinds of months. A month the cell also gave under another name, after it was invited anew, cannot be dropped either: the two together have all of it. Nothing can be dropped while a cell of that name is joined |
| A cell is lost for good | Nobody for days it did not give; remove it, so that the others' months do not wait |

In doubt nothing is drafted by itself: in a cell that has left, the months before are worked out only when an admin confirms
that the directory did not bill them. A cell's older statements stay readable there.

## Tasks

| Task | What |
| --- | --- |
| B-1 | The currency, plan prices and discounts (portal and API), the companies' days (done 2026-12-23) |
| B-2 | The calculation and the monthly drafts (done 2026-12-23) |
| B-3 | The statements page, approval, CSV, API, the reseller's view (done 2026-12-23) |
| B-4 | Lab check: a statement matches the call records of real calls exactly (`lab/done-when/billing.mjs`; done 2026-12-23) |

Left out: payments, tax, invoices, charges per number, prices per customer, suspending for unpaid
bills, a webhook for approved statements (maybe later).

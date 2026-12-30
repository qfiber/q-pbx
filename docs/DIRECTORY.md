# The directory: one portal and API for several cells (#9)

**Approved 2026-12-25. Built so far (`lib/qpbx/directory/README.md`): G-1, a directory server that cells
join; G-2, the index: cells reserve names there; G-3, the front door: the API, MCP, the event stream, SCIM and
phone provisioning reach the right cell; G-4, signing in: the directory asks for the email and sends the person
on to their cell; G-5 part 1: plans, prices, number formats and classes, limits and email texts are changed on the
directory and copied to every cell; and part 2: so are resellers, each let into the cells a platform admin chooses, while platform
admins and resellers' admins sign in once on the directory and open each cell from there; and G-6: the platform's and the resellers' pages show the
companies, live calls and health of all cells, and a reseller's limits on companies, extensions and numbers count over them; and G-7: the monthly statements, the alerts
and the audit log of all cells, a reseller's calls at once as one limit over them, and an alert for a silent cell.** The decisions it starts from are in
[CLUSTER.md](CLUSTER.md): every company lives in one cell; one portal and API for all; the directory
runs on its own server with a standby; phones and calls never depend on it.

## The idea

A cell stays what it is today: a whole Q-PBX that signs its people in, checks its API keys and serves
its pages. In front of the cells stands a small server that only answers **which cell**: it passes an API
request or a phone's on, and sends a person who signs in to their cell's own address. It never handles a call, and sees no company's calls, recordings or settings.

A single server or a single cell needs none of this and does not change.

## Finding the cell

For the API and phones, nginx on the directory asks the app beside it once per request (`auth_request`), gets the cell's
address, and passes the request there with TLS. WebSockets and uploads go the same way.

| Request | How the cell is found |
| --- | --- |
| A company's own address | DNS leads straight to the cell, not through the directory |
| A reseller's own address | DNS leads to the directory: its admins sign in there, its companies' users give their email and go on to their cell |
| `/v1`, MCP, the event stream | the key's SHA-256, or `X-Tenant` with a reseller's key |
| The shared portal, signing in | the email address, the only thing the directory asks; the browser goes on to the cell's own address for the password and everything after |
| The shared portal, signed in | not through the directory: the person is on the cell's own address |
| Phone provisioning | the MAC address; Unify phones use the cell's own address, since theirs is only in the request's body |
| Setup, voicemail and alert links, SSO's start and return | made in the cell, they lead to the company's or the cell's own address |
| SCIM | the token's SHA-256 |
| Faxes by email | the company's name in the address: its DNS leads to the cell |

A company's portal on its own address works also while the directory is down.

## What the directory holds

- **An index:** company, cell, addresses, and for keys, SCIM tokens, MACs, numbers and email addresses what
  finds them. A name or number is reserved there before a cell uses it, so it stays unique everywhere; an
  email address is in one cell, whether a user's or a reseller admin's. Keys and tokens only as hashes. A
  cell removed from the directory keeps its names until they are freed by hand, and finds nobody meanwhile.
- **What the business decides once:** platform admins, plans, resellers and their admins, prices, number
  formats and classes, platform limits, email texts. The directory is the only one that changes them;
  every cell keeps a copy and works from it, so a cell cut off goes on with the last one. A copy that would let a
  refused call through or leave a company unbilled is refused, until the directory has what it lacks.
- **Not there:** anything a company owns, and what describes a cell's machines (trunks, firewall, bans,
  media servers, backups, updates). Those stay in the cell.

A cell asks for changes over HTTPS with its own key and sends its own in the same call. With the directory
down, a cell refuses only what needs a reservation (a new company, number, phone, user or key).

## Pages and reports across cells

- **Resellers, plans:** from the directory.
- **Companies, live calls, health, alerts, audit log:** asked of every cell at once; a cell that does not answer
  is named, and the others are shown.
- **Alerts about the cells themselves** (built)**:** a cell not heard of for 10 minutes (a platform limit) is an alert on the directory. Each cell
  tells its alerts of no company with the heartbeat; the directory tells the 20 most serious in full to its platform admins, shared recipients
  and webhooks, named with the cell, and counts the rest; they are acknowledged in the cell. After three minutes without a good heartbeat the cell writes to its people itself.
- **Changes, and one cell's machines:** in the cell, on the same pages as today. A row on the directory opens its page there with a
  pass; a new company starts with choosing the cell.
- **A reseller's limits:** companies, extensions and numbers are counted in the directory: each cell sends its
  counts every minute and is told what the others have, so two cells may together go over within about two minutes. **Calls at once
  are one limit over all cells (decided):** the directory gives each cell a share, and the shares never add up
  to more than the limit. A cell checks a call against its own share, without asking anyone. It asks for
  more before the share is full, and the directory gives it what the others do not use, once they have
  given it up: all but one for each other cell with companies of the reseller, within about two minutes. A cell that is cut
  off keeps its last share, so calls never wait for the directory; until it is back or removed the others cannot have that
  share. A cell let in or upgraded late goes by the whole limit until there is room for its calls, a minute or two as a rule and five
  at most (built).
- **Statements** (built)**:** each cell counts its days as now; the directory adds them up and drafts, a month only once every cell gave
  all of it (`BILLING.md`, Over several cells: also who bills the month a cell joins or leaves in).

## Security

- The directory and each cell know each other by a certificate made when the cell joins (a one-time
  token, as for servers). A cell takes a client's address only from a request with the directory's.
- A cell can read and reserve for its own companies only: one broken into does not list the others'
  customers. It is told only so often an hour that a name is taken, and holds only so many names (platform
  limits). The directory never holds a cell's master key or signing key.
- An email address nobody has gets the same next page as any other: one of the cells, the same each time for that
  address while the cells stay the same, chosen with a secret of the directory. Accepted: when a cell joins, some
  unknown emails move to it, and whoever asked before and after knows that those have no account. The email goes to the cell in the address's fragment, which no
  server, log or referrer sees.
- Every page of a cell is on the cell's own address. Through the directory, all the cells' pages and the platform's
  would be one web origin, and one cell broken into could act there as a platform admin.
- Platform admins and resellers' admins are signed in at the directory and enter a cell with a one-time pass of 30
  seconds, written to both audit logs. No cell gets their password or second factor; signed out at the directory, they
  are out of the cells within about a minute; removed there, their accounts in the cells go too.
- A reseller may be in the cells a platform admin chose on the directory, none at first: only those get its mail server's password
  and logos, and only those its admins can open, are asked for its companies, and count towards its limits.
- A cell that always says it is full keeps what the other cells do not use of a reseller's calls, all but one for each with companies, until
  it is removed; taken out of the reseller's cells, it can still keep the share it has. Accepted, so that an honest reseller can use its whole
  limit in one cell. It takes no call another cell has in progress, and touches only resellers that may be in it or have a share there.
- What a cell answers is checked for shape and size and shown as text. A broken cell counts as one that did not answer: it cannot hide
  the others, nor show a reseller another's company as its own, and its answer is limited in bytes, rows and memory.
- New companies and numbers are made in a cell only; the directory refuses them.

## Order of work

Each lands with tests, a lab check, and a review by the reviewer and security agents.

| Step | What | Who can build at the same time |
| --- | --- | --- |
| G-1 | The `directory` role, cells joining it, certificates both ways | alone: everything stands on it |
| G-2 | The index: reservations and the cells' changes | with G-3 |
| G-3 | The front door: nginx and "which cell" for `/v1`, MCP, stream, provisioning | with G-2 |
| G-4 | Signing in through the shared portal: the email here, the rest at the cell's address; links | with G-5 |
| G-5 | Copied to the cells: part 1, plans and settings (built); part 2, resellers, their admins and platform admins (built) | with G-4 |
| G-6 | Platform and reseller pages across cells; a reseller's limits over them (built) | with G-7 |
| G-7 | Statements, alerts and audit across cells; the shares of a reseller's calls (built) | with G-6 |
| G-8 | An existing installation becomes the first cell; the standby; done-when with two cells | alone |

## Decided (2026-12-25)

1. The shared portal asks for the email first and the password on the next page: the directory never sees
   a password. Changed on 2026-12-26: the next page is on the cell's own address, and no page of a cell is passed
   through the directory (Security, above).
2. A reseller's calls at once are counted over all cells, by shares (above).
3. The platform admin chooses a new company's cell; the one with the most room is offered.
4. A cell that cannot reach the directory adds no users, phones, numbers or keys until it is back:
   otherwise the same name could be given in two cells.
5. A reseller's own address leads to the directory, not to a cell: its companies can be in several (2026-12-29).

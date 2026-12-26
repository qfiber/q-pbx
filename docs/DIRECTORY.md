# The directory: one portal and API for several cells (#9)

**Approved 2026-12-25. Built so far (`lib/qpbx/directory/README.md`): G-1, a directory server that cells
join; G-2, the index: cells reserve names there; and G-3, the front door: the API, MCP, the event stream, SCIM and
phone provisioning reach the right cell.** The decisions it starts from are in
[CLUSTER.md](CLUSTER.md): every company lives in one cell; one portal and API for all; the directory
runs on its own server with a standby; phones and calls never depend on it.

## The idea

A cell stays what it is today: a whole Q-PBX that signs its people in, checks its API keys and serves
its pages. In front of the cells stands a small server that only answers **which cell**, and passes the
request on. It never handles a call, and sees no company's calls, recordings or settings.

A single server or a single cell needs none of this and does not change.

## Finding the cell

nginx on the directory asks the app beside it once per request (`auth_request`), gets the cell's
address, and passes the request there with TLS. WebSockets and uploads go the same way.

| Request | How the cell is found |
| --- | --- |
| A company's or reseller's own address | DNS leads straight to the cell, not through the directory |
| `/v1`, MCP, the event stream | the key's SHA-256, or `X-Tenant` with a reseller's key |
| The shared portal, signed in | a cookie that names the cell (the cell still checks the session) |
| The shared portal, signing in | the email address, asked for first, on a page of its own |
| Phone provisioning | the MAC address; Unify phones use the cell's own address, since theirs is only in the request's body |
| Setup, voicemail and alert links | the cell's name in new links; older ones only on the cell's own address |
| SSO's return, SCIM | the company in the state; the token's SHA-256 |
| Faxes by email | the company's name in the address: its DNS leads to the cell |

A company's portal on its own address works also while the directory is down.

## What the directory holds

- **An index:** company, cell, addresses, and for keys, SCIM tokens, MACs, numbers and email addresses what
  finds them. A name or number is reserved there before a cell uses it, so it stays unique everywhere; an
  email address is in one cell, whether a user's or a reseller admin's. Keys and tokens only as hashes. A
  cell removed from the directory keeps its names until they are freed by hand, and finds nobody meanwhile.
- **What the business decides once:** platform admins, plans, resellers and their admins, prices, number
  formats and classes, platform limits, email texts. The directory is the only one that changes them;
  every cell keeps a copy and works from it, so a cell cut off goes on with the last one.
- **Not there:** anything a company owns, and what describes a cell's machines (trunks, firewall, bans,
  media servers, backups, updates). Those stay in the cell.

A cell asks for changes over HTTPS with its own key and sends its own in the same call. With the directory
down, a cell refuses only what needs a reservation (a new company, number, phone, user or key).

## Pages and reports across cells

- **Companies, resellers, plans, numbers:** from the directory.
- **Live calls, phones, health, alerts, audit:** asked of every cell at once; a cell that does not answer
  is named, and the others are shown.
- **One cell's machines:** the same pages as today, with the cell chosen at the top.
- **A reseller's limits:** companies, extensions and numbers are counted in the directory. **Calls at once
  are one limit over all cells (decided):** the directory gives each cell a share, and the shares never add up
  to more than the limit. A cell checks a call against its own share, without asking anyone. It asks for
  more before the share is full, and the directory takes unused calls from another cell once that cell has
  given them up. A cell that is cut off keeps its last share, so calls never wait for the directory; until
  it is back the others cannot have that share.
- **Statements:** each cell counts its days as now; the directory adds them up and drafts.

## Security

- The directory and each cell know each other by a certificate made when the cell joins (a one-time
  token, as for servers). A cell takes a client's address only from a request with the directory's.
- A cell can read and reserve for its own companies only: one broken into does not list the others'
  customers. It is told only so often an hour that a name is taken, and holds only so many names (platform
  limits). The directory never holds a cell's master key or signing key.
- An email address nobody has gets the same next page as any other.
- A platform admin is signed in at the directory and enters a cell with a one-time pass of 30 seconds,
  written to both audit logs.

## Order of work

Each lands with tests, a lab check, and a review by the reviewer and security agents.

| Step | What | Who can build at the same time |
| --- | --- | --- |
| G-1 | The `directory` role, cells joining it, certificates both ways | alone: everything stands on it |
| G-2 | The index: reservations and the cells' changes | with G-3 |
| G-3 | The front door: nginx and "which cell" for `/v1`, MCP, stream, provisioning | with G-2 |
| G-4 | Signing in through the shared portal, SSO and links | with G-5 |
| G-5 | Plans, resellers and settings copied to the cells | with G-4 |
| G-6 | Platform and reseller pages across cells | with G-7 |
| G-7 | Statements, alerts and audit across cells; the shares of a reseller's calls | with G-6 |
| G-8 | An existing installation becomes the first cell; the standby; done-when with two cells | alone |

## Decided (2026-12-25)

1. The shared portal asks for the email first and the password on the next page: the directory never sees
   a password.
2. A reseller's calls at once are counted over all cells, by shares (above).
3. The platform admin chooses a new company's cell; the one with the most room is offered.
4. A cell that cannot reach the directory adds no users, phones, numbers or keys until it is back:
   otherwise the same name could be given in two cells.

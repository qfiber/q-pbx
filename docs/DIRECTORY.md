# The directory: one portal and API for several cells (#9)

**Approved 2026-12-25. Built so far (`lib/qpbx/directory/README.md`): G-1, a directory server that cells
join; G-2, the index: cells reserve names there; G-3, the front door: the API, MCP, the event stream, SCIM and
phone provisioning reach the right cell; G-4, signing in: the directory asks for the email and sends the person
on to their cell; G-5 part 1: plans, prices, number formats and classes, limits and email texts are changed on the
directory and copied to every cell; and part 2: so are resellers, each let into the cells a platform admin chooses, while platform
admins and resellers' admins sign in once on the directory and open each cell from there; and G-6: the platform's and the resellers' pages show the
companies, live calls and health of all cells, and a reseller's limits on companies, extensions and numbers count over them; and G-7: the monthly statements, the alerts
and the audit log of all cells, a reseller's calls at once as one limit over them, and an alert for a silent cell; and G-8: an existing installation
becomes the first cell, and a standby for the directory.** The decisions it starts from are in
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

## The standby

Two directory servers in two sites and a small witness in a third: one inventory, with `qpbx_roles: [directory]` twice and
`[witness]` once. The database fails over as a cell's does ([CLUSTER.md](CLUSTER.md), Data), both servers run the app
and nginx, and the app's leader does what must be done once.

- **Finding it:** two A records for the directory's name, one per server, and nothing to change when one fails. Browsers
  and API clients go on to the other address when one does not answer; a cell's own requests do so within seconds, also for
  an answer that says the server is in trouble, and ask first the address that answered last. A reseller's own domain needs both addresses
  too (a CNAME to the directory's name does it), and a cell's firewall must let both in and out.
- **The same on both:** the secrets, the master key (or its wrapped copy), the authority the cells trust, sessions and passes.
  Files (logos) are in S3. **Its own on each:** the web certificates and the certificate its nginx shows the cells, which they know by
  its name and the authority. A certificate authority that checks a name over HTTP may ask either address: each server
  passes a question it does not know to the other.
- **What a failure costs:** measured in containers (`ci/cell/directory.py`), with the primary stopped hard or cut off from the others: the
  database moved in 29 to 36 seconds, and the sign-in page, requests with a key and what the cells ask lasted again after 39 to 53. On three real servers with the power cut: 30
  seconds, new names after up to a minute, the next heartbeat after up to 97 seconds. With the app
  of one server stopped, its visitors saw errors for 11 seconds and the cells none.
- **No answered change is lost:** a change is answered once both servers have it (Patroni's `synchronous_mode`): a sign-out, an approval, a
  removed cell or a reserved name stays so after a failover; no answered write was missing in any of these. When the standby goes away without a word, changes wait up
  to 11 seconds, until the primary goes on alone, and a new name in a cell may be refused meanwhile; pages go on. From then until the standby is back, the primary is the only copy: if
  it fails too, what it took alone is lost when it does not come back. Each change also takes the way to the other site and back.
- **Names after a failover or a restore:** the heartbeat's answer says which history the database has; when it is another one than the
  last, each cell compares its names with its next heartbeat, within about a minute, not the hour. A name that two cells have by then stays with both and is shown as a conflict.
- **A server that cannot serve refuses its visitors:** `qpbx-directory-door.service` asks its own app every 5 seconds; after three
  bad answers in a row (the app away, or a database it cannot write to) the firewall refuses HTTPS there, so a browser goes on to the other
  address, and one good answer lets visitors in again. nginx is left as it is, and port 80 stays open for certificates. The rule is in no file: a restart
  begins by asking. `systemctl status qpbx-directory-door` and its journal say what it did; `systemctl stop` lets visitors in whatever the app says.
  Certificates cannot be renewed while a dead address is in the DNS and asked by the certificate authority; they are renewed a month ahead.
- **Health and backups:** as in a cell: each server's health page is its own, there is no alert for a standby that is missing or behind
  (`patronictl -c /etc/patroni/17-main.yml list` shows it), and the first server of the inventory makes the backups of whichever is the
  primary, so there are none while it is off. Server health does not show the pair's second server.

**Not from a server with companies.** The playbook stops, before it changes anything, when a server with the role `directory` has companies, or a
database it cannot read, unless that server is a directory already: such a server becomes the first cell instead.

**Adding one to a running directory.** At a quiet hour: the directory stops for some minutes while its database moves under Patroni. No
cell joins again.

1. Two fresh Debian 13 servers. Guard the witness like the directory itself: it has a vote on which server is the primary.
2. An encrypted network between the three: the database and etcd have no encryption of their own. The playbook stops
   when `qpbx_cell_ip` of all three is not set to a private address. Your own (a VPN between the sites), or WireGuard by the role
   `cell_net`: on each server, before the run, `apt install wireguard-tools`, then as root
   `umask 077; wg genkey > /etc/wireguard/qpbx0.key; wg pubkey < /etc/wireguard/qpbx0.key`, and for each in the inventory `qpbx_wg_key` (what
   the last command printed), `qpbx_wg_address` (its address on the internet) and `qpbx_cell_ip` (its address inside, such as 10.214.0.1). UDP
   `qpbx_wg_port` (51820) must be open between them.
3. The inventory: the running directory first, then the standby and the witness. The first server gives the others its secrets and its database;
   the playbook stops, before it writes anything on any server, when a later one belongs to an installation and the first does not. Also the S3 store for the files (`qpbx_storage_type: s3`);
   the backups' settings, also when they were turned on in the portal, which cannot do it for two servers.
4. Run the playbook. The certificate checks work before the standby is in the DNS.
5. On the first server `qpbx rpc 'QPBX.Release.files_to_s3()'`.
6. The second A record, for the directory's name and the resellers' domains.

**Replacing one that is lost for good.** No cell joins again.

1. The lost one stays off: it must not come back with its old data. On a server that is left, `apt install etcd-client`,
   `etcdctl member list` and `etcdctl member remove <ID of the lost one>`.
2. A fresh Debian 13 server with the lost one's name in the inventory, its key and addresses as above.
3. The witness or the standby: the inventory's order stays. The first server: put the directory server that is left first, the fresh one after it; the
   backups are made from the new first one.
4. Run the playbook, for all three; for another address, the A record too.

Restoring: as a cell, on one fresh server alone in its inventory, then the other two again. A new version: the playbook with the new packages. Both servers restart
one after the other without waiting for the first to answer, so the page may be away for some seconds.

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
| G-8 | An existing installation becomes the first cell (built, below); the standby (built, above); done-when with two cells (passed) | alone |

## An existing installation as the first cell

The installation stays where it is, with its address, companies, phones, keys, files and master key, and becomes a cell. The directory is a
new server with an address of its own; a server that has companies cannot be made one. No call depends on any of these steps.

1. Install the directory (`qpbx_roles: [directory]`) with the same release as the installation, and its first platform admin. Make no
   plan, reseller, prefix or kind of number there: what the installation has comes up, and a directory with any of these refuses it.
2. On the directory, Platform > Cells > Invite a cell: a name, the installation's address, and "An existing installation that becomes the
   first cell". Or `qpbx rpc 'QPBX.Release.directory_invite("<name>", "https://<cell>", :first_cell)'`. It shows a token, good once and for a day.
3. On the installation: `qpbx rpc 'QPBX.Release.directory_join("https://<directory>")'`, and the token. It shows how many of each kind and
   which resellers go up, and asks for a yes; a script gives it with `:yes` after the address. When it is done the settings and resellers are the
   directory's, and copies here, read-only. Check with `directory_status()`.
4. On each reseller's page on the directory, "Send them their setup links": its admins came with name, email, language and notification
   choices, never with password, second factor, passkeys or API keys. Nobody is mailed before that.
5. Change the DNS of each reseller's own address to the directory when its admins have set up their account there. The directory then gets the
   certificate by itself, and the cell stops answering under that name with the next copy. A company's address and phones do not change.
6. Other platform admins: add them on the directory. Those of the installation stay in it, for when the directory is down.
7. `directory_status()` in the cell names the resellers' admins the directory does not have: added there between the hand-up and the first copy, or while
   the cell was out of the directory. The reseller's page in the cell marks them "This cell's own". They sign in at the cell only, and only
   there can they be removed; for one sign-in, invite them on the directory.

**Until then** a reseller's admins sign in as before, at the cell under its own address, its default one or the platform's, with the password
and second factor they have there; the page also leads to the directory, and entering the cell from there opens the same account. Once the account
on the directory has a password and a second factor (the app's codes or a passkey), the one in the cell loses both within about a minute, with its passkeys, recovery
codes, unused setup links and the sessions begun with them: from then on they sign in on the directory only, also after their second factor is reset there. The setup
link's email and the cell's sign-in page say so. API keys go on. With the directory down they cannot sign in to the cell, like all of the directory's people.

Removed on the directory, or the reseller taken out of the cell on its page there, the account in the cell goes too. A cell that was removed and has joined again
keeps these accounts, though its resellers have to be chosen for it anew before anybody can enter it. A removed admin's reseller keeps its API keys: revoke those the
person knew. Until `directory_status()` in the cell shows
when the settings were copied, an admin removed on the directory has to be removed in the cell as well.

Links in emails to its companies' people use the platform's address from the move on, which works before and after the DNS change.

**Cut off or refused**

| What happened | What is there | What to do |
| --- | --- | --- |
| No yes given | Nothing changed, the token still good | The same command again |
| Cut off while joining, the token used up | Nothing moved; at most the directory lists a cell as joined | Invite the same name as the first cell again, and join with the new token |
| Joined, then cut off or refused by the directory (it says why) | Nothing moved: the cell works with its own settings, and changes them, for as long as it takes | Put right what it says; the same command again, it asks for no token |
| The directory has it all, its answer was lost | Everything moved; the cell takes the copy with its next heartbeat, within a minute | Nothing, or the same command again |
| Given up before anything moved | | `directory_leave()` on the cell, `directory_remove("<name>")` and `directory_release("<name>")` on the directory |
| Given up after the move | | `directory_leave()` on the cell: all of it is its own again, as last copied, its resellers' admins too: those who signed in on the directory by then have no password here, and get a setup link from "Send them their setup links" on their reseller's page in the cell. One goes, whose email another reseller admin of the cell's own has by then. First remove there whoever should not come back. The directory keeps its own. To come back: `directory_remove("<name>")` there and an invitation with `:same_cell`; the copy is taken again unless something that matters differs by then |
| The directory was restored from a backup made after the cell joined and before the hand-up | The cell keeps its copies and accounts as they are; the directory has none of them | `directory_leave()` on the cell, invite the same name as the first cell again on the directory, and join with the new token |

The month of the move is billed in the cell, all of it, from the next one on the directory (`BILLING.md`, Over several cells).

## Decided (2026-12-25)

1. The shared portal asks for the email first and the password on the next page: the directory never sees
   a password. Changed on 2026-12-26: the next page is on the cell's own address, and no page of a cell is passed
   through the directory (Security, above).
2. A reseller's calls at once are counted over all cells, by shares (above).
3. The platform admin chooses a new company's cell; the one with the most room is offered.
4. A cell that cannot reach the directory adds no users, phones, numbers or keys until it is back:
   otherwise the same name could be given in two cells.
5. A reseller's own address leads to the directory, not to a cell: its companies can be in several (2026-12-29).

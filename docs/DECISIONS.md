# Decision log

Newest first. Each entry: date, what, why, alternatives rejected.

## 2027-01-02: Our address for a carrier is the trunk's, and travels in Record-Route (#128)

What: a trunk's optional `own_address`. Behind NAT, Kamailio names it to that carrier in the registration's Contact and in the
Via, Record-Route, Contact and SDP of its calls. Only on a server behind NAT (`qpbx_public_ipv4`), IPv4 only.
Why: a carrier on a private line reaches the router at an address that is neither the public one nor the server's. In FusionPBX
it is a SIP profile per carrier.
How: the trunk is known for a call's first request only. Later ones bring the address back as a parameter of our own
Record-Route, so nothing is stored per call, and calls go on after a Kamailio restart.
Rejected: choosing it by the carrier's IP address (host names, and carriers that signal from another address during a call); a
listener or FreeSWITCH profile per carrier (a playbook run for each); Kamailio's domain module, to take the address for its own (one more table).

## 2027-01-02: Any 1.x upgrades straight to any later 1.x

What: a server may skip every version between two 1.x releases. Only a new major version may ask for a step
in between (`packaging/release/upgrade-from`). `ci/upgrade/test.sh` holds us to it on every change, from
v1.0.0 and from the newest release: install, calls that fill the database, upgrade, rollback, upgrade.
Cost: a migration must work on the data of every 1.x, and may not count on a job or code of a release
in between having run; what is renamed or removed in settings stays readable until 2.0.
Why: people upgrade late, and an automatic update cannot make a stop on the way. CI only installed
fresh servers, so a migration that fails on old data showed on a customer's server first.
Rejected: a step at each minor version (an upgrade each, with its calls drained); testing every pair of
releases (the oldest and the newest find what the ones between would, at two runs).
Also: phones that do not come back do not roll an upgrade back. They return at their own pace, and a
rollback would restart their connections again.

## 2027-01-02: A woken app joins a ringing call with a leg of its own (#124)

- **What:** when an extension's desk phone already rings, its app, once woken and registered, is rung by a separate originate; its answer moves the caller to it with `uuid_bridge`.
- **Why:** FreeSWITCH cannot add a phone to a running bridge, and the desk phone must ring at once and without a break.
- **Rejected:** holding the dial until the app registers (the desk phone rings late on every call); ending the dial and dialling both again (the desk phone stops, rings again and lists a missed call); Kamailio holding the app's INVITE (dropped on 2026-12-01).

## 2027-01-01: The new cell checks a moved company, and a copy goes before the next move (#10, M-6)

- **What:** the new cell takes a moving company only when every foreign key leads to the company's own rows and its address, domain, trunks, firewall entries and every text that reaches a FreeSWITCH command are as the forms take them; the directory hands over only names that were the company's in the old cell. A company goes on to a third cell only once the one before has removed its copy.
- **Why:** row-level security and unique indexes do not stop a row of the company that points at another's, such as an address on the platform's trunk. With two old copies the first cell was told of neither its removal nor its late records.
- **Rejected:** trusting the cells of one directory (one that is broken into would reach all); keeping several copies and passing late records on from cell to cell.

## 2027-01-01: Alerts caused by an upgrade do not count against 1.0's two weeks

What: 1.0's condition, two weeks in production without a critical alert, counts faults of the running service. A critical alert that an
upgrade of Q-PBX causes (a service restarting, an upgrade that failed and was rolled back) is still sent, but does not start the two weeks again.
Why: releases come every few days during the beta, and the condition is there to show that the service is stable between them.
Rejected: counting every alert (each release could start it again); no alert at all during an upgrade (a real fault then would be missed).

## 2026-12-31: A moved company's certificate comes through the old cell, and the old copy goes when both are quiet (#10, M-4)

**What:** before the switch the new cell asks for the certificate of an address that still leads to the old cell, which sends the authority's question on to it. The old cell has the phones register
every minute while the company is prepared, and refuses them once it is gone. The new cell asks the old one for records written after the last copy, once a minute, until the copy is removed: after
some days (a platform limit, 7) or when an admin says so, but only while the new cell is well and the old one wrote no call for 30 minutes. Passkeys go on with the old cell's base domain, on the
company's address only. Numbers go with the company, never to the old cell's platform.
**Why:** a certificate asked for after the DNS change leaves phones on TLS without service for minutes, or for hours when it is refused. Registrations of an hour would keep phones away that long. A call can
end in the old cell after the last copy, and its record is the company's.
**Rejected:** the old cell's certificate and key handed over (a wildcard is everyone's there); DNS-01 for one name (needs a password for the zone); the old cell sending late records
(it would need a way into the new one); removal by a date alone (the new cell may be broken that very day).

## 2026-12-31: The directory's row alone switches a moving company (#10, M-3)

**What:** the move's row on the directory is `preparing`, `moving` (a numbered try) or `moved`; both cells ask for it, every two seconds during a try, and do what it says. The new
cell writes the company in one transaction and asks for the switch as the last thing before the commit. The old cell resumes a paused company when no try names it, and never one that is `moved`. Times are
checked when a cell asks, not by a timer. A paused company counts as a suspended one, and its changes are refused where every audited change passes (`Core.Audit`).
**Why:** one row in one database cannot say two things, so every cut line or crash ends in one of the two cells. Written before the switch, a company that the new database refuses
is found out while the old cell can still go on. Suspension already stops sign-in, keys and calls but not emergency calls; a second set of the same checks would miss one.
**Rejected:** the switch first and the company written after (a refusal then leaves it in neither); a two-phase commit over both databases (needs a path between them, and a lost
coordinator locks rows); the old cell resuming by itself after some minutes without the directory (the new one may have it already); a check at each place that changes something (hundreds, and new ones forget it).

## 2026-12-31: The new cell fetches a moving company, by comparing (#10, M-2)

**What:** the new cell asks the old one for what it lacks: every table compared by 4,096 digests, then the rows of the buckets that differ, then the files. Rows wait in
a table of the move's own until the company is switched. The old cell knows the new one by its certificate, which the directory names, and the move's id; there is no
separate ticket. Each cell asks the directory for its moves once a minute. Fetching has a pace, a platform limit (50 Mbit a second).
**Why:** one comparison gives all of it: the first copy, going on after a cut, what changed or was deleted meanwhile, and the proof at the end. A ticket would add
nothing to a certificate and an id that only the three know, and could be lost with a cut line. Rows put straight into the areas' tables would make a company that is still
elsewhere real here: its domain in Kamailio, its alerts, its bill.
**Rejected:** a log of changes in the old cell (a trigger on 69 tables); PostgreSQL's logical replication (a network path between the
databases, and secrets under the other cell's key); the old cell sending (it would need a way into the new one).

## 2026-12-31: A company moves between cells with its address, row by row

What (#10, `docs/MOVES.md`): the company keeps its SIP domain, reached by one DNS record; phones that still ask the old cell are not
passed on; the old cell's copy is locked for 7 days (a setting), then removed. `QPBX.Moves` copies the rows of every area's tables
itself, from one list, and PostgreSQL turns them into JSON and back.
Why: phones' passwords are bound to the domain. One list with a test that fails for a new table forgets nothing; an
export function in each area would be many copies of the same steps, and one forgotten column would be lost in silence.
Rejected: a new address in the new cell (every phone gets a new password); the old cell passing phones on (much more work, both
cells needed); `pg_dump` (no choice by company, and it would carry secrets under the old cell's key); logical replication (both databases open to each other).

## 2026-12-31: Kamailio counts the CSeq of calls to registration trunks

What (#16): Kamailio's `dialog` module, in memory and for registration trunks' calls only, raises the CSeq when a call is resent with the
credentials and keeps the rest of that call in step. The account in From and SRTP are choices per trunk, both off at first.
Why: RFC 3261 asks for a higher CSeq, and `uac_auth()` alone does not give one. Carriers differ on the From; SRTP offered as
required fails with a carrier that has none.
Rejected: FreeSWITCH answering the challenge (the carrier's password in dial strings and its log); SRTP on every TLS trunk;
SRTP offered as optional (carriers that require it want it as RTP/SAVP).
Known limit: a call in progress when Kamailio restarts loses the count, and the carrier may refuse our hang-up of it.

## 2026-12-31: A server behind NAT names its public address, in Kamailio

What (#104): with `qpbx_public_ipv4` set, Kamailio's IPv4 listeners advertise it, and Kamailio puts it in the Contact and SDP that
FreeSWITCH sends outside. A party with a private address gets the server's private one, also in Record-Route and in a lamp's NOTIFY. Without the setting
the configuration is the same as before. Single server and IPv4 only.
Why: small offices, home servers and clouds with 1:1 NAT have no public address on the server. Few routers lead a LAN phone to their own public address and back.
Rejected: FreeSWITCH's `ext-rtp-ip` (not used for calls that arrive over the loopback, and all come from Kamailio there); the public
address for everyone (LAN phones would depend on NAT reflection); finding the address by STUN or DNS while running (calls would change with an outside answer);
cells (each edge and media server would need its own pair).

## 2026-12-31: The documentation lives in this repository, the site builds it

What: `docs/guide/` holds the text and pictures of q-pbx.org/docs; its `README.md` is the menu, and a line without a link is a page still
to write. The site's build reads the main branch and fails on a link to nowhere.
Why: a feature and its page change in one commit, and anyone can correct a page with a pull request.
Rejected: GitHub's wiki (outside review and outside the site); the text in the site's own repository (it would fall behind the code).

## 2026-12-30: A certificate got outside Q-PBX is handed over by a command

What (#102): certificate mode `external`: the installer takes a certificate and key from two files, and `qpbx certificate` puts each
renewal in use after checking it (key, names, dates). The playbook takes the files again only when they are newer than what is in use.
Let's Encrypt over HTTP stays for the names it does not cover.
Why: the operator's tool knows when it renewed; a refused file must never replace a certificate that works, nor stop an upgrade.
Rejected: watching the operator's files (half-written ones, folders the services may not read); pointing nginx and Kamailio at them;
no Let's Encrypt at all, which would leave organizations' own domains without a certificate.

## 2026-12-30: An existing installation becomes a cell, and hands its settings and resellers up once

What (#9, G-8): the installation stays where it is and becomes the first cell of a new, empty directory, which takes its plans, settings and resellers with
the same ids in one transaction, or nothing, and only when its own export is then the same. The body goes in parts of 600 kB. The first
cell copies nothing before that. Resellers' admins are made on the directory without a password. They go on signing in at the cell until their account there has a password and a second factor;
then the cell's loses its own, for good, and is a copy like any other. Leaving gives it back without a password. An admin the cell gave the reseller while it was out of
the directory stays the cell's own: `directory_status()` names them, and only the cell can remove them.
Taking a reseller out of a cell ends its admins' accounts there; removing the cell, maybe by mistake, does not.
A reseller's own address goes on in the cell until the directory has a certificate for it. Its discount goes up too. The cell bills the month of the move.
Why: nothing is typed twice, no call, price or address changes on the day of the move, and an admin who never reads the email is not locked out.
Cost: with the directory down these admins cannot sign in to the cell; after leaving they need a setup link; both servers need the same release.
Rejected: turning the installation into the directory (its addresses, phones and keys would all have to move); copying passwords and second factors
up; one large request (nginx takes 1 MB); merging with what a directory already has; two sign-ins for one person (a password changed or a second factor reset in one place would not reach the other); ending the
cell's sign-in on the day of the move, before they have another; deleting an admin the directory never had.

## 2026-12-30: The directory's standby is a cell's data failover behind one name with two addresses

What (#9, G-8): two servers with the role `directory` and a witness in one inventory: PostgreSQL under Patroni, both apps one cluster, files in S3, no
Valkey. Both addresses are in the DNS under the directory's name. A cell asks the address that answered last and goes on to the other when it gets no answer in
its part of the time, or a 5xx. Each server has its own web certificate and front certificate, and passes on a certificate authority's question it does not know.
Why: everything but the client and that question was there and tested for cells; no DNS change and no address that moves between two sites is needed.
Patroni's synchronous mode, for the directory only: a sign-out, a removal or a name that was answered must not come undone. A server whose app is away or cannot write
refuses HTTPS by its own firewall table; the rule is measured anew all the time and in no file, so it is in nobody's way (nginx, the playbook, renewals, an upgrade).
The heartbeat's answer carries the database's timeline, and another one starts the comparison of names.
Cost: a request of a cell can arrive twice (each of them already had to bear a lost answer); a change waits for the other site, and up to 11 s when the standby
goes away without a word; while the primary runs alone it is the only copy.
Rejected: Patroni's strict mode, in which a dead standby stops every change; stopping nginx on a server that cannot serve, which an admin, the playbook or a renewal
would start again; a DNS change at each failure (slow, and one more service to depend on); an address moved by BGP or the provider (not everyone has one); copying the web
certificate between the servers, which needs a key from one to the other that `qpbx cluster` has and an inventory by hand has not; Valkey there, which nothing on a directory uses.

## 2026-12-30: The directory bills whole months, and a statement once approved stays as it is

What (#9, G-7): in a directory of several cells the statements are made there from the days the cells give, from the month a cell
joins; the cell bills again from the month it leaves in. A company on a plan or under a reseller of a cell's own on any day of a month
is billed by that cell for all of it. Companies whose days come after their customer's month was approved go on a further statement
with the same discount, only in a directory or a cell that is or was in one. A company that was there at the
approval with nothing to charge stays off it, also when its plan is given a price later. A deleted reseller's days are taken from the cells it was let into until they have heard of it.
Of a removed cell only whole months can be dropped, none with a company of it on an approved statement or
which the cell also gave under another name: the two together have all of it. Months that only a cell's word puts
on the directory (it came back under another name) are billed there once a platform admin accepts them; refused, the cell is told that they are its own.
Why: one customer gets one bill whatever the number of cells, no company is billed twice or by nobody, and what a customer was sent
cannot change under them.
Cost: a silent cell holds up the month until it is back or an admin works it out without it; now and then a customer gets two statements for a month.
Rejected: splitting a month by day between cell and directory; changing an approved statement; leaving late companies unbilled; refusing
the days of a deleted reseller, or taking them from any cell; dropping part of a month, after which the cell bills approved companies again;
taking a cell's word for months from before it was known, or passing them over in silence.

## 2026-12-30: Alerts are told by the worst they were, limited per organization, and end by themselves

What (#9, G-7): an alert keeps when it was told at each severity; holds, limits and "back to normal" go by the worst told, not by the severity of now. The hourly limit of
emails to one address counts each organization's alerts by themselves, all organizations' together up to ten times the limit, and what goes to the platform's
own people apart from what goes to the recipients of organizations and resellers. Alerts about SIP bans end a day after the last repeat, not with the ban.
Why: an alert that goes up and down is told once for each rise that is news, and each organization and the platform have their own share of emails. A phone
that keeps trying is banned again at once, so an alert that ended with the ban would come back all day.
Cost: such an alert stays open for a day after the last try; an admin of many organizations can get more emails in an hour than the limit says.
Rejected: going by the severity of now; one limit for everything sent to an address; ending with the ban.

## 2026-12-30: A reseller's calls at once are shared out, and what nobody uses goes to the cell that asks

What (#9, G-7): the directory gives each cell a share of the limit, never more than the limit together, and a cell checks a call against its own
share. Free calls go to the cells that ask; every other cell with companies of the reseller keeps one. A cell cut off keeps its share
until it is back or removed.
Why: a call must never wait for the directory, and a reseller whose calls are all in one cell must be able to use nearly its whole limit there.
Cost: a cell that always says it is full keeps what the others do not use; the first call in a cell without a share can be refused for up to
about two minutes; a cell never told a share goes by the whole limit, for five minutes at most while the directory answers.
Rejected: asking the directory at each call; the same fixed part for every cell; giving a silent cell's share to the others, which it may still be using.

## 2026-12-30: The cells' alerts and audit log are read in the cells, and the directory tells its people of a cell's own alerts

What (#9, G-7): the directory's pages of all alerts and of the audit log ask every cell each time and keep nothing. The alerts about a cell itself, of
no company, come with its heartbeat: the directory tells the 20 most serious in full to its platform admins, counts the rest in one more alert, and tells that a cell is
silent; the cell then writes about those 20 to its own admins only. After three minutes without a good heartbeat the cell tells the accounts copied from the
directory itself, also what was left to the directory since then and is still open. They are acknowledged in the cell, and shown on the page of all cells' alerts as the cell's, not twice.
Why: what a cell logged stays in one place, and a platform admin hears of a problem from one place, by their own choices, with the cell's name; and rather
twice after an outage than not at all.
Cost: a silent cell's entries are missing from the pages (it is named) until it is back; what the cell told while the directory was away, and is still open, the directory tells again.
Rejected: copying the alerts and audit log of every cell to the directory; every cell writing to the same platform admins; the cell staying quiet
while it is cut off from the directory; acknowledging on the directory,
which would need a way to change something in a cell.

## 2026-12-30: The terms accepted on the directory are accepted in its cells

What (#9): a platform admin's pass into a cell carries the version of the terms they accepted on the directory. When it is the cell's current one, the cell does
not ask again; when is in the directory's audit log.
Why: it is the same person, the same terms and the same operator.
Cost: a cell of another release, with other terms, still asks.
Rejected: asking again in each cell.

## 2026-12-29: A reseller's limits count over the cells by the heartbeat; changes stay in the cell

What (#9, G-6): each cell sends its counts per copied reseller with its heartbeat, is told the total of the others, and checks its own
plus theirs. The directory's pages over all cells only show; a row opens its page in the cell, whose path both sides take from a
fixed list. A cell whose answer has one row that is wrong counts as silent, whole.
Why: a cell asks nobody when it makes a company or an extension, so it works with the directory down; and one place
changes a company, its cell. Leaving out only the wrong rows would hide that the list is not complete.
Cost: two cells may together go over a limit within about two minutes; a cell can overstate a reseller's counts, only for those let
into it; an extension of a cell long silent still counts. The directory itself makes no company or number: it has no call control. A cell
with more than 10,000 companies or calls at once, ten times what a cell is made for, is not shown.
Rejected: asking the directory before each change (its failure would stop work in every cell); editing on the directory; telling
a cell totals of resellers that may not be in it.

## 2026-12-29: A platform admin chooses the cells of each reseller

What (#9, G-5 part 2): the directory keeps for each reseller the cells it may be in, none at first. Only those get its mail
server's password and logos, and only those its admins can open. Removing a cell takes it off every list. The list stays on the
directory. An account the directory has no more is deleted in the cells its person entered, and made again if they enter again.
Why: a cell needs a reseller's password only when the reseller works there, and the cell's own word that it has a company
of theirs is no proof. An account left behind would go on getting that cell's alerts.
Cost: one more step before a reseller's first company in a cell; until then its emails there have no password for its server.
Rejected: every cell getting every reseller's; following the companies a cell says it has; ending only the sessions of a removed
person; deleting anyone without the directory's clear answer.

## 2026-12-29: A reseller's address leads to the directory, and its admins sign in there

What (#9, G-5 part 2; changes 2026-12-25, where it led to a cell): in a directory, resellers' admins sign in at the directory
as platform admins do, and enter a cell with a one-time pass. A company under such a reseller has its own domain or its
default address in links, never the reseller's.
Why: a reseller can have companies in several cells, so no one cell is the right one; and a cell broken into must not
hold the password or second factor of someone who works in others.
Cost: with the directory down a reseller's address does not open; its companies' own addresses, phones and calls do.
Rejected: copying the admins' logins to every cell; choosing one cell per reseller.

## 2026-12-26: The notice is recorded as it is heard, and joined to the recording

What (#99): what the other party hears before the call is connected is recorded on their own channel, in a file of its own,
and put in front of the call's recording when that is stored. A call that turns out not to be recorded has it deleted.
Forwarded and follow-me calls play the forwarding extension's notice, only when recorded.
Why: the recording itself must show the notice was heard; only a recording of the channel does.
Cost: an incoming call's announcement is recorded for a moment before it is known whether the call is.
Rejected: putting the prompt's own file in front (it would say the notice was heard when the caller had cut it off);
recording from the first moment (menus, ringing and the voicemail too); only a line in the call's record.

## 2026-12-26: Recordings a company must keep go over its plan's storage

What (#98): a company sets the days its recordings are kept at least. Nothing younger is removed, by hand, for lack of
space or because the plan's most was lowered later. When storage is full and nothing is old enough, calls are still
recorded, over the plan, and the company's and the platform's admins get a critical alert. The company's own admins may
lower the days; the audit log has it. Without a minimum the oldest still go first, as before.
Why: a law can require recordings to be kept, and a company cannot bring one back.
Cost: the server's disk or S3 store carries what is over until the plan is raised.
Rejected: no more recording when full (the company then breaks the same law without a word); a margin above the plan (the
same, later); only the platform lowering the days (every correction would need it).

## 2026-12-26: A cell copies the platform's settings whole, or refuses them whole

What (#9, G-5 part 1): the heartbeat answers with a hash of all the settings; a cell with another one takes them whole, in
one transaction through its own changesets, or not at all. A copy never silently makes a refused call allowed, an expensive
number cheap, a risky class not risky, or a billed company unbilled: when it would, against what the cell decided itself,
nothing is written and the error says what to add or change on the directory. The cell is read-only from its first
copy on, except while the last copy was refused for such a reason: else nobody could put right what refuses it there. A plan or class only the cell has stays while something uses it, marked as its own. An empty kind on the
directory removes nothing of the cell's own. Companies that followed the cell's number format get it as their own when the
directory's differs. A cell that leaves keeps the copies as its own. An email text with its one-time link inside
another address does not refuse a copy: the cell sends its built-in text instead, so one old text stops nothing.
Why: a cell must work from its last copy, and nothing may cost a company money because the cell joined. Once a value came
from the directory, changing it is its admin's decision, as on any single installation.
Cost: a value an older cell does not know stops its copying until it is upgraded. A cell with its own prefixes, classes or
currency joins only after the lists are made alike by hand. Limits, date format, clock and emails are replaced without
asking, and noted in the audit log.
Rejected: merging the cell's rows into the directory's (nobody would know whose rule a call follows); a "take it anyway"
(it would be pressed); sending single changes (one lost leaves a cell different for good); a table of versions on the
directory (the hash needs none); converting prices.

## 2026-12-26: No page of a cell's portal goes through the directory

What (#9, G-4): the directory asks for the email and sends the browser to the cell's own address (changes 2026-12-25,
where it passed every request on). The session cookie takes the `__Host-` prefix, so a cell cannot set it for the
directory.
Why: passed through, all cells' pages and the platform's would share one web origin, and one cell broken into could
act as a platform admin.
Accepted: when a cell joins, some unknown emails move to it and are then known to have no account; everyone signs in
once more after the upgrade.
Rejected: a cookie naming the cell, with nginx passing the portal on; a redirect after the form (Chrome holds it
against `form-action`, which would have to name the cells).

## 2026-12-26: Plans limit users and API keys, with a default

What: `max_users` (1,000) and `max_api_keys` (100) in every plan; empty is no limit, as with the others. Existing plans
get the default, or their largest company's count when that is higher. Disabled users and expired keys count.
Why: any admin of a company, or its single sign-on, makes them without end, and in a directory each takes one of the
names its cell may hold.
Rejected: no default, as the other limits have (nobody would set it); a limit for resellers' own keys (the platform
chooses its resellers).

## 2026-12-26: The directory passes a request on only where nobody disputes it, and shields its portal from the cells

What (#9, G-3): a key follows `X-Tenant` to another cell only when exactly one cell holds that organization and
the key's own cell has nothing of it. A cell gets no cookie of the visitor's; what it answers runs in a sandbox,
sets no cookies and loses the headers that act on a whole site. The cells know the directory's nginx by the
subject of a certificate the directory's authority signed, a name no cell can have.
Why: a cell may claim any organization, and one broken into must reach neither the other cells' keys nor the
sessions of the shared portal.
Cost: the front's key cannot be revoked at the cells; only a new authority ends it, and every cell joins again.
Clients with an expired or weak certificate get 400 on everything but phone settings, on the directory and on
every cell that has joined.
Rejected: the sandbox on a cell's answers only (it told a known MAC from an unknown one).

## 2026-12-26: A removed cell keeps its names, and a cell learns and holds only so many

What (#9, G-2): removing a cell ends its certificate and frees nothing; joining again under the same name gives
its names back; freeing them is a command of its own (`directory_release`), audited. A cell gets 1,000 "taken"
answers an hour and holds 200,000 names at most, both platform limits, counted in the database. An email is one
cell's, as a user's and as a reseller admin's. In a cell one organization uses at most 100 of those answers an
hour; the name of a removed cell is invited again only by saying it is the same cell.
Why: a removed cell's phones and customers go on, so its names given to another would be in use twice. A cell
broken into could otherwise test lists of emails and numbers against the other cells, or fill the index. The
shared portal finds the cell by the email alone, so two cells cannot both have it.
Cost: past the hourly limit the cell adds no names, free ones neither, until the hour ends (answering for
those would tell them apart); index changes run one at a time over all cells.
Open: whether a company's users and keys get a most of their own.
Rejected: freeing the names at removal; counting in memory (a restart or a second process starts again).

## 2026-12-26: A name is reserved before the write, outside its transaction, and put right every hour

What: a cell asks the directory for new names first, then writes; gives them up after the commit; and
sends its whole list after joining and every hour (#9, G-2). Each request carries the cell's own clock:
a release leaves a name reserved again since, and the hourly list leaves the last ten minutes'
reservations alone. A name two cells have is shown on the one that came second, and nothing is changed.
Why: a slow directory then holds no database lock, and a crash between the two steps costs only a name
kept too long, never the same name given twice.
Cost: after a write cut off or a lost release, the other cells cannot use that name for up to about an hour.
Rejected: asking inside the transaction (locks held while waiting); a second call to confirm each write (it
can be lost too, so the hourly list stays needed); a queue of releases in the database (the list does it).

## 2026-12-26: The directory is a role of its own, never beside another

What: `qpbx_roles: [directory]` (#9, G-1) puts PostgreSQL, the app without telephony and nginx on one server; the
playbook refuses it with any other role or server. Its authority is made before nginx is configured.
Why: a problem in one cell must not take the portal from the other cells' customers.
Rejected: the directory inside a cell; an authority made at the first join (nginx could not check yet).

## 2026-12-26: A cell is known by its certificate, and removing the cell ends it

What: the directory's own authority signs one certificate per cell (#9, G-1), for a hundred years, against a
token that works once within 24 hours. nginx passes the whole certificate on; the app checks who signed
it and compares its SHA-256. The cell checks the directory by its web certificate.
Why: the directory looks the cell up on every request, so a removal counts at once and nothing has to be
renewed on a cell nobody watches. SHA-256 of the whole certificate, because the fingerprint nginx makes
itself is SHA-1, which is broken for collisions.
Rejected: nginx's fingerprint; short certificates with renewal (a cell cut off for long would lose its
place); the token in the command (process list, sudo's log).

## 2026-12-25: The directory says which cell, and nothing more

What: `docs/DIRECTORY.md` (#9). A small server in front of the cells finds a request's cell and passes it on;
cells sign people in, check keys and serve pages as today, and keep copies of plans, resellers and
settings. Names and numbers are reserved in the directory. The portal asks for the email first. A
reseller's calls at once are one limit over all cells, given out in shares.
Why: a cell goes on whole without it, and a fault or break-in there reaches no company's data.
Cost: with the directory down, cells add no users, phones, numbers or keys, and a share held by a cell that
is cut off cannot be used elsewhere.
Rejected: signing in at the directory (it would hold every password); a limit per cell (a reseller in two
cells would get it twice); asking the directory about each call (calls would depend on it).

## 2026-12-25: In a cell the firewall says which accounts reach etcd, Patroni and Sentinel

What: on every cell server only root and the services' own accounts may connect to ports 2379, 2380, 8008,
6379 and 26379, here or on another server (the `output` chain).
Why: these services have no login, and whoever writes to them controls the database. One of the web or phone
services broken into must not be enough.
Rejected: logins for etcd and Patroni's API: more secrets on every server, readable by the same accounts
that are let in now.

## 2026-12-25: A lost cell comes back as a single server and grows again

What: `install.sh --restore` on a cell's backups makes one server with all roles; the others are invited
again (#8). `restore.yml` refuses an inventory of several servers.
Why: a cell's backup is one database, one `/etc/qpbx` and one data folder, and growing from one server
is already built and tested. Service is back after one machine, not three.
Cost: no in-place restore of a cell to an earlier time: it takes a fresh machine.
Rejected: restoring into Patroni directly (its state in etcd has to be wiped and rebuilt on three
servers, a second way to make a cell that is used only in a disaster).

## 2026-12-25: A cell's first server installs the others, over SSH and WireGuard

What: `qpbx cluster` (#8, `docs/CLUSTER.md`, Installer). Roles are given at the invitation, not on the
server that joins. No separate "new cell" install and no `cluster init`: the first invitation does it.
Why: the playbook already builds a whole cell from one place, in the right order across servers
(database, then its replica; votes together). SSH gives the pinned address, the one-time key and the
encryption without a new network service. The first server deciding the roles keeps a leaked token
from choosing them.
Cost: the first server's key is root on the others, and losing that server loses the way to change the
cell (calls go on) unless `/etc/qpbx-install` was copied.
Rejected: each server running its own Ansible with settings it is sent (no order across servers, the
secrets on every machine, a new API for it); the server list in the database (needed when it is down);
a certificate authority for every service (WireGuard covers them all at once).

## 2026-12-24: Logs leave the server; keeping them unchangeable is the log server's part

What: the audit log and the server's journal go to the syslog server the platform sets (`docs/LOGS.md`).
Audit entries carry their transaction's number and are sent in that order, only once every earlier
transaction is over; the place reached stays in the database while the export is off.
Why: root on this server can change anything kept here, so only a copy elsewhere proves something. By
time alone, an entry committed late would be skipped. An intruder who turns the export off leaves that
line behind.
Rejected: a hash chain in the database (root can compute it again); writing to S3 with Object Lock
ourselves (log servers do it, and the key would be on this server); sending the audit log with Debian's
rsyslog service (a second copy under /var/log).

## 2026-12-24: The company's directory keeps its users, not their roles or phones

What: SCIM (`docs/SSO.md`) adds, changes, disables and removes users whose email is in the company's
domains; no groups, no roles, no extensions. Its token is made by the company's own admins only.
Why: a token that could make admins would hand its holder an account past the second factor, as
with API keys; roles already follow the groups in a sign-in. A phone in an office is often shared,
and switching it off with a person's account would surprise.
Rejected: SCIM groups (a second source for roles); deleting instead of disabling (their voicemail
and history link would go); a token usable without single sign-on (no domains to hold it to).

## 2026-12-24: Single sign-on is set by the company's own admins, in the portal only

What: `docs/SSO.md`. No `/v1` route and no access for a reseller inside the company. Organization
admins keep password and second factor even when single sign-on is required. People are matched
by the provider's ID, by email only the first time.
Why: whoever sets the provider can sign in as anyone in the company; keys and resellers may not do
that elsewhere either. An admin's password is the way back when the provider is down. Email
addresses move between people, the ID does not.
Rejected: finding the company from an email typed on the login page (it tells strangers who has an
account); a plan feature for it (nobody asked); a JWT library (two algorithms, OTP does both).

## 2026-12-23: 3CX's office hours become time conditions in front of each group

What: a 3CX ring group, queue or receptionist with its own holiday, break or closed destination
gets up to three time conditions before it, and whatever pointed at it points at the first. Only
version 20 backups without a password are read.
Why: 3CX keeps hours on the destination (by department), Q-PBX in the path to it; this keeps every
way in (numbers, menu keys, overflows) following the hours, with what Q-PBX already has.
Rejected: hours on the numbers only (menu keys and overflows would ignore them); departments in
Q-PBX (nothing else needs them); asking for the backup's password (its format is 3CX's own).

## 2026-12-23: Billing counts from the call records

What: each leg to a carrier carries its number's class into its call record; a day's talk time is the
sum of those, a call on the day it started.
Why: a customer can check a statement against its records, and FreeSWITCH writes them whatever
happens to the app. `call_usage` (the minute caps) is counted as calls run: real calls showed it
billing a group call a phone answered and missing one through an app restart.
Rejected: repairing `call_usage` for billing (two counts that can differ).

## 2026-12-23: Only approved statements leave Q-PBX

What: a draft is for platform admins only. Approving gives it the next number and freezes it; the CSV,
a reseller's page and its API key hold approved ones only. What is approved is what the admin saw: a
draft worked out again meanwhile is refused.
Why: the accounting system must never get a figure that changes later.
Rejected: a credit or correction inside Q-PBX (the accounting system makes those); approving by itself.

## 2026-12-23: Billing calculates; an accounting system invoices

What: `docs/BILLING.md`. Statements for resellers and direct companies only: a plan's price a month by
the day, extensions and minutes over what it includes, a percentage off. No payments, tax or
invoices. A record per company and day, refreshed hourly, is what a month is counted from.
Why: tax invoices have their own rules in each country; the plan, extensions and suspension of a past
day were kept nowhere, and a deleted company's usage goes with it. The included minutes go to the
dearest ticked class first, which no customer disputes; the order of the calls is not kept per class.
Rejected: invoices by Q-PBX (spec phase 11 as first written); charges per number; working the month
out from the audit log.

## 2026-12-22: A reseller's API key names its company in `X-Tenant`

What: a key with `reseller_id` and no tenant. With `X-Tenant` it becomes that company's key for the
request; without it only operations marked `reseller: true` answer, everything else 403. The header
on any other key is refused. Its rate limit is the platform's. Reseller admins get their companies'
alerts in the portal; email only for the categories they tick, also when the platform made them
mandatory.
Why: an endpoint nobody thought of stays closed; a platform key sent with `X-Tenant` would
otherwise act for the whole platform; a reseller with many companies would drown in email.
Rejected: a key per company (many secrets to keep); the company in the path (every endpoint twice).

## 2026-12-22: One own domain per company or reseller, beside its default address

What: `tenants.custom_domain`, like `resellers.portal_domain`; no plan feature. The first to add a
domain has it. The default stays the SIP realm, the phones' stored address and what provisioning
writes; Kamailio reads the own domain as an alias of it. Emails link to it only once its certificate
is issued. No passkeys there: they belong to the base domain.
Why: password hashes are built on the default domain, so an alias keeps every password; a link
before the certificate would open a browser warning.
Rejected: a domains table with several each (nobody asked); proving ownership by a TXT record (a
domain that does not point here gets no certificate and does nothing); a second set of passkeys per
domain.

## 2026-12-22: A company's number is always in its reseller's pool

What: `dids.reseller_id` follows the company: giving a number to a reseller's company puts it in the
reseller's pool, and a company moved to another reseller takes its numbers along (also past that
reseller's number limit: the move is the platform's choice). Backup numbers count in the limit.
Why: one rule for who may move a number and what the limit counts.
Rejected: numbers the platform gave a company directly staying outside the pool (the reseller would
see a number in its company that it cannot move).

## 2026-12-22: A reseller works in a company through its own session

What: opening a company's portal keeps the company's id in the reseller admin's session cookie. The
`/app` pages then run with the company's tenant scope and the reseller admin as the actor; whose
company it is gets checked on every request and page event. Opening or leaving reconnects the
session's other tabs, so none keeps showing the last company.
Why: every page, export and audit entry of the company works unchanged, and no user is made there.
Rejected: a hidden user in each company (would show in its lists and outlive the reseller); the
company in every address (all `/app` links would change).

## 2026-12-22: A reseller's limits hold whoever makes the change; emergency calls pass every call limit

What: a reseller's limits are checked where the thing is made (a company, an extension by the
company's own admin, a call), not only on the reseller's pages. Audit entries carry the reseller at
the time, so a company that moves takes no history to the next one. The platform's suspension is
marked as such and only the platform lifts it. An emergency call skips the concurrent-call limits.
Why: a limit checked only on one page is no limit. A reseller's busy company must never stop
another's emergency call, and the same holds for a company's own limit.
Rejected: finding a reseller's entries by its current companies (shows another reseller's past).

## 2026-12-22: The brand is worked out in one place, field by field

What: `Core.brand/1` gives what people see: the company's (plan feature `branding`), its reseller's,
the platform's, per field; the two logos go together. Pages take it from the signed-in account, else
the address. With a brand of its own the "Q-PBX by qFiber" credit goes; the source code link stays.
Email links stay on the platform's address.
Why: one rule for pages and emails; the AGPL asks for the source offer, not our name; a custom domain
not yet pointing here would break every setup link (R-6 will know which ones do).
Rejected: an accent colour now (needs contrast checks on both themes; nobody asked yet).

## 2026-12-22: A reseller's brand is set up in a wizard, each step or the platform's

What: a reseller admin's first sign-in opens a four-step wizard (name and support contacts, logos,
portal domain, mail server). Every step saves by itself and has "Use the platform's", which empties
its fields; an empty field means the platform's. Logos are stored through Notify (which already
uses Storage, and will put them in emails), not by the web area. The portal's live socket checks
origins with a function (`QPBX.Web.Origin`) so resellers' own domains connect. Reseller admins are
their own account table (`reseller_admins`), not platform admins with a reseller id.
Why: the user asked for a wizard with platform defaults. A separate account table fails closed:
code that knows only platform admins and users refuses a reseller admin, where a flag on platform
admins would have to be checked in every place a platform admin is trusted.
Rejected: one settings page (a new reseller would not know where to start); SVG logos (they can
carry script); a fixed origin list (each new domain would need a restart).

## 2026-12-22: Resellers: the platform's plans, suspension down the tree, custom domains on top

What: the reseller tier's design (`docs/RESELLERS.md`) is approved: one reseller level between the
platform and companies, using only plans the platform ticks for it; suspending a reseller suspends
its companies, whose emergency calls still go through; reseller admins may open their companies'
portals as admin, audited; SIP stays on the company's default domain, and resellers and companies
may add custom domains as a hosting panel does (default address always works, a custom one in use
once its DNS points at the platform; Kamailio still challenges with the default domain as realm).
A company's own brand is a plan feature (`branding`).
Why: the platform keeps control of what is sold (plans, carriers, servers) while a reseller runs
its customers under its own name; HA1 hashes depend on the SIP realm, so the default domain stays
the realm and custom names are aliases.
Rejected: resellers' own plans (a second limit system to keep in step); companies working on
through their reseller's suspension (the platform could not stop an unpaid reseller); a reseller
SIP domain replacing the company's (every phone's password hash would change).

## 2026-12-22: HubSpot first, with a service key; recordings by portal link

What: the first CRM adapter is HubSpot. A company connects with a HubSpot service key (Settings >
Integrations > Service Keys) it pastes into Q-PBX, stored encrypted. Each outside call is logged
on the caller's contact; a number HubSpot does not know is logged without a contact. The note
links to the call's page in the portal, not to the audio.
Why: HubSpot stopped new private app tokens in October 2026 and names service keys as their
replacement; an OAuth app would need a listed HubSpot app and a platform secret. HubSpot plays a
recording only from a public HTTPS address, and a lasting public link to call audio is a leak
waiting; the portal link asks the reader to sign in. Creating contacts for unknown numbers would
fill a company's CRM with spam callers.
Rejected: Zoho or Odoo first; OAuth now (later, with click-to-call from HubSpot, which needs a
HubSpot calling app anyway); a long-lived signed audio URL; creating contacts.

## 2026-12-19: The beta is v0.2.0-beta.N

What: Q-PBX leaves pre-alpha as a beta; its releases are tagged `v0.2.0-beta.1`, `beta.2` and so
on, and 1.0 will be `v1.0.0`.
Why: servers compare tags as versions (`ServerInfo.newer?/2` with Elixir's `Version`, and
`qpbx upgrade` with `sort -V`). Pre-release words compare as text, so `v0.1.0-beta.1` would sort
before `v0.1.0-pre.84`: no server would be offered it. Raising the minor version keeps every beta
newer than every pre-release under both comparisons.
Rejected: `v0.1.0-beta.1` (older than the installed pre-releases); a special case in both
comparisons (two places to keep right for one rename).

## 2026-12-18: Backups are turned on from the portal, without Ansible

What: backups' settings (an S3 store or an SFTP server, the restic password) are saved in the
database from the welcome page or the Backups page, and root's `qpbx-backup-config` reads them
through the release, checks every value again, writes pgBackRest's and restic's settings, creates
the repositories, starts the timers and the first backups, and copies them into the installer's
answers. The backup role became that command plus the tools, installed on every single server
with backups off; the inventory's settings go through the same command. The portal makes up the
password and shows it once, with a tick that it is kept off the server.

Why: the engine (pgBackRest, restic, the timers) was already there; only its settings came from
Ansible, so turning backups on meant answering the installer again or running the playbook. One
command writing the configuration for both paths keeps a single copy of it.

Rejected: the playbook run by the app (root rights for the whole playbook, minutes, and a failed
run leaves the server half changed); a settings file the app writes and root reads (the app
could then name any value; the command reads them from the database through the release and
checks each); always-on WAL archiving to a no-op (pgBackRest's own archive command is set when
backups are turned on, a one-time PostgreSQL restart, done before the first backup).

## 2026-12-18: Media servers drained from the portal; never the last one

What: #31. Platform > Server health lists the cell's media servers (taking calls, drained or not
connected, channels in use) with Drain and Put back, the same function `qpbx rpc` uses, now
audited; platform keys the same through `/v1/media-servers`. Draining the last server taking calls is refused, from the portal and the command line.
Why: maintenance on a media server without a shell; a drain that leaves no server would make
every new call fail, which nobody means. Channels, not calls: the app counts them already per
server, and none left is what a restart waits for.
Rejected: counting calls with `show calls` on each server every 10 seconds (one more round trip
per server for the same answer at zero).

## 2026-12-18: The wake-up snooze is a setting; its length is said, not recorded

What: #71's last item. A snoozed wake-up call waits the company's `wakeup_snooze_minutes` (10 by
default). The message says "press five to be called again later", and after 5 the caller hears
"we will call you again in" and the number of minutes, put together by the code (in Arabic and
Hebrew a phrase, then the number, as the queue's wait). Recorded with the same voices as the set.
Why: the old recordings said "ten minutes", so the value could not change without new ones;
saying the number keeps any value right.
Rejected: one recording per allowed value (60 files per language); saying the length in the
first message too (the menu prompt is one file, and the number would need the code in it).

## 2026-12-18: Dial rules by time and PIN; a route's limits carried on import

What: a dial rule may hold only while one of the company's time conditions is open (outside
its hours the rule is passed over, so a lone allow rule then lets nothing through), and an
allow rule may carry PINs, each named for who uses it (#88). A phone dialling a number such a
rule allows is asked for one, once; the audit log names whose was used. A forward, follow-me,
a company destination or a call placed without a phone cannot type a PIN, so such a rule
refuses them. PINs are embedded in the rule (Argon2 hashes, at most 20), not a table. Imports
carry FreePBX's time groups (a time condition per route), route passwords and PIN sets, caller
ID matches (rules for the matching extensions) and prepended digits (on the company's route for
those numbers, in national form after the digits); FusionPBX's outbound routes are now read too.
Why: companies moving from FreePBX keep who may call abroad and when; time conditions and the
PIN check already exist and are reused. Embedding PINs keeps them with their rule's audit.
Rejected: a separate "override" PIN that bypasses every rule (unclear what it allows); PIN
tries over several prompts (one try, then refused, as FreePBX); putting prepended digits on the
dial rule (digits sent to a carrier belong to the route).

## 2026-12-18: The outside-line prefix is a company setting, taken off before anything else

What: a company may set digits (one or two, often 9) that phones dial before an outside number
(#87). Call control takes them off first, so dial rules, routes, admission, the record and "Try a
number" see the number itself. After the prefix only an outside number is dialled (9102 is never
extension 102); emergency numbers work with and without it; the company chooses whether outside
numbers need it. While it is set, no extension, group, room, speed dial or parking number may start
with it, and it is refused while one does. A prefix may not start with 0 (the national prefix of
most countries). Imports set it, required, when every route strips the same digits.
Why: companies moving from FreePBX or FusionPBX keep their staff's habit, speed dials and phone
keys. Taking it off at the start keeps the rest of call control unchanged.
Rejected: a per-route strip (routes are the platform's here); allowing a prefix that a company
number starts with (a call to that number would go out or never reach it).

## 2026-12-18: FusionPBX is read from an export our script writes, into the FreePBX import's model

FusionPBX has no backup format of its own worth reading (its "backup" is a raw database dump and
the whole file tree, for every domain at once). We ship `priv/migration/fusionpbx-export.sh`:
run as root on the FusionPBX server, it only reads, and writes one domain as a `.tar.gz` of
JSON rows per table (PostgreSQL's `json_agg`, the domain's rows only) and that domain's audio.
The parser turns it into the model FreePBX's parser makes, so one set of import steps
(`QPBX.Migration.Import`, moved out of `FreePBX`) carries both, with the same report. What the
export holds that this version does not carry is listed by name in the report as skipped, so
a platform admin sees all of it, not only what was taken. Rejected: reading a `pg_dump` in the
app (another PBX's whole database, every domain, parsed from SQL text); a second set of import
steps for FusionPBX (two copies of the same rules).

## 2026-12-18: An outside number goes out only when a dial rule allows it

What (the user's decision): a number no dial rule matches is blocked (before: allowed); incoming
calls stay as they were (a caller no incoming rule matches is let in). Every existing company got
one rule for everyone allowing every outside number (`+.`, "All outside numbers", by a database
migration, not audited), so its calls go on as before and its own blocks still win. A new company
starts with nothing allowed out; the dial rules page says so, and a preset "Allow all outside
numbers" is one click. The plan's destination classes still apply on top.
Why: what a company can call should be what someone chose, as on FreePBX, where a number no route
takes cannot be called. Emergency numbers never meet dial rules.
Rejected: seeding each existing company from its plan's classes (dial rules are patterns, a class
is a prefix list the platform changes; one visible rule is easier to understand and remove);
switching existing companies off until their admin adds rules (calls would stop in production).

## 2026-12-18: Emergency numbers are refused as numbers inside a company

What (the user's decision): an extension, ring group, conference room, queue, paging group or speed
dial cannot have an emergency number of the company's country ("is an emergency number"). Company
admins see their country's emergency numbers, read-only, on "Who can call what". A number made
before its emergency route is a warning for platform admins (dashboard, numbering page, the
`emergency` health check's alert). The platform is not forced to set emergency routes: the
warnings of #60 stay the only push (the user chose warnings only). The FreePBX import gives such a
number the first free one above it of the same length and reports it.
Why: a phone's call is checked against emergency numbers first, so an extension 101 in Israel can
never be reached: dialling it calls the ambulance service. FreePBX numbers extensions from 100.
The platform's number rule is now readable inside a company's transaction (row-level security
allows reading the row with no company, not writing it), as a company without its own number
format follows the platform's country.
Rejected for the import: skipping the extension (its mailbox, phone and destinations lost) or
refusing the backup (the admin would have to renumber on FreePBX first).

## 2026-12-18: FreePBX outbound routes become the company's dial rules

What: each pattern of a FreePBX outbound route becomes a dial rule for the whole company that
allows it; any other number then has no rule and is blocked, as in FreePBX (see "An outside number
goes out only when a dial rule allows it"; the first version added a rule blocking `+.`, dropped
the same day). Emergency routes take nothing. A route's prefix to strip ("9 for an outside line"),
digits it prepends, its trunk, caller ID, PIN and times are noted in the report, not carried over
(the outside-line prefix is #87, since carried over when every route strips the same digits; times, PINs, caller matches and prepended digits since carried too, #88).
Why: trunks and the digits sent to a carrier are the platform's here, so phones dial the number
itself.
Rejected: leaving routes out (the user asked for them: what a company could call is part of its
setup).
Also: Q-PBX patterns now read a bracket mixing ranges and digits (`[2-489]`), as FreePBX writes them.

## 2026-12-18: The FreePBX import carries no phones from Endpoint Manager

What: #76 is done for backups without Endpoint Manager phones. Extensions keep their SIP login and
password (said in the report when one could not be kept), so a phone that is not provisioned only
needs the server address changed; provisioned phones are added on Q-PBX's devices pages (or by CSV
with their MACs) and pointed at its provisioning address.
Why: the commercial Endpoint Manager needs Sangoma's paid license and its code is encrypted, so its
tables cannot be filled or read back in the lab; guessing their shape would import wrong keys.
The production FreePBX we migrate from has no phones in it either.
Rejected: a trial license (not available); reading the tables from their names alone.

## 2026-12-17: Operating system updates are told, never installed, by the app

What: a root service on each server writes what waits; the app reads it and can only ask for a
check (an empty file in one folder). The app decides when a check is due, so the setting is in one
place. In a cell the servers without the app are read over SSH with the firewall helpers' key,
through an account whose only command prints the result or asks for a check.
Why: installing or restarting from the portal would give the portal root rights. Debian installs
its updates nightly by itself; what nobody saw was one that fails, or a restart that is due.
Rejected: a new command in `qpbx-fwd` (it only changes the firewall, and stays that small); live
kernel patches (Debian has none for its current kernels).

## 2026-12-17: Dates are day/month/year, and a setting

What: one module (`Core.DateStyle`) writes every date people read; day/month/year and 24 hours by
default, changed for the platform or one company. A test fails when a page formats its own.
Why: raw database times (`...T04:19:06Z`) were shown, and pages disagreed. `05/12` reads as May 12 in
the United States, so a company there needs month/day/year.
Rejected: following the portal's language (English is used in countries of both orders); a choice
for each person (one more setting on every account, until someone asks).

## 2026-12-17: A refused fax email is answered by us only when its sender is proven

What: a message that cannot be faxed is accepted and answered with our own email when SPF or DKIM
proves its sender, a person wrote it, and they had fewer than the day's few; otherwise the sending
server is refused while connected. An address that keeps being refused is blocked for a while, for
mail only.
Why: the words people saw were their own mail service's, which nobody here can style. Answering an
address nothing proves would send mail to whoever was forged (backscatter) and get the server on
block lists. A block for mail alone leaves an office's phones and portal alone, and mail servers try
again for days, so a wrong one only delays.
Rejected: bounces by Postfix (it would have to keep mail, and bounce to forged addresses); counting
in Postfix's logs with fail2ban (a second place for rules and blocks); blocking an address for
everything.

## 2026-12-17: Pause reasons are names in the company's call settings

What: a company's pause reasons are an ordered list of names in its call settings; a pause stores
the name. The five every company starts with stay the keys they were, translated by the portal.
Why: reports, webhooks and past pauses keep working unchanged, and a pause of last month still says
what it was for after the list changes.
Rejected: a table of reasons with ids (renaming one would rewrite what old reports say, and it
needs a page of its own for nine words).

## 2026-12-17: One call settings record per company; the wake-up snooze stays fixed

What: the times and tries fixed in code (#71) are one row per company (`Core.CallSettings`), with
today's values as defaults and limits on each, on one page and one `/v1` resource. The snooze of a
wake-up call stays 10 minutes.
Why: they were one value for everybody, so one value per company changes the least, and one page is
where an admin looks for them. The snooze's length is spoken in the recordings ("press five to be
called again in ten minutes"), in every voice language: another length would make them wrong.
Rejected: a field on every menu, queue, room and mailbox (the same number typed many times; an
object can still get its own later, over the company's); limits wide enough for any number (a PIN
tried without end, a message filling the disk).

## 2026-12-16: A queue callback keeps its place by when the caller first joined

What: the callback is kept on the row of the caller's wait. While it waits, a process of its own
stands in the queue, ordered by when the caller first joined; offered an agent, it keeps that one
agent, calls the caller, and the answered call takes over place and agent. The caller confirms the
number by key, only numbers the company could call itself are taken, and a callback is given up after
a number of hours the queue sets.
Why: one queue and one rule for who is next, so callers on the line and callbacks cannot pass each
other, and a restart rebuilds the order from the database. The agent is kept first because a person
called back must not wait again. The number check stops a caller from making the company dial what
its own phones may not.
Rejected: calling the caller first and looking for an agent after (they would wait a second time);
a list of callbacks served apart from the queue (two orders to reconcile); asking the person who
answers to press a key first, which would keep answering machines out (one more step for every
caller; it can be added when companies meet them).

## 2026-12-16: A test call is a Reach call marked `test`

What: "Test call" places an ordinary Reach call with `test: true`, in the portal and the API. Its
number may be one of the company's extensions; the calling hours, the calls to one number and the
retries are left out. The "do not call again" list, the plan, the dial rules and fraud protection
stay, and it counts as a call of the month. Its webhooks say `test: true`. Pages follow the calls
by an event of their own (`ReachCallChanged`), which is no webhook.
Why: the company hears exactly what its customers will, and its software sees the same webhooks. The
rules left out spare the people called; here the company calls itself. Software could set `test` to
pass its company's own hours, but the company can also switch those hours off.
Rejected: rules that apply to tests too (a menu tried in the evening would ring the next morning);
playing the menu by click-to-call (no Reach call, no webhooks).

## 2026-12-16: Reach's rules are checked when a call is due, in one place

What: a Reach call is a row waiting for its time; every second the cell's leader takes the due ones
and checks the company's settings then (and once when asked for, to refuse at once). A company
starts with calling hours from 9 to 20 every day on the clock of the person called, and 3 tries to
a number a day. "Do not call again" is a tick on a menu key beside its destination.
Why: settings changed, numbers opted out and plans changed while calls wait must count, and a
restart must lose none. Defaults that keep people from being called at night are safer than none,
and the company changes them. The key keeps its destination, so the company confirms with its own
recording (an announcement).
Rejected: scheduled Oban jobs for waiting calls (rules change under them, pacing needs the whole
picture); "do not call" as a destination of its own (no place for the confirmation); several
holiday lists (one per company exists already).

## 2026-12-16: Only the platform sets a company's country

What: the country code of a company's number format is changed by platform admins and platform keys
only; the company keeps its prefixes, area code and ring tone.
Why: numbers in the company's country count as calls at home. An admin who wrote another country
there made that country's calls local: past a plan without international calls, its minute caps
and fraud protection. It also picks the company's emergency routes.
Rejected: deciding "at home" by the platform's country alone (a company really in another country
would pay for its local calls as international); refusing only plans without international.

## 2026-12-16: Reach is its own area, its calls placed by Telephony

What: `QPBX.Reach` keeps the calls a company's software asks for and their results; Telephony
places them from an Oban queue on the cell's leader and drives the answered call with the same call
process and menus as an incoming one. The outside leg is the call itself. A call is tried once: a
job cut off with its server is ended as failed, never placed again.
Why: the same split as faxes, so the rules and the list (#44, #45) grow outside call control; a
person called twice by mistake is worse than one call reported as failed.
Rejected: a separate dialler or a Lua script in FreeSWITCH (a second call control, without dial
rules, admission and minutes); giving the call to the menu through a loopback channel (two legs for
one person, with the wrong numbers and minutes on both).

## 2026-12-16: Special numbers belong to a country

What: a company whose number format has another country code than the platform's gets the special
numbers (sent as dialled) the platform set for that country, or none; companies cannot add their own.
Why: they had the platform country's list, so a number that is ordinary in their country could go
out undecided as a short number, and their own short numbers could not be dialled.
Rejected: letting companies set them (they count as calls at home, so a pattern could carry any
number past the plan's destination classes); a list for every country in the code.

## 2026-12-16: Destination classes are data

What: the kinds of numbers are rows the platform edits (`destination_classes`), not four words in
the code. A class has a fixed key, a name, its place from cheap to costly, and flags: watched by
fraud protection, allowed in new plans, used for numbers matching no prefix at home or abroad (one
class each). A plan's minutes per class are one JSON map instead of twelve columns, with the same
limit names, so companies' overrides and `limit.reached` events keep working. A plan allows exactly
what is ticked.
Why: a platform in another country, or with other prices, needs its own kinds (satellite, shared
cost, special services), and a plan with nothing ticked quietly allowed three of them.
Rejected: a table row per plan, class and period (three joins for a map read whole); renaming keys
(prefixes, plans, overrides and recorded usage name a class by its key); deleting a class in use.

## 2026-12-16: No country is built in

What: the platform picks its country (the installer's question, the inventory's `qpbx_country`, or
Numbering in the portal); until it does there is no number format and no company can be created.
A list of countries (`QPBX.Core.Countries`: calling code and prefixes from libphonenumber, ring
tones from FreeSWITCH) fills the form in and is never in force by itself. The ring tone follows
the number format's country code and can be chosen per company. "Mobiles only" comes from the
platform's mobile prefixes (since #70's second part: "only" any class with prefixes at home). The push gateway has no default address. A server already in use gets
what it ran on stored as its own settings by the migration.
Why: Israel's rules applied wherever nothing was set, and a missing setting looked like a working
one: call control read the platform's rule inside the company's scope, where it is invisible, and
used Israel's whatever the platform had saved.
Rejected: another default country; refusing to start without one (the portal is where it is set).

## 2026-12-15: An AI voice agent's address is a stranger's

What: a company names an outside AI service by its SIP address (#68). The app resolves the host at
every call, refuses inside addresses and, with TLS, connects once to check the certificate for the
host's name before the call is sent. Kamailio sends every request of the call to the address
checked (the service's Contact and Record-Route do not move it) and ignores answers over a
connection whose certificate does not name the host. The service may send its caller on (a REFER)
only to the company's extensions, ring groups and queues, never with a Replaces; a redirect (302)
is a failure. Its login travels in variables FreeSWITCH leaves out of its log and the call's record
of the dial. IPv4 services only.
Why: the address is typed by a company, so it must not reach our inside network; and whoever talks
to an agent can talk it into "transfer me to +...", which must not place calls at the company's
cost.
Rejected: checking the name in Kamailio alone (it checks authorities when it connects, not names,
and `event_route[tls:connection-out]` cannot refuse a connection in 6.0.1); the app's check alone
(the server could change between it and the call, and Kamailio reuses connections); a trunk per
agent (trunks are the platform's, and a trunk's calls cost and count as outside calls); OpenAI's or
another provider's own API (audio through the app, and keys held here).

## 2026-12-15: A phone on TCP or TLS is registered only while its connection is there

What: Kamailio drops a TCP or TLS contact within seconds of its connection closing (#56, usrloc's
`handle_lost_tcp`), reported as `expired`. A registered phone's connection may stay idle for an
hour; a dead one is found by TCP keep-alives in about 120 s, as silent UDP phones are, and
Kamailio's send timeout is 110 s (it is also the sockets' TCP_USER_TIMEOUT: at 10 s, one lost
probe or a ten-second outage would now show a healthy phone offline). A restart loads no TCP or
TLS contact again (`db_clean_tcp`).
Why: Kamailio cannot open a connection to a phone behind NAT, so calls failed while the portal
showed it online; and Kamailio itself closed quiet connections (120 s on TCP, 10 minutes on
TLS), so a phone that registers hourly and sends no keep-alives lost its connection to us.
Rejected: `event_route[tcp:closed]` (our own map from connection to login, and no few seconds'
grace for a phone that reconnects at once); a long idle limit for every connection (scanners
would hold theirs too); probes every 30 s (they would wake mobile apps more for little gain);
keeping contacts of phones with a public address (few, and they register again themselves).

## 2026-12-14: Agents' risky changes wait for an admin; the request is stored, not the effect

What: MCP write tools (#66) apply everyday changes at once; dial rules and groups, incoming
rules and recording rules (who may call where, how calls are screened, what is recorded) are
stored as the `/v1` request they would make, with the key's id, and run as that key when a
company admin approves them on the portal (expiring after a day). A company may make every
agent change wait. Approval is a portal action only, never an API one.
Why: the request runs through the same checks as any API call at approval time, so a stale
or invalid proposal fails there and is kept as refused, and a revoked key's proposals die with
it; the admin sees exactly what will run. Rejected: a scope of its own for agents (a company
can already give an agent a read-only key, or switch on approval for everything); a diff of
the record (the request is what runs; a diff could drift from it); approval through the API
(an agent holding an admin key could approve its own change).

## 2026-12-14: The MCP server runs inside the app and answers through the API

What: `/mcp` (#65, spec phase 12 step 1) is part of the Phoenix app, MCP's Streamable HTTP
transport, stateless, with our own JSON-RPC handling (four methods). Each tool is one `GET`
request to `/v1` run in-process with the caller's key; its input schema comes from the
endpoint's OpenAPI description. A company key with `read`; platform keys refused; read-only.
Why: one place for access rules: the API's scope checks, row-level security, rate limit and
output apply unchanged, and a tool cannot show what the key could not fetch; the schemas cannot
drift from the API's. Nothing to install for users. Rejected: a separate program calling `/v1`
over HTTP (an install for each user, a second process); calling Core directly from each tool
(a second copy of every controller's checks and rendering); an Elixir MCP library (young, the
main one recently forked under another licence; the part we need is small); a scope of its own
for agents (read-only needs none yet; writes, with portal confirmation, will decide it).

## 2026-12-14: Passkeys are a second factor, for the base domain, checked by `wax_`

What: passkeys and security keys (WebAuthn, #64) are a second way through two-factor
authentication beside the app's codes and the recovery codes; the password stays first. Either
meets the admins' requirement; recovery codes come with the first second factor of either kind.
The relying party is the base domain, so one passkey works on the portal and on every company's
own address. `wax_` checks registrations and signatures; attestation "none" (no authenticator
models allowed or refused); a signature count that does not go up is refused unless it stays 0.
The browser part is a small script in `app.js` driven by data attributes (the CSP stays strict).
Why: a passkey cannot be phished or typed into the wrong site, and phones and laptops have one
already; keeping the password first changes no other sign-in rule (rate limits, lockouts,
alerts). Rejected: passkeys instead of the password (a later step on the same parts, once
people use them); the portal's host as relying party (a passkey per company address);
asking for attestation (needs the FIDO metadata service, outside calls, and refuses keys for no
gain here); writing the WebAuthn checks ourselves (CBOR, COSE and the signature formats are
where mistakes hide).

## 2026-12-14: A number's carrier address: worked out, given by API, CSV and the event

What: a company number's address for carriers keeping addresses by number (E911, E112, #62) is
the location whose call-back number it is, else the company's default; worked out when asked
(`Core.number_locations/1`), not stored. `location.changed` gains `numbers` (those whose address
a location's create, update or delete moved: compared before and after). The operator reads
`GET /v1/numbers/locations` (a platform key: every company's) or the CSV.
Why: the call-back number already ties a location to a number (E-2), so no new setting; nothing
stored means nothing to fall out of step. Rejected: a location field on each number (a second
place to say the same thing); platform webhooks for now (a feature of its own: endpoints,
deliveries, the portal; the API list serves a script until an operator asks for them); a
carrier adapter (none until an operator picks a carrier with an address API).

## 2026-12-14: The location with an emergency call: set on the caller's channel per try

What: a trunk's `emergency_location` (`none` by default, `with_call`, `by_number`) decides
whether its emergency calls carry a PIDF-LO. Before each trunk is tried, call control sets
FreeSWITCH's `sip_multipart` on the caller's channel (copied to the carrier's leg) or clears it,
and puts the `Geolocation` headers in that try's dial string. The part uses FreeSWITCH's `~`
form to carry its own `Content-ID`. Civic address and point go in two `<dm:device>` elements
(RFC 5491 rule 2).
Why: the XML cannot go in a dial string (commas, quotes); each try is its own bridge, so the
channel can be set per trunk; clearing it also stops a multipart a phone sent from reaching a
carrier. `none` by default: a carrier that does not expect a multipart INVITE may refuse it, and
an emergency call that fails is worse than one without a location. Rejected: Kamailio adding
the body (call control already knows the caller and the location); a compound location in one
`location-info` (RFC 5491 advises against it).

## 2026-12-14: Emergency warnings: worked out when shown, one health check, a critical alert

What: the warnings that emergency calls may not go out (#60) are worked out each time a page or
the health check asks (`QPBX.Web.EmergencyWarnings.list/2` from Core's emergency coverage and the
trunk monitor's view), nothing stored. The health check `emergency` is an error while any is
there, and its alert `emergency_gap` (category "emergency", critical) goes to platform admins
through the health alerts already in place. Companies see their extensions and devices with no
location on the Locations page; with a default location there are none.
Why: the inputs (routes, trunks, tenants' countries, trunk status) all change elsewhere, and a
stored list would need to follow each; the health runner already checks every 10 seconds and
turns a held change into an alert. Rejected: a warning level (a company that cannot reach
emergency services is not a "degraded" detail); a separate alert source listening to trunk and
config events (the same answer, more code). The warning for a trunk sending no location while
its companies have some waits for E-3 (#61) and E-4 (#62), which add those locations.

## 2026-12-13: Telling a company of an emergency call: an alert of its own category, a phone that listens

What: an emergency call raises the alert `emergency_call` in a new category, "emergency"
(critical, for the company's admins), and rings the one extension or ring group the company
picked, every device but the caller's, the screen showing "Emergency 101 HQ"; the answered leg
dials the listen code with the portal's `qpbx_listen` mark, so no `may_listen` is needed.
Why: a category of its own lets a company send these alone to a guard desk or a webhook without
security or health noise; reusing listen (#51) keeps one way of joining a call. The caller's own
extension is left out: its phone is on the emergency call.
Rejected: a spoken message now (new recordings in English, Arabic and Hebrew go through the voice
pipeline and the owner's listening; the caller ID shows the same words meanwhile); ringing in
the call process (a slow FreeSWITCH reply would hold up the emergency call: it runs in a task).

## 2026-12-13: Where a phone is: its office network first, then its own, its extension's, the default

What: a call's location is the location whose office network holds the device's registration
address; else the device's own; else its extension's; else the company's default. A user's
"Where I am now" sets the same field an admin sets on the device (their own devices only).
Why: a network seen on the wire is the best evidence of where a phone is, and needs nobody to
remember to change anything; a hand-set location is the fallback for networks nobody listed
(home, a hotel). One field per device keeps one answer to "where did someone say it is".
Rejected: the user's choice above the network (a stale "home" would win over an office the phone
is plainly in); a separate field for the user's choice (two hand-set answers to rank); locating by
the address only at call time (the portal could not show where a phone is, and E-4 needs it).

## 2026-12-13: Emergency calls without the app use global variables in FreeSWITCH

What: the app sets one FreeSWITCH global variable per company and emergency number, holding the
dial string the router would use; the static fallback dialplan bridges it for a phone's call
when the app does not answer.
Why: one copy of the routing (the router builds the string), nothing new to install, and changes
reach FreeSWITCH at once over the event socket. The value is sent quoted: unquoted, a second `=`
makes `global_setvar` a conditional set that stores nothing. Not URL-encoded with `url_decode`
in the dialplan: that is an API call inside a variable, which `api-expansion` keeps off.
Rejected: emergency routes rendered into the static XML by Ansible (stale after every change in
the portal, and no company numbers); a database lookup from FreeSWITCH (mod_db or ODBC: another
module, and the database may be what is down); separate globals per piece (the carrier's legs
differ by trunk type and address family, so the router's logic would be copied).
Limit: a FreeSWITCH restarted while the app is down has no variables until the app is back.

## 2026-12-13: An emergency call shows the company's number, then the carrier's if refused

What: an emergency call presents the extension's outside number, else the company's first number,
also through a trunk set to show only the carrier's own number; if that carrier refuses the call,
it is tried again at once on the same trunk with the carrier's number. Routes given no country
take the platform number rule's.
Why: the emergency service calls back and finds the address (E-4) by the number shown, so the
company's number is the right one; but a call that fails on a caller ID check is worse than one
that shows the carrier's number.
Rejected: honouring "own number" for emergency calls (the service sees a number that is not the
caller's); only the company's number (a strict carrier would refuse the call).

## 2026-12-13: Emergency calls are their own phase, for several countries and both location methods

What: emergency calls are phase E (milestone "Emergency calls", #55, issues #57 to #63), in the
order E-1, E-2, E-5, E-6, E-3, E-4, E-7. One platform serves companies in several countries, so
emergency routes belong to a country (a company's own, from its number rule). Both ways of giving
the caller's location are supported: sent with the call (PIDF-LO, NG911 and NG112) and kept by
the carrier per number (E911 and E112), and the operator picks per trunk. No country rules are
built in: each operator checks with their carriers and sets up their own.
Why: the spec leaves regulation to operators and asks for generic tools; operators' carriers
differ (the first one keeps addresses by number), so both have to work. Calls without the app
and the call-back come first, since they make today's emergency calls safer before any location
exists.
Rejected: one country per platform (today's routes); only one location method; a carrier's own
address API (none chosen yet: it would sit behind a behaviour).

## 2026-12-12: One wake-up call per extension, told to the company's admins

What: an extension has at most one wake-up call (a time, once or daily); setting another
changes it. It rings from the company's first number. A wake-up nobody confirms after its fourth
try raises an alert for the company's admins (operations, warning), resolved by that
extension's next confirmed one. Tries are 75 seconds without a result apart from the 5 minutes
between them, so an attempt that is never answered is known as one without waiting for
FreeSWITCH's report of the failed originate.
Why: a room needs one wake-up; several per room are a list to manage at the front desk for a case
nobody asked for. The front desk is whoever runs the company's portal, so its admins are who the
alert reaches (they choose email or push in their preferences). The issue's "the company's
number" has no setting today: the first of its numbers is the one callers know.
Rejected: several wake-ups per extension; a front-desk role or extension to ring on failure (a
new permission and a setting); a caller ID setting for wake-ups.

## 2026-12-12: Listening is one permission per extension, with no beep

What: an extension marked `may_listen` may listen to, whisper on and join any of the company's
calls by feature code; company admins may from the portal and the API, ringing their own phone.
Nobody on the call hears a beep or a prompt. Every listen and refusal is audited and written on
both calls' paths; the supervisor's own call record is how long they listened.
Why: the issue asks for listening by permission, audited; one flag on the extension is all a
company's supervisors need, and the audit log answers who listened to whom. A beep is a legal
matter that differs by country and company; FreeSWITCH plays none, and a company that must warn
callers already does with its recording notice.
Rejected: permissions per queue or per group of extensions (nobody asked; a list per extension
and a page to keep it); a beep or a setting for one; a separate record of listening time.

## 2026-12-12: The phonebook's name always names the caller; phones download it on a timer

What: a call from a number in the company phonebook takes the contact's name, with no setting
to keep a name the carrier sent: carriers here send none, and Q-PBX already ignored any
(`caller_from/3`). Grandstream phones download the phonebook every 30 minutes from
`/prov/pb/<mac>/phonebook.xml` with their own fetch password; a change reaches them at the next
download, not at once. A contact keeps its numbers as a plain list (the first is the main
number), with no kind per number; the CSV takes them in one cell.
Why: the issue's "unless the company prefers its own" has nothing to choose between today. A
check-sync makes a phone fetch its configuration, but whether that also downloads the phonebook
is not documented, and no phone was at hand to try it. Kinds per number (work, mobile) change
nothing in routing or on the phone's list.
Rejected: a per-company "carrier's name first" setting; a NOTIFY to every phone on each change
(a burst of fetches for a CSV import, and unproven); an embedded list of numbers with kinds.

## 2026-12-12: Hold music per queue and number is one recording each

What: a queue and a number each may name one of the company's prompts as their hold music
(`hold_prompt_id`); the most specific wins (queue, number, the company's). The music classes,
several recordings in turn, and choices on ring groups and extensions that #49 listed are left
out.
Why: what was asked is music per queue and per number; one recording each does that with two
columns and no new page. Classes can come later if a company asks for several recordings.
Rejected: music classes now (a table, a page, an API and a playlist for each media server).

## 2026-12-12: Calling features before Reach, and queue callback with Reach

What: a milestone "Calling features" before Reach: announcements (#48), hold music per queue and
per number (#49), a company phonebook with caller names (#50), listen, whisper and barge-in
(#51), wake-up calls (#52). Queue callback (#53) is Reach's step 6.
Why: a survey of what a PBX is expected to have found these missing; they matter to the companies
already on the system more than calls placed by software. Callback places a call, plays prompts
and reads keys as a Reach call does, so it reuses that code instead of a second copy; it is not
behind the `reach` plan feature, since any company with queues may want it.
Rejected for now: dial-by-name directory, hot desking, a browser softphone (WebRTC), SMS.

## 2026-12-11: Hebrew and Arabic prompts with VoxCPM2, and a voice language of its own

What: the Hebrew prompts are made with VoxCPM2 on our own machine, from the same reference voice as
the others, and the Arabic ones again with it (English stays SILMA). Arabic phone prompts say رقم
for a key ("اضغط أي رقم") and زر المربع for #; hundreds are two words ("ثلاث مئه"). A company's voice language is a setting apart from its portal's (`voice_language`;
empty: the same).
Why: Apache-2.0, and its Hebrew is clear word by word, which numbers and dates need; the owner
found SILMA's Arabic flat beside it. The portal has
no Hebrew, and what callers speak need not be what the admins read.
Rejected: Chatterbox Multilingual V3 (the first full set was made with it: it says the r of 10, 12
and 20 as an l, and no spelling cured it); SILMA (no Hebrew); offering Hebrew as a portal language
only to get its voice.

## 2026-12-10: The voice prompts are made with SILMA TTS

What: #12, D-8. The English and the Arabic prompts are made with one AI voice, SILMA TTS v1, run on
our own machine with its reference voice for commercial use. This replaces the 2026-12-04 decision
for a person. The owner listened to the files before they shipped.
Why: the owner's choice after hearing samples. The code is MIT and the weights are Apache-2.0, so
the files can be redistributed, with no duty to tell callers that the voice is AI.
Rejected: OpenAI and Azure (their terms ask for that notice), ElevenLabs (its terms stay on the
files), Piper's Arabic voice (the licence of its training data is unclear).

## 2026-12-10: Arabic prompts are their own recordings, put together in Elixir

What: #12. Arabic has its own list of recordings and its own sentences, not the English files
translated one by one. A number follows a phrase ("number of new messages: ... 3"), so no word
changes with it. Elixir builds numbers and dates; the language is applied once, where the call
process sends its applications. Arabic is switched on for the whole installation with its
recordings (`:voice_languages`), not by looking for files.
Why: Arabic nouns change with the number, and its word order differs, so joined English-style
pieces would be wrong. Looking for files would fail in a cell, where the app and FreeSWITCH are on
different servers.
Rejected: a FreeSWITCH `say` module for Arabic (C code to keep up with each FreeSWITCH release);
Arabic files under the English names (some sentences have no one-to-one match).

## 2026-12-10: Faxes by email: the app answers the mail server itself, behind Postfix

What: #20. Postfix takes mail for `fax.<organization>.<base domain>` and passes each SMTP session to
the app as it happens (`smtpd_proxy_filter`). The app checks the sender with Debian's DKIM and SPF
libraries in a sandboxed process, and its answer is what the sending server gets. SPF or DKIM must
prove the domain in From (same organizational domain), whether or not that domain publishes a DMARC
policy. A DKIM signature counts only for the addresses in its signed To and Cc.
Why: a refusal has to reach the sender while their server is connected. Refusing after the mail was
taken means a bounce to an address that may be forged. It also means no fax waits unencrypted in a
mail queue here, and when the app is down the sender's server keeps the mail.
A signed message can be sent on by anyone who ever got one: without the rule about To, an invoice a
customer once emailed could be faxed to a premium number at their cost.
Changed from the plan in the spec: OpenDKIM, OpenDMARC and LMTP (they judge after Postfix took the
mail, or cannot be used in front of the queue; OpenDMARC passes a domain without a policy); the PIN
in the subject (SPF or DKIM alone is enough here, and a PIN in plain text proves little).
Rejected: the app on port 25 without Postfix (an SMTP server of our own facing the internet);
`python3-authheaders` (it checks only the first signature and cuts a domain at its hyphen, so
`acme-evil.com` reads as `acme`); whole public mail domains as allowed senders (anyone could fax).
On by default: the port answers for the fax domains only, and only fax boxes that list senders send.

## 2026-12-09: In the call reports, a call is answered when a person took it

What: #21. A call that came in counts as answered when a phone answered it, or it reached the
conference room or fax box it was for. One that ended in a menu, a queue's music or voicemail is
missed. Talk time is the phones', not the time spent in menus. Only calls with the outside count.
Why: the line is answered by a menu too, so the call records alone say nearly every call was
answered, and the managers who read this ask how many callers reached somebody.
An extension's missed calls leave out those another phone of the group took first: ringing ten
phones for one call is not nine missed calls.
Rejected: the call record's own outcome (above); counting calls between extensions (they would
hide how the company treats its callers; the call history has them).

## 2026-12-09: A call's path is recorded by the call itself, as one row of steps

What: #21. Each step a call takes (the number, a time condition's branch, a menu and its key, who
was rung, a transfer) is kept by its call process and stored once, when the call ends, as a list
in `call_paths`. Routing leaves its steps on the action they lead to, and they count only when that
action runs.
Why: the process is the only place that knows why a call went where it did. Routing plans the
busy and no-answer branches before anything rings, so recording while planning would list places
the call never reached. One row written at the end costs one query a call and cannot slow a call.
Names are stored, not looked up, so an old call still reads right after a ring group is renamed.
Rejected: building the path from the call records (they hold legs, not decisions); a row per step
(nothing reads one step alone); from the events on the bus (they leave out the routing).

## 2026-12-09: A page is a small conference that calls the phones; intercom is `*47`, paging one phone `*48`

What: #39. A page puts the caller in a conference of their own (`page-<call id>`) which calls every
phone, muted, with a `Call-Info` header asking it to answer. Only devices of the kind desk phone
are paged. The two-way intercom is an ordinary dial with the same header, without forwarding or
voicemail. Both are feature codes followed by the extension.
Why: one voice to many phones is what a conference does, and FreeSWITCH calls the phones itself, so
there is nothing to follow or clean up: the page ends with its caller. An app on a mobile would
ring as if for a call, and a fax adapter would answer.
Do not disturb refuses both, because an intercom opens the called phone's microphone with nobody
touching it.
Rejected: `*80`, FreePBX's intercom code (our `*8` picks up a ringing call, and one code may not
begin another); multicast paging (does not cross an office's router from a cloud server); a list
of paging-group members in its own table (an array, as outside dialling groups have).

## 2026-12-09: The estimated wait is the queue's average call times the place in line

`Queues` keeps a moving average of the length of each queue's calls and estimates a wait as
position x (average call + rest) / agents working now.
Why: it answers "how long for me", changes at once when agents log out or pause, and needs no query.
Rejected: the average wait of the last callers (what Asterisk says): it is the same for the first
and the tenth in line, and lags behind a queue that fills up.
An offer waits for a sentence being said (a few seconds) instead of cutting it off.

## 2026-12-09: An agent's talk time comes from the call records; a queue's target is the one set now

The queue reports take an agent's talk time from its own leg in `cdrs` (the answered leg of the
call whose answer is the moment the wait ended), not from a second clock kept by the queue.
Why: the spec asks that the figures match the call records, and this way they cannot differ; a
caller the agent passes on stops counting for that agent. "Answered in time" compares each call
with the queue's target as it is set when the report is read.
Why: a target typed wrong, or added later, then applies to the calls already there.
Rejected: the call's end kept on `queue_calls` (counts the time after a transfer); the target
stored on each call (a new target would only show weeks later).

## 2026-12-09: A queue agent has one status for all its queues, kept in Core as periods

What: #35. `Core.Agents` keeps each agent's status (available, paused with one of five fixed
reasons, logged out) as rows with a start and an end; the open one is the status now, and none
means available. Call control reads it from the tenant snapshot, as do not disturb. A phone's
lamp is the feature code with the agent's own number (`*45101`), and dialling that same name
switches it; only the agent itself may. Pausing while logged out is refused from a phone.
Why: in the database, a restart or a new leader forgets nobody's break; periods are what the
reports need; one name for the lamp and the call lets one ordinary BLF key both show and switch
on any phone. Available by default keeps queues working with no login step.
Rejected: a status per queue (more codes and keys; nobody asked to take calls from one queue and
not another); the status in the `Queues` process (lost with it); reasons each company writes
itself (a phone needs a digit for each; can come later); agents having to log in first.

## 2026-12-08: Queues run by one process on the leader; the caller's call process rings the agents

What: #34. `Telephony.Queues`, one GenServer on the cell's leader, holds every queue's waiting
callers and every agent's state and decides who is offered which caller; the caller's own call
process answers, plays the music, rings the agents it is told to and reports the result. A phone
on a call it placed now also counts as on a call (`Calls.in_use/0`), not only one it answered.
Why: an agent can be in several queues and a cell has several media servers, so only one place
that sees all of them can promise an agent one call at a time; ringing from the caller's call
process keeps one call process per call, with its call record, recording and events as any
other dialled call. An agent busy on an outgoing call must not be offered a queue call, and call
waiting off should mean the same for calls made and taken.
Rejected: FreeSWITCH's mod_callcenter (state in FreeSWITCH, one per media server, and not in our
build); a process per queue (an agent in two queues would need a lock between them); agents
from Postgres on every offer (the state changes every few seconds).

## 2026-12-08: Reach, a new area for calls placed by the system, behind a plan feature

What: calls placed by the system from an API request (a message template with values filled in,
spoken by text to speech, keys that connect, repeat or opt out, calling rules, results by
webhook) are a new area, `lib/qpbx/reach/` (`QPBX.Reach`), named Reach, planned as milestone
"Reach" (#40 to #45). A plan feature (`reach`, off by default) gates it per company. Speech is
Piper on our own servers, in its own `.deb` installed with the app. Reach uses Core, Telephony,
Storage, Notify and the event bus through their public APIs only, and every part of the product
it touches (plans, portal menu, API scopes, webhooks, alerts, call records, backups, deletion)
treats it as it treats any other feature.
Why: it has its own data (templates, calls, opt-outs), jobs (pending calls, pacing) and pages,
as Fax does; not every company will use it, so a plan switches it on. Speech on our servers
keeps clients' details off outside services and costs nothing per call.
Rejected: spreading it over Telephony and Integrations (no one owner for its tables and jobs); an
outside speech provider first (an account, a cost per call, client data leaving the server; it
can be added later behind the same behaviour); "Remind" as the name (narrower than the first use,
status calls, and close to another product's).

## 2026-12-08: A conference room stays on one media server; callers elsewhere are bridged to it

What: #33. The calls in each room are registered (a `Registry`, on the leader where call control
runs) with the room's media server; a caller whose call landed on another server is bridged to
it over SIP between the media servers, with the room and role in `X-QPBX-Conference`, and joined
there by the dialplan answer without a second call process or call record. Live state and
controls come from FreeSWITCH itself (`json_list`, `conference` commands); its
`conference::maintenance` events become `ConferenceEvent`.
Why: mod_conference mixes only the members on one FreeSWITCH, and Kamailio picks a media server
before anyone knows the call is for a room. Asking FreeSWITCH for the room's state keeps one
source of truth instead of a copy in Elixir that could drift.
Rejected: steering room calls in Kamailio (it would need the room numbers of every tenant);
REFER or 302 to the phone (phones handle them unevenly); mod_conference's own cross-server
"outcall" (it places a new call, not the caller's own); keeping members in Elixir state.

## 2026-12-08: Shorter test runs: partitions locally, shards in CI

What: the unit tests run in 4 partitions (`scripts/test.sh`), each with its own database; the
call suite in CI runs in three shards, each on its own fresh server, from packages built once.
Why: most of a change's time was spent waiting: 74 s of unit tests (73 files cannot run async)
and a call-test job of about 18 minutes, one section after another on one server.
Rejected: more partitions (6 and 8 were no faster: the slowest file, `ESLTest`, sets the floor);
making the sync test files async (they share global state on purpose: the telephony cache,
the leader, named processes); a shard per section (each shard pays about 5 minutes to install
a server).

## 2026-12-08: Conference rooms: one static profile, the role chosen by the PIN typed

What: #32. FreeSWITCH gets one `conference.conf` profile (`qpbx`) for every tenant from Ansible;
each room is `qpbx-<room id>`, so nothing about a tenant lives in FreeSWITCH. A room has two
optional PINs; the one typed decides the role (moderator or participant), so they must differ.
With only a moderator PIN, participants press # (or wait). Waiting for the moderator plays
"the conference will start shortly", then 10 s of silence, again. The conference prompts join
`qpbx-sounds` (its revision 2). PIN rules are shared with voicemail (`Core.Pin`).
Why: rooms are tenant data in Postgres like every routing object; the call process already asks
for digits (voicemail), so the PIN check stays in Elixir with the hashes, never in FreeSWITCH.
Rejected: PINs in mod_conference's own `pin`/`moderator-pin` (they would have to be sent to
FreeSWITCH in clear for every call); a profile per tenant.

## 2026-12-08: Queues run in Elixir, not mod_callcenter; conference rooms first

What: call queues (#19) are run by Elixir as ring groups are: the cell's leader holds each queue
(callers waiting, agents and their state) and rings agents through the call processes;
FreeSWITCH only plays the audio. Conference rooms use mod_conference (the mixing has to happen
in FreeSWITCH). Built in seven steps, conferences first, position and wait announcements last
(English with the current number prompts until our own are recorded, D-8).
Why: with more than one media server, mod_callcenter keeps one queue per server, so a caller on
one would never reach an agent on another; the spec's architecture drives every call from
Elixir; our own state gives the events, the wallboard and stats that match the call records.
Rejected: mod_callcenter (the earlier build note), whose strategies come for free but split
queues across a cell and keep stats in its own tables.

## 2026-12-08: Breached passwords: Have I Been Pwned's range API, letting through on failure

What: #18. A new password is looked up in Pwned Passwords before it is saved and refused when
it is there. Only the first 5 hex characters of its SHA-1 are sent (k-anonymity), with padding
so the answer's size says nothing; the lookup runs once, on save, after the other checks.
Why: ASVS 6.2.4 and 6.2.12 ask for it; the service is free, needs no key and is the one the
standard names. An outage or a blocked network (3 s) lets the password through and logs it, as
the outside captchas do: setting a password must not depend on another company.
Rejected: a downloaded list on the server (tens of GB, kept current by hand); refusing when the
service does not answer; a platform setting to turn it off (none asked; the config has
`enabled: false`).

## 2026-12-08: Sign-in proof of work: 500,000 by default, and with a captcha if asked

What: the built-in proof of work searches up to 500,000 numbers by default (was 60,000), about a
second on average on a computer and a few on a phone, with "Checking security, please wait…"
shown while the browser solves after the form is sent. Platform admins can require it together
with an outside captcha; both must pass.
Why: the owner found 60,000 near instant (a desktop does about 250,000 tries a second), so it
cost a bot almost nothing. The visible spinner keeps a longer wait from looking stuck.
Rejected: solving when the page loads (wasted work for people who never sign in, and the
owner asked for it on the button); a fixed strength (it stays a setting).

## 2026-12-08: A company's own email server: a plan feature, set by the company admin

What: #17 (D-12). A plan feature `smtp`; the company admin sets its server, port, login and
sender (portal and API); all of the company's mail goes through it (voicemail, faxes, fax
reports, alerts, its users' setup links), from its own address and name. Platform mail stays on
the platform's server. Removing it, or a plan without the feature, sends through the platform's
again (the settings are kept).
Why: the owner's choices (company admin; a plan feature; all the company's mail). The server is
an address a tenant chose, so it gets the webhook rule: its host is resolved at each send, every
address must be public (or in `qpbx_outbound_allow_cidrs`), and the connection goes to that
address with the name kept for the certificate check, so DNS cannot point it inside.
Rejected: setup links always through the platform's server (the owner chose all the company's
mail; a broken server is seen with the test email first); a check on save only (DNS can change).

## 2026-12-08: A recording before connecting is chosen per extension

What: #29 plays one of the tenant's prompts to the party an extension calls out to, before they
are connected, chosen on the extension (`announce_prompt_id`). FreeSWITCH's
`group_confirm_key=exec` with `group_confirm_file` does it inside the bridge.
Why: the owner chose per extension (a user asked for it for their own calls). The FreeSWITCH
variables keep it to one dial-string change: the carrier's leg is answered (its call record's
answer time is right), the caller keeps ringing and is connected when playback ends.
Rejected for now: per click-to-call and per outbound route (not asked for); playing it from the
call process after the answer (a second bridge step, and the caller's leg would be answered
first).

## 2026-12-08: UnifiedPush wake-ups straight from Q-PBX, the address pasted per device

What: a Meow phone set to UnifiedPush is woken by Q-PBX itself: the address the app copies (a
WebPush subscription) is pasted on its device (portal, or `PUT /v1/devices/:id/push`), kept
encrypted, and each wake-up and cancel goes to it as the relay's own message encrypted with RFC
8291, besides the relay when the tenant has a token. Saving an address turns on the extension's
wake-up.
Why: #28, phones without Google services. It follows what Meow's `unifiedpush` branch already
does for FreePBX (paste the address, post the message directly), so the app needs no change
for Q-PBX; the message's `extension` is the device's SIP login, which Meow matches to its line.
Rejected: RFC 8599 push parameters on REGISTER (Meow does not send them; the spec keeps them
"not planned"); a VAPID signature (UnifiedPush servers do not ask for one, and the phone already
drops what does not decrypt); a second push provider setting for the installation (the address
belongs to one phone, not to the installation).

## 2026-12-08: Zero touch through DHCP option 66 only, no GDMS

What: a factory-reset Grandstream finds Q-PBX through DHCP option 66 on the office network.
Grandstream's GDMS redirect is not used, and the QR code for third-party apps is dropped too.
Why: the owner's choice. GDMS needs an account with Grandstream and keeping MACs in step with
it; no third-party app in use reads a QR code (Meow has its own setup code).
Rejected: GDMS redirect, which works behind any router (kept out: an outside account and
dependency for something option 66 covers).

## 2026-12-08: Failed logins for unknown users and from allowlisted addresses ban a port only

What: in Kamailio, failed logins for a login that does not exist in the tenant, and every
failed login from an address on the platform SIP allowlist, count toward the failing phone's
port ban only. Past the address limit (`auth_failures_ip`) such a failure bans the phone's port
at once (a reconnecting phone uses a new port each time), never the whole address. The app no
longer lifts per-phone bans of allowlisted addresses. The ban's reason carries the login, and
the alert names it.
Why: #26. A deleted device that keeps registering from an office got the whole office banned
(or, allowlisted, banned and lifted in a loop), so every other phone there stopped registering.
A guesser trying names gets its ports banned; a guesser on a known login (wrong password) from
an ordinary address still gets the address banned as before.
Rejected: a counter per login (another table replicated across edges, for the same effect);
leaving allowlisted addresses unlimited (a broken device then retries forever unseen).

## 2026-12-07: A cell's app servers: one leader for call control, files in S3

What: a cell's app servers form one Erlang cluster (`QPBX.Core.Cluster`, distribution on the
cell addresses). One of them, elected through `:global` (`QPBX.Core.Leader`), runs call control
(the event sockets to every media server, SFTP, the CDR import, the fax queue) and the workers
that must run once (Kamailio's reloads, bans, presence, the trunk monitor, webhooks, syslog,
alert sources); the others take over when it stops. Every app server serves the portal, the API,
FreeSWITCH's dialplan requests and Kamailio's reports; what reads live state is forwarded to the
leader (`Leader.run/4`, `:erpc`). Files go to S3, required with more than one app server.
Oban's Lifeline puts a job cut off with its server back after 30 minutes.
Why: #7. An app server must be able to stop without losing call control or jobs. A single
leader keeps call state in one place, so the call code written for one server is unchanged;
the switch takes the time `:global` needs to see the node gone (under a second on a stop).
Rejected (owner's choice): every app server driving calls (calls split by server, every live
action and every per-call state, such as ring group turns, parking and wake-ups, made
cluster-wide: a large change for no gain at a cell's size); a leader held by PostgreSQL
advisory locks (tied to the database's failover, which takes 30 s). Not done: handing live calls
over to the new leader (their audio goes on; features later in the call do not); HEP traces go
to the first app server only.

## 2026-12-07: Several media servers: SFTP for files, Kamailio's dispatcher by call load

What: the app drives every media server over its own event socket, routing each command by the
channel's server. Files FreeSWITCH plays from the app's media folder are copied to another
media server over SFTP (OTP's client, as `qpbx-files`, whose key from the app servers' addresses
runs only `sftp-server`), and what FreeSWITCH writes there (recordings, voicemail, received
faxes) and its CDR spool are read back the same way; same paths on every server. The edges send
new calls to the media servers through Kamailio's dispatcher (set 0, from the app's
`media_servers` table): call load per edge (algorithm 10), a server that does not answer within
2 s marked down and the next tried, a drained server disabled.
Why: #6. One media server per cell capped a cell's calls and made FreeSWITCH a single point of
failure. SFTP needs no new service or port and reuses the relay's key and known hosts (the
pattern of the firewall relay and the backups); the app's file handling stays as it is, with a
copy step only where the server is another one. The dispatcher already loads trunks from the
database, pings, and fails over; draining is one flag the edges reload.
Rejected (owner's choice): a shared file system (NFS or similar: one more service to run and
keep available, and a stall in it stalls calls); FreeSWITCH fetching media from the app over
HTTPS (`mod_http_cache`: the media folder holds decrypted audio that must not be served, and
recordings and faxes would still need a way back). Free capacity reported by each server
(`maxload`) was left out: per-edge call counts spread calls without a new report.

## 2026-12-06: The app keeps the other servers' firewalls over SSH

What: in a cell the app's firewall sync also replaces the sets of every server without the app
(edge, data, witness), through each server's own `qpbx-fwd`. It connects with OTP's SSH client
as `qpbx-relay`, whose key (from the app servers' addresses only) runs nothing but
`qpbx-fwd -relay`: one request line to the local helper, one reply back.
Why: #5. An edge server takes SIP and HTTPS from the internet and needs the same allow and block
lists and bans; data and witness servers had only the SSH allow list Ansible seeded. The pattern
is the one the cell's backups use, needs no new listening port, and the helper still validates
every request.
Rejected (owner's choice): `qpbx-fwd` listening on TCP with a token (the helper on the network,
the token in the clear until step 7); each server pulling its sets from a database view (a new
agent and a delay).

## 2026-12-06: A cell's edges each keep their own phones; bans shared by DMQ

What: in a cell every edge keeps the registrations of the phones connected to it, and the app
dials a phone through the edge that reported its registration (FreeSWITCH's `sip_route_uri`).
Bans and rate limits will be shared between edges by Kamailio's DMQ (htable replication). The
app sends reloads, presence and ban lifts to every edge; registration trunks register from one
(the default edge). The edge, media and app servers reach each other on their cell addresses;
on a single server every address stays 127.0.0.1 and the rendered configuration is unchanged.
Why: #5. The plan put registrations, bans and presence in Valkey, but Kamailio's `db_redis`
takes one fixed address and cannot follow Sentinel to a new primary. The edge that holds a
phone's connection must carry its calls anyway, so sharing registrations bought nothing but a
lookup across the network; the app already learns where each phone is from its reports.
Rejected: registrations in Valkey behind a proxy on every edge (one more service per edge, a
network lookup per call); DMQ-shared registrations with Path (two edges in every call to a phone
on the other edge); Valkey on the first data server only (no failover).

## 2026-12-06: Backups in a cell run on the app server

What: in a cell the nightly backups, their status files and the portal's "Back up now" stay on
the (first) app server. Its pgBackRest reaches both data servers over SSH as postgres and backs up
whichever is primary; the data servers archive their WAL straight to the same repository
(`archive_command` through Patroni). The SSH key may run pgBackRest only (a forced command, from
the app server's address only). Rebuilding a whole cell from its backups moves to step 7 (#8).
Why: #27. The portal, the health check and the alert on old backups read files on the app
server, so nothing in the app changes; pgBackRest picks the primary itself.
Rejected: the job on the data servers (the portal would need the status from another machine);
pgBackRest's TLS server (a certificate authority before the cell has one, step 7).

## 2026-12-06: The cell's data layer (cells step 3)

What: with two data servers (and a witness) the playbook runs PostgreSQL under Patroni with etcd
on the data servers and the witness, and Valkey with Sentinel on the same three. The app and
Kamailio list every data server and connect to the primary themselves (Postgrex `endpoints` and
`target_server_type: :primary`; libpq's host list and `PGTARGETSESSIONATTRS=read-write`). The
first data server keeps its database (a single server growing into a cell keeps its data); the
others start Patroni only once some server is primary, so an empty one never makes a database of
its own. A former primary whose history went another way is copied again rather than rewound.
Secrets are made on the cell's first server and copied to the others. Patroni ttl 30 s.
Why: #4. `ci/cell/test.py` (four containers: app, a data server per site, the witness): failover
in 35 s with the app and Kamailio following at once; a cut-off primary steps down before the
other side promotes. The first run without the "primary first" wait made a second, empty
database on site B when site A failed early.
Rejected: HAProxy or a moving address in front of PostgreSQL (a part more to run, and an address
cannot move between sites); pg_rewind (needs a superuser login over the network); a third data
server (the witness votes for a fraction of the cost).
Not yet: TLS between the cell's servers (with the join tokens, step 7). Backups: see the entry above.

## 2026-12-06: Install by role (cells step 2)

What: `qpbx_roles` (`edge`, `media`, `app`, `data`, `witness`; default the first four, a single
server) picks the playbook's roles, and the firewall opens only the chosen roles' ports: SIP on
`edge`, RTP on `media`, 80 and 443 on `app` or `edge` (certificates), and the local-port rules
name only the accounts that exist there. The installer takes `QPBX_ROLES` (never asked).
`witness` installs only the base (hardening, firewall, logs) until step 3 adds etcd and Sentinel.
Why: one release for every size (#3). A server with `media`, `data` or `witness` alone installs
and runs only its services (`ci/roles/test.sh`); a single server installs as before (the call
suite in CI's container; the lab server's firewall unchanged but for comments).
Rejected for now: `edge`, `media` and `app` on separate servers. They still reach each other on
127.0.0.1 until steps 4 to 6 (in a cell they reach the data servers since step 3).

## 2026-12-06: Call recordings at 16 kHz

What: FreeSWITCH records calls at 16 kHz (`record_sample_rate`, a global in `freeswitch.xml`)
instead of each call's own rate.
Why: recordings are MP3 encoded live; a call from an Opus phone was encoded at 48 kHz, and 150
recorded Opus calls broke up on 4 vCPU (worst MOS 2.26); at 16 kHz they used 2.6 cores at MOS 4.5.
16 kHz keeps the wideband audio of HD calls between phones.
Rejected: 8 kHz (the cheapest in every case, about a fifth less than 16 kHz for carrier calls, but
HD calls between phones recorded as narrowband); the call's own rate (the cost above).

## 2026-12-06: Kamailio's connection limits are settings; 4 TCP workers by default

What: `qpbx_kamailio_max_connections` (4,096 by default, from Kamailio's 2,048; the open-file
limit follows it), `qpbx_kamailio_connections_per_ip` (1,024, Kamailio's own) and
`qpbx_kamailio_tcp_children` (4). A server for 20,000 TLS phones raises the first to 25,000 and
`qpbx_kamailio_shm_mb` to 1,536 (about 54 KB per TLS phone, measured).
Why: the edge load test (#2). 4,096 covers a cell's 1,000 devices with room inside the default
256 MB. 16 workers answered REGISTER 3 to 4 times faster at 20,000 phones, but each worker holds
its own database connections (23 for Kamailio with 4, near PostgreSQL's 100 with 16), and moving
registrations to Valkey (cells step 4) removes the wait they help with.
Rejected: 16 workers by default (the database connections); no per-address limit (one address
could take every connection).

## 2026-12-05: Cells for 100,000 devices

What: `docs/CLUSTER.md`. Independent cells of 1,000 devices, every tenant in one; each cell two
sites (A active, B a live standby by asynchronous replication, up to 100 ms apart, at least
100 Mbps) and a witness; roles edge, media, app, data and witness on every server's same release;
registrations in Valkey through Kamailio's `db_redis`; phones given both sites' edges (DNS, not
anycast for now); a global directory on its own server (with a standby) behind one portal and
API; the installer sets up a single server, a new cell, or a server joining one with a token; a
single server grows into a cell without reinstalling; tenants move between cells with a short
outage; releases go to a canary cell first.
Why: availability and scale are the product's core: a fault or bad upgrade reaches one cell,
never every customer, and each cell stays small enough to reason about.
Rejected: one large cluster for every tenant (a cluster-wide fault reaches everyone); both
sites serving at once (100 ms on every cross-site query); keeping calls alive across a failure
(months of work; calls in progress may drop, new calls work within seconds); one control machine
installing every server over SSH (joining servers one by one fits growth better).

## 2026-12-05: Design target 100,000 devices; FreeSWITCH kept and hardened

What: the system is to grow to 100,000 devices. That needs a clustered SIP edge: Kamailio nodes
sharing registrations (DMQ replication or Valkey, to be chosen in the cluster design), calls
reaching a phone through the node that holds its connection, and phones with a second server.
Until then registrations stay in Kamailio's memory with a copy in PostgreSQL (2026-12-04).
Why: availability and scale are the product's core; at that size, writing every refresh to the
main database is the limit, and a NAT'd phone on TLS can only be reached over its own
connection, so storing registrations elsewhere alone does not give failover.
FreeSWITCH stays, without the paid FreeSWITCH Advantage: we build it from source, so a fix can
be applied the day it is published. A daily CI job (`scripts/check_freeswitch.sh`) fails on a
newer release or an advisory our version does not fix; Kamailio refuses SIP MESSAGE (405), in a
call too, since Q-PBX has none and FreeSWITCH's handling of it held a remote code flaw
(CVE-2026-116779); mod_conference, mod_callcenter and mod_local_stream are no longer built or
loaded (unused; the first two return with conference rooms and queues).
Rejected: FreeSWITCH Advantage (cost); replacing FreeSWITCH (months of work, and the
alternatives have their own advisories).

## 2026-12-05: The From host towards carriers and phones

What: FreeSWITCH's calls carry `sip_invite_domain`: a phone sees the caller at the organization's
SIP domain; a registration trunk the registrar's host (the domain it registers in); an IP trunk
the server's service address in the trunk's family. For an IPv6 carrier FreeSWITCH refuses an IPv6
`sip_invite_domain` and cannot send an IPv6 request line from its 127.0.0.1 socket, so it sets
the whole From and To URIs and Kamailio writes the request line from the address it picks
(rejected: a FreeSWITCH SIP socket on the service IPv6, which would bypass Kamailio). The request line and To
of a carrier's leg name the carrier too (its first address, or the registrar), with Kamailio
reached through `sip_route_uri`, as phones' legs already were.
Why: the From and Remote-Party-ID said `127.0.0.1`, FreeSWITCH's own address.
Rejected: the organization's domain towards carriers (a carrier checking the From host expects
the address it knows us by, or its own domain); rewriting the From in Kamailio (dialogs would
need the tag and URI put back on every in-dialog request).

## 2026-12-05: An analog adapter's MAC stays in one organization

What: the ports of an HT8xx share its MAC (one device per port), so the unique index on `mac`
became one on `(mac, port)`, and an exclusion constraint (`btree_gist`) keeps every row with a
MAC in one tenant.
Why: an organization adding a MAC cannot see another organization's devices (row-level
security), so only the database can refuse a MAC that is already someone else's; a second
organization's port on it would get the first one's config.
Rejected: a check in Core (it runs under the organization's scope and sees nothing); a separate
table of adapters (one more object for what a MAC already says).

## 2026-12-05: FreeSWITCH's address never leaves the server

What: Kamailio rewrites the Contact of every message FreeSWITCH sends out (new calls, in-dialog
requests, replies to INVITE and UPDATE): `127.0.0.1:5080` or `:5082` becomes the service IPv4
or IPv6 address with `qpbx-core=<port>`, and an in-dialog request carrying that parameter gets
its request URI put back to FreeSWITCH's before routing, so the rest of the in-dialog checks
are unchanged.
Why: phones and carriers saw `sip:...@127.0.0.1:5082;transport=udp` as the remote target.
Calls worked (in-dialog requests follow the Record-Route), but it showed the inside of the
server and named a transport the phone was not using.
Rejected: `topoh` and `topos`, which rewrite every message for every peer (registrations, push,
carriers, presence); `topos` keeps dialogs in memory, so calls across a Kamailio restart would
lose their BYE. FreeSWITCH's `ext-sip-ip`: it is used only toward addresses outside its local
network, and Kamailio is on the loopback.

## 2026-12-04: An HT8xx port is a device; fax-safe settings on every port

What: each port of a Grandstream HT8xx is its own device (kind `ata`, port 1 or 2) on the
extension it serves; the ports share the adapter's MAC, one config file and one fetch password,
and belong to one organization. Every port gets the fax-safe settings (G.711 only, T.38 switched
on by the fax tone, a fixed jitter buffer).
Why: a port behaves like a phone on its extension (its own SIP login, rings with the extension).
An extension's call type "fax" means the server receives the fax, so it cannot say whether a fax
machine is plugged in; analog phones gain nothing from better codecs, so one profile serves both.
Rejected: one device for the whole adapter with a second extension on it (port 2 would need its
own SIP login anyway); a per-port "fax machine" switch (one more thing to forget).

## 2026-12-04: A device's new password reopens its first-fetch window

What: "New password" on a provisioned device always opens a new 7-day window in which its MAC
may fetch without the phone's fetch password (before, only for a phone that had never fetched
with it).
Why: zero touch (DHCP option 66) means factory-resetting a phone, and a reset phone has lost its
fetch password; without this it could only come back by deleting and re-adding the device. A
working phone closes the window at its next fetch, since it sends the password.
Rejected: a separate "allow a fresh fetch" button (one more control for the same step: a reset
phone needs its account again anyway); keeping the window open for good (MACs are guessable).

## 2026-12-04: Provisioned phones keep their SIP password encrypted; first fetch by MAC

What: a device with a MAC keeps its SIP password encrypted with the master key, because the
phone's config must carry it; devices without a MAC stay hash-only (HA1). A registered MAC may
fetch its config without a password for 7 days; that config sets the phone's own fetch password
(random, stored encrypted), and every later fetch needs it. Zero touch through GDMS redirect and
DHCP option 66 both.
Why: Grandstream phones take the plain SIP password; without the first-fetch window a
factory-reset phone could not provision itself, and after it a guessed MAC gets nothing.
Rejected: a new SIP password on every fetch (a fetch that fails halfway leaves the phone and the
server apart); an open fetch by MAC forever (MACs are guessable in ranges).

## 2026-12-04: The portal says "organization"; the code and the API say "tenant"

What: every text people read (portal, emails, alerts, the install guide, the website) calls a
tenant an organization (Arabic مؤسسة); "company" went the same way. The code, the database, the
API (`/v1/tenants`, `tenant_id`, its error messages and OpenAPI docs), page addresses and the
developer docs keep "tenant".
Why: the owner's choice; the Arabic مستأجر read as "renter", and the portal mixed "tenant" and
"company" for one thing.
Rejected: renaming the API and the code (breaks integrations and every reference for no gain to
the reader; "tenant" is the usual developer term).

## 2026-12-04: TLS key exchange post-quantum first

What: every TLS endpoint and client offers the hybrid X25519MLKEM768 first, then X25519,
P-256 and P-384 (`qpbx_tls_groups` for nginx and Kamailio, `QPBX.Core.TLS` for the app).
Why: recorded traffic (portal sessions, SIP over TLS and the SRTP keys it carries) could be
decrypted later by a quantum computer; the hybrid is at least as strong as X25519 alone, costs
about a kilobyte per handshake, and a peer without it falls back with no extra round trip.
Rejected: ML-KEM alone (no fallback for phones, which mostly lack it); post-quantum signatures
(certificates and release signing: no browser or CA support yet, and forgery is a future risk,
not a recorded one); changing data at rest (AES-256 is not meaningfully weakened).

## 2026-12-04: Phones that stop answering keep-alives are dropped; an address change is an alert

What: Kamailio drops a phone behind NAT after 120 s without an answer to its keep-alive
OPTIONS (nathelper's `keepalive_timeout`, pings every 30 s), reported as `expired`. The app
raises `address_changed` when a phone of a tenant comes back from a new public address while
others last seen at the old one have not, and the registrations page reads Kamailio's live
table.
Why: the office's public address changed in production; the Grandstream stayed "registered"
at the old one for up to an hour (its registration interval) and calls to it rang into nothing
with no hint why.
Rejected: forcing short registration times on phones (each phone's own setting, and it only
shortens the wait); dropping phones faster (one lost reply on a poor line would flap them, so
four missed pings); alerting on any address change (mobile apps change networks all the time,
so only phones that shared the old address count); keeping the addresses in the database (an
address change during an app restart goes unnoticed, noted as a shortcut).

## 2026-12-04: SFTP backups the server cannot delete: daily copies on the backup server

What: the backup server copies each installation's backup folder (pgBackRest and restic) every
day to a root-only folder outside the SFTP chroot, unchanged files hard-linked to the previous
copy, 14 days kept.
Why: a server taken over could delete or rewrite its own backups over SFTP; the copies are out
of its reach, and the database backups are covered as well as the files.
Rejected: restic's `rest-server --append-only` (it covers restic only; pgBackRest has no
append-only mode over SFTP, rewriting its info files and renaming temporary files on every run);
OpenSSH's `internal-sftp -P remove,rename` (breaks both tools, and still allows overwriting);
pulling backups from the backup server (a different design for both tools).
Limit: a backup made since the last daily copy can still be deleted (at most a day).

## 2026-12-04: Phone registrations survive a Kamailio restart

What: usrloc writes every registration through to `kamailio.location` (db_mode 1) and loads
the table at start; the Kamailio role may write that one table.
Why: every release that restarted Kamailio left phones unreachable until they registered
again (in production 1 of 11 back after 7 minutes; desk phones up to an hour).
Rejected: db_mode 2 (write-back on a timer: a crash loses the last minute of registrations);
db_mode 3 (database only: a query per call lookup); shorter registration times on phones
(more traffic, and not ours to set on every phone).

## 2026-12-03: Everyone passes the human check; skipping the sign-in limits is its own scope

What: the login, 2FA and setup forms show the human check to every address. An address is
never blocked by the failed sign-in limits only when a platform allow entry with the new
scope `login` ("Sign-in limits" on the Firewall page) covers it; `all` and `https` entries no
longer imply it. The installer's management addresses are seeded with scope `ssh`, not `all`.
Why: the SSH address the installer pre-fills silently became an HTTPS, admin pages and
sign-in exemption nobody chose. Each grant is now a visible entry of its own.
Rejected: a setting outside the firewall page (one list for every address rule); a migration
rewriting existing `all` entries (they keep SSH, SIP, HTTPS and admin pages; an operator who
wants the sign-in exemption adds a `login` entry).

## 2026-12-03: Server hardening: converter sandbox, migrations' credentials, local ports

What: the fax converters enter an AppArmor profile stacked on the app's (`px -> &qpbx-convert`),
with `prlimit --fsize` and `--nproc=1` and ghostscript stopped after 101 pages (more than 100
is refused, not cut short). Migrations run as `ExecStartPre=+/usr/local/sbin/qpbx migrate`,
which alone reads the schema owner's password from a root-only file. The firewall's `output`
chain lets only named service accounts reach the localhost-only ports, and is written at the
end of `site.yml` on a new server, once those accounts exist. The setup-link job holds the
link encrypted with the master key.
Why: under NoNewPrivileges AppArmor allows only a transition to a stack that keeps the current
profile, which is what is wanted (the converter keeps the app's limits and loses more). `+`
keeps ExecStartPre's behaviour: a failed migration fails the start and `Restart=` retries it,
where a separate unit's failure would not be retried. `--nproc` counts every process of the
user, and the app's own threads exceed 1, so 1 means no new process at all.
Rejected: a child profile (refused under NoNewPrivileges); bubblewrap or namespaces (the unit
has `RestrictNamespaces`); a `qpbx-migrate.service` (no retry of qpbx after it fails); dropping
the setup-link job's arguments after sending (they stay while it retries).

## 2026-12-05: SRTP offered to phones registered over TLS

What: a call to a device registered over TLS offers SRTP (`rtp_secure_media_outbound=optional`:
SDES `a=crypto` on RTP/AVP, as phones offer it to us); to devices on UDP or TCP plain RTP. The
transport comes from Kamailio's registration report and its location table, as the IPv6 family
does.
Why: the spec makes TLS with SRTP the default for phones and apps, and calls to phones were
plain RTP (the 2026-11-27 entry left it "until decided per device"): a call from an encrypted
phone to Meow was encrypted only on the caller's side. The SDP carries the keys, so they are
offered only over an encrypted connection. Optional, so a phone that does not take SRTP answers
plain RTP and the call works as before.
Rejected: a per-device setting (the registration already says what the phone can protect);
SRTP on every call (keys in clear over UDP); mandatory SRTP (phones without it would fail).

## 2026-12-05: pgBackRest without resume under a lock

What: with `qpbx_backup_lock_days` above 0, pgBackRest runs with `resume=n`.
Why: with resume on, pgBackRest writes the backup's `backup.manifest.copy` at the start, during
the copy and again before checking the WAL, all inside the locked backup set; a lock refuses the
second write (R2: 409 `ObjectLockedByBucketPolicy`), so every backup after the lock was set
failed at its end. With resume off the copy is written once, at the end. The lab's S3 store
(Garage) has no object lock, so the lab never showed it.
Cost: an interrupted full backup starts over instead of resuming (minutes at this size).
Also: a backup that failed under the lock leaves a partial set the next backup tries to delete,
which the lock refuses too; it has to be removed with the lock lifted, or waits out the lock.
Rejected: keeping the manifests outside the lock (R2 locks by prefix, and they sit inside the
set's folder); locking only the WAL (the backup sets are what a restore starts from).

## 2026-12-03: Backups the server cannot delete: the provider's lock, cleanup kept clear of it

What: for S3 targets, the provider's lock rules (Cloudflare R2 bucket locks; S3 Object Lock
elsewhere) on the backup data's prefixes, and `qpbx_backup_lock_days` so the nightly cleanup
never deletes anything younger than the lock: restic keeps every snapshot of the period and
removes only data no snapshot uses (no repacking); pgBackRest only expires backups older than
the full backups kept, so the lock must fit inside them (checked).
Why: R2 tokens that can write can also delete, so the key on the server cannot be made
append-only; a lock at the storage holds whatever key asks. The info and index files both tools
rewrite on every run stay outside the lock (they are rebuilt from the data if lost).
Rejected: a delete-less key (R2 has none); a pgBackRest repository host and restic
rest-server --append-only (a second server to run; kept for SFTP targets).

## 2026-12-03: Work with the image's UFW, not around it

What: when a server runs UFW (some providers' Debian images enable it, allowing SSH only), the
firewall role opens Q-PBX's ports in it: 80 and 443/tcp, 5060, 5061/tcp and the audio range.
nftables stays the firewall that decides who may use them (management IPs, bans, allowlists).
Why: UFW's rules apply on top of ours and it returns on every reboot, shutting out the portal,
SIP and audio. The owner chose to integrate with the system's firewall rather than switch it
off.
Our ruleset replaces only its own table (no "flush ruleset", which also wiped UFW's tables).
Rejected: disabling UFW (removes a protection an admin may rely on); UFW as the only firewall
(no named sets for bans and allowlists).

## 2026-12-03: IPv6 phones through a second FreeSWITCH profile, picked by their registration

What: when the server has an IPv6 service address, FreeSWITCH gets a second SIP profile `qpbx6`
(127.0.0.1:5082, media on that address). Kamailio sends calls that arrive over IPv6 there; call
control dials phones registered over IPv6 through it (a table fed by Kamailio's registration
reports, refilled from Kamailio's location table when the app starts).
Why: FreeSWITCH offers one media address per call from its profile and switches family by
itself only for ICE, which desk phones and Meow do not use; one profile per family is how
FreeSWITCH is meant to be run dual-stack. Kamailio keeps one registration per login, so a login
has one family at a time. IPv4-only servers are unchanged (no second profile).
Rejected: two `rtp-ip` values in one profile (FreeSWITCH would still offer IPv4 to an IPv6
phone); dialling every phone through both profiles at once with Kamailio refusing the wrong
family (a busy phone's result could be lost behind the other leg's refusal); a media relay
(rtpengine), planned with WebRTC, not needed for this.

Added the same day: a trunk is one address family (its IPv6 addresses make it an IPv6 carrier,
called through `qpbx6`; mixing families in one trunk is refused, because Kamailio fails over
between a trunk's addresses after FreeSWITCH has offered the media). Host names count as IPv4:
a carrier on IPv6 is given by its IPv6 addresses (Kamailio resolves a name to its IPv4 address
first; a name with IPv6 records only is not supported; `dns_try_ipv6=no` cannot enforce IPv4,
since it also stops Kamailio sending to IPv6 addresses written out). Rejected: an "address family" setting per
trunk (one more field that can contradict the addresses); resolving host names in the app
(Kamailio resolves them itself and could pick the other family).

## 2026-12-03: Admin pages by address are a firewall scope, enforced by the app

What: platform firewall entries take a scope `admin`. With one admin allow entry, the platform
administration (pages, login, a platform admin's requests and live sockets, platform API keys)
answers 404 to addresses not allowed for admin or all; admin block entries refuse an address
either way. A change that would shut out the person making it is refused.
Why: one place for every address list (audited, expiring, the same page and API), as the user
asked for an allow and deny list. The app enforces it because the admin pages share port 443
with the companies' portals, so nftables cannot tell them apart. 404 rather than 403, so the
administration does not show it exists. Off until the first admin entry, so existing
installations and new ones keep working.
Rejected: reusing the management IPs (SSH) as the admin list (would restrict every existing
installation at once, and SSH and web access are often from different places); a separate
platform setting with its own list (a second list of addresses to keep in step); nginx rules
(the list lives in the database and changes without a reload).

## 2026-12-03: Feedback items added to the spec; AWS-native deployment kept for later

What: from an outside comment, the spec gains admin pages limited to the management IPs (next),
TLS and SRTP to carriers, agent and queue reports with queues, AI voice agents as a SIP
destination (the tenant's own service and keys) and Cisco multiplatform phones. An AWS-native
build (Lambda, Fargate, RDS) is not scheduled, kept for later consideration.
Why: each item fits the current design and is small or already near a planned phase. Lambda
cannot run Kamailio or FreeSWITCH (long-running, fixed addresses, wide UDP port ranges for
audio) and Fargate makes media awkward; the parts of AWS that fit (S3, RDS, Route 53, KMS)
need no new architecture. The user's decision.
Rejected: built-in AI voices and API keys held by Q-PBX (a SIP destination reaches any agent
service with less code and keeps the keys with the tenant); AWS-native now.

## 2026-12-03: Call records to syslog (4-30)

What: one RFC 5424 line per stored call and per fax, the record as JSON, to a syslog server
set by the platform (UDP, TCP or TLS). Calls are sent when their record is stored (a new
event, `CallRecorded`), not when the call ends: the record is what an investigator needs and
what the portal and exports show, so the line and the database agree.
Why: asked in the replies to the announcement by people in incident response; syslog reaches
every SIEM without a receiver to build (webhooks need one).
Rejected: one line per leg (an investigator wants the call; the legs are in the portal and the
API); a per-tenant syslog target (tenants send to their own tools with webhooks already;
platform-wide logging is the operator's); a file on disk (journald and log shipping already
exist for files, and a file outlives retention rules).

## 2026-12-03: The deploy does not touch SSH; the installer advises

What: the hardening no longer writes any SSH setting. The installer ends with advice when SSH
accepts passwords or root logins: keys only, and an admin account with sudo instead of root.
Why: on some hosting providers root is the only account, and the first production install
locked the owner out of SSH (recovered through the provider's console). The owner's way in is
theirs to change, told how. The user's decision.
Rejected: switching off root or passwords only in some cases (still decides for the owner; a
later run from another session could lock out again).

## 2026-12-03: Backups to S3-compatible storage; restore from the installer and qpbx restore (4-28)

What: S3-compatible storage is a backup target beside SFTP for both pgBackRest and restic; the
installer asks for it. The answers file is the one thing to keep off the server: with it,
`install.sh --restore` rebuilds a server on a fresh machine, and `qpbx restore` brings a running
server back to its backups, the latest state or a point in time (files from the newest snapshot
before that time).
Why: most people have object storage (Backblaze, Wasabi, Hetzner, AWS) and no second server to
receive SFTP; S3 also needs no key exchange, so backups start on the first install. Reusing
restore.yml keeps one restore path for installer servers and workstation-managed ones.
Rejected: backing up the answers file into the same repository (it holds the keys needed to
reach that repository); the S3 file storage backend for live media (not needed for backups; a
later task for high availability).

## 2026-12-03: Recording retention as a plan maximum with a tenant choice; search on the server (4-27)

What: the plan carries the most days recordings are kept (a limit like the others, so the
platform can override it per tenant); the tenant may choose fewer. Nothing set means no time
limit (the storage quota still trims the oldest). A daily job removes older recordings, rows
first in one transaction, then files. The recordings list is filtered in the database (days in
the tenant's zone, number, extension, direction) instead of searching the newest 300 in the
browser.
Why: a reseller sells retention as part of a plan, and a company may be required to keep less
(privacy rules) but should not get more than it pays for. Removing rows before files means a
failure leaves at most an orphan file (space), never a listed recording without audio. A
search over only the newest 300 could not find older calls, which is what retention makes
people look for.
Rejected: a retention per extension (no one asked; the company's rule is the policy that
matters legally); deleting from storage first (a crash in between would list recordings that
no longer play).

## 2026-12-03: CSV import of extensions and numbers (4-26)

What: bulk import from CSV in the migration area, beside the FreePBX importer and with its
report. Extensions take their call features (the user chose these over a core set); numbers
come in two forms, the user's choice of both: the platform's (number, trunk, company,
destination) and a tenant's (number, destination). Existing rows are left as they are; a row
with a value that does not fit is not imported at all, with the line and the reason. Made-up
SIP passwords and voicemail PINs are shown once in the report.
Why: setting up a company of 100 phones one form at a time is slow; the replies to the
announcement asked for it and it was added to the plan. Whole-row refusal keeps an import predictable: a half-made
extension is harder to find and fix than a row the report names. Checking every value with
the same changesets in the dry run means the dry run tells the truth.
Rejected: a CSV library (a small RFC 4180 reader covers spreadsheets' output, quotes and
semicolons included); updating existing extensions from the file (an import that overwrites
is easy to run by mistake; editing stays in the portal and the API); storing the uploaded file
(it lives in the page's memory and is gone with it).

## 2026-12-03: Minimum server 1 vCPU and 1 GB, measured

What: the stated minimum is 1 vCPU and 1 GB of RAM, with 2 vCPU and 2 GB or more for real use.
The installer refuses under 1 GB (it used to refuse under 4 GB) and warns under 2 CPUs or 2 GB.
Why: measured on a 1 vCPU / 1 GB Debian 13 VM with no swap: the installer (peak 742 MB), the
call suite, 5 five-page faxes each way, and 30, 60 and 100 concurrent G.711 calls (all
answered, MOS 4.5, no loss; CPU 73% idle at worst; 808 MB of 967 used at 100 calls). The old
figures (4/4 to try, 8/16 for real use) were guesses that kept small offices away. 2 GB is
recommended because 1 GB leaves about 160 MB free at 100 calls, and backups, upgrade snapshots,
document conversion and recordings need room on top.
Rejected: keeping 4 GB as the floor (not supported by the measurement); stating 1 GB as enough
for real use (too little headroom for the jobs above).

## 2026-12-03: Alert words per reader, isolated values, local times in emails (4-25)

What: an alert keeps its untranslated sentences and values (`data.i18n`) beside its English
title and message; emails, pushes and the portal render them in the reader's language
(`QPBX.Notify.AlertText`), webhooks and the API keep English. Values inside a sentence are
wrapped in Unicode isolates (FSI/PDI) in right-to-left emails or when they hold right-to-left
text; times are shown in the tenant's zone with its name. A ring group's recording follows the
member who answered. API lists documented newest first page in that order.
Why: the user's Arabic test emails showed English titles and reordered numbers and dates;
alert receivers (Alertmanager, scripts) need stable English. Translating at the moment of
reading keeps one alert row for every reader. Rejected: translating at raise time (one
language per alert, while recipients differ); HTML `<bdi>` only (plain-text parts and subjects
would stay broken); the strictest member's rule for a ring group (records a "never" member).

## 2026-12-03: Plan additions from the Reddit replies; high availability across two sites

What: before go-live, bulk CSV import (4-26), recording retention and search (4-27), and
backups to S3-compatible storage with `qpbx restore` (4-28). After 1.0: the call's path on each
call record and reports for managers (phase 14, right after provisioning), white-label
branding with the reseller tier, MCP safety rules (read-only first; trunks, routes, dial rules,
international destinations, limits and recording rules always need a person's confirmation),
Alcatel and Yealink provisioning after Grandstream. High availability becomes a standby server
in another location, reached through DNS SRV and both addresses at the carriers.
Why (the user chose them): installers and MSPs said migrations, recordings and backups decide
adoption; a call's path answers "what happened to this call" without logs; an AI agent with
write access is one bad prompt away from toll fraud. Two sites survive a building, provider or
network outage, which a floating IP inside one site does not. Rejected: keepalived with a
floating IP (one site only); more phone brands now (no users with them yet).

## 2026-12-02: Fax images and the combined calls and faxes export (4-24)

What: JPEG and PNG are accepted for sending and made one PDF at submit (a page per image) by
Pillow in a separate limited process; the PDF is what is stored and sent. One CSV of calls and
faxes (`/app/history/export`, `/v1/history/export`), a row per call's a-leg and per fax, merged
by time; faxes do not become call records.
Why (the user chose both): phone photos need their EXIF orientation and landscape pages turned,
which Pillow does and Ghostscript does not; converting at submit keeps the rest of sending (one
stored PDF, the page count, retries) unchanged. The export answers "everything that happened"
without changing call counts or minutes. Rejected: ImageMagick (its history of decoder bugs);
`img2pdf` (no turning landscape images); faxes as call records (they would count as calls and
minutes in usage and reports).

## 2026-12-02: Upgrades replay the release's playbook; rollback restores a dump (4-23)

What: `qpbx upgrade` (a root script shipped by the app role, `/usr/local/sbin/qpbx-upgrade`)
upgrades by running the new release's own playbook with the installer's saved variables, and
rolls back by running the previous release's playbook (kept in `/opt/qpbx-install/<version>`;
the package tasks allow downgrades). The database is saved with `pg_dump` right before and
restored (dropped, recreated, `pg_restore`) only when the highest migration changed. Health
after: services, the portal's health details through nginx (the critical components only),
a SIP OPTIONS answer, FreeSWITCH, migrations, within 5 minutes. Automatic updates: an hourly
timer; the mode and hour are platform settings (portal), the installer's answer the first
value. Security releases: an annotated tag whose message says `[security]`; the oldest
version that can upgrade straight to a release: `packaging/release/upgrade-from`. Releases
are published as normal releases, not pre-releases (GitHub's "latest" skips pre-releases).
Why: the playbook already makes a server match a release exactly, configuration included, so
the same path upgrades, downgrades and repairs. A dump taken seconds before is the exact state
to go back to, needs no backup server, and restores in seconds at this size; pgBackRest stays
for disasters. Only the critical components gate an upgrade, so a carrier that is down does
not block one. Rejected: apt upgrades of the packages alone (the configuration would not
follow, and a rollback would leave new configuration with old code); restoring through
pgBackRest point-in-time recovery (needs backups configured and takes the whole cluster back);
a rollback that keeps new migrations (old code on a newer schema); the update mode in a file on
the server (the portal must be able to change it).

## 2026-12-02: The installer's release bundle and signature (4-22)

What: a release is one bundle (`qpbx-bundle.tar.gz`: the four packages, the playbook and roles,
and the Ansible collections) with a detached OpenPGP signature, plus `install.sh`, which carries
the release's public key. The installer installs Debian's own `ansible-core` and runs the bundle's
`site.yml` against the server itself (local connection). Answers are kept in
`/etc/qpbx-install/answers.env` (root only) so a rerun asks nothing and repairs. Backups switch
on only once the backup server accepts this server's key (the installer prints the key; the next
run switches them on).
Why: one signature over everything the installer runs, checked with `gpgv` before anything is
unpacked; the collections are inside so the server downloads nothing unsigned (no Ansible
Galaxy at install time); the roles stay the one way to build a server. Rejected: an APT
repository (signed packages, but the playbook and its collections would still need their own
channel and signature); `curl | bash` without a signature check; switching backups on before the
key is authorized (the first backup would fail and raise an alert on a fresh install).

## 2026-12-02: Debian 13 done with Debian's own Kamailio and PostgreSQL (4-20)

What: FreeSWITCH 1.11.4 (the newest release, PCRE2), and Kamailio 6.0 and PostgreSQL 17 from
Debian 13's own packages instead of the Kamailio and PostgreSQL project repositories.
Why: Debian 13 ships exactly the Kamailio series we used (6.0) and a newer PostgreSQL than the
16 we took from outside; Debian's packages get Debian's security updates through the same
channel as the rest of the system, and two outside repositories (and their keys) are gone.
FreeSWITCH 1.11.4 is a security release and the first series FreeSWITCH builds on Debian 13.
Rejected: keeping the outside repositories (newer point releases, but a second update source to
trust and watch); PostgreSQL 16 from outside on Debian 13.

## 2026-12-01: An automated installer and guarded upgrades, before go-live (4-22, 4-23)

What: installing becomes one command on the server that asks its questions, checks the answers
and installs everything; upgrading becomes `qpbx upgrade` with guards, a backup right before,
health checks after and automatic rollback; automatic updates are optional. Both come before
go-live, so the first real tenant's server is upgraded this way from the start.
Why: installing today needs a workstation with Ansible, built packages and a hand-written
inventory, which only developers can do; upgrades are a playbook run with no rollback. The
installer runs the same Ansible roles against the server itself, so there stays one way to build
a server (the roles are already tested in the lab and CI). Rejected: a separate shell installer
that duplicates the roles (two install paths drifting apart); automatic updates on by default
(a PBX upgrading itself in a busy hour; the operator chooses); rollback of packages only (a
migration that ran would leave the database ahead of the code).

## 2026-12-01: Debian 13 before go-live (4-20)

What: the platform moves from Debian 12 to Debian 13 as the next task, before the CI call
tests and go-live; FreeSWITCH moves to a newer version that uses PCRE2.
Why: Debian 12's regular security support has ended (long-term support only), Debian 13 is the
stable release, and moving before the first real tenant avoids upgrading a live server. A trial
build on Debian 13 (2026-12-01) built sofia-sip, spandsp and libshout (with GCC 14's new pointer
errors kept as warnings) and stopped at FreeSWITCH 1.10.12's configure, which requires PCRE 1,
gone from Debian 13. Rejected: bundling PCRE 1 into our FreeSWITCH package (keeps the tested
version but carries an unmaintained library; the user chose the newer FreeSWITCH); staying on
Debian 12 until after go-live.

## 2026-12-01: Hardening and capacity (4-19)

What: AppArmor enforces every Q-PBX service's profile; rules added from what complain mode
logged on the lab, each commented; the fax converters run inside the app's profile. IP trunks'
carriers skip Kamailio's flood and rate limits. A load tool runs bridged calls from a second
machine and reads the quality back from the call records. Poor audio (the hints' rule) becomes a
`CallQuality` event, and three in 15 minutes an alert for the tenant's admins.
Why: complain mode's log covered the real paths (calls, fax, push, imports) over weeks, so the
profiles are tight and proven; NoNewPrivileges forbids switching to a child profile at exec, and
dropping NoNewPrivileges for that would weaken more than a narrower converter profile gains;
carriers deliver many calls from one address, and limiting them turns a busy hour into
refused calls (the operator could allowlist them by hand, and would learn it the hard way); one
poor call is noise, a few in a quarter of an hour is a trunk or network problem worth a look.
Rejected: a converter child profile (refused under NoNewPrivileges); limits per carrier (no
data yet to set them); an alert per poor call; RTCP-XR or a separate quality probe (FreeSWITCH's
counters already give MOS and loss per leg).

## 2026-12-01: FreePBX importer (4-18)

What: a new area, `QPBX.Migration`, reads FreePBX's own backup format (its Backup module's
`.tar.gz`: per-module JSON plus SQL dumps and files) and creates the tenant's configuration
through Core's and Telephony's public functions, with a dry run first. Devices keep FreePBX's
SIP secrets. The backup gets in by a platform admin's upload (200 MB), the API, or a release
command through `rpc` for anything larger.
Why: a backup is what a FreePBX admin can always make, with no access to the FreePBX database;
reading it in memory (only the needed entries) keeps archive paths off the disk; going through
public functions keeps every check (limits, row-level security, destinations) and every
announcement. Keeping the secrets means phones need only the new server and domain, which is
what makes a migration day short (the user's choice). Rejected: the importer inside Web (import
logic in the web layer), reading FreePBX's MySQL directly (needs access to the old server's
database), new passwords for every phone.

## 2026-12-01: Mobile wake-up as the FreePBX module does it (4-17)

What: Q-PBX works with the Meow apps exactly as the FreePBX Meow Push module does, with nothing
of Meow built in: an extension switched to "wake the mobile app" gets a wake-up through the
relay on every incoming call, the caller hears ringing, the dial goes at once with
`X-Meow-Push`, and a dial that reached no phone waits for the extension to register and dials
again; nothing in time, the cancel and the no-answer steps. Each tenant pastes its own relay
token (made in the licence portal for its SIP domain), so Q-PBX sends the relay exactly what
FreePBX sends. This replaces 4-16's platform token and `sipDomain`, and drops QR login, RFC 8599
and Kamailio holding the INVITE from the plan (the user, 2026-12-01: "make it compatible, but
not implement Meow into this system").
Why: the relay already chooses phones by the token's owner and domains, so a token per tenant
needs no relay change and keeps tenants apart; the module's behaviour is proven with real
phones. Dialling first and waiting only when the dial reached no phone is the module's
"CHANUNAVAIL, then the new contact" with Kamailio's 480 standing in, and it rings an open app at
once. Two Kamailio changes make it quick: renewals are reported to call control (a woken app
may keep its contact, which Kamailio otherwise reports to no one), and a NATed TCP/TLS phone's
gone connection fails at once (a closed app's contact). Rejected: polling Kamailio's location
from call control (call control cannot depend on the edge, and it adds a round trip every
250 ms); waiting before every dial (an open app would ring late); the relay change for
`sipDomain` (not needed with tenant tokens); a status page as the module has (the call's log
lines and the check cover it for now).

## 2026-12-01: Push (4-16)

What: push lives in Notify behind one behaviour; the provider (push gateway or none) is a
platform setting with the gateway's address (qFiber's by default) and a write-only token. The
gateway client speaks the Meow relay's existing protocol and adds two things the relay will
accept: `sipDomain` on every request, and a `notification` request (id, kind, title, body).
Notification pushes are a third channel next to portal and email, for users with an extension,
off until switched on. A breaker pauses push for 30 s after 5 failures in a row.
Why: the relay chooses phones by extension within the token's domains, so on a multi-tenant
installation one token would wake every tenant's extension 101 without the domain (the user
chose to add `sipDomain` to the relay over one token per tenant); the relay has no notification
type yet, so Q-PBX defines it and keeps it off until the relay and the app take it. The token
follows its host so a typed address cannot receive it (as the FreePBX module does). Rejected:
one relay token per tenant (a token to make and manage per customer); building notification
pushes later (the format would be decided without the server side in mind); a general HTTP
client for the gateway (the outbound client's checks apply: HTTPS, public addresses, limits).

## 2026-12-01: Incoming call rules (4-15)

What: rules on calls from outside, for the company or one number, by caller pattern (the dial
rules' syntax), private callers or everyone else; allow, block (refused, 603, no message) or
send to any destination. The most exact pattern decides across the number's and the company's
rules, then the private rule, then everyone else. "Allow only these" is an "everyone else:
block" rule, offered as a quick button, not a separate mode. A caller that is withheld, missing
or not a number counts as private.
Why: one ordering by exactness means a company-wide block on a nuisance number holds even on a
number whose own rules send everyone else to voicemail, which is what people expect; reusing
the dial-rule patterns and destinations keeps one way of writing numbers and one destination
picker. Rejected: levels where the first level with any match decides (as dial rules do for
extensions and groups: here a number's catch-all would swallow the company's blocks); a block
with a message (it tells a nuisance caller the number works; "send" to an IVR or a message does
that when wanted); a separate allow-only switch (the rule says the same and shows in the list).

## 2026-12-01: Extension call types (4-14)

What: an extension has a call type (voice only, fax only, voice and fax) and a fax box its
faxes go to; a fax extension receives every call as a fax with no listening; a mixed one is
answered, the caller hears ringing for 6 seconds while mod_spandsp listens for the calling
tone (CNG), then the fax or the usual ringing. Without a box or fax in the plan it behaves as
voice only.
Why: a calling fax machine beeps every 3.5 s from the moment it is answered, so a short window
before the phones ring is reliable and simple (one decision point, read back from a channel
variable), and a dedicated fax extension skips even that. The faxes land in a fax box so
recipients, retention and the inbox work as for numbers. Rejected: listening while the phones
ring (stopping a bridge being set up when the tone comes is fragile, and a tone after a person
answered would cut the call); a fax machine on an ATA as the meaning of "fax only" (that is a
voice extension with a device today and works already); its own fax settings per extension
(the box has them).

## 2026-12-01: Fax sending (4-13)

What: the Fax area owns what a sent fax is (checks, the stored original, the TIFF, the outcome
and its retries, the report); call control owns the call: an Oban job per try that originates
`txfax` and follows the channel's events itself, rather than a parked call process. The number
goes the same way an outbound call does (dial rules, route, trunks with failover, admission,
minutes). The trunk's existing `fax_mode` and `ecm` now apply to both directions. Retries are
set per fax box (tries, minutes apart); busy, no answer and failures are retried, refusals (dial
rule, plan, route) are final. The report goes to whoever sent the fax (the portal user or none
for an API key, which has webhooks); the box's recipients get received faxes only. Plans can cap
sent pages per month (`fax_pages_per_month`), checked before each try. No call record is written
for a sent fax; the fax log is its record.
Why: a fax send has no caller leg to park, so the call process's machinery (features, transfers)
would be dead weight, while the job gives retries and survival across restarts for free; reusing
the outbound path keeps dial rules and fraud limits from being bypassed by fax. Rejected:
retries per tenant (boxes for different carriers want different patience); a CDR per try
(double counting in call history next to the fax log); JPEG and PNG now (ghostscript reads
them only through a PostScript helper that `-dSAFER` restricts; ImageMagick is a large attack
surface; left for 4-24).

## 2026-12-01: Fax receiving (4-12)

What: the fax box is a routing object in Core (a destination like an IVR, checked like one);
the new Fax area keeps the faxes, the receive job and conversion. A call to a fax box is
answered and received with `rxfax` by the call process; the job turns the TIFF into a PDF with
`tiff2pdf` in its own OS process under time and memory limits, stores it encrypted, logs it,
emails it to the box's recipients and announces `fax.received`. The proof in the lab is a
second FreeSWITCH on the backup VM (the fax peer, lab only) faxing a number through Kamailio as a
carrier would; it will also receive what 4-13 sends.
Why: Core must check that a destination is the tenant's and cannot read another area's tables
(the user chose Core over a run-time indirection); converting in a separate limited process
keeps a broken file from harming the app; a second FreeSWITCH through the real edge is the only fax
path testable without a fax machine (one FreeSWITCH faxing itself through two of its own SIP
profiles was tried first and dropped: test-only paths inside the product, and it hid the real
cause below). The SIP profile now sets `rtp-timer-name=soft`: without a media timer this build
reads audio only when a packet arrives, so anything that waits for the far end to speak first
stalls. Rejected: the box in the Fax area with a pluggable
destination check (around the boundary); converting in the app process (one bad file could
take memory); ghostscript for TIFF to PDF (tiff2pdf keeps the pages as they came; ghostscript is
for sending). Email-to-fax is planned in the spec, phase 7 (Postfix, SPF/DKIM with DMARC, the
fax box's allowed senders, limits, the same sending job).

## 2026-11-30: Hints and registrations (4-11)

What: hints are rules over what the trace and the media counters already hold, returned as
keys with values; the portal words them (so they translate and can be improved without touching
call control). A device's registration history is read from the same captured messages, by the
From user. Why: one source of truth for the ladder, the hints and the history; plain rules are
easy to test and to grow (each new case: a rule, a sentence, a test). Rejected: a separate
registration log written by Kamailio (a second source that can disagree), free-text hints in
Telephony (untranslatable), an AI summary (not predictable; maybe later as an extra).

## 2026-11-30: SIP capture and the call ladder (4-10)

What: Kamailio mirrors every SIP message as HEP3 (`siptrace`, `trace_mode` 1, no script changes)
to a collector in the app on the loopback; the app keeps `INVITE` dialogs and `REGISTER` only,
for the tenant a Call-ID belongs to, with digest secrets removed; FreeSWITCH's per-leg media
counters come from its call records. A call's page draws the ladder; tenants see their side of
Q-PBX (no FreeSWITCH hop, internal addresses masked), platform admins everything. Why: Kamailio
sits on both sides of FreeSWITCH, so one capture point sees phone, Q-PBX and carrier; HEP is the
standard (a Homer server can take the same feed later); attributing before storing means
strangers and scanners leave nothing, so a flood cannot fill the database. Rejected: Homer as a
required service (one more thing to run); sofia's own capture in FreeSWITCH (it misses the
phone and carrier side); storing everything and filtering at read time (unbounded under
attack); tcpdump of RTP (audio is out of scope; counters say enough for now). TCP and TLS
messages are written as UDP in the pcap: the SIP is what matters. Retention is a plan limit
(`sip_trace_days`, 7 when not set).

## 2026-11-30: Dial rules (4-9)

What: patterns in the dialling form (FreePBX's `X`, `N`, `Z`, `[..]`, `.`), compiled into E.164
with the tenant's number rule; levels extension, permission group, everyone; at the first level
with a match the most exact pattern wins, a block over an equally exact allow; no match:
allowed (the plan's classes and limits still apply; changed 2026-12-18: no match is blocked). A pattern written with the international
prefix means "abroad" (the home country excluded unless its code follows), so `00.` does not
also block local numbers. Rules are decided for the extension placing the call, including its
own forwards and follow-me; the tenant's routing (ring groups, number destinations, IVRs)
follows everyone's rules. An extension is in at most one group. Why: one model a non-technical
person can predict without ordering rules; checking every path to a carrier closes the classic
bypass (forward your own phone abroad). Rejected: ordered rule lists (first match wins; hard to
predict), regular expressions, matching the digits as dialled (forwards and the API use E.164),
groups as a field of the extension (kept with the group so the page shows them together).

## 2026-11-30: Dial rules and troubleshooting added to phase 4 (4-9 to 4-11)

What: two features made first-class and placed in 1.0, before fax: dial rules written the way
people dial (`052XXXXXXX`) with allow or block per everyone, permission group or extension and a
"try a number" box; and troubleshooting: every SIP message captured (Kamailio `siptrace` over HEP
to the app), a call's SIP ladder with FreeSWITCH's media facts and plain-language hints, and a
registration history per device. Why: diagnosing one-way audio, failed registrations and
dropped calls is the hardest part of running a PBX, and allowing or blocking numbers is hard in
FreeSWITCH; both decide whether operators switch. Before the first real tenant goes live,
because that is when they are needed. Who sees traces: tenant admins (own calls, platform
addresses hidden) and platform admins. Retention: a plan setting (days). Rejected: a separate
capture server (Homer) as a requirement (one more service to run; HEP keeps the door open to
one later); after 1.0 (go-live needs it); traces for every user (SIP shows addresses and
numbers of others). Enhancements (time-of-day rules, PIN override, live device trace, MOS
alerts, audio in the pcap) come later.

## 2026-11-29: Call-flow editor (4-8)

What: a number's routing drawn as a tree of HTML boxes (LiveView), edited by dragging a palette
item onto a branch (native HTML drag and drop, one small hook) or by clicking the item and then
the branch. No graph library: the routing is a tree from the number, so nested lists with CSS
connector lines show it, work right to left, on phones and with a screen reader. Records already
on the path are drawn once ("back to"), so loops end. Changes call the existing Core updates
(number destination, time condition, IVR, ring group), so the forms' checks, audit and cache
refresh apply. Rejected: a free-form canvas (a JavaScript graph library, positions to store;
it belongs to phase 8's flow builder, which can replace this page); drag only (no touch or
keyboard). Outside numbers are typed in the forms: there is nothing to drag.

## 2026-11-29: Recording (4-7)

- **Rules for the company, an extension or a route; the most specific wins** (the extension
  called, then the calling one, then the route, then the company). Queues join with 5-2.
- **MP3 written by FreeSWITCH (`uuid_record`), stored encrypted after the call.** Rejected:
  Opus (no FreeSWITCH file writer for it here; MP3 plays everywhere and voicemail already uses it).
- **On demand is `*1` during the call** (FreePBX's in-call key) or the API; `always` cannot be
  stopped from a phone.
- **The plan's `recording_storage_gb` is kept by removing the oldest recordings**, as the spec
  says; no separate retention days.
- **The caller is told when an extension has no phone online and no voicemail** (early media,
  then refused as before), instead of silence.

## 2026-11-29: Call parking (4-6)

- **FreePBX's layout**: transfer to 70 for the first free slot, to 71-78 for a given one; dial
  the slot to take the call; back to whoever parked it after 45 seconds. All per tenant.
- **The parked call holds its slot itself** (a registry key owned by its process), so a slot
  can never outlive the call; no table of parked calls to clean up after a crash.
- **The slot's lamp is the slot number's presence** (`71@domain`), so any phone key set to
  watch 71 lights with no extra configuration.
- **Parking numbers share the short-number space** with extensions and ring groups, checked
  both ways, while parking is on.

## 2026-11-28: Feature codes (4-5)

- **FreePBX's default codes** (`*97`, `*78`/`*79`/`*76`, `*72`/`*73`, `*90`/`*91`, `*52`/`*53`,
  `*8`, `**`), so phones and habits carry over from the system Q-PBX replaces; each tenant can
  change any of them, and only the changes are stored.
- **A code may not begin another**: a phone dials digits with no end mark, so `*7` beside
  `*72` could never be told apart.
- **Forwarding codes take the number after the code** (`*72<number>`). Rejected: asking for it
  with a prompt (more steps for a call that is usually dialled from a phone's speed key).
- **Pickup takes the caller's channel with FreeSWITCH's `intercept`**, after the ringing call
  has given itself up, so its no-answer step never runs. Park and retrieve come with call
  parking (4-6), recording on demand with recording (4-7).

## 2026-11-28: My account and recovery codes

- **Everyone has a "My account" page**: name and language, password, 2FA (a new phone; on;
  off only for tenant users, admins must keep it), recovery codes, sessions. Credential changes
  ask for the current password and end the other sessions, keeping the one in use.
- **No self-service password reset** (decided with the product owner): a forgotten password is
  a new setup link from an admin. Rejected: an emailed reset link (one more way in for an
  attacker who controls someone's mailbox).
- **Ten recovery codes, handed over when 2FA is set up** (at sign-in, on a new phone, on
  request), shown once and stored as SHA-256: each holds 50 random bits, so a slow hash adds
  nothing. A code is typed where the 6-digit code goes and works once. Admins can still clear
  someone's 2FA ("Reset 2FA") when both phone and codes are gone.

## 2026-11-28: Editable emails

- **Platform admins reword the emails, tenant admins do not**: one wording for the whole
  platform, per language. Rejected: per-tenant texts (not asked for; the platform's operator
  speaks for the service).
- **Plain text with `{placeholders}`**, the HTML part made from it. Rejected: editable HTML or
  a template language (escaping and broken markup become the admin's problem, and a template
  language can run more than it should). Unknown placeholders and missing required ones (the
  setup link's `{url}`) are refused on save.
- **Only changed texts are stored**; the rest come from the translations, so a new language
  or a corrected translation reaches every email nobody reworded.
- **One branded HTML layout for every email**, around the editable text: tables and inline
  styles (what email programs render), the logo as a PNG inside the email (remote images are
  blocked by default and SVG is not shown), one button (the first link that stands alone or
  after a short "Label:"), the alert's colour and severity. Admins edit words, never markup.

## 2026-11-28: Language menu and the maker's credit

- **Languages are a dropdown** in the top bar and on the sign-in pages, each language written
  in its own script, so a community-added language needs no layout change. Rejected: one
  button per language (fine for two, unusable at ten).
- **The credit ("Q-PBX by qFiber", linked to q-pbx.org) is always shown**, at the bottom of the
  sidebar and under the sign-in card, beside the version and a link to the source code. The
  source link answers AGPL-3.0 section 13 (users over a network are offered the source).
  Emails carry no credit: they go to the tenants' own people and customers.
- **The build is named by its commit** (the short id, linked to GitHub; "-modified" when built
  from uncommitted changes) until there are release numbers. The package build reads it on the
  host (`.git` is not copied into the build container) and passes `QPBX_REVISION`.

## 2026-11-28: IVR (4-4)

- **The menu runs in the call process** (`IvrFlow`, like voicemail), not as FreeSWITCH's
  `ivr` application with generated XML: a key then goes through the same Elixir routing as
  everything else, and a change applies on the next call with no reload.
- **Attempts are counted by us**, one `play_and_get_digits` try each, so a timeout and a
  wrong key can go to different destinations. No terminator key, so `#` and `*` can be
  options; typed extension numbers end two seconds after the last key.
- **Keys are an embedded list on the menu**, like ring group members (see 4-2).
- **A key press starts the hop count again** (a person chose it, so menus can link back to
  each other); timeouts and wrong keys add a hop, so a menu that sends unanswered calls to
  itself stops after the router's limit.
- **The greeting is one tenant prompt or one offered system prompt.** Rejected: chaining
  several prompts per menu (one recording does the job; not asked for).
- **Hold music is one of the tenant's prompts**, marked on the prompts page; no music ships
  with the server (the FreeSWITCH music packages are not installed, and their licence and size
  are not worth it when every business uploads its own). A menu can connect callers with it
  instead of a ring tone.
- **The hold music is kept decrypted** in the private temporary folder (one copy per tenant,
  removed when it stops being the hold music): every caller hears it, possibly many at once,
  so decrypting it per call would cost more than it protects. Voicemail stays decrypted only
  while it plays.
- **FreeSWITCH accepts key presses in every form** (`liberal-dtmf`): carriers and some phones
  send SIP INFO instead of RFC 2833 events, and the menu must hear them all.

## 2026-11-28: Time conditions and holidays (4-3)

- **One holiday list per tenant**, which each time condition follows or ignores
  (`use_holidays`). Rejected: several named holiday calendars per tenant (a calendar picker
  and a join for a need no tenant has shown; a second list can come later without changing
  how a holiday is stored).
- **Weekly rules are embedded in the condition** (days, from, to; a `to` at or before `from`
  runs past midnight into the next day), not a `schedules` table: they are read whole on
  every call and never shared.
- **Times are local wall-clock times** in the tenant's time zone, evaluated per call with the
  time zone database, so daylight saving needs nothing.
- **The override is a field on the condition** (closed, open, or the schedule), switched in the
  portal, the API, or from a phone with `*28<code>`; the phone code only toggles "closed now"
  and back, the common case. Rejected: a timed override ("closed until 14:00"), not asked for.

## 2026-11-28: Ring groups (4-2)

- **Members are an ordered embedded list** on the group (`members` jsonb), not a join table:
  the order is the ring order, a member can be an outside number with no record of its own,
  and a list sent replaces the saved one. Rejected: a `ring_group_members` table (an extra
  table, ordering and cleanup for a list read whole on every call). The tenant check on
  extension members is done in code on save; a deleted extension is skipped when ringing.
- **An extension member rings its phones only**, not its forwarding, follow-me or voicemail:
  the group decides what happens when nobody answers. Do not disturb skips the member.
- **Round robin's turn lives in the call-control cache** (an ETS counter per group), so it
  starts over on a configuration change or restart. Rejected: a database counter (a write on
  every call for a fairness detail nobody would notice resetting).
- **Extensions and ring groups share the short numbers**, checked on save of either.

## 2026-11-28: Destinations and prompts (4-1)

- **A destination is three fields on the record that points** (`<prefix>_type`, `_id`,
  `_number`), the shape numbers already had, with one validator and one router for all.
  Rejected: an embedded JSON value (it would change the numbers API and hide "what points at
  this extension" from plain queries).
- **Prompts are stored as uploaded** (WAV or MP3): our FreeSWITCH plays both
  (`mod_sndfile`, `mod_shout`), so no conversion tool is installed or run. Rejected:
  converting with sox or ffmpeg (another program to sandbox, for nothing callers hear).
- **System prompts are a curated list** of the English set: it also holds jokes no business
  would play ("asterisk_like_syphilis"), so the full folder is never offered.

## 2026-11-28: Phase 4 plan

- **No text-to-speech for IVR prompts:** a synthetic voice is not wanted for callers; uploaded
  recordings and the system prompts only. Rejected: a local or outside TTS engine.
- **Order:** calls first (destinations, ring groups, time conditions, IVR, feature codes,
  parking, recording, the call-flow editor), then fax, then push and Meow, then the importer
  and go-live; the parts that need the cloud server (real carrier, push keys, the first
  tenant) are built and tested against simulations first and finished there.

## 2026-11-28: Which repeats tell people again

- **Only events repeat their notice** (another attack, another fraud hit), at most every 15
  minutes. A condition that is still the same (a trunk still down, seen again after a
  restart) and anything acknowledged are counted silently. Rejected: remembering told states
  across restarts in the trunk and health monitors (each source would need it; the alert
  already knows it is open).

## 2026-11-28: Email and sign-in settings in the portal

- **Platform admins set outgoing email and the sign-in check in the portal**, which wins over
  the installation's (Ansible) values; an empty field falls back to them, so a fresh install
  works before anyone opens the page. Read at each email and each check: a change applies at
  once, with no restart. Rejected: a cache (one row read per email or sign-in is cheap, and
  a cache would need clearing on every node later).
- **If the settings cannot be read, sign-in uses the installation's check** rather than
  failing: signing in must not depend on this row.

## 2026-11-28: Shared portal components

- **One list component for every list** (`PagedTable`, a LiveComponent): search and paging
  live in it, so pages hand it rows and columns and no page has its own paging code. Rejected:
  the page number in the URL for these lists (each page would need its own params handling);
  server-paged lists (call records, audit log) keep theirs.
- **Pages compose `QPBX.Web.UI`** (chips, avatars, sections, the Save bar) instead of styling
  each one by hand, so a change to a piece changes every page.

## 2026-11-28: Portal design (3-13)

- **Meow's web palette and rules** (brand teal for actions, cyan for links and icons, amber
  scarce, every region with an edge, gradients only on night bands), as daisyUI themes, so
  qFiber's products look like one family. Fonts IBM Plex Sans and Vazirmatn (SIL OFL, served
  by the app; the CSP allows fonts from the app only).
- **A grouped sidebar instead of a row of buttons:** pages grouped by what people come to do.
  It is a plain fixed panel with a checkbox for phones, not daisyUI's drawer, which put the
  pinned sidebar off screen in right-to-left pages.
- **Dashboards as home pages, every card a link** to the page behind its number. The tenant
  list moved to `/platform/tenants`. Phones online come from Kamailio's memory at render
  time (no table of registrations; Kamailio is the source).
- **Forms on a page are cards by a layout rule** (`.page > form`) rather than editing every
  page, so related settings read as a group everywhere at once.

## 2026-11-28: Usage reports by email at any severity (3-12)

- **Usage thresholds and the monthly summary go to a person's email even at info.** The spec
  gives thresholds severity info (warning from 90%) and its done-when expects the email at
  80%; 3-8's rule (a person's email carries warning and critical only) kept it in the portal.
  Thresholds exist to warn people by email, so usage reports are the exception; other info
  alerts (missed calls, test alerts) still stay in the portal. Rejected: raising 80% to
  warning (the spec sets the severities) and emailing every info alert (3-8's reasons stand).

## 2026-11-28: Webhooks in the call tests (3-10)

- **The CI receiver is HTTPS with a throwaway CA**, made per run by `ci/calls/test.sh` and given
  to the playbook like an operator's `qpbx_outbound_ca_pem`, with only the receiver's address
  allowed inside. Rejected: a plain HTTP exception for CI, since webhooks are HTTPS only with
  no setting to turn that off.

## 2026-11-28: Alert sources (3-9)

- **Sources publish events; one Notify process turns them into alerts** (`QPBX.Notify.Sources`),
  because Telephony already depends on Notify and Notify must not call back. Each mapping is a
  pure function, tested per alert.
- **A change must hold for two checks before it is news** (health components, trunks), so a
  restart that takes a few seconds or one lost OPTIONS reply does not page anyone.
- **Kamailio's OPTIONS pings now accept live answers code by code.** `class=4` and `class=5`
  had included the 408 and 5xx the transaction layer makes itself when nothing answers, so a
  dead carrier stayed "active" forever (found by the 3-9 lab check; a phase 2 setting).
  Accepted: 2xx and 400, 401, 403, 404, 405, 407, 480, 481, 484, 488, 489, 501.
- **Usage thresholds fire on crossing:** each call's minutes are compared before and after,
  so a threshold fires once per period without storing which ones fired. Thresholds live on
  the plan (default 50, 80, 90, 100) with a per-tenant list replacing them. Minutes are shown
  to a tenth (a 1-minute lab allowance read "0 of 1" with whole minutes).
- **Notices are recorded resolved** (logins, usage, missed calls, voicemail): things that
  happened, with nothing to acknowledge and no "back to normal".
- **Login alerts:** the last 10 login addresses are kept per account; a login from another
  address is a notice to the person (not on the first login ever).
- **Crash loops come from the logger:** crash reports counted per kind of process (3 within 5
  minutes). Rejected: wrapping every supervisor.
- **A phone offline is an alert only after 15 minutes** (configurable), so re-registering
  phones and short network blips stay quiet; registering again resolves it.

## 2026-11-28: Notification service (3-8)

- **One alert per open key:** repeats while an alert is not resolved are counted on it, and
  recipients hear of them at most every 15 minutes, grouped. A partial unique index keeps two
  raises of the same key from making two alerts.
- **The catalogue is code** (kind: category, severity, audience); sources raise by kind. Only
  the mandatory categories (a platform admin's choice) are stored.
- **A person's email carries warning and critical alerts;** info alerts stay in the portal.
  Rejected: per-severity choices for each person (a form that saves unchanged would start
  emailing every info alert). Shared recipients set their own minimum severity, so billing@
  can get info by email.
- **Quiet hours hold back email only** (critical alerts excepted); the portal entry is always
  made. At most 20 emails an hour to one address.
- **One `notifications` table for what each recipient was told** on each channel (portal
  entries included, with `read_at`), instead of the spec's separate `notifications` and
  `notification_deliveries`: one row is one delivery. Templates are Gettext texts in code
  (no `notification_templates` table); usage thresholds arrive with 3-9.
- **The acknowledge link is a page with a button,** not an action on opening: mail scanners
  open links. Its token is random per email (only a hash stored), so Notify does not need the
  web layer's signing secret.
- **Alertmanager format for operators' receivers;** acknowledgements are not sent in it
  (Alertmanager has none).
- **Preferences are portal-only;** the API manages alerts and shared channels (a key is not a
  person).
- **The lab has a mail catcher** on the backup VM (`lab/tools/smtp_sink.py`, lab SMTP points
  there) so checks read the real email; recipients at `bounce.test` are refused, to test hard
  bounces.
- **The API's reply helper accepts a bare record:** returning a getter's struct had answered
  500 twice (3-5 and 3-8); the helper now renders it.

## 2026-11-28: Click-to-call and call control (3-7)

- **Click-to-call is an ordinary call from the extension:** its phones ring first (showing
  the number), and once answered the parked leg is routed exactly as if the phone had dialled
  the number, so admission, records, events and routing need nothing new. The leg is tagged
  with channel variables only Q-PBX can set (no SIP request can).
- **Hang up uses `uuid_kill`;** a hangup message waits behind the running bridge.
- **Blind transfer moves the caller's side** (the call id's channel); the other side is
  released. Moving the far side would need a second call process for a leg Q-PBX did not
  route. Hold, park, recording and barge come with their features (phases 4 and 6).
- **Only numbers reach FreeSWITCH:** targets are validated before any command is built.
- **A click that is not answered leaves no event yet** (FreeSWITCH's failed job is logged);
  the caller sees no call.* events for it.

## 2026-11-28: Live event stream (3-6)

- **The key goes in the WebSocket handshake header** (`Sec-WebSocket-Protocol`, Phoenix's
  `authToken` scheme), never in the URL, where nginx and the app would log it. Rejected: a
  `?token=` parameter; a key in the join message (every socket could then be opened without
  one).
- **Tenant keys with `read` only;** platform keys do not stream (no cross-tenant stream yet).
- **Same message as webhooks, same event id:** bus events get their `id` when published, so a
  program using both can match them. Adding the field kept version 1 (a new field, nothing
  removed or changed).
- **Revocation closes the stream at once** (`ApiKeysRevoked`), and every channel re-checks
  its key each minute, which catches expiry and a deleted tenant.
- **No origin check on this socket:** no cookie is involved, so the check would guard
  nothing and would block dashboards on customers' own domains. Sobelow's cross-site
  WebSocket rule is ignored for it in `.sobelow-conf`, and a test keeps the portal's `/live`
  socket on its origin check so the ignore cannot hide a mistake there.

## 2026-11-28: Webhooks (3-5)

- **Signature like the common providers':** HMAC-SHA256 over `"<timestamp>.<body>"`, sent as
  `x-qpbx-signature: v1=<hex>` with `x-qpbx-timestamp` and `x-qpbx-event-id`; the timestamp
  lets receivers refuse replays (5 minutes), `v1=` leaves room for a second scheme during a
  change. The secret is encrypted, not hashed: signing needs it.
- **Retries:** 30 s doubling to at most 6 hours apart, for 24 hours, then dead and
  `WebhookDeadLettered` (the 3-9 alert). A 2xx is success; any other answer, a timeout or a
  refused address is a failure.
- **No ordering promise:** deliveries run in parallel (10 at once) so one slow receiver or a
  retry does not hold back the rest; the body's `created_at` and `id` let receivers order and
  drop repeats. Rejected: one queue per endpoint in order (a failing endpoint would stall
  every later event for a day).
- **Resend makes a new delivery of the same event** (same `id`), so the log keeps both.
- **Deliveries are kept 30 days** (daily prune).
- **Endpoints are checked at save and on every delivery:** an address that resolves inside
  is refused when saved (a clear message) and again when sent (DNS can change).
- **The secret can be rotated** (the old one stops at once), so a leaked secret does not
  mean losing the endpoint and its log.

## 2026-11-28: Outbound request safety (3-4)

- **One client in the integrations area** (`QPBX.Integrations.request/3`), the first piece of
  that area: webhooks (3-5) live there, and notifications (3-8) will call it. Rejected: a
  separate top-level area (the module map has none for it).
- **Mint directly, not Req/Finch:** connecting to the checked address while verifying the
  certificate for the name needs `Mint.HTTP.connect(..., hostname:)`; a pooled client would
  resolve the name again on its own. One connection per request (these calls are few).
- **One inside answer refuses the whole name** (a name with public and private answers is a
  rebinding trick, not a mistake).
- **HTTPS only, always** (2026-11-28, final; replaces the phase 3 approval's "a
  platform admin can allow plain HTTP"): no setting turns plain HTTP on. Trusted inside
  networks (`qpbx_outbound_allow_cidrs`) and extra certificate authorities
  (`qpbx_outbound_ca_pem`) are installation settings in the inventory, not portal toggles:
  they lower a boundary, so they need server access. The lab trusts the backup VM, whose test
  receiver serves HTTPS with a certificate from the lab's own CA (`lab/tools/lab-ca.sh`).
- **Backup target host keys are pinned per address:** a target that moves is scanned once at
  its new address (trust on first use, as before), instead of failing until someone deletes
  the file by hand.

## 2026-11-28: Call and registration events (3-3)

- **One call event type with a `type` field** (`CallEvent`: started, ringing, answered,
  transferred, ended, missed) on one topic, rather than six structs: every step shares the
  same fields, and webhooks and the event stream subscribe once. Version 1.
- **`ringing` is the far end's ringing** (FreeSWITCH's progress events on the caller's
  channel), not the moment a dial starts: an extension with no phone registered never
  "rings". **`missed`** is a call that rang extensions and ended without anyone answering
  (also when it then went to voicemail); calls out to carriers are never missed.
- **Kamailio pushes registration changes** to the app over HTTP (`http_async_client`, its own
  worker, so SIP replies are not held), only for new, removed and expired contacts.
  Rejected: polling Kamailio's location table (seconds late, and a growing dump to compare);
  a write-through location table in Postgres (Kamailio would need write access to the
  database). The phone's user agent goes hex-encoded, so nothing in it can break the JSON.
- **Explorer uploads (binary bodies) move to 3-11**: the explorer sends JSON only;
  fax (phase 5) is the first big upload API, so 3-11 is where it gets file inputs.

## 2026-11-28: API resources (3-2)

- **One security component for every route** (suggested in review, kept as built): the key
  pipeline (`QPBX.Web.Api.Auth`) and the per-action check (`QPBX.Web.Api.Authorize`) are
  written once; a route only declares its scope and key kind, the same declaration the
  OpenAPI document shows. Tenant isolation stays in Core (scoped calls, row-level security).
- **Records and their OpenAPI schemas come from the Ecto schemas,** with secrets left out
  by rule (redacted fields plus a fixed list of names). Rejected: a hand-written JSON view per
  record, which drifts from the schema and can leak a new secret field.
- **The API takes numbers in E.164 only.** The portal turns local formats (02-123-4567) into
  E.164; programs send the canonical form. Rejected: guessing local formats in the API.
- **Setup links are emailed, never returned by the API.** A link sets the account's password,
  so returning it would hand the account to whoever holds the key. A device's SIP password and
  a new key's token are returned once, in the creating response, as in the portal.
- **Voicemail audio is fetched through a signed link valid 5 minutes** (no key needed), so a
  browser or a CRM can play it without holding the key. Rejected: audio only with the key
  (no way to hand it to a player).
- **Call records and the audit log page in the database** (time, then id); configuration
  lists page in memory. Bans are one list (they expire within hours).
- **Parity is a test:** every portal page action is mapped to its API route; form-only events
  and a person's own sessions are the only exceptions. Tenant-owned trunks exist in Core but
  have no portal page, so the API does not expose them yet.
- **Lifting a fraud block or a ban is idempotent** (204 even when nothing was blocked), as Core
  already behaves.

## 2026-11-28: API foundation (3-1)

- **Scopes:** `read` (every GET), `write` (changes to configuration), `calls` (call control,
  3-7), `fax` (phase 5), `admin` (users, keys, webhooks). Platform keys use the same scopes on
  platform resources. Each endpoint also says which kind of key may call it (tenant,
  platform, or either).
- **Keys are `qpbx_` plus 32 random bytes, stored as SHA-256 only**, shown once, revoked by
  deleting the row (the next request fails). Why SHA-256 and not Argon2: the key is random and
  long, so a slow hash adds nothing, and every request checks it. Expiry is chosen at creation
  (30, 90 or 365 days, default 90, or never). Rejected: forcing an expiry on every key, which
  breaks integrations without warning.
- **A wrong API key does not count towards the login IP block.** A misconfigured integration
  retrying an old key would otherwise lock its office out of the portal, and a 256-bit key
  cannot be guessed.
- **Rate limit:** fixed one-minute windows per key, counted in memory on the node. Rejected:
  counting in Postgres (a write for every request). Good while one node serves the API.
- **The OpenAPI document is built from the code:** each API action describes itself once
  (`operation/1`), the same description enforces scope and key kind, and a route without one
  fails the tests. Rejected: the `open_api_spex` library (a large DSL for what a page of code
  does, and its Swagger UI loads from a CDN, which the portal's CSP forbids); bundling Swagger
  UI (about 1.5 MB of outside JavaScript). The explorer is a small script of our own.
- **The document and the explorer are public** (they describe the software, not anyone's
  data); every call from the explorer needs a key.
- **Idempotency keys** are kept in Postgres for 24 hours per API key, tied to the request
  (method, path, body); server errors are not kept, so a retry runs again.
- **Pages:** an opaque cursor over the id order. Configuration lists are paged after loading
  (hundreds of rows at most); call records will page in the database (3-2).

## 2026-11-27: Phase 3 approved, with three choices

- **The portal design pass runs right after phase 3** (task 3-13), over every page at once,
  before phase 4; building it earlier would redo the pages phase 3 adds.
- **Email:** hard bounces are caught at send time in phase 3 (the relay refuses them at once);
  delayed bounces wait for phase 7, which builds the inbound mail server anyway; per-tenant SMTP
  goes to Phase D until a tenant asks.
- **Webhooks to plain HTTP are refused by default;** a platform admin can allow them for the
  installation (the lab's test receivers need it). Private and internal addresses stay refused
  either way. (Replaced on 2026-11-28: HTTPS only, always; see 3-4.)

## 2026-11-27: Phase 2 closed; known limits moved to a deferred phase

- Phase 2 is closed on its done-when conditions (all met in the lab). The real Grandstream
  phone test agreed for phase 2 is deferred, and the known limits (design pass, real
  carrier, IPv6, S3 and append-only backups, tenant deletion, prompt license, email delivery,
  runtime translations, an unused API) go to "Phase D" in `docs/STATUS.md`, to be scheduled
  later.

## 2026-11-27: Tenant users and their own extension (2-11)

- **One user per extension, one extension per user** (`users.extension_id`, unique), set by a
  tenant admin; linking an extension to a new user unlinks it from the previous one.
- **What a tenant user may change is a fixed list** (DND, call waiting, forwarding, ring time,
  follow-me), enforced in Core, not only in the page; name, number, outside caller ID and
  devices stay with admins (spec: tenant users see their devices).
- **Recordings and the fax inbox** join My extension when those features exist (phases 3 and 4).

## 2026-11-27: Our own libshout in the FreeSWITCH package (2-11)

- **Cairo and X11 came from Debian's libshout3** (through libtheora, a video codec), which
  `mod_shout` needs for MP3 voicemail. Rather than drop MP3 or accept a graphics stack inside
  the media server, the package builds libshout 2.4.6 without Theora into its own prefix, as
  it already does for sofia-sip and spandsp, pinned to the checksum Xiph publishes.
- FreeSWITCH is also configured without PNG and FreeType (video overlay features Q-PBX does not
  use), and the build no longer installs FFmpeg headers.

## 2026-11-27: Backups and restore (2-10)

- **SFTP to another server for both tools** (pgBackRest 2.60 from the PostgreSQL repository has
  an SFTP repository type; restic too), with a chrooted SFTP-only account. S3 targets (spec: "or
  an S3 bucket") are a settings change in both tools, added when an operator needs one.
- **The order of a restore is fixed by the keys:** restic's password comes from the inventory
  (kept off the server), restic returns the secrets file, which holds pgBackRest's cipher and
  the master key. So the inventory password is the one thing that must survive the server.
- **A new backup key on the rebuilt server** (authorized on the target by the playbook), rather
  than restoring the old one: the old key is not needed to read the backups.
- **Status files, not log parsing,** feed the health check; the backup jobs write them.
- **The restore test never writes into the real repository** (`qpbx_restore_test`), and removes
  its key from the target afterwards.
- Later: an append-only target (restic rest-server, pgBackRest repository host) so a
  compromised server cannot delete its own backups.

## 2026-11-27: Call tests: the real playbook in a container (2-9)

- **CI installs Q-PBX with the same Ansible playbook as a server**, into a Debian 12 container
  running systemd (podman, privileged), instead of a hand-written compose setup that would drift
  from production. One switch, `qpbx_in_container`, skips what a container cannot do (load
  AppArmor profiles, set the clock, realtime scheduling); everything else is identical.
- **SIPp runs on the server, on loopback addresses**, so Kamailio tells phones from carriers by
  source address as in production, and the same suite runs against the lab VM.
- **Answering scenarios log a marker and stop themselves**, rather than counting calls:
  Kamailio's OPTIONS pings to carriers (answered with `-aa`) would otherwise count as calls.
- **Calling scenarios are generated straight-line files** (`gen.py`): SIPp fixes pcap paths and
  response codes when it loads a scenario, and branches are fragile.
- **The test waits for Kamailio to see the carriers up** (OPTIONS every 20 s) instead of
  shortening the ping interval for tests.

## 2026-11-27: Call records from the JSON spool only (2-8)

- **The spool is the one source of CDRs.** The plan said "from event-socket events, written in
  batches; import of the spool". Every leg is in the spool anyway, with every variable, and the
  spool must be imported for the app-down case; reading the events as well would be a second
  path doing the same thing, needing de-duplication. Batches come from the spool (up to 500
  files a round); the cost is up to about 4 s before a call shows in the portal.
- **The spool moved to `/var/lib/qpbx/cdr-spool`** (group `qpbx-media`), where FreeSWITCH writes
  and the app may delete.
- **Rows show what people know:** the call process tags legs with extension numbers, the
  dialed destination, the tenant and the trunk, rather than device logins.
- **One row per leg; the portal shows one per call** (a-legs) unless every leg is asked for.
- **`usage_daily` is kept up to date at import** (no nightly job), in the tenant's time zone.
- Platform-wide CDR search and the tenant export archive (spec: configuration, CDRs,
  recordings, voicemail, faxes) come with the API work in phase 3.

## 2026-11-27: Voicemail and encrypted storage (2-7)

- **Voicemail lives in Telephony** (tables `mailboxes`, `greetings`, `voicemails`), next to
  the call process that records and plays it; Core keeps extensions. Web and Edge use it
  through `QPBX.Telephony`'s API and events.
- **A data key per file, wrapped by the master key, in the file's own header** (spec: "a data
  key per file wrapped by the master key"): a table stores only the file key, and moving to
  KMS changes nothing in the files' format. AES-256-GCM with the format tag as AAD.
- **Plain audio only in tmpfs** (`/run/qpbx-media`, group `qpbx-media`): FreeSWITCH records
  there and plays decrypted copies from there; each file is removed as soon as it is stored
  or played. Rejected: FreeSWITCH writing to `/var/lib/qpbx/voicemail` (plain on disk).
- **The call process drives voicemail over the event socket** (answer, playback, record,
  play_and_get_digits), like every other feature; no `mod_voicemail`, which would keep its
  own storage and config.
- **MP3 recordings** (mod_shout): small enough to attach to email; browsers play them.
- **The email job carries the storage key, not the audio**, so Oban's table never holds
  audio and a deleted message is not sent.
- **English prompts: FreeSWITCH's "Callie" set** in its own package (`qpbx-sounds`, 8 kHz,
  voicemail, digits, IVR, misc, time), pinned by SHA-256. Its license is listed as MPL by
  packagers; to confirm before a public release.
- **Without a mailbox, unanswered calls end as before**; a mailbox needs a PIN (Argon2,
  trivial PINs refused, 3 tries per call).

## 2026-11-27: Call admission and fraud protection (2-6)

- **Admission runs in the call process before each carrier bridge,** not in the dialplan
  answer: the destination is known only after routing (forwarding, follow-me, transfers), and
  every path out goes through a trunk dial that carries its number and class.
- **An empty class list allows local, mobile and international, never premium,** so existing
  plans keep working and the high-cost list is blocked unless a plan names premium.
- **Minute caps are enforced during the call** (`sched_hangup` with the seconds left), so one
  long call cannot run past a cap. Usage is counted now (hourly rows) rather than waiting for
  CDRs (2-8).
- **Concurrency and velocity counts live in memory per node** (one active node carries calls;
  revisit with HA). Blocks are stored; lifting one clears its attempt window.
- **Money-based caps stay out** (spec: only if operators need them).

## 2026-11-27: Echo test, transfers and redirects in phase 2; SRTP from phones (2-5b)

- **Moved into phase 2 (decided by the project owner):** the `*43` echo test, blind and
  attended transfers and following 302 redirects. Without `*43` nothing tested audio, and
  transfers are basic PBX behaviour. The rest of the feature codes stay in phase 4.
- **The echo is a loopback service bridged like any answered call,** so attended transfers
  (REFER with Replaces) work with it; its dialplan is served to loopback channels only.
- **SRTP from phones:** accept SDES on RTP/AVP (`rtp_allow_crypto_in_avp`,
  `rtp_secure_media_inbound=optional`) and run the sofia profile with `enable-soa=false`:
  FreeSWITCH 1.10.12 answers RTP/SAVP, and sofia-sip's offer/answer engine then rejects the
  stream (`m=audio 0`, a call without audio). With it off, Meow gets SRTP and audio.
  Calls to phones stay plain RTP until offering SRTP is decided per device.
- **A registration replaces the login's older contacts** (one login, one device).

## 2026-11-27: Accept optional SRTP offers (2-0b)

- **`rtp_allow_crypto_in_avp=true` (global):** phones and Meow offer SRTP as `a=crypto` on
  RTP/AVP (best effort, RFC 4568 practice); FreeSWITCH otherwise refuses the call with 488.
  Set globally because the offer is checked before any dialplan runs.

## 2026-11-27: Busy lamps in production; a device may log in as its extension (2-0b)

- **A device with no label logs in as the extension number** (one per extension). Most
  phones, softphones (Meow) and FreePBX habits expect login = extension: they dial and watch
  "102", and show callers as "101". Other devices keep `<extension>-<label>`. Changes the
  2-2 rule (every login `<extension>-<label>`) only by allowing the empty label.
- **Busy lamps follow the 2-0a design:** the call process emits `CallState`, the edge area
  publishes it through `pua_json`; Kamailio's presence server answers subscriptions. The
  app republishes voicemail lights when Kamailio's start time changes, because its presence
  state is in memory.

## 2026-11-27: Call control (2-5)

- **Inbound event socket, one connection:** Elixir connects to FreeSWITCH (127.0.0.1:8021),
  receives channel events and starts one process per parked call; commands go back as
  `sendmsg`. Rejected: outbound sockets (FreeSWITCH connecting per call), which add a listener
  and a second failure path, for the same one-process-per-call result.
- **The dialplan only parks;** the router decides after the park, as an action tree (busy /
  no answer / failed branches), so every rule is a pure, tested function and FreeSWITCH holds
  no tenant logic. Admission (limits) will run before the park answer in 2-6.
- **Failover between carriers in Elixir,** across a trunk's addresses in Kamailio. Busy and no
  answer are final; carrier errors move on.
- **Outward caller ID is a number, never a name** (the name equals the number), so no internal
  name or login reaches a carrier. Forwarded calls show the tenant's number that was called.
- **Static fallback answers 503** (500 at the carrier through Kamailio): the carrier's
  forward-on-failure to a backup number takes over.

## 2026-11-27: Protection settings in the admin panel; bans on disk; plain PostgreSQL

- **Thresholds live in the database (`edge_settings`), read by Kamailio at run time** through
  an htable reloaded on change, so an admin changes them without a restart. pike was replaced
  by per-address counters in 2-second buckets, because pike's threshold is fixed at start.
- **Bans are stored (`edge_bans`) and loaded by Kamailio at start with their expiry;** the
  short-window counters stay in memory (a restart only resets a window).
- **No TimescaleDB.** Nothing so far is time-series at a scale plain PostgreSQL 16 cannot
  handle; the largest such table, the call log (2-8), is about 36 million rows a year at
  100,000 calls a day, handled with indexes and, if needed, native monthly partitioning.
  TimescaleDB would add an extension to package, back up and upgrade, with parts under its
  own licence. Revisit only for heavy usage analytics.

## 2026-11-27: Edge protection (2-4)

- **Kamailio detects and bans in memory at once; the app carries whole-address bans to
  nftables** (polling every 5 s), so the kernel drops a banned address before Kamailio sees
  it. Rejected: Kamailio calling the app (an outbound HTTP module, and a failure path when
  the app is down).
- **Bans of one address and port stay in Kamailio,** because many phones share an office
  address and nftables sets hold addresses only.
- **Office IPs are never banned as a whole;** an alert is raised (the spec's "never without an
  alert"). Notifications pick up `EdgeAlert` in their phase.
- **Ban expiry in the kernel (nftables element timeouts),** not only in the app's 60 s sync,
  so bans end on time even while the app is down.

## 2026-11-27: The Kamailio edge (2-3)

- **Registration trunk passwords reach Kamailio over JSON-RPC (`uac.reg_add`), not a view.**
  They are encrypted in the database and the key is not in it; the app pushes and reconciles
  every minute, which also covers a Kamailio restart. Rejected: storing HA1 for carriers (the
  carrier's realm is not always known in advance).
- **Registration trunks are identified by the R-URI user** (Kamailio registers as the trunk's
  UUID, which is unguessable); **IP trunks by source address** in the dispatcher, which holds
  IP trunks only. A shared host made the first-match source lookup ambiguous.
- **Outbound failover across a trunk's addresses happens in Kamailio** (priority order, 4 s
  per address, OPTIONS pings); failover between carriers stays with call control (2-5).
- **No in-dialog relaying:** requests from outside may only go to FreeSWITCH, because every
  call is bridged there.
- **FreeSWITCH reaches phones through Kamailio** with `sip_route_uri`; trunks by naming the
  trunk's edge id in a header Kamailio removes.
- **SNI from a generated `tls.cfg`** (one profile per tenant certificate directory), rewritten
  after each certificate change; acme.sh signals tenant issues and renewals by touching
  `tenants/.updated`.

## 2026-11-27: Telephony data model (2-2)

- **One SIP login per device** (`<extension>-<label>`), not per extension: a lost phone is cut
  off alone, and the extension rings all its devices.
- **Platform trunks are the carriers;** no separate `carriers` table, which would hold only a
  name. Tenant trunks are bring-your-own-carrier.
- **An IP trunk's address belongs to one IP trunk across all tenants,** because Kamailio
  finds the trunk (and tenant) of an incoming call by its source address. Registration trunks
  may share a host (two tenants on the same carrier).
- **Trunk passwords are encrypted with Cloak** (Kamailio needs them in clear to register;
  they will reach it over JSON-RPC, not through a database view).
- **DID destinations are `destination_type` with `destination_id`,** plus `destination_number`
  for an external number. Phase 2 has extension and external; more types come with their
  features.
- **Number rules: platform default, tenant override, Israel built in** when neither exists.
  Country-specific short forms (Israeli 1-800, star numbers) are not handled yet.
- **Every telephony write announces `ConfigChanged` after its commit;** call control (2-5)
  drops its cache on it.

## 2026-11-27: How Kamailio reads credentials (2-1)

- **Read-only views shaped for Kamailio's htable,** loaded into memory and reloaded on change
  over JSON-RPC (`QPBX.Edge`), as the spec's "keeps routing data in shared memory" asks.
  Kamailio keeps working from memory while PostgreSQL is down. Rejected: `auth_db` (a
  database query per request).
- **Only HA1 is stored,** never the password. HA1 is MD5 because SIP digest and the phones
  require it, and it is password-equivalent for its realm, so only Kamailio's role reads it.
  SHA-256 digest (RFC 8760) can be added later for clients that support it.
- **The digest realm is the tenant's SIP domain;** tenant slugs are therefore fixed after
  creation.
- **The `kamailio` role in the playbook now runs after the app,** whose migrations create
  the views Kamailio loads at start-up.

## 2026-11-27: The busy-lamp trial in two steps (2-0)

- **2-0a first:** Kamailio's presence server, with states published as JSON through
  `pua_json` (by a script standing in for Elixir), checked with scripted subscribers for the
  dialog, presence and message-summary packages. **2-0b once calls work:** Meow's own live
  engine test, which needs a real call between two extensions to see ringing and on-call lamps.
  Why: the Meow proof needs call control (2-5); the publishing design should not wait for it.
- **Elixir publishes through `pua_json`** (JSON over Kamailio's local JSON-RPC), so Q-PBX needs
  no SIP stack of its own to drive lamps. To confirm in 2-0a.

## 2026-11-27: Invoicing later; busy-lamp trial with Meow

- **Billing and invoicing becomes phase 11** (after 1.0): rates, charges per client from CDRs
  (DIDs held, external minutes), automatic detailed invoices by email. Its spec is written and
  approved before it starts. Version 1 stays without billing, as the spec says.
- **No Grandstream phone is available now:** the phase 2 busy-lamp and voicemail-light trial
  uses Meow (desktop build from qFiber's Meow repository, on a throwaway profile) plus a
  scripted SIP client as the other party. The Grandstream check is repeated once a phone is
  available; until then that part of phase 2's Done-when stays open.

## 2026-11-27: Phase 2 setup

- **Lab testing:** the team registers a real Grandstream phone and Meow to the lab and makes the
  test calls; carriers are simulated in the lab (two test carriers standing in for Partner
  and Cellcom); a real carrier is tested later on a public server.
- **Kamailio 6.0** from the Kamailio project's signed Debian repository. Rejected: Debian's
  5.6 (no longer maintained upstream).
- **Voicemail is encrypted from phase 2:** the storage layer gets per-file envelope encryption
  now, and recordings and faxes reuse it in phase 4 (moves part of security item S10 earlier).
- **Backups in the lab go to a second VM;** the timed restore runs onto a third, fresh VM.

## 2026-11-27: Certificates without root (1b-8)

- **acme.sh runs as `qpbx-acme`;** reloading nginx and Kamailio, which needs root, moved to a
  root-owned systemd path unit that watches the certificate files. Rejected: a sudo rule for
  the reload (a wider door), or keeping acme.sh as root.
- **Tenant certificate renewals inside `tenants/` are not watched yet:** Kamailio does not
  serve them until phase 2, which adds a watch per tenant certificate.

## 2026-11-27: Master key in AWS KMS (1b-6)

- **The same master key is wrapped by KMS** (Encrypt), not replaced by a new KMS data key, so
  switching needs no re-encryption of stored data and can be reversed with the backed-up key.
- **AWS credentials sit in the server's environment file.** A thief of the server can still
  ask KMS for the key while the credentials are valid, but every unwrap is logged in AWS and
  access can be revoked there; the plain key is never on disk. On AWS machines, an instance
  role would remove the stored credentials (later, if Q-PBX runs on AWS).
- **The switch removes the plain key from the server only after the app has started with
  KMS, and only when the operator confirms an off-server backup** (`qpbx_kms_key_backed_up`).

## 2026-11-27: Login protection details (1b-3)

- **Blocks are per client IP only;** accounts are never locked, so nobody can lock an
  admin out on purpose. Platform-allowlisted IPs are exempt from blocks and checks.
- **The human check fails open on an outside service's outage** (network error or 5xx), as
  Friendly Captcha's documentation advises; per-IP limits still apply. A 4xx (wrong key) fails
  closed so a misconfiguration is noticed.
- **Built-in proof of work uses the ALTCHA format** (public, documented), so the open-source
  ALTCHA widget could replace our small solver later. Used challenges are remembered per node
  (ETS); a shared store comes with the second app node (phase 9).

## 2026-11-27: Fraud caps without rating

- Phase 2 caps minutes per destination class per hour, day and month, and treats a
  platform-managed list of high-cost prefixes as premium (blocked unless allowed). Why: real
  money caps need a per-prefix rate table, close to the rating the spec excludes; class caps
  plus the high-cost list stop toll fraud without it. Rejected for now: money-based caps.

## 2026-11-27: Visual call-flow editor in 1.0

- Phase 4 adds a drag-and-drop editor for each DID's routing (time conditions, IVRs, ring
  groups, voicemail), built on the LiveView canvas that the phase 8 flow builder extends.
  Rejected: forms only until phase 8; a read-only diagram in 1.0.

## 2026-11-27: Trunks and carrier failover

- **Several signalling addresses per trunk** with OPTIONS health checks (Kamailio dispatcher),
  because carriers differ (Partner gives one IP, others two or four).
- **Outbound failover between carriers** is standard and is already in the spec's ordered
  trunk failover; added: per-trunk caller ID rules, because a carrier may refuse to present a
  number it does not hold.
- **Incoming failover between carriers** cannot be done by the PBX alone: only the carrier
  holding a number can deliver its calls. Q-PBX supports it by accepting backup (alias)
  numbers that route like the DID, for use with the carrier's "forward on unreachable".

## 2026-11-27: Phase 1 review answers

- **FreeSWITCH modules confirmed, plus additions:** mod_opusfile and mod_shout (recordings as
  Opus or MP3, as the spec says), mod_bcg729 (G.729, optional in the spec; built from
  xadhoom/mod_bcg729 against Debian's libbcg729), mod_loopback (local routing and transfers)
  and mod_json_cdr (every call leg also spooled to disk as JSON, so no CDR is lost while
  Elixir is down; Elixir imports the spool in phase 2). Packages carry a build stamp.
- **nginx in front of the app** (reverses the P1-09 "app serves TLS itself" choice), so the
  operator can run ModSecurity. nginx terminates TLS, serves ACME challenges, and runs as
  `www-data` with only `CAP_NET_BIND_SERVICE` (no root master). The app listens on
  127.0.0.1:4000 and holds no capabilities. The real client IP comes from nginx
  (`X-Real-IP`, trusted from localhost only); behind a CDN, nginx trusts the CDN header only
  from the CDN's published ranges.
- **Tenant office IP limits confirmed:** at most /24 (IPv4) or /48 (IPv6).
- **Secrets file goes into the encrypted file backup** (phase 2), with the backup password
  kept off the server.
- **Login rate limits:** per client IP, 5 failed attempts block for 1 hour, 5 more for
  24 hours (phase 1b).
- **Languages are configuration:** one list in `config :qpbx, :locales`; each language has its
  own `.po` files, so adding one needs no code change.

## 2026-11-27: Security baseline

- **What:** the spec gains a "Security baseline" (database, login, TLS everywhere, sessions,
  encryption at rest, encrypted recordings, private temp data, least privilege). STATUS.md
  has the phased plan.
- **Changes to earlier decisions:**
  - Sessions move from signed cookies with a 12 h expiry (P1-04) to server-side sessions
    checked on every request: 15 min idle timeout, 12 h maximum, instant revocation.
  - 2FA becomes mandatory for tenant admins too, not only platform admins.
  - The Cloak key gets a key-provider behaviour (local file, AWS KMS) instead of only an
    environment variable.
- **Answers:** plain SIP on 5060 stays open for phones and trunks (carriers mostly
  use it), with TLS 5061 and SRTP as the default and in provisioning; AWS KMS is the first
  external key store; a built-in self-hosted proof of work is the default login challenge,
  next to Friendly Captcha, Turnstile and Captcha.eu; full-disk encryption is a later option.
- **Why now:** sessions, login protection, enforced row-level security and the database role
  split change code that phase 2 builds on, so they come before phase 2 ("phase 1b").
  Recording encryption and private media buffers come with recording (phase 4), and
  cross-server TLS with HA (phase 9).

## 2026-11-27: Certificates (P1-10)

- **acme.sh**, pinned by commit, runs as root from systemd timers (daily renewal, and every 5
  minutes for new tenant domains in per_host mode). Rejected: certbot (no broad DNS plugin
  set without extra packages per provider).
- **Reload without restart:** after every issue or renewal, the app clears Erlang's PEM cache
  over `bin/qpbx rpc`, and Kamailio reloads TLS over JSON-RPC. Calls and portal sessions stay up.
- **Wildcard certificate files use `*.<domain>` as the main name,** so wildcard and per_host
  certificates never share files in acme.sh's store.
- **Lab testing uses Pebble** (Let's Encrypt's test ACME server) with real HTTP-01 and DNS-01
  validation (`lab/acme/`); the lab-only DNS plugin never ships in the roles.

## 2026-11-27: Packaging and server layout (P1-09)

- **FreeSWITCH modules:** the spec's list (sofia, xml_curl, event_socket, spandsp, conference,
  callcenter, opus) plus the core modules FreeSWITCH cannot run calls without: mod_dptools
  (answer, park, bridge, playback), mod_commands (API commands), mod_dialplan_xml (static
  fallback), mod_sndfile, mod_native_file, mod_tone_stream, mod_local_stream, mod_say_en,
  mod_console and mod_logfile.
- **FreeSWITCH is built from public GitHub sources** (signalwire/freeswitch v1.10.12,
  freeswitch/sofia-sip v1.13.17, freeswitch/spandsp at commit 0d2e6ac, because newer spandsp
  breaks mod_spandsp in 1.10.12). No SignalWire token is needed for this.
- ~~The app terminates TLS itself on 443~~ Replaced by nginx in front (phase 1 review, above).
- **Secrets are generated on the server** (`/etc/qpbx/secrets.json`, root only) on first
  install and never leave it. It must be in the backups: losing the Cloak key makes TOTP
  secrets unreadable.
- **PostgreSQL 16 comes from the PostgreSQL project's apt repository** (Debian 12 ships 15).
- **Kamailio is Debian 12's 5.6 package** for phase 1; the version for phase 2 is chosen with
  its real config.
- **App package versions carry a build stamp** (`0.1.0+YYYYMMDDHHMMSS`), so every build upgrades.

## 2026-11-27: Dual-stack IPv4 and IPv6

- **What:** every client-facing part (SIP edge, RTP, portal, API, provisioning, firewall)
  supports IPv4 and IPv6; the service IP gets one address of each family. Spec updated.
- **Why:** IPv6 is common on mobile networks and some ISPs, and native IPv6 avoids NAT, which
  causes most SIP audio problems. Carriers are often IPv4-only, so trunks pick their family
  and FreeSWITCH bridges between the two.
- **Rejected:** IPv4 only (the spec did not mention IPv6).
- **Lab gap:** the local libvirt network is IPv4-only, so IPv6 is tested in containers and
  unit tests until a lab network with IPv6 exists.

## 2026-11-27: Developer documentation layout

- **What:** the developer guide is `docs/DEVELOPING.md`; each module documents its purpose,
  public API, events and gotchas in its own `README.md`; `docs/STATUS.md` and this log are
  updated in the same commit as the code. The spec section on tooling-specific project memory
  was removed.
- **Why:** the repository should read as a normal open source project; editor and tooling
  configuration stays on each developer's machine.

## 2026-11-27: Firewall design (P1-08)

- **Twelve named sets** `<allow|block>_<ssh|sip|https>_<v4|v6>`; scope `all` fills all three
  scopes. The allowlist wins through rule order in the base ruleset (allow accepted before
  block dropped). Rejected: one set per kind (cannot express scope).
- **Every sync replaces all sets in full** (atomic per set in `qpbx-fwd`), on each change and
  every 60 s. Simpler than diffs and it repairs drift. Expiry is handled by the next sync
  (within 60 s), not by nftables timeouts.
- **Lockout guard:** an empty database never empties the SSH allow sets; Ansible seeds the
  first management IPs into both the base ruleset and the database.
- **Tenant entries** are SIP allow only and at most /24 (IPv4) or /48 (IPv6), because they
  bypass SIP bans for everyone. The spec gives no width limit; this one is a safety default
  that is easy to change.
- **Tenant entries are allowed at the nftables level for all SIP traffic;** per-tenant
  meaning (only that tenant's domain) is applied by Kamailio in phase 2.

## 2026-11-27: License: AGPL-3.0 plus a contributor agreement

- **What:** Q-PBX stays AGPL-3.0, as the spec says. Outside contributors sign a CLA
  (`CLA.md`) that lets qFiber relicense their contributions, including under commercial terms.
  Copyright holder: qFiber.
- **Why:** the goal is free software that only qFiber can sell under closed, commercial terms.
  The AGPL alone does not stop others from selling or hosting it, but it forces them to publish
  their changes; the CLA keeps qFiber able to dual-license.
- **Rejected:** PolyForm Noncommercial and FSL-1.1 (source-available, not open source, against
  the spec's goal of an open source release).

## 2026-11-27: Accounts (P1-04)

- **Row-level security semantics:** inside `QPBX.Core.with_tenant/2`, `app.tenant_id` is set
  and only that tenant's rows are visible or writable. Outside it (platform admin screens,
  background jobs) the setting is empty and all rows are visible. This is the spec's "safety
  net": it catches a tenant-scoped request whose query forgot its filter. Rejected: denying all
  rows when unset, which would force every platform query through a bypass role.
- **Setup links are signed tokens** (`Plug.Crypto`, 48 h) carrying a fingerprint of the
  password hash, so a link works once and dies when the password is set. No token table.
- **Separate login pages** for platform admins and tenant users, since they are separate tables.
- **TOTP accepts the current and the previous 30 s window,** and never a code at or before the
  last accepted one.
- **TOTP secrets are encrypted with Cloak**, as the spec asks for secrets.
- **Every changing Core function takes an actor** and writes its audit entry in the same transaction.

## 2026-11-27: Plans, tenants and the database role (P1-03)

- **A nil plan limit means unlimited.** Tenant `limit_overrides` may set a limit to nil too.
- **Only minute caps for now** (per day and per month). Spend caps wait for an answer on rates
  (see STATUS.md, open questions). Rejected: guessing a rating model.
- **The app's database user is not a superuser** in every environment, because superusers
  bypass row-level security. Dev/test use role `qpbx`.
- **Time zones use the `tz` package** with bundled IANA data. Rejected: `tzdata`, which
  downloads updates at runtime, unwanted on a hardened server.

## 2026-11-27: Phase 1 clarifications

- **`qpbx-fwd` is written in Go.** Why: one small static binary that is easy to audit and
  ship as a `.deb`, kept outside the BEAM. Rejected: a second Elixir release (much larger
  for three commands), C (harder to keep its input parsing safe).
- **CI is GitHub Actions** on `qfiber/q-pbx`.
- **Two certificate modes** (spec updated): a wildcard through DNS-01 with any acme.sh DNS
  provider (Cloudflare by default), or one certificate per hostname through HTTP-01, including
  one per tenant SIP domain issued on tenant create. Why: not every operator uses Cloudflare
  or has a DNS API. Rejected: wildcard-only (the original spec).
- **Certificates get a ninth Ansible role, `certificates`,** using acme.sh. Why: the spec's
  eight roles named none, and the certificate is shared by Kamailio and the web server.
- **The phase 1 lab is a local Debian 12 VM** (libvirt) until real lab hardware is ready.
- **User model for 1.0:** each user belongs to one tenant; platform admins live in their own
  `platform_admins` table, as the data model lists. Rejected for now: users with roles in
  several tenants.
- **Reseller tier is scheduled as phase 10** (spec updated). It stays out of 1.0, as the spec's
  non-goals say. Its design is written and approved before that phase starts.
- **Setup links in phase 1:** a minimal SMTP mailer sends account setup links, and a CLI
  command prints them. The rest of the notification service stays in phase 3. Why: a tenant
  admin needs a way to set a password and 2FA before phase 3 exists.
- **FreeSWITCH is built as our own `.deb` in CI** with only the spec's modules, using the
  SignalWire token (a CI secret). Rejected: installing SignalWire's prebuilt packages at
  deploy time (the install would depend on their repository).

## 2026-11-26: Decisions locked in by the product spec

Source: `docs/SPEC.md`, "Decisions locked in". The spec does not record the alternatives
that were rejected, so they are not listed here.

| Area | Decision |
| --- | --- |
| Name / repo | Q-PBX (`qfiber/q-pbx`) |
| Deployment | Multi-tenant SaaS |
| Media engine | FreeSWITCH |
| SIP edge | Kamailio |
| Control plane | Elixir, Phoenix, LiveView, Oban; one Mix project with enforced module boundaries |
| Database | PostgreSQL |
| Hosting | qFiber's own servers and IP space; Debian 12, native install with Ansible |
| Reliability | Single server first, active/standby later |
| Scale target | Under 500 extensions in version 1, designed to grow |
| Portal languages | English and Arabic (full RTL) |
| First phone brand | Grandstream |
| Desktop and mobile app | Meow (existing qFiber product) |
| Push | A per-installation provider; qFiber uses its own push gateway and sells access to other operators |
| License | AGPL-3.0 |

Architecture choices the spec also fixes (same date, same source):

- One Mix project with the `boundary` library instead of an umbrella. Why: the isolation of an
  umbrella without eleven separate apps to maintain. Rejected: umbrella project.
- Kamailio authenticates all SIP; FreeSWITCH accepts SIP only from Kamailio; `mod_xml_curl`
  serves dialplan and configuration, not a user directory.
- One routing path: every call is parked and driven by an Elixir call process over the event
  socket. No feature is also written as XML dialplan.
- Registration-based carrier trunks are registered by Kamailio, so FreeSWITCH nodes hold no carrier state.
- The Elixir app runs without root; nftables changes go through the separate `qpbx-fwd` helper
  (three commands over a Unix socket, `CAP_NET_ADMIN` only).
- No Docker in production; Docker only for CI integration tests and a later demo.

## 2026-12-18: The installer asks three things; the master key may live in a key service

The installer asks only the domain, the first admin's email and where the master key is kept;
everything else has a default or is set on a welcome page at the first sign-in (#89). The
master key may be kept by AWS KMS, Google Cloud KMS, Azure Key Vault or a self-hosted HashiCorp
Vault or OpenBao (Transit, AppRole), each a small module behind `KeyProvider` speaking the
service's HTTPS API, with no new dependency (Google's service-account token is signed with
OTP's `:public_key`). The installer makes the key, shows it once to keep off the server, and the
playbook wraps it, checks it unwraps, and removes the plain copy once the app has started.
Rejected: direct PKCS#11, which needs each HSM maker's native library and a separate helper
process; an HSM is reached through Vault/OpenBao or a cloud's HSM-backed key service. Moving the
key from the portal: the web app would hand the master key to a root process.

## 2026-12-18: Transcription by outside services only

Transcription of recordings and voicemail (#94), and later live call audio (#95), use outside
services only, chosen per company with the company's own key and off by default; Q-PBX holds no
AI keys of its own. Why: a Q-PBX server can be 1 vCPU and 1 GB, which cannot run a speech model,
and recordings are private, so each company decides whether its audio leaves the server.
Rejected: a local model on the server, or as an optional separate server.

## 2026-12-18: Two-factor for everyone; only a signed-in person grants access

Every account must have a second factor, company users included, and cannot remove its last one
(the security audit found company users signing in with a password alone). Changing a second
factor, or making an API key, asks for the password and a current code, counted as sign-in
attempts, so a stolen session and password cannot swap in the attacker's factor. API keys cannot
make keys, platform admins or tenant admins, or clear anyone's 2FA: a key acts without a second
factor, so any of those would turn a leaked key into an account. This is the one exception to
"anything in the portal, the API can do", like approving an agent's change. A passkey-only
account confirms with a recovery code (shortcut: no passkey ceremony on My account yet).
Rejected: 2FA optional per company (an admin choice that leaves the weakest accounts open);
keys making keys with fewer scopes only (the child still outlived its maker's revocation).

## 2026-12-19: Reach test calls ring one outside number; a single allowed fax sender needs more than its domain

What: a Reach test call may ring the company's extensions or the one `test_number` of its calling
rules. A fax box's sender listed as a single address is proven by SPF only when the envelope sender
is that same address, else by a DKIM signature; a whole listed domain is as before.
Why: a test call skips the calling hours and the calls to one number, which protect the people
called, so it must reach only the company itself. SPF vouches for a domain's servers, and providers
check the envelope sender against who signed in more often than From.
Rejected: test calls to extensions only (a company tries its menu from outside too); a confirmation
by email for each fax (no provider needs it whose customers cannot write as each other).

## 2026-12-19: Nobody listens to an emergency call

What: the phone that rang on an emergency call and listened in (2026-12-13) is removed, with its
setting and API. Listen, whisper and join never reach an emergency call, the emergency service's
call back, or any other call of an extension on one; a listener already there is cut off. The
company is still told (alert, email, push, webhook), and the caller can bring a colleague in with
their phone's own conference.
Why: the one listening may be who the caller is afraid of, and their keys could talk over the
emergency service. The other calls count too: a phone that joined them carries the emergency call.
Rejected: listening only, without speaking (the same danger); letting each company choose (the one
who chooses may be the danger); a phone that only rings (the alerts tell the same).

## 2026-12-19: Admins neither end, move nor, by default, record an emergency call

What: hanging up and transferring are refused to every admin, the platform's too, for an emergency
call, the service's call back and the other calls of an extension on one. They are recorded only
with one platform setting, off at first, on the settings and welcome pages with a warning; on, the
companies' own recording rules apply to them.
Why: an admin may be who the caller fears, and a recording is listening afterwards. Some countries
forbid recording these calls, and an operator elsewhere may have to keep them.
Rejected: a setting per company (its admin would be the one choosing); allowing the platform's
admins to hang up a stuck one (its own phone, the carrier, or a restart ends it).

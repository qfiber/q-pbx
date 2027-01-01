# Moving a company to another cell (#10)

**Approved 2026-12-31. Built (`lib/qpbx/moves/README.md`), M-1 to M-6: a company fetched by the new cell while it works in the old one, then paused and
switched, with its certificate, phones and passkeys, and the old copy removed, by the directory's pages ([guide](guide/platform/move-an-organization.md)). The
whole was reviewed, and moved in the lab while lines were cut and servers stopped (`lab/done-when/directory-move-faults.mjs`).** It starts from [CLUSTER.md](CLUSTER.md) (a company's rows and files are
copied to the new cell, its DNS and phones repointed, a short outage) and [DIRECTORY.md](DIRECTORY.md).

A platform admin starts a move on the directory, on the company's row: **Move**. Both cells are in the same
directory and on the same release; anything else is refused.

## What stays the same

- **The company's address and SIP domain.** Every phone's password is stored bound to that domain, and phones set up by hand have it
  typed in. So `acme.cell-a.example.com` keeps its name and leads to cell B by one DNS record of its own, which wins over cell A's
  wildcard. A company's own domain that is a CNAME to it follows by itself.
- Users with their passwords and second factors, phones with their logins, keys, webhooks, single sign-on, numbers, menus, recordings,
  voicemail, faxes, call records, audit log. All ids stay (they are UUIDs, so none can clash in the new cell).
- Passkeys, on the company's own address: the new cell goes on using the name they were made for. To be proven in the lab.

People sign in again: sessions are not copied.

## The steps

1. **Check.** The page lists what stands in the way and what the admin has to do. Most of it is known only when cell B has the company's rows, so it is
   worked out during the preparation, again and again, and the switch cannot begin while something is refused or not chosen:
   - refused: releases differ, the plan or the reseller is not in cell B, too little disk space (cell B stops fetching files below 10% free), no emergency
     route in cell B for the company's country, no certificate for the company's address in cell B yet (it asks for one by itself, through cell A; one with its own certificates only, `selfsigned`, needs none);
   - to choose: for each of cell A's own trunks that the company's routes use, the trunk of cell B that takes its place;
   - to do outside Q-PBX: the DNS record; carriers that send the company's numbers to cell A's address, or know
     its trunk by that address; phones set up by hand with `sip.<cell A>` as their proxy, listed by name.
2. **Prepare**, with the company working as always: the admin adds the DNS record, still leading to cell A, with a
   lifetime of 60 seconds (and one for `fax.<address>`, if faxes come by email: a record of its own ends cell A's wildcard below it); cell A tells the company's phones to register every minute. Files and the history (call records, audit log, past
   faxes) are copied, for as long as it takes; cut off, it goes on where it was. A record or file deleted meanwhile is deleted in cell B too.
3. **Move**, when the admin says so or at a time they chose. It begins once the company has no call in progress; after a wait the admin sets,
   they give up, or end the calls (the wait may be up to a day). Before it waits, cell B is brought up to date once more, so that the pause is short. Then:
   1. Cell A pauses the company: no new calls but emergency calls, nothing can be changed, waiting faxes, webhooks and calls
      placed by Q-PBX go along, emails already queued are sent from cell A. It says so once 10 seconds have passed, for the records of the last calls.
      The admin sets how long the pause may last (10 minutes unless changed); after that cell A goes on.
   2. What changed since the preparation is copied, and compared on both sides: rows per table, and every file's size and checksum.
   3. Cell B writes the company and, before it commits, asks the directory, which gives the company's names to cell B in one transaction. **This is the point of no
      return.** If the answer is lost, cell B hears it at its next question and writes the company then.
   4. Cell B turns the company on. The admin changes the DNS record; the page asks for it and shows when it is seen.
      Cell A drops the phones' registrations and closes their connections, and provisioned phones are told to fetch their settings.
4. **After.** The page shows which phones have registered in cell B, whether the DNS and the certificate are right, and calls to the
   company's numbers that still arrive in cell A, whose records cell B fetches. Cell A keeps a locked copy for some days, then removes rows and files, once no call came for 30 minutes and while cell B is well.

**Before the point of no return** any failure ends the pause: the company goes on in cell A as if nothing had happened, and what cell B has stays for the
next try, until the move is cancelled. Which side it is on is decided by the directory's row alone, so a crash or a cut line at any moment leaves the company in one
cell, never in two and never in none. While cell A cannot reach the directory during a pause, it stays paused, since it cannot know; taking it out of the
directory ends that, and is safe only when the company is not in cell B.

**Emergency calls** work throughout: through cell A during the pause and for phones still registered there, through cell B from the
switch on. A phone that is between the two has no service at all until it registers: that is the outage, and why it is kept short.

**The outage:** the last copy, then the DNS record's lifetime and one registration. A minute or two is the aim; the lab measures it.

## Security

- **The two cells talk directly**; the directory never sees the data, as now. It tells each of the two
  cells of the move: cell A the certificate of cell B, cell B the address of cell A. Cell B asks with its own certificate and the move's id (known to these three; it takes
  the place of a separate ticket) and gets that company's data only, until the move ends.
- Cell B takes what it gets as input from outside: every row must be the company's own and as its forms would take it, and the directory hands over only names that were the company's in cell A (`QPBX.Moves.Accept`). A broken cell harms the company it hands over, nobody else.
- Passwords, keys and files are encrypted with a cell's own master key. Cell A opens them, sends them over TLS, and cell B
  encrypts them with its own; nothing is written unencrypted. No cell gets the other's master key.
- Cell B checks what comes: every row is of this company, of a known table and valid, every file key well formed. A broken cell A can
  spoil the company it hands over, not another.
- Tables are listed as copied, left out or handled on their own; a test fails for a new table in none of the lists, so nothing is forgotten in silence.
- Start, switch, failure and removal are in the audit logs of the directory and both cells.
- Cell A's backups hold the company until they expire, as after a deletion; the page says until when.

## Billing

The days counted in cell A stay counted, cell B counts from the day of the switch, whose earlier calls came along. The directory makes one statement for the month as if nothing had
moved, whichever cell it asks first. A company's own discount goes along. The minutes used of the plan's month go along, so a move does not start the allowance again.

## Not built

- Moves without a directory, or between directories.
- Cell A passing phones or calls on to cell B: see Decided, 2.
- Changing the DNS by itself: providers differ, and it needs a password for the whole zone.
- Many companies in one go: one at a time per pair of cells.
- Moving back is a move like any other. On to a third cell only once the cell before has removed its copy, late records included.
- Moves through `/v1`: a person starts one, chooses the trunks and changes the DNS records while the page is open.

## Decided (2026-12-31)

| # | Question | Decided | Rejected |
| --- | --- | --- | --- |
| 1 | The company's address | Stays; one DNS record per moved company | A new name under cell B: no DNS work, but every phone gets a new password and those set up by hand must be visited |
| 2 | Phones that still ask cell A after the switch | Not passed on: they are away until the DNS change reaches them, a minute or two | Cell A passes them on for some days: hardly any outage, but much more work, and those phones depend on both cells |
| 3 | Cell A's copy after the move | Locked for 7 days (a platform setting), then removed; or at once with a button | Removed at once: nothing left to look at when something is missing |

## Order of work

Each lands with tests; the lab check comes with M-4 and grows in M-5.

| Step | What |
| --- | --- |
| M-1 | The list of tables; a company written out and read in, secrets and files included, tested by reading it into a second database |
| M-2 | Ticket and transfer between cells, preparation that can be cut off and goes on |
| M-3 | The check, the pause, the switch in the directory, and going back on any failure |
| M-4 | DNS, certificate, phones, trunks, passkeys in the new cell; removal in the old one |
| M-5 | The pages (English, Arabic), billing of the month, the guide |
| M-6 | One bug and one security review of the whole, then done-when: a company with phones, voicemail and recordings moves in the lab, everything works in the new cell, the old one keeps nothing; with the line cut and each cell and the directory stopped at every step |

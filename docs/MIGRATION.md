# Moving a company from FreePBX, FusionPBX or 3CX

For platform admins. A company's setup on FreePBX 15 to 17, one domain of FusionPBX, or a 3CX 20
system comes over into a Q-PBX company in one step: you upload a file, read what would happen, and press Import.
Nothing changes on the old server. Running the import again leaves alone whatever already exists
(only the numbers are pointed again), so you can import early and again just before the cutover.

## 1. Get the file

**FreePBX 15, 16 or 17.** In FreePBX, Admin > Backup & Restore, make a backup with at least the
modules you use (all of them is fine) and download the `.tar.gz`. Call records in it are never
read. A backup from FreePBX 13 or 14 cannot be read: restore it on FreePBX 15 or later and back
it up there.

**FusionPBX.** FusionPBX has no backup of one domain, so Q-PBX ships a small export script. It only
reads. On the FusionPBX server, as root:

```sh
curl -fsSLO https://raw.githubusercontent.com/qfiber/q-pbx/main/priv/migration/fusionpbx-export.sh
bash fusionpbx-export.sh pbx.example.com        # the domain's name, as FusionPBX shows it
```

It writes `fusionpbx-pbx.example.com.tar.gz` in the current folder (readable by root only; a
second argument names another file): the domain's settings from FusionPBX's database, its
recordings, voicemail greetings and hold music. It holds the phones' SIP passwords and voicemail
PINs: keep it as safe as a backup. Given a domain that is not there, it lists the ones that are. It needs `psql` reaching FusionPBX's database as `postgres` (the
default install); set `PGDATABASE` if the database is not called `fusionpbx`.

**3CX 20.** In the web client's admin pages, Backup, make a backup **without a password** and
download the `.zip`. Tick the options for recordings of menus and voicemail greetings if you want
them to come over; call history and call recordings are never read. It holds the phones'
passwords, voicemail PINs, the licence key and the certificate's key: keep it safe, and delete the
copies when done. A backup from an older version cannot be read: update 3CX first.

## 2. Import

1. Create the company in Q-PBX (Platform > Organizations), with a plan that allows enough
   extensions, ring groups, menus, queues and rooms.
2. Add the company's phone numbers to a trunk for it (Platform > Numbers). Numbers that are not
   on the server yet are reported and left out; import again once they are.
3. On the company's page, "Import from FreePBX, FusionPBX or 3CX": upload the file and press "Check
   the file". Nothing is written yet. The list shows every item with what would happen to it:
   new, already there, partly carried over (with the reason), or not carried over (with the reason).
4. Press Import. The list then shows what was done. New SIP passwords and voicemail PINs (when
   the old ones were too weak) appear here once: note them.

The same through the API, with a platform key: `POST /v1/tenants/{id}/freepbx-import`,
`POST /v1/tenants/{id}/fusionpbx-import` (the file as the body, `application/gzip`) or
`POST /v1/tenants/{id}/threecx-import` (`application/zip`), and `?apply=true` to import. On the server: `bin/qpbx rpc 'QPBX.Release.fusionpbx_import("slug",
"/path/file.tar.gz")'` (or `freepbx_import`, `threecx_import`), then again with `, true`.

## What comes over

- Extensions with their names, caller ID, ring time, call forwarding, follow-me and do not
  disturb; their phones keep their SIP passwords, so they register again without being touched
  once they point at Q-PBX.
- Voicemail boxes (PIN, email, attachment) and their greetings.
- Phones FusionPBX provisions: MAC address, model and busy-lamp keys. (FreePBX's Endpoint
  Manager phones are not read: add them on the devices pages or by CSV.)
- Ring groups, IVR menus and their recordings, announcements, time conditions with their hours
  and holidays, day/night switches and FusionPBX's call flows (each gets a Q-PBX feature code,
  given in the report next to the old one), queues with their agents, conference rooms with
  their PINs, paging groups, call parking.
- Where each number goes, including routes by caller ID; blocked numbers; the phonebook; hold
  music.
- FreePBX's and FusionPBX's outbound routes become the company's dial rules (which numbers it
  may call), with their times, PINs and caller ID matches; digits a route adds go on the
  company's route for those numbers.
- "Dial 9 for an outside line": when every outbound route strips the same digits, they become the
  company's outside-line prefix (FreePBX and FusionPBX), so phones and their speed dials keep
  working.

### From 3CX

- Extensions, with the forwarding of their "Available" status and "ring my mobile" as follow-me;
  voicemail (PIN, email, the greeting for every status); ring groups, paging groups, queues with
  their agents, digital receptionists with their recordings, trunks' numbers and where they go,
  blocked numbers, the company's and departments' contacts, the company's and queues' hold music.
- **Hours.** Where 3CX sends a group's, queue's or receptionist's calls elsewhere on holidays, in
  breaks or when closed, Q-PBX gets a time condition in front of it, named after it ("Main menu
  (802) hours"), and everything that pointed at it points there. Holidays of all departments become
  the company's, for the next two years.
- **Outbound rules** become dial rules by prefix and length. A rule by length alone allows numbers at home of
  that length, and numbers abroad only when it is long enough (nine digits after the
  international prefix); the prefix every rule strips becomes the outside-line prefix. A rule for
  some extensions only applies to everyone here, and the report says so.
- **Phones must be set up again.** 3CX phones sign in with a random name (3CX's
  "authentication ID"), Q-PBX's with the extension number; the password stays the same. Desk
  phones with a MAC address and their busy-lamp keys come over, so pointing them at Q-PBX's
  provisioning address is enough. 3CX's own apps do not work with Q-PBX.
- Not carried over: the other statuses' forwarding, different forwarding for calls from inside,
  announcements 3CX plays before a closed, break or holiday route, departments, users' own
  contacts, call flow apps and fax.

## What does not

The report names each of these with the reason, so nothing is dropped silently:

- Users of the old portal (invite them in Q-PBX), call records, logs.
- Trunks and gateways: carriers are the platform's in Q-PBX.
- Settings with no Q-PBX equivalent, for example a queue's join announcement, a FusionPBX
  conference centre's second room (give it its own number), and modules
  such as DISA or dynamic routes.
- A number that is an emergency number in the company's country gets the next free one, and the
  report says so.

## 3. Cut over

1. A day or two before, import and read the report. Fix in Q-PBX what it says was not carried
   over and matters to the company.
2. At the cutover, import again (only what changed in between is added), then point the phones
   at Q-PBX: the company's SIP domain is on its page. Phones Q-PBX provisions can be pointed at
   its provisioning address instead.
3. Move the numbers: ask the carrier to send them to Q-PBX (or move the trunk).
4. Make a test call in and out, check voicemail and the main menu, then turn the old server off
   when you are sure.

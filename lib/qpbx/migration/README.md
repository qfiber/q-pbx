# Migration (`QPBX.Migration`)

**Purpose:** bringing a tenant over from another PBX (FreePBX 15 to 17, from a backup made by its
Backup module; one FusionPBX domain, from the export our script writes; 3CX 20, from its backup), and bulk imports from CSV files people fill in (extensions, numbers, the phonebook). Only
through Core's and Telephony's public functions; no tables of its own.

**Public API:**
- `freepbx_dry_run(scope, path)`: what importing the backup at `path` into the scope's tenant
  would do, writing nothing.
- `freepbx_import(scope, path, actor)`: does it. Running it again skips what exists.
- Both take `only` (`Only`): one company's part of a backup that served several,
  `%{extensions: [...], ring_groups: [...], dids: [...], ivrs: [names], announcements: [names],
  time_conditions: [names], queues: [...], conferences: [...], paging: [...], daynight: [names],
  contacts: [group names], blocked: true, parking: true}`;
  a kind left out takes nothing, a ring group keeps only this company's extensions and outside
  numbers (a queue or paging group only its extensions). `QPBX.Release.freepbx_import(slug, path, apply, only)` passes it.
- `fusionpbx_dry_run(scope, path)`, `fusionpbx_import(scope, path, actor)`: the same for one
  FusionPBX domain's export (`priv/migration/fusionpbx-export.sh`); `{:error, :not_an_export}` for
  any other archive; `only` as FreePBX's. `QPBX.Release.fusionpbx_import(slug, path, apply, only)`
  on a server.
- `threecx_dry_run(scope, path)`, `threecx_import(scope, path, actor)`: the same for a 3CX 20
  backup (`.zip`, made without a password); `only` as FreePBX's.
  `QPBX.Release.threecx_import(slug, path, apply, only)` on a server.
- `backup_dry_run(scope, path)`, `backup_import(scope, path, actor)`: any kind; a zip is 3CX's, an
  archive with `qpbx-export.json` FusionPBX's (the platform's import page).
- They return `{:ok, %{items: [%{kind, name, status, notes, id}], stopped: false}}` (kinds `prompt`,
  `extension`, `ring_group`, `ivr`, `announcement`, `holiday`, `time_condition`, `queue`,
  `conference`, `paging`, `did`, `inbound_rule`, `blocked`, `contact`, `parking`, `trunk`,
  `route`, `dial_rule`, `device` (a phone), `other` (what a module the import does not carry
  holds); status `new`, `exists`, `partial`,
  `skipped`; notes in plain English) or `{:error, reason}` (`:not_a_backup`, `:legacy_backup`,
  `:encrypted` and `{:threecx_version, version}` (3CX), `{:too_large,
  name}`, `{:unreadable, text}`, an archive error).

- `csv_template(kind, scope)` / `csv_columns(kind, scope)`: a file to fill in (header and
  example rows) and its columns; `kind` is `:extensions` (a tenant's) or `:numbers` (the
  platform's columns with a platform scope, a tenant's with a tenant scope).
- `csv_dry_run(kind, scope, text)` / `csv_import(kind, scope, text, actor)`: the same report
  shape (item kinds `extension`, `did`, and `file` for columns the import does not take) or
  `{:error, reason}`: `:empty`, `:too_large`, `:too_many_rows` (the platform's `csv_upload_mb`, 2, and `csv_rows`, 2,000), `:not_utf8`,
  `:unclosed_quote`, `:missing_number_column`.

- In a cell of a directory (#9) every import ends at the first name the directory did not reserve because it
  is away or at a limit (`Stop`): `stopped: true`, the last item says why, what came before it is imported. An
  extension whose phone could not be reserved is removed again, so the same import run later adds both.

**CSV (`QPBX.Migration.CSV`):**
- `CSV.parse/3`: RFC 4180 quoting, CRLF or LF, a byte-order mark, `;` as the separator when the
  header has no comma (spreadsheets in many countries); column names lowercased, spaces as `_`;
  blank rows skipped; each row keeps its line number for the report.
- `CSV.Extensions`: `number, name, caller_id, sip_password, mac, voicemail, voicemail_pin,
  voicemail_email, call_waiting, dnd, ring_seconds, forward_always, forward_busy,
  forward_no_answer, follow_me, call_type, fax_box`. Each row: the extension, one desk phone
  (login = the extension number; the password given when Core takes it, else a new one in the
  notes; the MAC kept for provisioning) and, with `voicemail` yes, a mailbox (the PIN given, or
  a new one in the notes; one refused as weak is replaced). Empty cells keep the defaults; yes
  or no as yes/no/true/false/1/0; phone numbers as the tenant dials them (made E.164);
  forwarding and follow-me take an extension number or a phone number (follow-me numbers
  separated by spaces or `;`, given ones switch follow-me on); `fax_box` by name. Every value
  is checked (with the extension's own changeset) before anything is written, so the dry run
  and the import refuse the same rows, with the line and the reason.
- `CSV.Numbers`: platform `number, trunk, reseller, company, destination_type, destination` (the trunk by
  name, the company by slug or name, empty keeps the number with the platform; a number already
  here for the same company only gets its destination, one held elsewhere is refused); tenant
  `number, destination_type, destination` (the tenant's own numbers). `destination_type` is a
  destination kind or `none`; `destination` is an extension's number, a ring group's number or
  name, an IVR's, announcement's, time condition's or fax box's name, or an outside number.
- `CSV.Contacts` (#50): `name, company, numbers, speed_dial`; up to five numbers in one cell,
  separated by `,`, `;` or `|`, read with the company's numbering. A contact already here by
  the same name (case not counted) takes the row's values (`exists`), and a column the file
  does not have is left as it is; the file needs a `name` column (`:missing_name_column`).
- A number, extension or contact name on two lines: the second is refused. Rows already here
  are `exists`.

**How (`QPBX.Migration.FreePBX`):**
- FreePBX 15, 16 and 17 backups (the Backup module's `.tar.gz`), PJSIP and chan_sip extensions
  alike (the `sip` table holds both drivers' secrets); FreePBX 13 and 14's Backup & Restore
  (`manifest`, `mysql-<n>.sql`) is refused as `:legacy_backup` (restore it on 15 or later first).
- `Backup.read/1`: lists the `.tar.gz` and reads only what it uses into memory (no path from
  the archive touches the disk): `modulejson/{Core,Ringgroups,Ivr,Announcement,Recordings,Timeconditions,
  Voicemail,Findmefollow,Callwaiting,Callforward,Donotdisturb,Queues,Conferences,Paging,Daynight,
  Miscdests,Blacklist,Contactmanager,Parking}.json`, `files/tmp/Devices_dump/Devices.sql`,
  `files/etc/asterisk/voicemail.conf`, recordings `files/var/lib/asterisk/sounds/<lang>/custom/*.wav`,
  greetings `files/var/spool/asterisk/voicemail/default/<box>/{unavail,busy,temp}.wav`, music
  on hold `files/var/lib/asterisk/moh/[<class>/]<track>.{wav,sln16,ulaw,alaw}` (one format per
  track in that order; raw ones decoded to 16-bit PCM WAV; a track past a prompt's limit once
  decoded, or past 40 MB of music in all, left out; `music`: class => tracks, the top folder is
  "default"); at most 20 MB a file, 150 MB in all. CDR and CEL dumps are never read.
- `Sql.rows/2`: rows of a MySQL dump's INSERTs (the devices and their PJSIP settings).
- `Parse.parse/1`: a plain model in FreePBX's terms (the newer kinds in `ParseFeatures`);
  destinations (`context,exten,priority`) as `{:extension | :voicemail | :ring_group | :ivr |
  :announcement | :time_condition | :queue | :conference | :misc, ref}` (a day/night switch is
  the time condition `"dn<id>"`), `:hangup`, or `{:unsupported, text}` (paging, custom
  destinations, ...).
- `Import.run/4` (state and shared helpers; steps in `Import.Extensions`, `Import.Routing`,
  `Import.Features`, `Import.Wiring`, `Import.Company`): the steps, in order: recordings used by
  IVRs and announcements (prompts, by name); the hold
  music (the music class the kept numbers' incoming routes and ring groups use most, else
  "default": its first track as a prompt "<track> (hold music from <source>)", made the company's
  hold music; more tracks in the class are noted; left alone when the company already has hold
  music); every other class a number or queue plays, its first track as a prompt that number or
  queue plays; extensions
  (name, outbound caller ID, ring time 5-120, call waiting, follow-me as it was (on or off; numbers
  left switched off are noted), call forward always, busy and unavailable (an extension of the
  backup, else E.164), do not disturb) each with one device whose login is the extension number and whose password is FreePBX's
  PJSIP secret (8 to 128 printable characters; otherwise a new one, in the notes); mailboxes
  (PIN, email, attach; a PIN the mailbox refuses as weak is replaced, in the notes) and
  greetings; ring groups (`ringall` all at once, `hunt`/`memoryhunt` one after another,
  `random` round robin; members that are extensions, outside numbers (`#` or a leading 0/+),
  others left out), IVRs (prompt, direct dial, timeout 1-30, attempts 1-5), announcements (recording, skip with a
  key; "return to IVR", a key to repeat and playing without answering are noted) and time
  conditions
  (Asterisk `times|weekdays|monthdays|months`: hours and weekdays; dates beside them are noted,
  not carried over; codes from 1) without destinations. A time condition whose times are only
  dates is a holiday list: the next two of each date (FreePBX repeats them yearly) become the
  company's holidays, and the time condition is always open except on holidays, its open and
  closed swapped. A day/night switch becomes a time condition always open, closed by its code
  (night). Queues (strategy, ring time, longest wait, wrap-up, position announcements every
  20-600 s, static and logged-in members, the class's hold music; a join announcement is noted),
  conference rooms (PINs; one the room refuses as too easy is replaced, in the notes; option `w`
  waits for the moderator) and paging groups (members; two-way is noted). Then their
  destinations (they point at each other; a misc destination is its outside number); then the
  tenant's numbers by number, with the hold music of their route; a route only for some callers
  becomes an incoming call rule on that number (send), and FreePBX's route for any number is
  reported. Last the Blacklist as incoming call rules for the whole company (block), Contact
  Manager's external contacts as the phonebook (by name), the default parking lot (left alone
  when the same), the trunks listed as the platform's, and the outbound routes as dial rules
  (`Import.DialRules`): each route's patterns allowed for the whole company (any other number
  has no rule, so it is blocked, as in FreePBX); a rule already allowing every outside number is
  reported (`dial_rule`, partial: the routes' limits hold only once it goes); emergency routes
  take nothing; when every pattern of the other routes strips the same prefix (FusionPBX: the
  digits before the number's group in every outbound route's expression, `^9(...)`), it becomes
  the company's outside-line prefix, required as there (`call_settings`, #87; left out and named
  when a number of the backup starts with it, or the company has another); otherwise a prefix to
  strip is noted. A route's times, PINs and caller ID matches are carried
  (`Import.RouteLimits`, #88): its time group becomes a time condition "<route> hours" the
  rules hold in; its route password and PIN sets become the rules' PINs (named after the set;
  one too easy or short for Q-PBX left out and named); a pattern with a caller ID match becomes
  rules for the extensions whose numbers it matches. Digits a pattern prepends go on the
  company's route carrying those numbers (digits to take off and add, so it sends the national
  number after them), unless that route already changes numbers or none carries them (named).
  FusionPBX's outbound routes come over the same way: patterns read from each route's
  expression (`^9(0\\d{8,9})$`), the digits its bridge adds, its `pin_number`; an expression
  this cannot read is named. A number of the backup (extension, ring group, queue, conference
  room, paging group) that is an emergency number of the company's country gets the first free
  one above it of the same length (`Import.Renumber`, decided from the backup alone, so a second
  run finds it); the report says so, an extension's phone login changes with it, and
  destinations and members follow (the steps refer to everything by its FreePBX number). Numbers are read as dialled, else as a carrier delivers
  them (a national number without its prefix, as FreePBX keeps DIDs), else as international
  without `+`. A number not yet on this server is reported (the platform adds it to a trunk).
  What exists (by number, or by name for IVRs, announcements, time conditions, recordings and
  contacts; holidays by dates, rules by pattern) is left as it is and used for destinations.
- `Unread.items/1`: what the backup holds in modules the import does not carry (DISA,
  directories, PIN sets, dynamic routes, misc applications, call recording rules, allowlist,
  voicemail blast, language routes, caller name lookup, ... ; FreePBX users as one line; users
  with fax on), each a skipped `other` item; installed modules with nothing set say nothing.
- `Only.apply/2` (`QPBX.Migration.Only`, shared with FusionPBX): one company's part (`only`):
  extensions, ring groups, numbers, IVRs, announcements, time conditions (a FusionPBX chain
  follows its first part's name), queues, conferences, paging groups, day/night switches by name,
  contact groups by name (`contacts: true`: those without a group, as FusionPBX's), and
  `blocked: true` and `parking: true` for the company-wide ones.

**FusionPBX (`QPBX.Migration.FusionPBX`):**
- `priv/migration/fusionpbx-export.sh <domain> [out.tar.gz]`, run as root on the FusionPBX
  server; it only reads. One domain's rows of each table it knows (`db/<table>.json`, written by
  PostgreSQL's `json_agg`; tables an older FusionPBX lacks are left out), its recordings, voicemail
  greetings and music on hold, and `qpbx-export.json` (`source`, `format` 1, `domain`, `version`).
  Not exported: users, call records, logs, gateways (the platform's trunks).
- `Export.read/1`: the archive through `QPBX.Migration.Archive` (shared with FreePBX's reader:
  entries listed with their sizes in a process of its own limited to 128 MB, so an archive of
  millions of empty entries is refused instead of taking the node down; only chosen ones read
  into memory, 20 MB a file, 150 MB in all; music the lowest rate per track, 40 MB at most).
- `Parse.parse/1`: the same model as FreePBX's (`source: "FusionPBX"`): extensions (name, SIP
  password, outbound caller ID, ring time, voicemail on or off, follow-me and its numbers,
  forwards always, busy and no answer, do not disturb) with their `phones` (each enabled device
  whose first line registers as the extension: MAC, model from its template, busy-lamp keys;
  other keys noted), mailboxes (PIN, email, attach) and each box's chosen greeting, numbers
  (inbound destinations: the first action, plus an incoming call rule per caller ID condition),
  blocked numbers (incoming, by number; others noted), contacts, every recording
  (`keep_recordings`) and music category (the first as the company's hold music, the others as
  prompts, `music_keep`). `ParseRouting`: ring groups (simultaneous and enterprise all at once,
  sequence and rollover one after another, random round robin; members in their delay order,
  outside numbers kept; the timeout destination), IVR menus (greeting by recording file name,
  keys, direct dial, timeout, wrong keys; FusionPBX's exit as both timeout and wrong-key
  destination), time conditions read from their dialplan details (groups of dates are holidays,
  groups with weekdays and hours are open times; neighbouring groups with the same kind and
  destination are one time condition, each next one the previous one's closed destination, the
  last group without times the fallback, so calls meet them in FusionPBX's order; other
  conditions noted) and call flows as day/night switches (the report gives the new code beside
  FusionPBX's). `Dest`: every FusionPBX destination (`transfer <number> XML <domain>`) by what its
  number is (a paging group, which no call is sent to here, is reported as such).
  `ParseFeatures`: call center queues (strategy, agents from the tiers in level and position
  order, their ring time and wrap-up, the longest wait, announcements, hold music category, the
  timeout action; a greeting and more than one tier level noted), conferences (a conference
  centre's first room on the centre's number with its PINs and "wait for the moderator"; more
  rooms reported; plain conferences on their own numbers) and paging groups with their members.
  `left`: devices with no line, outgoing blocks, more rooms of a centre, reported as skipped.
- The import steps are shared (`QPBX.Migration.Import`, below): an extension with phones gets a
  device per phone (the first with the extension's number as login, the next `<n>-phone2`, ...,
  noted), each with the FusionPBX password and keys.

**How (`QPBX.Migration.ThreeCX`):**
- `Backup.read/1`: `<digits>Db.xml`, `httpprompts/*.wav` and `vmailprompts/<extension>/` of the
  zip, into memory; nothing else (the licence, keys and call history stay unread). `Xml`: the
  settings as plain maps (`xmerl`'s SAX parser; entities refused, no atoms from the file).
- `Parse.parse/2` (with the company's number format): the import model; 3CX's own recordings and
  menus (777, QCB) and the web meeting line are skipped.
- `ParseRouting`: a group's holiday, break and closed routes become time conditions in front of it
  (holidays, breaks, hours, only those that apply; the same for a number whose rule differs out
  of hours), with exact `rules`; holidays as dates (`holidays` in the model); an outbound rule by
  length as numbers at home and, from nine digits after the international prefix, abroad.
- Phones: 3CX logs them in with a random name that is not carried (`docs/MIGRATION.md`).

**Callers:** the platform page `/platform/tenants/:id/import`, `POST
/v1/tenants/:id/freepbx-import`, `fusionpbx-import` and `threecx-import` (platform keys), and `QPBX.Release.freepbx_import/3` (through
`bin/qpbx rpc` on the server). CSV: `QPBX.Web.CSVImportLive` (`/app/extensions/import`,
`/app/numbers/import`, `/app/contacts/import`, `/platform/numbers/import`), `POST
/v1/extensions/import`, `POST /v1/numbers/import`, `POST /v1/contacts/import` and their `GET
.../import-template`.

**Tests on real backups:** `test/fixtures/migration/` holds the lab test servers' FreePBX 17 and
16 backups, FusionPBX's two domain exports and a 3CX 20 backup, trimmed to what the importers read
(`lab/tools/migration_fixtures.py`); `fixtures_test.exs` imports each. A change to what an
importer reads (a new module or table) means trimming them again: `lab/tools/migration_lab.py`.

**Events emitted:** none of its own (Core and Telephony announce what they create).
**Consumed:** none.

**Gotchas:** FreePBX 17 keeps an IVR's keys under its id (`entries`: id => rows); the parser
also reads a flat list. Notes are plain English (a platform admin's tool). New SIP passwords and voicemail
PINs appear in the report once; they are not stored anywhere else (in the CSV import too). FreePBX users (portal
accounts) are not imported: invite them. The importer does not change what already exists. Phones in Endpoint Manager are not imported (licensed and unreadable in the lab, `docs/DECISIONS.md`): add them on the devices pages or by CSV.

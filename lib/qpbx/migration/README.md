# Migration (`QPBX.Migration`)

**Purpose:** bringing a tenant over from another PBX. Today FreePBX 15 to 17, from a backup made
by its Backup module. Only through Core's and Telephony's public functions; no tables of its own.

**Public API:**
- `freepbx_dry_run(scope, path)`: what importing the backup at `path` into the scope's tenant
  would do, writing nothing.
- `freepbx_import(scope, path, actor)`: does it. Running it again skips what exists.
- Both return `{:ok, %{items: [%{kind, name, status, notes, id}]}}` (kinds `prompt`,
  `extension`, `ring_group`, `ivr`, `time_condition`, `did`; status `new`, `exists`, `partial`,
  `skipped`; notes in plain English) or `{:error, reason}` (`:not_a_backup`, `{:too_large,
  name}`, `{:unreadable, text}`, an archive error).

**How (`QPBX.Migration.FreePBX`):**
- `Backup.read/1`: lists the `.tar.gz` and reads only what it uses into memory (no path from
  the archive touches the disk): `modulejson/{Core,Ringgroups,Ivr,Recordings,Timeconditions,
  Voicemail,Findmefollow,Callwaiting,Callforward}.json`, `files/tmp/Devices_dump/Devices.sql`,
  `files/etc/asterisk/voicemail.conf`, recordings `files/var/lib/asterisk/sounds/<lang>/custom/*.wav`,
  greetings `files/var/spool/asterisk/voicemail/default/<box>/{unavail,busy,temp}.wav`; at most
  20 MB a file, 150 MB in all. CDR and CEL dumps are never read.
- `Sql.rows/2`: rows of a MySQL dump's INSERTs (the devices and their PJSIP settings).
- `Parse.parse/1`: a plain model in FreePBX's terms; destinations (`context,exten,priority`)
  as `{:extension | :voicemail | :ring_group | :ivr | :time_condition, ref}`, `:hangup`, or
  `{:unsupported, text}` (queues, announcements, custom destinations, ...).
- `Import.run/4` (state and shared helpers; steps in `Import.Extensions`, `Import.Routing`,
  `Import.Wiring`): the steps, in order: recordings used by IVRs (prompts, by name); extensions
  (name, outbound caller ID, ring time 5-120, call waiting, follow-me numbers copied switched
  off) each with one device whose login is the extension number and whose password is FreePBX's
  PJSIP secret (8 to 128 printable characters; otherwise a new one, in the notes); mailboxes
  (PIN, email, attach; a PIN the mailbox refuses as weak is replaced, in the notes) and
  greetings; ring groups (`ringall` all at once, `hunt`/`memoryhunt` one after another,
  `random` round robin; members that are extensions, outside numbers (`#` or a leading 0/+),
  others left out), IVRs (prompt, direct dial, timeout 1-30, attempts 1-5) and time conditions
  (Asterisk `times|weekdays|monthdays|months`: hours and weekdays; dates are noted, not carried
  over; codes from 1) without destinations; then their destinations (they point at each other);
  then the tenant's numbers by number. Numbers are read as dialled, else as a carrier delivers
  them (a national number without its prefix, as FreePBX keeps DIDs), else as international
  without `+`. A number not yet on this server is reported (the platform adds it to a trunk).
  What exists (by number, or by name for IVRs, time conditions and recordings) is left as it is
  and used for destinations.

**Callers:** the platform page `/platform/tenants/:id/import`, `POST
/v1/tenants/:id/freepbx-import` (platform keys), and `QPBX.Release.freepbx_import/3` (through
`bin/qpbx rpc` on the server).

**Events emitted:** none of its own (Core and Telephony announce what they create).
**Consumed:** none.

**Gotchas:** notes are plain English (a platform admin's tool). New SIP passwords and voicemail
PINs appear in the report once; they are not stored anywhere else. FreePBX users (portal
accounts) are not imported: invite them. The importer does not change what already exists.

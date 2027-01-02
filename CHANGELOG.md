# Changelog

User-visible changes per release, newest first. Format follows
[Keep a Changelog](https://keepachangelog.com/). Each release's section becomes its notes on
GitHub (and on q-pbx.org): a release is refused when its version has no section here. Changes
wait under Unreleased until the next release takes them.

## [Unreleased]

## [v1.3.0] - 2027-01-02

### Added

- A trunk can have **Our address for this carrier**, for a server behind NAT whose carrier is on a private line: the registration and the calls then name that address, not the public or the private one. Also in `/v1/trunks` (`own_address`). (#128)

### Fixed

- On a server behind NAT, when a phone or carrier changed a call (hold, for example), Q-PBX's answer named an inside address in its Contact.

## [v1.2.0] - 2027-01-02

### Added

- `sudo qpbx upgrade` and `sudo qpbx rollback` wait at the end, 5 minutes at most, for the phones that were registered before, and name those that are not back: calls do not reach them yet. An upgrade is done by the script of the version you come from, so this shows from the upgrade after this one.

### Changed

- Any 1.x version upgrades straight to any later 1.x, whatever lies between; every change is tested for it, from v1.0.0 and from the newest release, a rollback included.

## [v1.1.0] - 2027-01-02

### Added

- With several cells under one directory, a platform admin moves an organization from one cell to another: **Move** next to it in the list of organizations. It is copied while it works, then switched with a short pause. Its address, numbers, passwords, recordings, voicemail and call records stay. (#10)

### Fixed

- A mobile app woken by push now rings when a desk phone on the same extension is already ringing. Before, only the desk phone rang and the call went to voicemail. (#124)
- A woken app is told when a desk phone on the same extension took the call before the app was ready.
- A desk phone renewing its registration is no longer taken for the woken app, which could make a ring group ring without it.

## [v1.0.0] - 2027-01-01

The first stable release. Q-PBX has run real phone service in production for two weeks without a
critical fault. The program is the same as v0.2.0-beta.19; only its version number and the
documentation changed. Upgrading from any beta works as before: `sudo qpbx upgrade`.

Good to know before you start: registration trunks were tested with simulated carriers, and fax
through a phone adapter with one fax machine. Try your own carrier and machines first.

## [v0.2.0-beta.19] - 2027-01-01

### Added

- The UDP ports of calls' audio can be set in the installer's answers (`QPBX_RTP_PORT_MIN`, `QPBX_RTP_PORT_MAX`), for a server that shares its public address with other services. Platform > Server health shows the range. (#119)

### Fixed

- An upgrade no longer raises the critical alert "The firewall is not taking changes" when it restarts the firewall helper.

## [v0.2.0-beta.18] - 2027-01-01

### Added

- Registration trunks can have a login name other than the user, and a SIP domain other than the carrier's address, in the portal and `/v1/trunks`.

### Fixed

- A trunk that sends the registration user as the caller keeps the `+` of a number, instead of `%2B`.
- An upgrade restarts the app on a server that is only a directory. It installed the new version and went on running the old one until the next restart.

## [v0.2.0-beta.17] - 2027-01-01

### Fixed

- An app that uses Opus reaches phones without Opus. The phone was offered the caller's codec only, refused the call (488), and the caller got the voicemail; now it is offered the others too, and Q-PBX converts the audio.
- A call's page no longer says that a call went out through the next trunk when it went to the voicemail.

## [v0.2.0-beta.16] - 2026-12-31

### Fixed

- Phones can renew their busy lamps and voicemail light. The renewal was refused, and phones on TLS were sent to the unencrypted port for it, so each started over with a new subscription; some, such as the Grandstream HT802, every 90 seconds.

## [v0.2.0-beta.15] - 2026-12-31

### Added

- **Usage** for the platform admin: every organization's extensions, numbers, and calls and minutes in a month, also as CSV. The resellers' page shows extensions and numbers too.

## [v0.2.0-beta.14] - 2026-12-31

### Fixed

- A trunk's codecs are checkboxes. The list showed two of the five, so G.722, G.729 and Opus were hidden. (#106)
- The trunk page's password field stays empty for a saved trunk, also while other fields are edited.

## [v0.2.0-beta.13] - 2026-12-31

### Added

- A trunk can require encrypted audio (SRTP) on calls to the carrier, for carriers such as voip.ms that ask for it with TLS. (#106)
- A registration trunk can send its registration user as the caller (From), with the caller ID in P-Asserted-Identity. (#16)

### Fixed

- Spaces pasted around a trunk's address are removed, also from trunks already saved; calls on such a trunk timed out. (#108)
- A call that nobody replied to is explained as that, no longer as an answer that was never confirmed. (#108)
- **Registration trunks:** calls out are resent with the password under a new sequence number (CSeq); strict carriers refused them. (#16)
- **Registration trunks:** calls out over TCP or TLS no longer go out over UDP. (#106)
- **Registration trunks:** calls in find the number called when the carrier names it in To; they were refused as unknown.
- **Registration trunks:** registered over TLS, the carrier is told to call back over TLS. (#106)

## [v0.2.0-beta.12] - 2026-12-31

### Added

- A single server can run behind NAT (a router's port forwarding, or a cloud's 1:1 NAT): the installer asks for the public address when the
  server has private addresses only (`QPBX_PUBLIC_IP`). Phones and carriers outside get that address, phones on
  the server's own network its private one. On an installed server, run the installer again. (#104)

### Fixed

- **Who can call what:** the list for everyone no longer says that every number is allowed when there are no rules. Outside numbers are blocked until a rule allows them, as before.

## [v0.2.0-beta.11] - 2026-12-30

### Added

- In a directory of several cells, platform admins and resellers' admins sign in once, on the directory, and open each cell from
  there; no cell gets their password or second factor. Signed out or removed on the directory, they are out of the
  cells within about a minute. The terms of use, accepted on the directory, are accepted in every cell.
- Resellers are made and changed on the directory and copied to every cell, where they are read-only. A platform admin chooses on the
  reseller's page which cells it may be in; only those get its mail server's password and logos.
- The directory shows the organizations, live calls and server health of all cells on one page each, and resellers' admins their own
  organizations and calls. A row opens its page in the cell; a cell that does not answer is named. A new organization
  starts with choosing its cell.
- The directory shows the alerts and the audit log of all cells and its own on one page each, newest first and by cell, and resellers' admins their
  own organizations'. An alert's row opens that alert in its cell, to acknowledge and resolve it.
- On a directory, a cell not heard of for some minutes is an alert (Platform > Limits: 10 by default), and so is
  what is wrong with a cell's own servers: every platform admin there hears of it by their own choices, with the cell's name.
- A reseller's limits on organizations, extensions and numbers count over all cells of a directory, and its pages show the total.
- A reseller's limit on calls at once is one limit over all cells of a directory: each cell gets a share and asks for more before it is
  full. The reseller's pages on the directory show the calls and, for platform admins, each cell's share.
- In a directory of several cells, the monthly statements are made on the directory from the days of all cells, one for each customer.
  A month is worked out by itself only once every cell gave all of it; Statements names the cells that are missing, and an
  admin may work it out without them (`anyway` in the API). A reseller's discount is set on the directory, an organization's without one in its cell.
  Organizations whose days come after their reseller's month was approved are on a further statement (`further` with every statement in the API, false in an installation in no directory, and in a directory or its cells a last column in the CSV).
  An organization on a plan or under a reseller of a cell's own is billed in that cell, for the whole month. The days of a removed cell can be dropped
  on Billing (`/v1/billing/removed-cells`), but for months with approved statements of its organizations and those it gave under another name too. Months a cell says
  the directory bills from before it was known there wait for an admin to accept or refuse them (`/v1/billing/claimed-months`).
- An existing installation becomes the first cell of a new directory without typing anything again: its plans, prices, settings and resellers go up
  when it joins, after it showed them and got a yes. Its organizations, phones, keys and files stay where they are, and nothing changes for calls or prices.
  Resellers' admins go on signing in where they do until their account on the directory has a password and a second factor; from then on they
  sign in there only (`docs/DIRECTORY.md`). The email that asks them to is a template of its own.
- Cells are invited on the directory's Cells page as well.
- The platform dashboard of a new server shows the first steps to a working extension, until there is one (#101).
- Your own certificate, got and renewed outside Q-PBX: certificate mode `external` in the installer, and
  `qpbx certificate` to put each renewal in use (#102).
- A device's UnifiedPush form also says where to copy the address in NovaDialer (#101).
- A directory can have a standby in a second site, with a small witness in a third (with Ansible, `docs/DIRECTORY.md`): when one server stops, the
  shared sign-in page, the API and what the cells ask go on at the other within about a minute, without a DNS change. A running directory gets one without
  any cell joining again. What was answered as done is on both servers; one that cannot serve refuses its visitors, so that browsers go to the other.
- The playbook stops every server, before it writes anything, when the first one in the inventory is not of the running installation, when two are
  of different installations, or when a database would be copied over by an empty one.

### Changed

- A server that has organizations cannot be set up as the directory: it becomes a cell of a new one.
- A directory refuses new organizations and numbers of its own, also by the API and CSV: they are made in a cell.
- In a directory of several cells, a reseller's own address leads to the directory, where its admins sign in. Admins of a reseller
  that is still kept in one cell sign in at that cell's own address, and the sign-in page says so.
- Alert emails to one address are limited per hour by severity: alerts as severe or worse count, and critical ones have a limit of their
  own (60, or the platform's when that is more).
- Alert emails are limited per organization, also when sent again; those to the platform's own people count by themselves.
- An organization's delivery log lists its own recipients (a reseller's its admins too).

### Fixed

- In a cell with two app servers, after the link between them was cut and came back, both could go on running what only one of them should
  (call control, webhooks, alerts, scheduled jobs), and neither took over when the other stopped. Now the one that is no longer the leader
  stops within seconds and takes over again when it is needed.
- nginx no longer warns about its open file limit and the old way to turn HTTP/2 on. The warning about "user" stays: that
  line keeps `nginx -t` run by root from giving nginx's folders to another account (#100).
- The portal's icon in the browser tab.
- An organization moved under a reseller counts with its extensions against the reseller's limit.
- The count under long lists reads in the right order in Arabic.
- Arabic emails whose title or a paragraph begins with a Latin name read from right to left.
- The audit log says "signed in" of a sign-in, no longer "signed in as" with nothing after it.
- An answered Reach call counts towards the calls at once of the organization's reseller, and Reach places no more calls than that
  limit leaves room for. A queue callback counts as one call, not two.
- A warning that turns critical (a disk that fills up, say) is shown as critical and told again, also when it was acknowledged as a warning.
- Alerts about blocked addresses and failed logins end by themselves: one about an address blocked at sign-in when the block
  ends, the others a day after it last happened. Those older than a day end with the upgrade, without an email for each.

## [v0.2.0-beta.10] - 2026-12-30

### Fixed

- The portal of v0.2.0-beta.8 and v0.2.0-beta.9 had no styles and refused every sign-in and setup link with "The automatic
  check did not pass": the packages were built without the portal's CSS and JavaScript. Calls and phones
  were not affected. On a server with one of these, run `sudo qpbx upgrade` (#100).

## [v0.2.0-beta.9] - 2026-12-29

### Fixed

- An upgrade failed, and was rolled back, while the nightly file backup was cleaning up: with a storage that locks its
  backups the cleanup could run for two hours, over the 3:00 of automatic updates. The upgrade no longer waits for
  the backup's lock, and the cleanup no longer tries to delete files the storage protects (those already tried
  are gone after the lock's days).
- A server that died during that cleanup left a lock behind: every later file backup failed, and so did a restore. Backups
  now remove a lock whose server is gone, and a restore needs none.

## [v0.2.0-beta.8] - 2026-12-28

### Added

- More than one server from the installer: `qpbx cluster invite` on an installed server prints the command
  that joins another one (a second full server, a witness, or single roles), and the installation grows into
  a cell that survives the loss of a server, with its organizations and phones as they were. Everything
  between the servers goes over WireGuard. `qpbx cluster status` shows them. See `docs/INSTALL.md`, More than
  one server.
- `qpbx cluster remove` takes a server out of a cell: its calls end first, the database moves to the other
  server, and a new server can take its place. `--lost` for one that failed for good.
- A whole cell can be rebuilt from its backups: `install.sh --restore` brings it back as one server with
  everything, and `qpbx cluster invite` adds the others again.
- A cell's master key can be kept in a key service: every app server holds the same wrapped copy, none the key itself.
- A plan limits a company's users (1,000) and API keys (100), or the platform may change or remove the limit; also per
  company. Existing plans get these limits, or as many as their largest company has already.
- A directory of several cells passes API, MCP, event stream, SCIM and phone provisioning requests to the
  right cell.
- With several cells, the shared sign-in page asks for the email and leads to the right cell's own sign-in page (#9).
- In a directory of several cells, plans, prices, number formats and classes, platform limits and email texts are changed
  once, on the directory; every cell takes them within a minute and shows them read-only. A cell refuses them, and says why,
  when they would let a refused call through, make an expensive number cheap or leave a company unbilled;
  until it takes them they can be changed in the cell. `directory_leave()` takes a cell out of its directory, and its nginx
  stops trusting it.
- The link in the emails with a setup or acknowledge link must stand alone on its line when you reword them; texts saved before are
  still sent, except one with the link inside another address: the built-in text is sent instead.
- A company can set the days its recordings are kept at least: no younger one is removed, by hand or because the storage is
  full; calls are then still recorded, over the plan. The Recordings page and `/v1/recording-storage` show the storage
  used and left; the company's admins and the platform get an alert when it is nearly full (80%, under Limits) and when
  it is over (#98).
- With a rule that records every call, the recording begins with the notice the other party heard: an announcement on an
  incoming call, or the recording an extension plays to whoever it calls. Recorded calls that an extension forwards
  outside, or its follow-me, play that extension's notice too (#99).

### Changed

- Everyone is signed out once by this upgrade: the session cookie has a new name that no other host can set.
- Signing out leads platform and reseller admins to their own sign-in page.
- The reseller sign-in form has the same request limit in nginx as the other sign-in forms.

### Fixed

- In a cell, a database server that died while it was the primary, with changes the other had not received
  yet, never came back as its copy: the cell went on with one database and no failover left. It is now
  copied again by itself. On an existing cell, run the playbook once.
- Setting up a server with its master key in a key service stopped with an error
  ("Conditionals must have a boolean result").
- In a cell, a server that died could take the others' phone service with it: its connections to the database stayed
  open for two hours, none were left for the SIP edge, which then ended and was not started again. The database lets
  go of them within two minutes and takes 300 (`qpbx_pg_max_connections`); the edge is always started again. On an existing cell, run the playbook once.
- Installing or joining a server while Debian installs its own updates waits for them instead of stopping.
- In a cell, the state of the backups is shown on every app server, not only on the one that makes them.
- `install.sh --restore` stopped with an error when only something minor was wrong, such as DNS records
  still pointing at the lost server. It now fails only when something critical is down.
- A file store (S3) with its own certificate authority could not be used: the app was not allowed to read
  that certificate.

## [v0.2.0-beta.7] - 2026-12-24

### Added

- Single sign-on: an organization's people sign in to the portal through its own OpenID Connect
  provider (Microsoft Entra ID, ADFS, Google, Okta, Keycloak), with roles from its groups and
  accounts made at the first sign-in. See `docs/SSO.md`.
- Directory sync (SCIM 2.0): the organization's directory adds, changes and disables its users by itself.
- The audit log and the server's own logs (services, SSH sign-ins, `sudo`) can go to an outside log server
  over syslog, next to the call records: a copy nobody on the server can change. Nothing is skipped while it
  is away, and turning it off is itself sent. A log server with its own certificate authority works. See
  `docs/LOGS.md`.
- A user can be disabled (Users page, `active` in `PATCH /v1/users/{id}`): signed out at once, no sign-in.

### Fixed

- A call to a ring group or follow-me with an outside number in it no longer uses the plan's minutes, nor is
  cut off when they run out, when a desk phone answers it.
- With the plan's minutes used up or no outbound call free, a ring group or follow-me rings its phones
  without the outside numbers, and a forward to an outside number is skipped (voicemail, for example).
  The whole call was refused before.

## [v0.2.0-beta.6] - 2026-12-23

### Added

- Call records in `/v1/calls` have a `destination_class` on each leg to a carrier (`leg=all`): the
  kind of number a statement charges.

### Fixed

- Billing: a call to a ring group or follow-me with an outside number in it was charged as an outside
  call also when a phone answered, and a call under way while the app restarted was not charged.
  Statements now count from the call records. Set prices only from this version on.

## [v0.2.0-beta.5] - 2026-12-23

### Added

- Import from 3CX version 20: its backup (made without a password) uploaded on an organization's
  import page, checked, then imported, as FreePBX's and FusionPBX's; also `/v1/tenants/{id}/threecx-import`
  and `QPBX.Release.threecx_import`. See `docs/MIGRATION.md`.
- Billing: a currency, prices for each plan (a month, extensions and minutes over what is
  included) and discounts, under Customers > Billing and `/v1/billing`. From the upgrade on, each
  organization's day is recorded, and on the 2nd a draft statement is made for each reseller and each
  organization without one. Under Billing > Statements a platform admin reads and approves them;
  approved ones are numbered, final, in the CSV and `/v1/billing/statements`, and shown to their
  reseller. Q-PBX takes no payments and issues no invoices (`docs/BILLING.md`).

### Fixed

- Call diagnosis and registration history name the reseller's or organization's product, not Q-PBX,
  in the portal, the API and the text download. So do the entry in an authenticator app, a passkey's
  name and test notifications (an authenticator entry already made keeps its old name).
- A call whose caller's name was not UTF-8 text (a carrier sending "Müller" in Latin-1) was answered with
  a failure instead of being routed. A name cut in the middle of a letter (Arabic and Hebrew ones)
  could keep every call record after it from being stored; they waited on the server and are stored
  after the upgrade.
- An import's report said a voicemail greeting was "not taken" when it was.

## [v0.2.0-beta.4] - 2026-12-22

### Fixed

- Certificates dropped or issued while the server was applying others could leave organizations'
  portal addresses with the wrong certificate, and Kamailio naming missing files, until the next change.
  Upgrading to v0.2.0-beta.3 could cause it on a server with one certificate per address that had
  held other names before: `sudo systemctl start qpbx-tls-apply` repairs it. One address nginx refuses
  no longer takes the others with it.

## [v0.2.0-beta.3] - 2026-12-22

### Added

- Resellers: platform admins can create resellers (Customers > Resellers, or `/v1/resellers`),
  choose the plans each may use and its limits, and put organizations under them.
- Reseller admins: invited from the reseller's page, they sign in at `/reseller` with two-factor.
- Reseller onboarding wizard: product name and support contacts, logos, a portal domain of its own
  and the mail server for its companies' emails, each step with "Use the platform's".
- Reseller API keys (`/reseller/api-keys`): manage the reseller's organizations and numbers through
  `/v1`, and with the `X-Tenant` header (an organization's ID) work inside one of them, also through
  the MCP server.
- Reseller admins see their organizations' alerts on a notifications page with a bell, and by email
  for the categories they choose.
- Own domains: an organization can have its own domain for its portal and phones (Integrations >
  Domain, or `/v1/domain`), and a reseller for its pages, beside the default address. The certificate
  comes by itself once the domain points at the server, also in the `wildcard` certificate mode.
  Links in emails then use it. Passkeys keep working on the default address only.
- Reseller and platform pages no longer open on another reseller's or an organization's address.
- Numbers for resellers: the platform gives a number to a reseller (Platform > Numbers, a `reseller`
  column in the CSV import, or `reseller_id` on `/v1/numbers`), within the reseller's limit; the
  reseller gives it to its organizations and takes it back on its Numbers page.
- A reseller opens an organization's portal as its admin, from the organization's page; a bar across
  the top says whose it is and leads back. The organization's audit log names the reseller. Resellers
  also see their organizations' live calls, and each one's calls and minutes per month (also as CSV).
- Resellers create and manage their own organizations at `/reseller`, within their plans and limits
  (organizations, extensions, calls at once), and have their admins and audit log there. A reseller
  cannot lift a suspension the platform made.
- Emergency calls are no longer refused when an organization is at its limit of calls at once.
- Brands shown: a reseller's name, logo and support contacts on the sign-in pages of its address, in
  its organizations' portals and in their emails. An organization can have its own (Integrations >
  Brand, or `/v1/brand`) when its plan includes "Own brand". Email templates have a `{product}`
  placeholder; ones already reworded keep their words.
- Suspending an organization, or a reseller with all its organizations: no sign-in, no API, no
  calls except emergency calls, until resumed (its page, or `/v1/.../suspend` and `/resume`).
- HubSpot: a company whose plan includes CRM links pastes a HubSpot service key under
  Integrations > HubSpot (or `/v1/crm/hubspot`), and every outside call is logged in HubSpot on
  the caller's contact, with a link to the call's page in the portal. Unknown numbers are logged
  without a contact. If HubSpot refuses the key or stays down, logging pauses and the company's
  admins get an alert. Not yet checked with a real HubSpot account.

### Fixed

- A brand with a name but no logo shows its name in the portal and in emails, not the Q-PBX logo.
- An organization's audit log no longer names the platform's or its reseller's admins (their emails
  were readable there or through `/v1/audit`).
- A setting saved at the very moment a company's settings were being loaded could leave its
  extensions unreachable, or an old setting in use, until the next change.

## [v0.2.0-beta.2] - 2026-12-19

### Security

- Root's jobs (backups, upgrades) no longer follow links in the app's data folder when they
  read or write its status files: a compromised app could have used them to overwrite or read root's
  files. The portal's backup settings can no longer set anything but where backups go, and a
  store's certificate authority must be certificates only.

- A phone that fetched its settings without a password closes its first-fetch window 10 minutes
  later, instead of leaving it open for 7 days. An unknown MAC gets the same answer as a known
  one, one IPv6 network counts as one address for the provisioning limit, and WorkPoint answers
  Unify phones only.

- MCP: an agent's change never shows a PIN or a password and keeps its body only while it waits;
  a change with fields the endpoint does not take is refused; the admin sees all of it; checking a
  change needs a write key.

- Listening to calls through the API (`POST /v1/calls/listen`) needs the `admin` scope.

- A Reach test call rings the company's extensions or the one outside test number set in its calling
  rules (`test_number`), since it skips the calling hours. Set that number to keep testing on an
  outside phone.

- Faxes by email: where only one address is allowed, not its whole domain, SPF counts only when the
  envelope sender is that address too, otherwise a DKIM signature must prove it. A signed message
  cannot be sent in again once its fax was removed. A message that hangs or crashes the check counts
  against the address that brought it.

- Nobody can listen to an emergency call, admins included. The phone or ring group that rang and
  listened in on one is gone (Locations page, `/v1/emergency-notify`); the company is still told by
  portal, email, push and webhooks. Listen, whisper and join refuse an emergency call and every
  other call of an extension that is on one, and end at once when it calls an emergency number.

- Nor can an admin hang up or transfer those calls, from the portal, the API or MCP: the API answers
  422 `emergency_call`.

- Emergency calls are no longer recorded, whatever a company's recording rules say. The platform can
  turn it on in Administration > Settings or on the welcome page, which warn that it may break the law
  in some countries.

- The fax converters and the check of mailed faxes get none of the app's settings or secrets.

- An archive of millions of empty files is refused by the FreePBX and FusionPBX imports instead
  of exhausting the server's memory. The FusionPBX export script makes its archive readable by
  root only from the start, and never writes over an existing file.

### Fixed

- After a restart of the server, phone service starts at once even when the server's IPv6 address
  comes up late. Kamailio failed its first start then and came up some seconds later.

- Running the installer again to repair a server works while the Q-PBX app is stopped. It took the
  server's own nginx for another program and refused ("port 80 is already in use").

- `qpbx upgrade` now sees a release (`v0.2.0`) as newer than its betas (`v0.2.0-beta.1`).

- `install.sh --yes` writes a generated backup password to `/root/qpbx-backup-password` instead
  of the screen.

## [v0.2.0-beta.1] - 2026-12-19

The first beta: Q-PBX runs real phone service in production and the features for version 1.0
are in. Upgrading from a pre-release works as before (`qpbx upgrade`); this version counts as
newer than every `v0.1.0-pre` one.

### Security

- Two-factor authentication is required for every account, company users included. Anyone
  signed in without it sets it up at the next sign-in. The last second factor can no longer be
  removed.

- Changing a second factor on My account (a new phone, turning the app off, new recovery codes,
  adding or removing a passkey) asks for a current code as well as the password. Making an API key
  asks for one too.

- API keys can no longer make API keys, platform admins or tenant admins, or clear someone's
  two-factor authentication: `POST /v1/api-keys`, `POST /v1/platform-admins`,
  `POST /v1/tenants/{id}/users` and the `reset-2fa` routes are gone, and `/v1/users` takes only
  the `tenant_user` role. Those are done in the portal.

- Wrong two-factor codes count against the account even from an address exempt from the sign-in
  limits, and a right password alone no longer clears an address's failed attempts.

- Passkeys: each challenge works once on any server, only the portal's and the companies'
  addresses are accepted, and a passkey whose signature count goes back is written to the audit
  log.

- Master key in a key service: if its wrapped copy is lost, the installer and playbook stop
  instead of making a new key (which would have made all encrypted data unreadable). AWS KMS can
  use the server's instance role instead of stored keys. A key service's address must be HTTPS.
  `install.sh --yes` writes the key to `/root/qpbx-master-key` instead of the screen. The app
  writes no core or crash dumps.

- In a cell, the app servers connect to each other over mutual TLS with the cell's own
  certificate: the Erlang cookie alone no longer lets anyone on the cell's network into the app.

### Added

- Two commands on the server for getting back in: `QPBX.Release.reset_two_factor("<email>")` for an
  admin who lost the authenticator app, and `QPBX.Release.unblock_sign_in("<address>")` to lift a
  sign-in block at once (both audited).

- An organization's certificate is asked of Let's Encrypt only once its name points at the server
  in DNS. Until then its page in the portal, and Server health, say what to point where; the
  server checks every 5 minutes. A refused certificate is tried again after an hour.

### Fixed

- The install guide: the installer no longer prints a new setup link when run again (the command
  that does is named), and a section for the common problems after a fresh install.

- A device's MAC address is formatted as it is typed (00:0B:82:…), as intended; it never was.

- How long an outside number rings before giving up is a company call setting (60 seconds by
  default; emergency calls always ring at least a minute). How many phone settings files one
  address may fetch a minute is a platform limit (30 by default): an office with more phones
  behind one address was refused when they all restarted.

- The company phonebook and number addresses CSV files are no longer kept by browser caches,
  like the other downloads.

- A FreePBX or FusionPBX import with one recording larger than a prompt may be no longer stops
  as a whole: that recording is left out and named in the report.

- The FreePBX and FusionPBX import commands now return an error for a company that does not
  exist, instead of reporting success.

- A fax refused for the plan's monthly pages no longer leaves its converted file in the
  temporary folder. Wake-up calls show the company's main number, never a backup number.

- Every fax event (received, sent) reached webhooks and the live event stream twice, each copy
  with its own id; now once.

- An alert's repeat email said "0 more since" the time it was sent; it now gives the number of
  repeats and since when. Acknowledging an alert someone had just resolved no longer opens it
  again.

- An outside number rung by a ring group or follow-me now gets what a direct outside call gets:
  only the trunk's codecs (a carrier that takes only G.711 refused some of these calls) and the
  number as the caller's name (an extension's internal name could reach the carrier).

- A SIP scanner or flood banned by the firewall is now information, not a critical alert: the
  ban worked and nothing needs doing (a server on the internet sees hundreds a day). An office
  address that would have been banned is its own warning, since its phones need a look. Alerts
  still open take the new severity at the upgrade.

- Turning backups on with a folder that already holds another server's backups (or this server's
  from before it was installed again) now says so and what to do, instead of a raw restic error.

## [v0.1.0-pre.84] - 2026-12-18

### Added

- A welcome page for the platform's admins: the license and terms of use first (each admin
  accepts them once, and again when they change), then the country and number format, language,
  outgoing email with a test email, backups, updates and sign-in protection. Every step saves by
  itself and can be skipped.
- Backups turned on from the portal (the welcome page or Platform > Server health > Backups): an
  S3-compatible store or an SFTP server; the page makes up the backup password and shows it once.
  The server sets everything up and runs the first backups, without the installer or Ansible.
  Also through the API (`GET` and `POST /v1/backups/setup`).
- The master key can be kept in a key service: AWS KMS, Google Cloud KMS, Azure Key Vault, or a
  self-hosted Vault or OpenBao.

### Changed

- The installer asks three things: the domain, the first admin's email and where the master key
  is kept. Everything else has a default and is set later on the welcome page.
- The installer and `qpbx upgrade` keep only the current and the previous release on the server.
- The "a server needs a restart" email is one line saying so, then the updates, then the advice.

### Fixed

- The Updates settings said "not set up by the installer" on servers that were.
- An install on a freshly started server failed while Debian's own updates were running.
- The sign-in protection settings showed the site key fields for the built-in check.

## [v0.1.0-pre.83] - 2026-12-18

### Added

- Moving from FreePBX 15 to 17 and from FusionPBX: a company's extensions, voicemail, phones,
  numbers, ring groups, menus, time conditions, day/night, queues, conferences, paging, recordings,
  blocked numbers, contacts and outbound routes (as dial rules) imported in one step, with a dry
  run first and a report of anything left out.
- Phones that set themselves up: Yealink, Fanvil, Poly, Cisco (multiplatform), Snom and Unify
  OpenStage/OpenScape, besides Grandstream and Alcatel: the account, keys, phonebook and time.
- Dial rules by time and by PIN; an outside-line prefix (dial 9 for an outside line).
- Reach: calls a company asks for through the API, answered by its own menu, with calling hours,
  pacing, retries and the results.
- Queue callback: a waiting caller hangs up and is called back in turn.
- A cell's media servers on Platform > Server health: drain one before maintenance and put it
  back.
- Operating system updates checked on every server and shown to the platform's admins.
- Limits, call settings, date formats and the wake-up snooze length set in the portal instead of
  fixed in code.
- No country built in: the number format, ring tone and special numbers are settings the platform
  sets per country.

### Changed

- An outside number goes out only when a dial rule allows it; emergency numbers cannot be used
  inside a company.
- The installer shows its progress, lists the DNS names it needs, works without a wildcard DNS
  record and refuses SSH addresses that would lock you out.
- Provisioning leaves the phone's own language alone.

### Fixed

- Kamailio's allow lists missed a reload right after a ban.

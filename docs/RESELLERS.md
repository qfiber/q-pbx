# Resellers and white-label branding

**Approved 2026-12-22** (spec phase 10: "Design to be written and approved before this phase
starts"). Nothing here is built yet; the decisions on the open questions are at the end.

## What it is for

A reseller is a company that sells Q-PBX to its own customers under its own name: an IT provider,
an ISP, a telecoms partner. The platform admin creates the reseller and gives it limits; the
reseller creates and runs its companies inside those limits, and its customers see the reseller's
name, logo and colours, never Q-PBX's or the platform's. The platform admin keeps access to
everything.

## The three levels

| Level | Who | Sees and changes |
| --- | --- | --- |
| Platform | Platform admins (today's `platform_admins`) | Everything, as today: servers, carriers and trunks, firewall, numbering, destination classes, plans, every reseller and every company |
| Reseller | Reseller admins (new) | Its own companies and their users, the plans and numbers the platform gave it, its brand, its companies' calls, usage and audit log |
| Company | Company admins and users (today's tenants) | Their own company, as today |

One reseller level only: a reseller cannot create resellers. A company belongs to one reseller or
to none (the platform's own, as every company is today). Existing companies stay with the
platform; nothing changes for them.

## Data

- `resellers`: name, slug, `suspended_at`, limits (companies, extensions in total,
  numbers in total, concurrent calls in total; empty is none), the plans it may give its companies,
  its brand (below), timestamps. Platform table, no `tenant_id`.
- `reseller_admins`: an account as `platform_admins` (the same `Credentials` fields: password,
  two-factor required, passkeys, recovery codes, sessions, sign-in limits), plus `reseller_id`.
- `tenants.reseller_id` (nullable): the company's reseller.
- `dids.reseller_id` (nullable): a number the platform gave a reseller, free for it to give to its
  companies. A company's number is always in its reseller's pool: it follows a company moved to
  another reseller, and stays in the pool when taken back or when the company is deleted. The platform keeps importing numbers and handing them out, as today.
- Plans stay the platform's; resellers make none. The platform ticks which plans a reseller may
  use; the reseller picks one of those for each company and may lower (never raise) a company's
  limits with the existing overrides.
- `tenants.suspended_at`: a suspended company's users cannot sign in (their sessions end at once)
  nor its API keys work (403 `suspended`; open event streams close within a minute), its phones'
  calls are refused except emergency calls, and calls to its numbers are refused as not in
  service (`UNALLOCATED_NUMBER`). Its data and its phones' registrations stay. The platform
  suspends a company or a whole reseller (every company of it with it); a reseller suspends its
  own companies, and cannot lift, or delete away, a suspension the platform made
  (`tenants.suspended_by`).

## Who may do what

The reseller scope is a third `Scope` kind: `%Scope{kind: :reseller, reseller_id: id}`.

- Reseller functions in Core take it and filter by `reseller_id` explicitly, as tenant functions
  filter by `tenant_id`. Row-level security gets the same safety net: `Scope.run/2` sets
  `app.reseller_id`, and a policy on `tenants`, `dids` and `resellers` hides other resellers' rows.
- When a reseller admin works inside one of its companies, the request runs with that company's
  tenant scope (the existing functions, RLS and audit), after one ownership check
  (`Core.Owned`-style: the tenant's `reseller_id` is the admin's). The audit entry names the
  reseller admin as the actor, so the company's audit log shows "Acme Telecom (your provider)".
- Every create, change and delete checks the reseller's limits in the same transaction (as
  `Core.Changes` does for a company's plan limits).
- The platform's own functions are unchanged and still see every row.

What a reseller can do:

- Companies: create (its slug under the platform's base domain, as today), change name, plan,
  limit overrides within the plan, time zone and language; suspend and resume; delete (the
  existing deletion, D-7). Moving a company to another reseller, or to the platform, is the platform's only.
- Inside a company: everything the company admin can, through the same pages (users and their
  setup links, extensions, devices, routing, numbers from its pool). It cannot clear a company
  user's two-factor (the company's own admins can) or read their secrets.
- Its own numbers: give a pooled number to one of its companies, take it back.
- Its own admins: invite, remove; each signs in with two-factor.
- Read: its companies' live calls, call records, usage and its own audit log; a usage CSV per
  company per month (the base for billing it does itself until phase 11).
- Its brand and its portal address.

What stays the platform's: servers and their health, carriers and trunks, outbound routes,
numbering and destination classes, the firewall and bans, fraud rules, backups, updates, platform
settings, plans themselves, importing numbers, FreePBX and FusionPBX imports (the platform runs
them into a reseller's company), emergency settings.

## Portal and API

- Reseller pages live under `/reseller` on the reseller's own portal address (below), with their
  own `live_session` and `on_mount` (`:reseller_admin`): dashboard (companies, calls now,
  usage against its limits, alerts), Companies (list, new, one company's page with "Open portal
  as admin"), Numbers, Plans (read-only: the ones it may use), Admins, Brand, Audit log.
- "Open portal as admin" opens the company's admin pages inside the reseller's session with a bar
  across the top naming the company and a way back; nothing in the company's own sessions changes.
- Platform pages gain Resellers (list, new, one reseller: limits, plans, numbers, admins, its
  companies) and a reseller column and filter on Companies.
- `/v1`: reseller API keys (`tenant_id` nil, `reseller_id` set) for `/v1/tenants`,
  `/v1/dids` (its pool) and, with the `X-Tenant` header naming one of its companies, every company
  endpoint. Scopes as today. Platform keys keep working unchanged.

## Brand

One set of fields, kept on the platform settings, each reseller and each company:

- Product name (the portal's title, emails, the browser tab), logo for light and dark themes
  (PNG or WebP, at most 512 KB, stored through `QPBX.Storage`; no SVG: it can carry script),
  favicon, accent colour (checked for contrast against both themes, as WCAG AA asks), support email
  and support link (shown in the portal's help menu and emails' footer).
- Email sender: name and address. The address needs the brand's own mail server (the company mail
  server feature, #17, reused: a reseller sets one for all its companies), or it goes out from the
  platform's server with only the name changed, so mail is not refused by SPF or DMARC.

What a visitor sees is the first set that has a value, field by field: the company's, then its
reseller's, then the platform's; a name with no logo anywhere is shown as text, never beside ours.
Companies get their own brand only when their plan has the
`branding` feature (new plan feature); otherwise they see their reseller's.

Where the brand shows: the sign-in, two-factor and setup pages (chosen by the address the visitor
came to, before anyone signs in), the portal shell, every email (`Notify.EmailTemplates` gets the
brand's name, logo link, colour and footer), the API explorer's title. Not in voice prompts or
phone screens (phones show the company's name already). "Q-PBX" stays only in the AGPL notice and
source link the licence requires, in the portal's About page.

## Addresses

As a hosting panel does it: every reseller and company has a default address under the platform's
base domain that always works, and may add one domain of its own (R-6, done 2026-12-22).

- Defaults: a company's `<slug>.<base domain>` (portal and SIP, as today) and a reseller's
  `<reseller slug>.<base domain>` for its pages. These never change.
- Own domains: a reseller (in its wizard), a company admin (Integrations > Domain, also a reseller in
  the company's portal) or the platform adds one (`portal.acme-telecom.com`,
  `pbx.dental-clinic.com`). The page shows the CNAME to create and checks where it points. The
  certificate timer gets its certificate by HTTP-01 once it points here (in `per_host` and
  `wildcard` mode), nginx and Kamailio serve it, and links in emails use it from then on (a company
  without one: its reseller's). Taken off, its certificate goes too. A domain is one tenant's or one
  reseller's only (the first to add it), and never a name under the platform's base domain.
- Passkeys belong to the platform's base domain, so a browser offers none on an own domain: there
  the two-factor page takes the app's code and names the default address for the passkey.
- On a company's own domain the portal and SIP work; provisioning keeps the default address. Phones
  may register to it: Kamailio maps it to the company, challenges with the default domain as the
  realm (the stored password hashes are built on it) and keeps the phone under the default, so
  calls and lamps are the same on both.
- The sign-in finds a reseller or company by the address the visitor came to, for its brand.
- Reseller pages open only on that reseller's addresses and the platform's, platform pages only on
  the platform's (`QPBX.Web.AddressRule`, 404 elsewhere).

## Onboarding wizard (2026-12-22)

A reseller admin's first sign-in opens `/reseller/welcome` (the home page does until it is
finished or skipped; it stays in the menu as Brand and setup). Four steps, each saving by itself,
each with "Use the platform's", which empties that step's fields:

1. Name: product name, support email, support link (https).
2. Logo: PNG or WebP, 512 KB at most, one for the light theme and one for the dark; served at
   `/brand/:id/:theme`.
3. Address: the default `<slug>.<base domain>` shown; a domain of its own (not under the base
   domain, one reseller's only) with the CNAME to create, a check of where it points, and its
   certificate from the certificate timer (`QPBX.Release.list_sip_domains/0` lists
   resellers' addresses too; nginx serves each once issued). The live socket accepts it
   (`QPBX.Web.Origin`).
4. Email: its own mail server and sender for its companies' emails, or the platform's server with
   its product name as the sender's name.

The platform sets the same through `PATCH /v1/resellers/:id/brand` and
`PUT`/`DELETE /v1/resellers/:id/logos/:theme`. The email step sends a test email.
## Alerts and notifications

- Alerts about a company (its usage, its trunks down, its phones banned) go to the company as today
  and also to its reseller's admins: in their portal always, by email for the categories they tick.
- Platform alerts (servers, backups, updates) stay with the platform.

## Events

New: `ResellerChanged` (created, changed, suspended, deleted) and `TenantsChanged` gains
`reseller_id`. Webhooks: none new for companies; a reseller's own webhooks (its companies created,
suspended, over their limits) come later if asked for.

## Cells

With a directory (#9, `docs/DIRECTORY.md`) a reseller is made and changed there (those of an installation that becomes the first cell go up with it), and every cell has a copy; its companies may be in
several cells. Its limits on companies, extensions and numbers count over all of them, and so does the one on calls at once, given
out to the cells in shares. Without one, a reseller and its companies live in
one installation.

## Done when

1. The platform admin creates a reseller with limits and two plans, gives it numbers and invites
   its admin, who signs in with two-factor on the reseller's own address, with its brand.
2. The reseller creates a company, its admin gets a branded setup link email, a phone registers,
   and a call reaches a number from the reseller's pool.
3. The reseller cannot see or change another reseller's companies, the platform's own, or any
   platform page, through the portal or the API (lab check with two resellers, and RLS tests).
4. A limit reached (companies, extensions) is refused with its reason; a suspended reseller's admins
   and its companies' users cannot sign in, its phones' calls are refused, and an emergency call
   from one still goes through.
5. Every reseller action shows in its audit log and in the company's, naming the reseller admin.

## Tasks (after approval)

| # | Task |
| --- | --- |
| R-1 | Resellers, `tenants.reseller_id`, the plans and limits; platform pages and `/v1/resellers` (done 2026-12-22) |
| R-1b | Suspending a company and a reseller (sign-in, API keys, calls refused but emergency ones) (done 2026-12-22) |
| R-2a | Reseller admins invited by the platform (its reseller page, `/v1/resellers/:id/admins`), their sign-in at `/reseller/login` with two-factor, the reseller scope, a home page (done 2026-12-22) |
| R-W | Onboarding wizard: name, logos, portal domain, mail server, each or the platform's (done 2026-12-22) |
| R-2 | Reseller pages: companies (create within limits and plans, change, suspend, delete), admins, audit log; the RLS policy for the reseller scope (done 2026-12-22) |
| R-3 | Inside a company as its reseller: the company pages under the reseller's session, audit naming the reseller; its companies' live calls and monthly usage, also as CSV (done 2026-12-22) |
| R-4 | Number pool: numbers given to a reseller and on to its companies; the number limit (done 2026-12-22) |
| R-5 | Brand: platform, reseller and company fields, the sign-in pages by address, the portal shell, emails, the `branding` plan feature (done 2026-12-22; left out: an accent colour, a separate favicon (the logo is used), the platform's own brand) |
| R-6 | Default reseller address; custom domains for resellers and companies (DNS check, certificate, nginx, Kamailio domain and TLS); admin pages by address for resellers (done 2026-12-22; one own domain each) |
| R-7 | Reseller API keys and `X-Tenant`; alerts to reseller admins (done 2026-12-22) |
| R-8 | Lab done-when (two resellers, the five conditions): all met 2026-12-22, `lab/done-when/resellers-done.mjs` 19/19 |

R-1 left the reseller admins, the reseller scope and its row-level security to R-2, where they
are first used: an invitation is no use before its admin can sign in. `ResellerChanged` comes
with its first listener.

## Decisions (2026-12-22)

1. Plans: only the platform's, ticked per reseller.
2. Suspension: suspending a reseller suspends its companies too; emergency calls still work.
3. A reseller admin may open its companies' portals as admin (audited).
4. The platform's SIP domain is fine for resellers' phones; custom domains, as a hosting panel
   offers them, come on top (Addresses).
5. A company's own brand needs the `branding` plan feature.

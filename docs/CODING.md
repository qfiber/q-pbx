# Coding standard

How code is written in Q-PBX. Read it before any change, together with `DEVELOPING.md`.
The first part names the published guides we follow; the second adds our own rules; the
third lists where the shared pieces live, so new code uses them instead of writing them again.
The last part is the cleanup roadmap: what in the current code does not meet this yet.

## 1. Guides we follow

Where a guide and this file disagree, this file wins. Where two guides disagree, the one for
the language wins over the general one.

| Area | Guide | What we take from it |
| --- | --- | --- |
| Elixir | [Anti-patterns](https://hexdocs.pm/elixir/what-anti-patterns.html) (code, design, process, meta-programming) | All of it. Review against it. |
| Elixir | [Naming conventions](https://hexdocs.pm/elixir/naming-conventions.html) | `foo!` raises, `foo` returns `{:ok, _}`/`{:error, _}`, `foo?` returns a boolean, `get`/`fetch`/`fetch!` |
| Elixir | [Library guidelines](https://hexdocs.pm/elixir/library-guidelines.html), [community style guide](https://github.com/christopheradams/elixir_style_guide) | Module layout and attribute order, one module per file, pipes, `@doc`/`@spec` on public functions |
| Phoenix | [Contexts](https://hexdocs.pm/phoenix/contexts.html), [Phoenix.Component](https://hexdocs.pm/phoenix_live_view/Phoenix.Component.html) | Callers use context functions only; shared markup is a function component with declared `attr`/`slot` |
| Go (`fwd/`) | [Effective Go](https://go.dev/doc/effective_go), [Go Code Review Comments](https://go.dev/wiki/CodeReviewComments), [Google Go style](https://google.github.io/styleguide/go/) | gofmt, handle every error, early returns, small interfaces where used |
| Python (lab, CI) | [PEP 8](https://peps.python.org/pep-0008/), checked by [ruff](https://docs.astral.sh/ruff/) | Imports at the top, snake_case, no bare `except:` |
| Shell | [Google Shell Style Guide](https://google.github.io/styleguide/shellguide.html), checked by [ShellCheck](https://www.shellcheck.net/) | `set -euo pipefail`, quote every expansion, past ~100 lines rewrite in Python |
| Ansible | [Tips and tricks](https://docs.ansible.com/ansible/latest/tips_tricks/ansible_tips_tricks.html), [ansible-lint](https://ansible.readthedocs.io/projects/lint/profiles/) `production` profile | Name every task, FQCN modules, explicit `state:` |
| Review | [Google: what to look for in a code review](https://google.github.io/eng-practices/review/reviewer/looking-for.html) | Design, no over-engineering, complexity, tests, names, consistency, docs |
| Security | [OWASP ASVS 5.0](https://asvs.owasp.org/), level 2; [OWASP Cheat Sheets](https://cheatsheetseries.owasp.org/) | The bar for the security audit and for any auth, session, input or outbound-request code |

## 2. Our rules

### Reuse before writing

Before writing a function, look for it, in this order, and take the first that fits:

1. The shared pieces in section 3.
2. Another module's public API (`QPBX.<Area>`), never its internals.
3. Elixir, OTP, Phoenix or an installed dependency.
4. Only then new code, in the place section 3 says that kind of code lives.

Search with the words the code would use (`grep -rn "shift_zone\|strftime" lib/`), not only by
function name: the same logic often hides under another name.

### One copy

- The second time the same logic is needed, move it to its shared home and point both callers
  at it, in the same change. Do not leave the first copy for later.
- "The same logic" means the same rule or the same steps, even with different names or a
  slightly different shape. A changed regex anchor between two copies is a bug waiting.
- Two pieces of code that look alike but change for different reasons stay separate (for
  example two forms that today have the same fields but belong to different features).
- The fix for a bug in shared code goes in the shared code, once. Grep every caller first.

### Shape

- A module file past ~400 lines, or a function past ~30 lines, gets split along its own
  sections. Generated files (`core_components.ex`) are exempt.
- One module, one job. A LiveView with two features on one page moves the second into a
  LiveComponent or a `*_parts.ex` module.
- No option, setting, wrapper or abstraction nobody asked for. No "for later" code.
- Nothing an administrator might want different is fixed in code: limits, times, counts, texts,
  formats and templates are in the portal (and `/v1`), or at least in the installer's answers,
  with a sensible default and a range. Emails are templates (`Notify.EmailTemplates`). What stays
  in code: protocol and security rules, and internal timers nobody would choose.
- Comments say why, not what. A known limit gets `shortcut: <the limit>, <when to fix>`.

### Boundaries and data

- Each area uses other areas through `QPBX.<Area>` and events only (`boundary` enforces it).
- Tenant-facing code passes `QPBX.Core.Scope`; Core runs it under `Scope.run/2` and still
  filters by `tenant_id`.
- Audited writes go through `Core.Changes`; ownership checks through the shared check
  (section 3), not a fresh `Repo.exists?`.
- Errors are `{:error, reason}` with an atom or a changeset. Validation messages use bindings
  (`"is %{n} long"`, `n: 5`), never interpolation, and are listed in `QPBX.Web.ErrorMessages`.

### Tests

- New logic lands with tests. Tests use the helpers in `test/support`; a helper written in a
  second test file moves there.
- Lab scripts import the shared lab helpers (section 3) instead of copying `ssh`, `app` or
  `check`. Tools copied alone to a server (`lab/tools/sipua_daemon.py`) stay self-contained.

### Before every commit

- [ ] Searched for an existing helper before writing a new one.
- [ ] No logic copied from another file; anything needed twice moved to its shared home.
- [ ] No file grew past ~400 lines without a split.
- [ ] Names follow the Elixir conventions; public functions have `@doc` and `@spec`.
- [ ] Tests added; `mix precommit` and `mix dialyzer` pass (precommit does not run Dialyzer).
- [ ] Docs updated: `STATUS.md`, the module `README.md` if its API changed, `DECISIONS.md` if a
      choice was made, and section 3 here if a new shared piece was added.

## 3. Where shared things live

Paths are under `lib/qpbx/` unless they start elsewhere. When you add a shared piece, add it
here in the same change.

**Portal markup** (all imported by `use QPBX.Web, :html`)

| Need | Use |
| --- | --- |
| Page shell, flash, theme, language | `<Layouts.app flash={@flash} {@shell}>` on signed-in pages (`on_mount` fills `@shell`), `Layouts.auth/1` |
| A date or time (the reader's zone and format; never `Calendar.strftime`, a test checks); a duration | `UI.local_time/3` by shape, `UI.duration/1`; outside the portal `Core.DateStyle.text/4`, `named/4` |
| An import row's outcome | `UI.import_status/1` |
| Buttons, inputs, header, table, list, icon, changeset errors | `CoreComponents` (`web/components/core_components.ex`), `translate_error/1` |
| Chips, avatars, sections, field groups, form actions, colours for a state | `UI` (`web/components/ui.ex`): `tone/1`, `severity_tone/1`, `state_tone/1`, `agent_tone/1`, `health_tone/1`, `health_label/1`, `event_label/1`, `disposition_label/1`. New `*_tone`/`*_label` mappings go here. |
| A list with search and pages | `PagedTable` (live component), `Pager` |
| Calls in progress: a table; or rows among call records, live from call events | `LiveCallsParts.calls/1`; `follow/1`, `on_event/2`, `still_live/3`, `live_row/1` |
| One call's numbers, state, time so far, direction | `LiveCallsParts.parties/1`, `state/1`, `since/1`, `direction/1` |
| A directory's page over all cells: asking them, the silent ones named, the way into one, pages further back; which page of a cell a pass opens | `CellsParts.ask/2`, `silent/1`, `open/1`, `pages/1`; `QPBX.Web.CellPage` |
| Listen, Whisper and Join for an extension's call (rings the admin's own phone) | `LiveCallsParts.listen_buttons/1`, `listen/4` |
| A device's location: where it is now and a list to set it | `LocationParts.device_location/1`, `now_of/1`, `result/1` |
| Queue agents with their status, changed in place | `AgentStatus` (live component; a queue's with their live state, or a user's own) |
| "Where calls go" picker; the tenant's records it offers | `DestinationFields.fields/1`; `DestinationFields.choices/1` |
| A number input within limits; a settings page's sections of them | `UI.range_input/1`, `UI.range_sections/1` |
| What an own domain needs in DNS, and where it points now | `DomainParts.dns_help/1`, `QPBX.Web.DomainCheck.state/1` |
| The brand (name, logo, support) on a page; its forms; a test email's result | `@brand` (every page has it) with `Logo.logo/1`; `BrandParts`; `UI.mail_test_result/1` |
| An organization's page pieces (title, region, limits, suspend, delete); a reseller's admins | `TenantParts`; `ResellerAdminParts` |
| Who has a phone number, chosen in a list (the `assign` event and its flash) | `NumberParts.owner/1`, `assigned/2` |
| Plan limit inputs | `PlanFields.limits/1` |
| Weekly open hours inputs (rows of days, from, to) | `HoursFields.fields/1`, `params/1` |
| Number format inputs | `NumberRuleFields.fields/1`, `to_form/1`, `params/1` |
| Steps several pages share (setup link sent, an empty field as none) | `QPBX.Web.LiveHelpers` (imported in every LiveView): `setup_link_sent/3`, `blank_to_nil/1`; devices online after a registration event: `online_after/2` |
| The current password and code before a change of credentials (counted as sign-in attempts) | `AccountParts.current_check/1` in the form; `LiveHelpers.assign_sign_in_ip/1` at mount, `proof/2` to `Core.confirm_identity/2`, `check_error/1` for its refusal |
| A page of what a cell's directory decides (read-only there, its events refused, a line with the address) | `LiveHelpers.managed/3` (a reseller's: with `directorys_reseller?/1`), `UI.directory_note/1`, `UI.cell_own/1` |
| A page of one company: refuse every event while it moves to another cell | `LiveHelpers.unless_moving/2`, `TenantParts.moving_note/1`; a refused change elsewhere: `LiveHelpers.not_saved/1` |
| Routes only a directory of several cells has | plug `QPBX.Web.DirectoryOnly` |
| Refuse a change to an account that is on the directory (`from_directory`) | `Core.DirectoryAccounts.own/1` |
| Audit log table | `AuditTable.audit_table/1` |
| A report page: the days with 7, 30 and 90 day buttons, by day (or week) and hour, CSV button | `QPBX.Web.ReportParts`; the file: `QPBX.Web.CSV.send_report/3` (any other CSV file: `send_rows/3`) |
| A month with the one before and after | `ReportParts.month_nav/1`, `ResellerController.month/2`, `name/1` |
| Stacked columns over time, with the numbers on hover and as a table | `QPBX.Web.Chart.columns/1` (series colours `--chart-1..4` in `app.css`) |
| A CSV row (quoting, spreadsheet formulas) | `QPBX.Web.CSV.line/1` |
| Dashboard tiles and meters | `Dashboard` (`stat`, `meter`, `panel`) |
| Typed phone numbers to E.164, comma lists | `QPBX.Web.NumberInput.normalize/3`, `split/1` |
| Who is signed in, page access | `on_mount` in `web/auth.ex` (`:tenant_admin`, `:tenant_user`, `:platform_admin`) |
| Setup links | `QPBX.Web.send_setup_link/2` |
| Client address; whether a request came through this server's nginx | `QPBX.Web.RealIP.client_ip/2`; `loopback?/1` on the connection's own peer |

**REST API** (imported by `use QPBX.Web, :api_controller`)

| Need | Use |
| --- | --- |
| Reply from a Core result (200/201/204/404/422) | `Api.Helpers.reply/3`, `data/3`, `paged/4` |
| A list paged in the database; a list returned whole | `Api.Helpers.keyset_paged/4`, `whole_list/2` |
| The request's scope and actor; a text error as 400 | `Api.Helpers.scope/1`, `actor/1`, `bad_request/1` |
| Errors | `Api.Fallback` (return the error tuple), `Api.Error.send/5` for anything else |
| Pages and cursors | `Api.Page` |
| A logo sent as the body | `Api.Helpers.put_brand_logo/4` |
| OpenAPI | `Api.Schemas`, `Helpers.op/5`, `query/3`, `report_days/0`, `objects/1` |

**Core and the rest**

| Need | Use |
| --- | --- |
| Whose address a host is; where a link for an account or company goes; an own domain's checks | `Core.address_owner/1`, `Core.portal_url/1`, `Core.Addresses.validate/2`; its certificate: `Core.TenantCertificate.state/1`; whether a name leads to this cell: `Edge.leads_here/1` |
| Tenant transaction under RLS | `Core.Scope.run/2` |
| Audited insert, update, save, delete; announce a change | `Core.Changes` |
| Whether a company's people and keys are let in (not suspended, not moving) | `Core.Suspension.let_in/1` |
| As many of a kind as the company's plan allows | `Core.PlanLimit.lock/1`, `check/6` in the transaction that adds it |
| Writing or deleting a name no two organizations may share (slug, domain, number, MAC, email, key hash) | `Core.Reservations.write/3`, `delete/2` around the write, never inside a transaction; a new such field: a row in its `@sources` |
| An id a tenant typed is that tenant's row | `Core.Owned.validate/5`, `owned?/3`; a list of extensions: `extensions/4` |
| When a day starts in a time zone; a local time in UTC; a moment in local time; the first and last day typed in a filter | `Core.LocalDay.start/2`, `at/3`, `local/2`; `first/2`, `after_last/2` |
| An embedded list given whole by a form or the API (menu keys, open hours) | `Core.WholeList.cast/3` |
| A tool for AI agents (MCP) | a row in `QPBX.Web.Mcp.Tools`' list naming its `/v1` endpoint (read-only `GET`), or in `QPBX.Web.Mcp.Writes`' (a change: `:now` or `:approval`); a `/v1` request run inside the app for a key: `Mcp.Request.run/7` |
| A report's range of days from its filters; a row per day or hour | `Telephony.ReportRange.parse/2`, `by/4` |
| An email address; a short number (extension, group, parking); numbers within limits (`validate_ranges/2`) | `Core.Formats` |
| How much of its limits a reseller uses, over all cells | `Directory.reseller_use/1`; what the limits add from the other cells: `Core.ResellerUse` |
| A question to all cells: its answer's limits and checks | `Directory.Answer` (bytes, rows, shape), asked through `Directory.Questions`; a text a cell sent, or sends: `Directory.line/2` (one line, cut by code points) |
| Something a directory decides for its cells: refuse its change in a cell; copy a table of it | `Core.SharedSettings.changeable/0`; `rows/3`, `write/5`, `drop/4`, `changed/2`; what a copy may never do to calls: `Core.SharedCheck`; what a first cell hands up of it: `Core.HandedUp` |
| A text that a cell or its directory takes from the other: one line, cut | `Directory.line/2`; an alert's in every language `Directory.texts/1` |
| A limit of the whole platform (sign-in, alerts, API, upload sizes) | `Core.PlatformLimits` (a field with its range), read through `Core.platform_limits/0` |
| In call control: a time or a number of tries a company may change | `Core.CallSettings` (a field with its default and range), read through `Telephony.Cache.settings/1`; outside call control `Core.call_settings/1` |
| A queue agent's status or pause reason in words | `Tenant.AgentStatus.label/2`, `reason_name/1` |
| Audit entry by hand | `Core.Audit` |
| Phone numbers: check, convert, classify | `Core.E164`, `Core.Numbers` |
| Extension, group or room number free in the tenant; which numbers are taken | `Core.Dialable.free/4`, `used/2` |
| A PIN typed on a phone (check, hash, compare) | `Core.Pin.put_hash/3`, `ok?/2` |
| In call control: a step on the call's path (who was rung, a branch taken) | `Telephony.Call.Trail`: `via/2` in routing, `add/2` in the call process |
| In call control: the ring tone a caller hears | `Telephony.Call.Steps.ring_tone/1` (the company's, from its number rule) |
| A destination class's name in the portal | `UI.class_label/2`; the list: `Core.list_destination_classes/0` |
| A country's calling code, prefixes and ring tone | `Core.Countries` |
| A company's time zone for a phone: as a POSIX rule, or its offset and summer time parts | `Provisioning.PosixTz.rule/1`, `parts/1` |
| A phone file in Fanvil's text format (Fanvil, Alcatel): modules, time zone, function keys | `Provisioning.VoipText.file/1`, `time/1`, `keys/2` |
| A phone model's key count from a table of model names | `Provisioning.Settings.key_count/2` |
| A value in a phone's XML file (escaped, line breaks as spaces) | `Provisioning.Settings.xml_escape/1` |
| The company phonebook in a brand's format | `Provisioning.Phonebook.of_tenant/2` |
| A call the system places to an outside number (or an extension), through the company's routes and limits; whether it may call one | `Telephony.Placed.dial/1`, `callable?/2`, `emergency?/2` |
| In call control: digits asked with a prompt | `Telephony.Answer.collect/4` |
| In call control: something said to the caller (a prompt, a number, a date), in the company's language | `Telephony.Voice`: an English prompt's path, `{:number, n}`, `{:received, at, zone}`, `{:clock, h, m}`; sent through `Call.Steps.flow/2` or `say/2`, which translate |
| A destination is valid and the tenant's | `Core.Destination.validate/3` |
| Another server of the cell over SSH (the app's key, one fixed command there) | `Core.CellSSH.connect/2`, `request/2` |
| The certificates in a PEM text an admin gave | `Core.TLS.certificates/1` |
| TLS options for a connection the app opens (verified, post-quantum first) | `Core.TLS.client_opts/2`; only the groups: `Core.TLS.groups/0`; the authorities (system plus a PEM file): `Core.TLS.cacerts/1` |
| State only the cell's leader holds (live calls, where phones are), or something to run once per cell | `Core.Leader.run/4`, `cast/3`; a once-per-cell process: add it to the leader's children in `application.ex` (or `Telephony.control_children/0`); one that chose not to start (`:ignore`), later: `Core.Leader.start_child/1` through `run/4` |
| A signed webhook POST (one try, its log) | `Integrations.Webhooks.Signature.post/4` |
| A CRM adapter (contact by number, log a call) | a module with `Integrations.Crm.Adapter`'s callbacks, added to `Crm`'s `@adapters` |
| HTTP to an address a tenant chose | `Integrations.OutboundHTTP.request/3`; saving one: `Integrations.validate_destination/2`; another protocol's host (a mail server, an AI voice agent): `Integrations.resolve_public/1`, then connect to that address (saving one: `validate_host/2`; its certificate: `check_tls/3`) |
| Outgoing email fields (server, port, login, sender) and their checks | `Core.SmtpFields` (the platform's settings and a tenant's) |
| IP addresses and prefixes (parse, text, ranges) | `Core.IP` |
| Block one address in the firewall for a while (SIP, mail, HTTPS) | `QPBX.Firewall.block/5` |
| An email's words (built-in, translated, reworded by an admin) | a kind in `Notify.EmailTemplates`, its text in `Notify.EmailTexts` |
| Address public (outbound requests) | `Integrations.Address` |
| Fax variables (T.38, ECM, station id) | `Telephony.FaxVars` |
| A program reading files or mail from outside, in its own limited process | `Fax.Limited.run/3` (none of the app's environment, its secrets, reaches it) |
| A `.tar.gz` or `.zip` from another PBX read without unpacking (sizes checked, chosen files into memory) | `Migration.Archive.entries/2`, `read/2` |
| In call control: a tenant's extension (by id, number or device login), its logins, a DID | `Telephony.Cache.extension/3`, `logins/1`, `did/3`; never read the snapshot's `extensions` or the DID index directly |
| Kamailio | `Edge.rpc/2`, `Edge.reload/1` |
| An Oban queue whose jobs drive a media server (on the leader only) | `{Telephony.LeaderQueue, {queue, limit}}` in `Telephony.control_children/0` |
| Text or JSON from FreeSWITCH (a caller's name may not be UTF-8) | `Telephony.FsValue.decode/1`, `json/1` |
| FreeSWITCH commands | `Telephony.ESL.Connection.api/2`, `bgapi/2` (a channel UUID or a media server's host first); a new call's server: `Telephony.Media.pick/0` |
| A file FreeSWITCH wrote, or one it plays, on another media server | `Telephony.Media.pull/2` (before reading it; `Media.written/2` first waits until FreeSWITCH has closed it); a command naming a media-folder file copies it itself |
| Files (encrypted) | `QPBX.Storage` |
| A new table with a `tenant_id`, or a secret or file column in one | its row in `Moves.Tables` (copied when a company moves, or left out and why) |
| Something placed or sent for a company on its own (a scheduler, a job) | leaves `Core.moving_tenants/0` alone: paused to move to another cell, or gone |
| How full a disk is | `Core.free_percent/1`; the files' disk: `Storage.free_percent/0` |
| Events | `QPBX.Events.publish/1`, `subscribe/1`; one versioned struct per event |
| A nightly prune | an Oban cron worker whose `perform` calls the context's `prune/0` (`fax/prune.ex`) |
| An email job | the `queue: :notify` worker pattern (`notify/voicemail_email.ex`) |
| A file root's jobs write into the app's data folder for the app to read (status, results) | `/usr/local/sbin/qpbx-put-status DIR NAME < text` (follows no link the app's user could leave) |
| Install one of our `.deb` packages (Ansible) | `import_role: qpbx_package` with `qpbx_package_deb` and `qpbx_package_notify` |

**Tests** (`test/support/`): `DataCase` (`errors_on/1`), `ConnCase` (`signed_in/3` returns
`{conn, account}` signed in with two-factor, `signed_in_conn/3` only the conn;
`setup :sign_in_tenant_admin` gives `%{conn, tenant, admin, scope}`), `Fixtures`
(`tenant_fixture`, `user_fixture`, `platform_admin_fixture`, `api_key_fixture` and
`api_token_fixture`, `proof` (what My account's credential changes ask), `totp_enabled`, `totp_code`, `live_call_fixture` and `end_live_call` for a
call in progress), `QPBX.HttpsReceiver.start/1` (an HTTPS server on 127.0.0.1 that the outbound client trusts, for a fake webhook receiver or CRM), `QPBX.DirectoryNginx` (this installation as a directory and its cell, or a cell of one elsewhere; `copy/1` its settings), `QPBX.MadeUpCells.cells/1` (cells of this directory answering its questions as a test says), `QPBX.SharedSettingsHelpers` (plans, prices, prefixes and classes for such a copy), `QPBX.FullCompany.make/1` (a company with a value in every column of every table a move copies), `QPBX.OldCell` (the cell a company leaves, over HTTPS, from a copy of it), `QPBX.FirstCell` (this installation handing itself up to a new directory, which is rolled back), fakes for the firewall helper, push,
fax conversion and certificates; `QPBX.FakeAuthenticator`, a passkey in software (answers
Core's WebAuthn options as a browser would). Real FreePBX and 3CX backups and FusionPBX exports of the
lab test servers, trimmed: `test/fixtures/migration/` (rebuilt by `lab/tools/migration_lab.py`).

**Lab and CI scripts**: Python `lab/lib/qpbx_lab.py` (`LAB`, `RUN`, `check` and `results`,
`ssh_to`, `run`, `app`, `sipua`, `recorded_call` (what a phone hears, recorded on the server), `audio_samples` and `find_clip` (a recording found in call audio), `https_receiver` (the lab HTTPS receiver on the backup VM), `insecure_tls`, `point_lab_names_at` for `*.pbx.lab.test`
without a hosts file, `md5`, `digest`), `lab/tools/srtp.py` (encrypted call audio, the share of a tone in it); Node `lab/done-when/lib.mjs` (`sshTo`, `rpcVia`,
`reporter`, `fill`, `submit`, `totp`, `setUpAccount`, `ownDomain`, `shot`, `sleep`, `sipuaOn` for the SIP
agent); shell `lab/lib/lab.sh`
(`LAB`, `LAB_SSH`); Python `lab/lib/web_forms.py` (`Browser`: a test server driven through its own
web pages, forms sent as a browser sends them, uploads).

## 4. How it is checked

| Check | Where | State |
| --- | --- | --- |
| `mix format`, warnings as errors (code and tests), Credo strict, Sobelow, Dialyzer, boundaries | CI | On |
| Credo `DuplicatedCode` (copied code, `lib/` and `test/`) | CI | On |
| `gofmt`, `go vet` | CI | On |
| ansible-lint, `production` profile (`ansible/.ansible-lint`) | CI | On |
| ruff (Python, `ruff.toml`), ShellCheck (shell) | CI | On |
| File size over 400 lines | review | By hand |

## 5. Cleanup roadmap

Found by a survey of the code on 2026-12-03, ordered by payoff. Each item is one change with
its tests; tick it off here when it lands.

1. [x] **Switch on Credo `DuplicatedCode`** and fix what it finds (2026-12-03): the number
   format form and the setup-link step shared; one `signed_in/3` in `ConnCase` for the 27
   test copies, `totp_enabled/1` in `Fixtures` for four more.
2. [x] **Tests** (2026-12-03): `setup :sign_in_tenant_admin`, `api_key_fixture/3` for four
   copied key helpers, the last copied sign-in; tests now fail on compiler warnings (seven
   fixed). Not done on purpose: an `extension_fixture` and a shared `@actor`, since each is
   one call to Core's public API or one value, not copied logic.
3. [x] **Portal** (2026-12-03): `@shell` for the layout (56 pages), `UI.local_time/3` and
   `UI.duration/1` (9 and 2 copies), `blank_to_nil/1` (12 copies), `UI.import_status/1` (2).
   Not done on purpose: a generic save or delete handler and an assigns-matching helper. The
   handlers call different functions with different messages and next steps, and matching
   `socket.assigns` is plain Elixir; a wrapper would hide more than it saves. Most "copied"
   `*_label` and `*_tone` helpers map different things (device kinds, mailbox greetings,
   delivery states) and stay with their page.
4. [x] **Core** (2026-12-03): `Core.Owned` for 6 ownership checks; dial and inbound rules
   write through `Core.Changes` (new `save/3`), now tested for their audit entries;
   `Core.Formats` for 6 email checks (three let a trailing newline through) and 4 short-number
   checks. Not changed on purpose: the audited writes in `own_account` (a transaction that keeps
   secrets out of the log), `sessions` (no line when nothing ended) and `webhooks` (outside
   Core, through `Core.audit/4`); the two checks in `Dialable` (a number taken, not ownership).
5. [x] **Network and API** (2026-12-03): `Core.IP` replaces `Firewall.CIDR` and the range math
   in `Integrations.Address`, and parses or prints addresses in 9 more places;
   `Integrations.validate_destination/2` for the two URL checks on save; `Api.Helpers` gets
   `scope/1`, `actor/1`, `bad_request/1` (22 controllers), `keyset_paged/4` (3) and
   `whole_list/2` (8); `Telephony.FaxVars` for faxes sent and received (the station id now cut
   to 20 characters both ways). Lab: webhooks 10/10, fax 9/9, admin pages 11/11. Not changed
   on purpose: the three loose `:inet.parse_address` calls (the outbound request check among
   them; strict parsing would change which inputs count as addresses), the push URL check
   (Core's own rule: no query, no login) and `Diagnosis`'s private-address test (a NAT
   question, not the outbound blocklist).
6. [x] **Scripts** (2026-12-03): `lab/lib/qpbx_lab.py` replaces 24 copies of `check`, 22 of
   `app`, 11 of `ssh`, 10 of the SIP agent's start and 11 TLS contexts in the lab and CI
   scripts; the six phase 3 scripts reach `*.pbx.lab.test` without a hosts file
   (`point_lab_names_at`). `lib.mjs` gets `rpcVia`, `shot` and `setUpAccount`; `lab/lib/lab.sh`
   the lab's ssh options. ruff (`ruff.toml`: pyflakes and pycodestyle errors) and ShellCheck run
   in CI; every finding fixed or marked with its reason (`install.sh` and `qpbx-upgrade`: only
   comments and one unused line). Lab sample: phaseD-delete 7/7, phase2-calls 29/29,
   phase3-webhooks 10/10, phase4-csv 12/12, the call suite's hints 10/10, admin pages 11/11,
   portal screenshots. Not shared on purpose: `sipua_daemon.py` and the SIP tools (copied alone
   to servers), the wait loops (each waits for something else), fax's `app` (its own ssh
   retry), `static-ip.sh` (plain `sh`, no arrays).
7. [x] **Ansible** (2026-12-03): the `qpbx_package` role installs the app, `qpbx-fwd`,
   FreeSWITCH and the voice prompts (and the fax peer's FreeSWITCH) instead of four copies of
   the same three tasks; ansible-lint's `production` profile is required. Lab: the whole
   playbook on the lab server, a changed package restarting its service through the shared
   role, `--tags app` reaching it. Checked and not a bug: the two "Restart postgresql" handlers
   live in different plays (`postgres` in the first, `backup` included in a later one), and
   restarting `postgresql` restarts the cluster. Not shared on purpose: the systemd hardening
   drop-ins (tuned per service: ports below 1024 for nginx, JIT for PostgreSQL, shared memory
   for Kamailio) and the AppArmor task and handler (four lines each, and a shared one would
   pass template paths between roles).
8. [x] **Large files** (2026-12-03), split along their own sections with no behaviour change:
   the call process (`Call` 850 to 235: `Call.Channel`, `Call.Routing`, `Call.Steps`,
   `Call.Features`), `Router` (741 to 370: `Router.Carrier`, `Router.Extensions`,
   `Router.Helpers`), `Cdrs` (`Cdrs.Search`), `Notify.Sources` (607 to 197: `Sources.Security`,
   `.Health`, `.Usage`, `.Personal`), `Notify.Alerts` (`Alerts.Delivery`), `Layouts`
   (`Layouts.Nav`), and the account, alerts and settings pages (`*_parts.ex`). Over 400 on
   purpose: `core.ex` (the Core facade, one module by the boundary rules), `core_components.ex`
   (generated), `web/router.ex` (the route list) and `dial_rules_parts.ex` (440, already a parts
   file).
9. [x] **Security audit** against ASVS 5.0 level 2 (2026-12-03): five areas read in parallel,
   every finding checked against the code; the fixes are listed in `docs/STATUS.md`. Checking
   new passwords against breached ones (ASVS 6.2.4, 6.2.12) followed on 2026-12-08 (#18).

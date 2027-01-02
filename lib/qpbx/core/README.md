# Core (`QPBX.Core`)

**Purpose:** tenants, plans, limits, users, roles, audit log, and the telephony configuration
(extensions, devices, trunks, DIDs, routes, number rules and classes).

**Public API** (`QPBX.Core`; exported schemas `Plan`, `Reseller`, `Tenant`, `PlatformAdmin`, `User`, `AuditLog`,
`SipCredential`, `Extension`, `Device`, `Trunk`, `TrunkAddress`, `Did`, `OutboundRoute`,
`EmergencyRoute`, `NumberRule`, `NumberClass`, `ApiKey`; `Vault`, `Encrypted.Binary` (the
Cloak field type, for other areas' encrypted columns), `Scope`, `KeyProvider`, `TLS`; `Numbers` and
`Formats`, `IP`; `Leader`, `Cluster`).
Every changing function takes an `actor` (`%PlatformAdmin{}`, `%User{}`, `%ApiKey{}` or `{:system, name}`)
and writes an audit entry in the same transaction. Each entry keeps names as they were
(`actor_label` "Name (email)" or the API key's name, `target_label` the record's own name,
`tenant_label`), so it still reads right after the account, record or tenant is removed
(removing a tenant clears its entries' `tenant_id`; the name stays).
- A tenant's users (tenant scope, for tenant admins; `QPBX.Core.Users`): `list_tenant_users/1`,
  `invite_user/3` (role, optional `extension_id`; the caller sends the setup link),
  `set_user_extension/4` (one user per extension: it moves from whoever had it),
  `set_user_role/4` (a change ends the user's sessions, so open pages reload with the new
  role), `delete_user/3` (ends their sessions); the last tenant admin cannot be
  demoted or removed, nobody removes themselves. For the signed-in tenant user:
  `my_extension/1`, `update_my_extension/3` (call features only: DND, call waiting,
  forwarding, ring time, follow-me). `users.extension_id` is cleared when the extension goes.
- Operating system updates waiting on the servers (`ServerUpdates`, #72): `list_server_updates/0`,
  `waiting_server_updates/0`, `check_server_updates/1` (audited). A root service per server (Ansible
  role `os_updates`) leaves `status.json`; `ServerUpdates.Sweep` (Oban, every 5 minutes) reads every
  server's (this one, the other app servers over Erlang distribution, `remote_hosts` over SSH), asks
  for a check when due (`os_update_checks` a week) and publishes `ServerUpdatesWaiting` unless
  `os_update_alerts` is off. A server not heard of for 30 days is dropped.
- `CellSSH`: another server of the cell over SSH, as an account with one fixed command.
- Dates and times for people (`DateStyle`, #73): `of/1` (a tenant's style, else the platform's:
  `date_format` `dmy` | `mdy` | `ymd`, `clock` `24` | `12`, on both `platform_settings` and
  `tenants`), `put/1` (a page's process), `text/4` by shape (`:datetime`, `:seconds`, `:date`,
  `:day`, `:clock`...), `named/4` with the zone's short name (emails). Programs get ISO 8601.
- Platform limits (`PlatformLimits`, one row `platform_limits`, #71; defaults and ranges there):
  `platform_limits/0`, `change_platform_limits/2`, `update_platform_limits/2` (audit
  `platform_limits.update`), `max_upload/1` (`:fax`, `:audio`, `:csv`, `:backup`, in bytes). Read from the database each
  time, so a change counts at once on every app server. Sign-in blocks, session lengths (12 hours
  and 15 minutes are the most), when alerts are raised and repeated, platform keys' requests,
  webhook retries, upload sizes, and on a directory of cells its cells' names and when a silent one is an alert (`QPBX.Directory`).
- Welcome steps (#89): `terms_version/0`, `terms_accepted?/1`, `accept_terms/1` (a platform
  admin accepts the current terms; audited `platform_admin.accept_terms` with the version; a new
  version is accepted again; accepted on the directory it is accepted in the cells an admin enters), `finish_welcome/1` (`welcome_finished_at`, audited).
- Backups set up in the portal (#89): `backup_settings/0`, `change_backup_settings/1`,
  `save_backup_settings/2` (one row, keys and password encrypted; audited `backup.setup` with
  the type and target, never a key). `BackupSettings.to_config/1` is what root's
  `qpbx-backup-config` reads (through `QPBX.Release.backup_settings/0`).
- Platform settings (`PlatformSettings`, one row): `platform_settings/0`,
  `change_platform_settings/2`, `update_platform_settings/2` (audited without the password and
  secret). Outgoing email (SMTP host, port, login, encrypted password, sender) and the sign-in
  check (provider, site key, encrypted secret, proof-of-work strength `pow_max_number`,
  10,000 to 2,000,000 numbers searched, default 500,000; `pow_with_captcha`: with an outside
  captcha, proof of work as well); an empty field falls back to the
  installation's value, an empty password or secret keeps the saved one. Push:
  `push_provider` (`gateway` or `none`), `push_url` (https, no query or login; needed
  with `gateway`; `push_host/1`), `record_emergency_calls` (default false; call control keeps it in
  memory: `ConfigChanged` "platform_settings"), `default_timezone` and `default_locale` (what the new company form
  starts with),
  `push_notifications` (off by default). Automatic updates (read by `qpbx upgrade`'s hourly
  timer): `auto_update` (`off`, `notify`, `security`, `all`; off by default, the installer
  sets the answer it was given) and `auto_update_hour` (0-23, server time; default 3). Syslog:
  `syslog_enabled`, `syslog_host` (needed to switch it on), `syslog_port` (`syslog_port/1`: else
  514, or 6514 for TLS), `syslog_transport` (`udp`, `tcp`, `tls`), `syslog_ca_pem`, `syslog_audit`, `syslog_server_logs`
  (`QPBX.Core.LogExport`: `next_audit_exports/1`, `audit_exported/1`, `log_export_state/0`; a change leaves
  `log-export/request` in the data folder for root's `qpbx-log-export`). Tenants' tokens: `push_settings/1`,
  A tenant's own email server (#17, `QPBX.Core.TenantMail`; schema `QPBX.Core.MailSettings`,
  table `tenant_mail_settings` under RLS, the fields and checks shared with the platform's
  through `QPBX.Core.SmtpFields`): `mail_settings/1`, `change_mail_settings/2`,
  `put_mail_settings/3` (needs the plan feature `smtp`, else `{:error, :not_in_plan}`; a server
  needs `mail_from`; an empty password keeps the saved one; audit `mail_settings.update`
  without it), `tenant_mail/1` (the settings when the plan has `smtp` and a server is saved, else nil).
  Single sign-on (#92, `QPBX.Core.Sso`, `docs/SSO.md`; schema `QPBX.Core.SsoSettings`, table
  `tenant_sso_settings` under RLS; no row: off): `sso_settings/1`, `change_sso/2`, `put_sso/4` and
  `delete_sso/2` (audit `sso.update`, `sso.delete`; `{:error, :not_allowed}` unless the actor is the
  company's own user), `sso_of/1` (by slug), `sso_only?/1` (no password for this account),
  `sso_sign_in/2` (the account of verified claims: linked in `users.sso_subject`, matched or made).
  The company's directory (SCIM, `QPBX.Core.Scim`): `new_scim_token/2`, `revoke_scim_token/2` (company's own
  user only; audit `scim.token`, `scim.token_revoke`), `authenticate_scim/1` (the settings behind a token),
  `scim_users/4`, `scim_user/2`, `create_scim_user/2`, `update_scim_user/3`, `delete_scim_user/2` (users in the
  company's domains only; never a role). `set_user_active/4`: a user disabled (`users.disabled_at`: sessions
  ended, no sign-in or setup link; audit `user.disable`, `user.enable`); the last admin stays.
  `push_settings_of/1` (jobs), `change_push_settings/2`, `put_push_settings/3` (`QPBX.Core.MobilePush`; schema `QPBX.Core.PushSettings`,
  table `push_settings` under RLS: `push_token` encrypted, bound to the gateway host it was
  saved with (`push_token_host`), `wait_seconds` 3-30, `ringback`; an empty token keeps the
  saved one, nil removes it; audit `push_settings.update` without the token; `ConfigChanged` kind
  `push_settings`).
- `set_device_kind/4`: a device moves among desk phone, softphone and mobile app (audit
  `device.kind`); an analog adapter's kind stays (`{:error, :fixed_kind}`).
- A device's UnifiedPush address (#28, `QPBX.Core.DevicePush`): `put_device_push/4` (the pasted
  WebPush subscription, checked: an https endpoint, a P-256 key and a 16-byte auth secret; nil or
  "" removes it; audit `device.push` without it; also turns on the extension's `push_wake`,
  `ConfigChanged` kind `extensions`), `device_push?/1`, `device_push_any?/1`,
  `device_push_targets/2` (an extension's devices to wake: login, endpoint, keys),
  `device_push_gone/2`. Stored on the device as `push_platform` "unifiedpush" and `push_token`
  (encrypted).
- Audit entries take their tenant from the target, else the actor, else the details'
  `tenant_id` (a platform admin or a system job acting in a tenant).
- Accounts for the portal: `list_platform_admins/0`, `issue_setup_link/2` (audited token; the
  CLI's `setup_link` uses it too), `account_emails/2` (names for the audit log; with a tenant
  id only its users), `list_my_audit_logs/2` (a tenant's own, under row-level security),
  `user_setup_link/3` and `sign_out_user/3` (a tenant admin, own users only).
- Settings a directory decides for its cells (`QPBX.Core.SharedSettings`, #9): plans, destination and number classes,
  the platform's number format, special numbers, platform limits, and `billing_currency`, `date_format` and `clock` of
  the platform's settings. In a cell, once it has a copy, every function here that changes them answers `{:error, :directory}` (`changeable/0`);
  a company's own number format stays its own. `export/0` and `put/2` are the directory's side and the cell's,
  `rows`, `write`, `drop` and `changed` (the kinds that changed, with what is no more) what Billing and Notify build theirs on
  (`lib/qpbx/directory/README.md`). `Core.SharedCheck` compares what is decided about calls before and after `put/2` and refuses
  it; `own/1` makes the copies the cell's own when it leaves (and answers the logo files left to delete),
  a reseller without a company only when Billing still needs it (the ids it is given).
  Resellers are among them (`QPBX.Core.SharedResellers`): `changeable/1` with a reseller tells whether it is the directory's
  (`{:error, :directory}` from every change of it and its brand, and a new admin) or the cell's own; their password and logos come
  by `put_password/2` and `put_logo/3` for those `wanting/0`; `gone/1` are those to remove.
  `offered_plans/1`: which of these plans a new company may get there.
- An installation that becomes the first cell of a new directory (`QPBX.Core.HandedUp`, G-8): in the cell `give/0` (its resellers' domain, mail password,
  onboarding and admins; marks the resellers `moved` and the admins `handed_up`), on the directory `made/0` (what an admin made there already), `emails/1` (which of them are of admins that came so), `begin/1` and `take/1`. The admins stay the
  cell's own accounts beside the directory's of the same id: listed in `directory_accounts/0` with `own: true`, not among the reserved names.
  `finish_directory_accounts/1` makes copies of those the directory has with a password and a second factor: theirs here go, with passkeys, recovery codes, unused setup
  links and the sessions not begun with a pass (audit `directory.account_finished`). `admins_only_here/0`: emails of a copied reseller's admins the directory does not have.
- A directory's people in its cell (`QPBX.Core.DirectoryAccounts`, #9): `enter/2` makes (`handed_up` when the pass says so and the reseller is `moved`) or updates the platform or reseller admin
  with the directory's id (`from_directory`, no password or second factor) and starts their session (audit `account.login`,
  method `directory`); `{:error, :own_account | :no_reseller | :suspended}`. Emails are unique among this installation's own
  accounts only: a directory's may repeat one, and a search by email finds the own one first. What changes such an account
  or its credentials (setup link, password, 2FA, passkeys, profile, `confirm_identity/2`) is `{:error, :directory_account}`.
  `leave_directory_accounts/0` removes them and their sessions, but gives back those `handed_up` as the cell's own, without a password; `remove_directory_accounts/1` those of `directory_accounts/0` the
  directory has no more, unless a copy entered since (audit `directory.account_removed`). `admins/1`, on the directory: who has these ids, and
  whether the account is `finished` (a password and a second factor).
- Plans: `list_plans/0`, `get_plan!/1`, `change_plan/2`, `create_plan/2`, `update_plan/3`
  (announces `ConfigChanged` "plans", so call control uses the new limits at once).
- Resellers (platform, `QPBX.Core.Resellers`, table `resellers`; `docs/RESELLERS.md`, R-1):
  `list_resellers/0` (`[{reseller, companies}]`), `get_reseller!/1`, `reseller_tenants/1`,
  `change_reseller/2`, `create_reseller/2`, `update_reseller/3`, `delete_reseller/2` (audited
  `reseller.*`; `{:error, :has_tenants}` while it has companies). A reseller: name, slug (fixed;
  companies and resellers share the names under the base domain, `Tenant.validate_slug/2`), the
  plans its companies may be on (`plan_ids`; one a company is on cannot be taken away), limits over
  all its companies (`max_tenants`, `max_extensions`, `max_numbers`, `max_concurrent_calls`; nil
  none; companies when one is made or moved under it, extensions in `create_extension/3`, calls
  in `Telephony.Admission`, numbers in `create_did/3` and `update_did/4`, whoever makes the change). A company is put under one by
  `tenants.reseller_id` through `create_tenant/2` and `update_tenant/3` (platform only), whose plan
  must then be one of the reseller's (`Resellers.validate_tenant/1`).
- Reseller admins (`QPBX.Core.ResellerAdmin`, table `reseller_admins`, R-2a): `create_reseller_admin/3`,
  `delete_reseller_admin/2` (its sessions end; in a cell also its own admin of a directory's reseller), `list_reseller_admins/1`, `get_reseller_admin/1`,
  `change_reseller_admin/1`, `authenticate_reseller_admin/2` (`{:error, :suspended}` with its
  reseller). Same credentials as platform admins (setup links, TOTP, passkeys:
  `passkeys.reseller_admin_id`). `Scope` kind `:reseller` (`reseller_id`); `Scope.run/2` for it
  hides tenant tables' rows. Sessions: `end_all/2` takes the kind.
- Reseller brand (`QPBX.Core.Brand` rules, `QPBX.Core.ResellerBrands`): `change_reseller_brand/2`,
  `update_reseller_brand/3` (`brand_fields/0`: product name, support email and https link, portal
  domain outside the base domain and unique, mail server and sender; audited `reseller.brand`
  without the password), `finish_reseller_onboarding/2`,
  `check_logo/1` (PNG or WebP, 512 KB), `reseller_default_address/1`, `reseller_mail/1` (by company
  id, or a reseller), `get_reseller/1`.
- Addresses (`QPBX.Core.Addresses`): `address_owner/1` (whose a host is: a company, a reseller or
  nil), `custom_domain?/1`, `default_host/1`, `certificate_domains/0`, `portal_url/1` (where links
  for an account or company go), `change_tenant_domain/2`, `update_tenant_domain/3` (audited
  `tenant.domain`, publishes `TenantsChanged`). One own domain each, unique across both tables. A reseller copied from a
  directory has none here: its addresses lead there; one that was this cell's own before (`moved`) keeps them, never in links, its own domain
  until the directory has a certificate for it (`Addresses.issued?/1`; the copy brings a hash of the domain until then).
- A reseller's own companies (`QPBX.Core.ResellerTenants`, R-2), all in its scope:
  `list_reseller_tenants/1`, `get_reseller_tenant!/2` (raises for anyone else's),
  `list_reseller_plans/1`, `create_reseller_tenant/4`, `update_reseller_tenant/4` (only the fields a
  reseller may change; limit overrides below the plan's, what the platform gave above it stays),
  `list_reseller_audit_logs/3` (`audit_logs.reseller_id`: the reseller at the time of the change),
  `reseller_account_emails/2`, `act_in_tenant/2` (R-3: the reseller
  admin as the admin of one of its companies, `:error` for any other; its scope is then that
  tenant's, `User.role/1` `"tenant_admin"`; it cannot clear a user's two-factor), `reseller_names/1`. `Scope.run/2` of a reseller scope sets
  `app.reseller_id`: the policies on `tenants`, `resellers` and `audit_logs` show only its rows. Policies
  are ORed in PostgreSQL, so `tenants` has one for both scopes.
- The brand people see (`QPBX.Core.Brands`, R-5): `brand/1` (an account, a company or its id, a
  reseller; else the platform's) gives `%{name, own?, support_email, support_url, light, dark}`,
  field by field the company's (its plan's `branding` feature), its reseller's, the platform's;
  `brand_of_host/1` by portal address, `brand_owner/1` for serving a logo. A company's own:
  `change_tenant_brand/2`, `update_tenant_brand/3`, `put_brand_logo/4` (a reseller's too; a storage
  key, returns the old one), `{:error, :not_in_plan}` without the feature; `brand_look_fields/0`.
- `tenant_names/2`: names of companies by id, with a reseller's id only of its own.
- A reseller's use of its limits (`QPBX.Core.ResellerUse`): `reseller_use_here/1` (by id: `tenants`, `extensions`, `numbers` in this
  installation), `reseller_use_elsewhere/1` (in the directory's other cells, as last told; the limits add it),
  `copied_reseller_ids/0` and `put_reseller_use_elsewhere/1` for the heartbeat. Pages use `QPBX.Directory.reseller_use/1`, the total.
  Calls at once: `reseller_call_shares/0` (each reseller's limit and this cell's share of it, `calls_share`, nil: the whole),
  `put_reseller_call_share/2`, `reseller_shares_joined/0` after joining a directory, and `lock_reseller_limits/1` for the directory's
  side (`QPBX.Directory.CallShares`).
- Suspension (`QPBX.Core.Suspension`, R-1b): `suspend/2` and `resume/2` take a tenant or a
  reseller (audited `tenant.suspend`, `reseller.resume`, ...; its users' sessions end; announces
  `TenantsChanged` per company), `suspended?/1` (by itself or with its reseller). A suspended
  company's users get `{:error, :suspended}` from `authenticate_user/2`, its sessions no longer
  fetch, its API keys get `{:error, :suspended}` (`{:error, :moving}` while it moves to another cell); the telephony snapshot carries `suspended`.
- A company that moves to another cell (`QPBX.Core.Moving`, #10): `hold_tenant/1` pauses it (`moving_at`; as a suspended one, and every audited change of it by a person or a key
  is refused with `{:error, :moving}` where the audit entry is written, in the change's own transaction), `resume_tenant_here/1`, `tenant_gone(id, cell, address)` (`moved_to`, `moved_address`; for good, its names are no
  longer this cell's), `remove_moved_tenant/1` (its copy, with its numbers, no name released; through `Telephony.remove_moved_tenant/1`, which also removes the files); in the new cell `check_arrival/1` (`ArrivalCheck`: its address, domain, trunks, AI voice agents and every text that reaches a FreeSWITCH command as the forms take them; the texts alone, for records that come later: `check_arrival_texts/1`), `tenant_name_digests/1`, `tenant_arrived/1` and `announce_arrival/1`; `free_address?(host, tenant_id)`, `trunk_address_taken?(hosts)`. Whatever places or sends something on its own leaves `moving_tenants/0` alone.
  Audited `move.paused`, `move.resumed`, `move.gone`, `move.arrived`, `move.removed`.
- `free_percent(path)`: how much of the disk is free. `emergency_route?(country_code)`: whether that country's emergency calls have a route here.
- Tenants: `list_tenants/0` (plan and reseller loaded), `any_extension?/0` (whether any company has one), `get_tenant!/1`, `change_tenant/2`, `create_tenant/2`, `update_tenant/3`,
  `create_tenant_with_admin/3` (tenant and first tenant admin in one transaction),
  `delete_tenant/2` (its rows cascade, its numbers return to the platform unassigned, its audit
  entries stay without the tenant; audited `tenant.delete` as a platform action; announces
  `TenantsChanged` and `SipCredentialsChanged`; stored files are not touched: callers use
  `QPBX.Telephony.delete_tenant/2`).
- Accounts: `create_platform_admin/2`, `create_user/4` (role `tenant_admin` | `tenant_user`),
  `get_platform_admin/1`, `get_user/1`, `find_account_by_email/1` (any kind),
  `find_account_by_email/2` (one kind only), `list_users/1`, `authenticate_platform_admin/2`,
  `authenticate_user/2`, `change_user/1`, `change_platform_admin/1`, `change_password/2`.
  A new password (12 to 256 characters) that is in a known breach is refused ("has appeared
  in a data breach; choose another"; `QPBX.Core.BreachedPasswords`, Have I Been Pwned's range
  API: only 5 characters of its SHA-1 leave the server; no answer in 3 s lets it through, logged;
  `enabled: false` in its config turns it off, as in the tests).
- Setup links: `setup_token/1` (raises the account's `setup_link_counter`: only the newest
  link works; links last 48 hours and end when the password is set),
  `account_from_setup_token/1`, `complete_setup/2`.
- TOTP: `new_totp_secret/0`, `totp_uri/2`, `totp_enabled?/1`, `two_factor?/1` (the app's codes
  or a passkey; every account must have one, set up at sign-in before any session),
  `enable_totp/3`, `verify_totp/2` (a recovery code works in place of the 6-digit code once,
  also for an account with passkeys only;
  audit `account.recovery_code_used`; a code's use is written conditionally, so two requests
  with the same code cannot both pass), `recovery_code?/1` (text shaped like a recovery code).
- My account (`QPBX.Core.OwnAccount`; each credential change asks for the current password,
  ends the account's other sessions but keeps `keep`, the one in use, and is audited). A change
  of a second factor takes a `proof` (`%{password:, code:, ip:}`) checked by
  `confirm_identity/2`: the password, then a current code (the app's, or a recovery code) when the
  account has a second factor; wrong ones count as failed sign-ins from `ip` (nil: exempt), and
  it also makes an API key in the portal. `update_my_profile/3` (name, language),
  `change_my_password/4`, `set_my_totp/5` (on, or a new phone; returns new recovery codes),
  `disable_my_totp/3` (only while a passkey remains: the recovery codes stay),
  `new_recovery_codes/2`, `first_recovery_codes/1` (right after enrolment at sign-in),
  `recovery_codes_left/1`. Admins: `reset_totp/2` (any account; platform admins) and
  `reset_user_totp/3` (a tenant's own users) clear 2FA, the passkeys and the codes and end every
  session.
- Passkeys and security keys (`QPBX.Core.Passkeys`, WebAuthn through `wax_`; table `passkeys`, a
  user's or a platform admin's): a second factor beside the app's codes. `passkey_registration/1`
  and `passkey_sign_in/1` give `{challenge, options}` (the options for the browser, binary values
  in base64url; the caller keeps the challenge and uses it once); `enrol_passkey/3` (the first
  second factor at sign-in, none yet), `add_passkey/5` (My account, after a `proof`; other
  sessions end), both `{:ok, account, codes}` with new recovery codes when it is the first
  second factor; `verify_passkey/3` (a signature count that does not go up is refused, unless it
  stays 0; written conditionally, as codes are; a count going back is audited as
  `account.passkey_count_back`), `remove_passkey/4` (after a `proof`; never the last second
  factor), `list_passkeys/1`, `passkeys?/1`. Each challenge is spent in
  `passkey_challenges_used` when used, so it works once on any server. Audit
  `account.passkey_add` and `account.passkey_remove`. The relying party is the base domain
  (`:webauthn_rp_id`, set in `runtime.exs`; the portal's host when outside it), so one passkey
  works on the portal and every company's address. People of a company that came from another cell keep that cell's base
  domain, and their passkeys work on the company's address only (`passkeys_here?/2`); the browser's origin is the portal's address
  (`:portal_url`) or a company's `sip_domain`, over HTTPS on 443.
  No self-service password reset: an admin sends a setup link. Recovery codes
  (`QPBX.Core.RecoveryCodes`): ten, `xxxxx-xxxxx` from a 31-letter alphabet with the strong
  random generator, stored in `recovery_codes` as HMAC-SHA256 with a random salt per code
  (`v2$<salt>$<mac>`; codes stored earlier as plain SHA-256 still work), shown once.
- API keys (`QPBX.Core.ApiKeys`; tenant scope: the tenant's keys, reseller scope: the reseller's
  (`reseller_id`), platform scope: keys with neither): `list_api_keys/1`, `change_api_key/1`, `create_api_key/3` (`name`, `scopes` from
  `ApiKey.scopes/0` (read, write, calls, fax, admin), `expires_in` 30/90/365 or "never";
  returns `{:ok, key, token}`, only the SHA-256 is stored; a key made by another key takes no
  scope beyond its maker's and expires no later than it), `revoke_api_key/3` (deletes it; publishes `ApiKeysRevoked`),
  `authenticate_api_key/1` (`{:ok, key}` with tenant and plan, `{:error, :invalid | :expired | :suspended}`;
  last use written at most once a minute), `api_key_in_tenant/2` (a reseller's key acting in one of its
  companies: `tenant_id` set on the struct only; `{:error, :no_company}` for others'),
  `api_key_by_id/2` (the same checks by id, a reseller's in the given company, for a
  request the app makes for a key later: an agent's approved change), `api_rate_limit/1`.
  Agent changes (#66, `AgentChanges`, table `agent_changes`): an MCP agent's `/v1` request
  that waits for a company admin. `propose_agent_change/3` (scope, key, `tool`, `method`,
  `path`, `body`, `summary`; publishes `AgentChangeEvent` proposed), `list_agent_changes/1`,
  `get_agent_change/2`, `pending_agent_changes/1`, `approve_agent_change/4` (claims it in one
  statement, so only one approval runs it, then calls the given function with it: `{:ok,
  reply}` applied, `{:error, reply}` failed; audited as the admin), `reject_agent_change/3`;
  pending past a day: expired (`AgentChange.state/1`). The body (it may hold a PIN or a password)
  is kept only while the change waits: cleared when it is decided, and hourly for expired ones
  (`prune_agent_changes/0`, `AgentChanges.Prune`); the summary never shows `pin`, `password` or
  `secret` values and is never cut shorter than the body may be. `agent_changes_approval?/1` and
  `set_agent_changes_approval/3`: the tenant's `agent_changes_approval` (every agent change
  waits, off by default). `Scope.for_account/1` takes a
  key (its tenant, or the platform). Idempotency (`QPBX.Core.Idempotency`, table
  `api_idempotency`): `idempotency_claim/3` (`:claimed`, `{:replay, status, body}`,
  `:in_progress`, `:mismatch`), `idempotency_finish/4` (5xx frees the key); kept 24 hours,
  an unfinished claim given up after a minute.
- Sessions: `create_session/2`, `fetch_session/2` (`touch: false` for checks that are not
  activity), `list_sessions/1`, `revoke_session/3`, `revoke_sessions/3` (`except:`),
  `end_session/1`, `session_idle_timeout/0`, `fetch_session_by_id/2` (as `fetch_session/2`, for one a cell asks about);
  in a cell those begun with a directory's pass: `pass_sessions/0`, `end_pass_sessions/1`. A setup link and 2FA set up at sign-in revoke all
  sessions; changes on My account keep the session in use.
  `QPBX.Core.SessionSweeper` ends idle/expired sessions every 30 s.
- Login limits: `login_check/1`, `login_failed/4` (IP, optional account, `:password` or
  `:totp`, and whether the IP counts: false for an address exempt from the limits, whose
  account still counts), `login_succeeded/2` (IP, and the account after its 2FA step; never after
  the password alone),
  `login_totp_check/1`, `login_unblock/1` (an address's block lifted; `QPBX.Release.unblock_sign_in/1`) (`QPBX.Core.LoginGuard`; an IPv6 client counts by its /64; passwords
  never lock an account, but 10 wrong 2FA codes refuse its 2FA step for 15 minutes). Publishes
  `LoginAlert`: `failed_2fa`, `account_failures` (every 5th on one account), `ip_blocked`;
  sessions publish `new_ip` for a login from an address not among the account's last 10
  (`login_ips`; not on the first login).
- Alert sources: `extension_user/1` (the user linked to an extension), `tenant_id_for_domain/1`,
  `usage_thresholds/1` (the tenant's `usage_thresholds`, else its plan's; plans default to 50,
  80, 90, 100).
- Audit: `audit/4` (for changes made by other areas), `list_audit_logs/1` (`limit`, `tenant_id`,
  `before: {inserted_at, id}` for keyset paging), `list_my_audit_logs/3` (scope, limit, before).
- SIP credentials: one per device, made, reset and removed through the device functions
  below (`QPBX.Core.SipCredentials` inside Core); each change announces
  `SipCredentialsChanged`. Tenant creation and updates announce `TenantsChanged` (after commit).
- Extensions (tenant scope): `list_extensions/1`, `get_extension!/2`, `change_extension/2`,
  `create_extension/3` (checks `max_extensions` under a lock on the tenant row),
  `extension_counts/0` (every company's, for billing), `update_extension/4`, `delete_extension/3` (removes its devices and their SIP logins).
  `push_wake` (wake a mobile app before ringing, `QPBX.Telephony.PushWake`);
  `announce_prompt_id` (#29: a tenant prompt played to whoever answers its outside calls before
  they are connected; no foreign key, Telephony plays it only if it is the tenant's); `call_type`
  (`Extension.call_types/0`: `audio`, `fax`, `mixed`) with `fax_box_id` (needed
  for fax and mixed, must be the tenant's; deleting the box clears it, and the extension
  rings as audio again); `may_listen` (#51: may listen to, whisper on and join the company's
  calls by feature code; admins only, not among a user's own fields).
- Devices: `change_device/1`, `add_device/4` (own SIP login `<extension>-<label>`, or the
  extension number itself when the label is empty (one such device per extension); returns the
  password once; `password` in the attributes (8 to 128 printable characters) is used instead of
  a generated one: a migration keeps the old PBX's), `delete_device/3`, `reset_device_password/3`.
  A device with a MAC is provisioned (`Core.Provisioned`): its SIP password is kept encrypted
  (`sip_credentials.password`; others stay HA1-only), it gets its own fetch password
  (`devices.prov_secret`) and a 7-day first-fetch window (`prov_until`); a password reset keeps
  the fetch password and opens a new window (for a factory-reset phone). An analog adapter's
  ports (kind `ata` with a MAC, `port` 1 or 2, port 1 when not given; other devices have none)
  are devices sharing its MAC and one fetch password; the window is the adapter's (any port's
  open, closed for all). A MAC is shared only by one adapter's ports, one port each
  (`devices_mac_port_index`), and stays one organization's (exclusion constraint
  `devices_mac_one_tenant`, `btree_gist`: row-level security hides the other organizations' rows).
  `get_device/2`: one of the organization's devices with its SIP login (nil otherwise).
  `save_device_keys/4`: a provisioned phone's keys (`DeviceKey`: position 1 to 16, the extension
  or `*` feature code it watches and dials, a label), audited (`device.keys`); `keys_managed` marks that Q-PBX sets them. For
  `QPBX.Provisioning`: `provisioning_device/1` (by MAC, with what the config needs; `ports`: an
  adapter's ports by number),
  `provisioning_confirmed/1` (closes the window), `provisioning_confirmed/2` (a Unify phone's
  first exchange: closes it, and a device without a model takes the phone's),
  `provisioning_fetched_open/1` (a fetch without the password: the window ends 10 minutes later at
  the latest), `provisioning_first_fetch?/1`.
- Trunks (platform scope: shared carriers; tenant scope: its own): `list_trunks/1`,
  `trunk_choices/1` (own and platform trunks for a tenant's routes), `get_trunk!/2`,
  `change_trunk/2`, `create_trunk/3`, `update_trunk/4`, `delete_trunk/3`,
  `registration_trunks/0` (all tenants, decrypted password: for `QPBX.Edge` only); each trunk
  has a database-generated `edge_id` (Kamailio's dispatcher set). Delete is refused while a
  route or emergency route uses it. Addresses are nested (`addresses: [...]`); an address of
  an IP-authenticated trunk may belong to one IP trunk only, across tenants. Passwords are
  encrypted. A trunk is one address family: IPv6 addresses and IPv4 ones (or host names, taken
  as IPv4) cannot share it; `Trunk.ipv6?/1` (its addresses are IPv6) makes it an IPv6 carrier,
  called over FreeSWITCH's IPv6 profile and registered from the service IPv6 address.
  `from_account` (registration): the account in From, the caller ID in P-Asserted-Identity;
  `auth_username` and `domain` (registration, #116): the login when it is not `username`, and the account's SIP domain when it is not the
  first address (`Trunk.domain/1`);
  `srtp`: calls to the carrier require SRTP, refused unless every address is TLS;
  `own_address` (#128): behind NAT, our IPv4 address as this carrier reaches it, when it is not the public one.
  `emergency_location` (#61): how its emergency calls carry the caller's location, `none`
  (the default), `with_call` (a PIDF-LO by value, NG911 and NG112) or `by_number` (the carrier
  keeps an address per number, E911 and E112, #62); also in `/v1/trunks`.
- DIDs: platform `create_did/3`, `update_did/4` (moving tenants clears the destination and the
  hold music; backup numbers move along), `delete_did/3`; tenant `set_did_destination/4` (a
  destination, below, and `hold_prompt_id`, the number's own hold music: one of the tenant's
  prompts, not checked here; not on backup numbers); `list_dids/1`, `get_did!/2`, `change_did/2`,
  `change_did_destination/2`. `reseller_id` (R-4) is the pool it is in: given by the platform, or that
  of its company's reseller (it follows the company); a reseller scope lists and reads its pool, and
  `assign_reseller_did/4` gives one to its company or takes it back (nil).
- Destinations (`QPBX.Core.Destination`): where a call can go, kept as three fields on the
  record that points (`<prefix>_type`, `_id`, `_number`). `types/0` (`extension`, `voicemail`
  straight to an extension's mailbox, `ring_group`, `time_condition`, `ivr`, `announcement`, `conference`, `queue`,
  `voice_agent`, `external` E.164, `hangup`; fax boxes join with their task), `validate/3` (the kind, the tenant's own
  record, E.164, unused fields cleared). An empty type means nowhere: refused.
- Ring groups (tenant scope, `QPBX.Core.RingGroup`): `list_ring_groups/1`,
  `get_ring_group!/2`, `change_ring_group/2`, `create_ring_group/3`, `update_ring_group/4`,
  `delete_ring_group/3`. `caller_hears` `ringing` or `music` (the tenant's hold music while it
  rings). `strategy` `all`, `sequential` or `round_robin`; `ring_seconds` (5 to
  300) for the group or, one after another, each member (a member's own `ring_seconds` wins);
  `members` an ordered embedded list (`extension` with the tenant's `extension_id`, or
  `external` E.164), and a list given replaces the saved one; `no_answer_*` a destination;
  optional `number`. Extensions, ring groups, conference rooms, queues, paging groups and the phonebook's speed dials share the short numbers
  (`Dialable`: `free/4`, and `used/2` for call parking's numbers): a number taken by one is
  refused for the others, and so is an emergency number of the tenant's country ("is an
  emergency number": a phone dialling it reaches the emergency service), and one starting with
  the outside-line prefix (#87; call parking's numbers too; `Dialable.outside_prefix/1`,
  `starting_with/2`). Audit `ring_group.create/update/delete`; `ConfigChanged` kind
  `ring_groups`.
- Conference rooms (#32, tenant scope, `QPBX.Core.Conference`, table `conferences` under RLS):
  `list_conferences/1`, `get_conference!/2`, `get_conference_any/1` (by id, any tenant's, or
  nil: call control), `change_conference/2`, `create_conference/3`,
  `update_conference/4`, `delete_conference/3`; as many as the plan's `max_conferences`.
  `name`, optional `number`, `pin` and `moderator_pin` (write-only, kept as `pin_hash` and
  `moderator_pin_hash`; a PIN left out keeps the saved one, `remove_pin` /
  `remove_moderator_pin` drop it; the two must differ), `wait_for_moderator` (needs a moderator
  PIN). Audit `conference.create/update/delete` without the PINs; `ConfigChanged` kind
  `conferences`. PINs typed on a phone (rooms, voicemail): `QPBX.Core.Pin` (`put_hash/3`: 4 to
  10 digits, not an obvious one, Argon2; `ok?/2`).
- Call queues (#34, tenant scope, `QPBX.Core.Queue`, table `queues` under RLS): `list_queues/1`,
  `get_queue!/2`, `change_queue/2`, `create_queue/3`, `update_queue/4`, `delete_queue/3`; as
  many as the plan's `max_queues`. `name`, optional `number`, `strategy` (`longest_idle`,
  `round_robin`, `ring_all`, `fewest_calls`), `ring_seconds` (5 to 120, each offer),
  `max_wait_seconds` (10 to 7200, or nil: no limit), `wrapup_seconds` (0 to 600),
  `target_seconds` (1 to 3600, default 20: answered in time, for the reports), `announce_seconds` (20 to 600, or nil:
  never; how often a waiting caller hears their place and estimated wait), `members` an
  ordered embedded list of the tenant's `extension_id`s (each once), `overflow_*` a destination
  (empty: the call ends), `hold_prompt_id` (#49: the queue's own hold music, a tenant prompt;
  nil: the number's or the company's), and the callback's settings (#53): `callback_enabled` (off),
  `callback_after_seconds` (5 to 3600, default 60), `callback_key` (one digit, "1"),
  `callback_other_number` (off), `callback_ring_seconds` (10 to 120, 30), `callback_tries` (1 to 10,
  3), `callback_retry_minutes` (1 to 1440, 5), `callback_max_hours` (1 to 168, 24). Audit `queue.create/update/delete`; `ConfigChanged` kind `queues`.
- Paging groups (#39, tenant scope, `QPBX.Core.PagingGroup`, table `paging_groups` under RLS):
  `list_paging_groups/1`, `get_paging_group!/2`, `change_paging_group/2`, `create_paging_group/3`,
  `update_paging_group/4`, `delete_paging_group/3`. `name`, `number` (required: what phones dial),
  `extension_ids` (the tenant's, 100 at most; one deleted later stays in the list and is
  skipped). Audit `paging_group.create/update/delete`; `ConfigChanged` kind `paging_groups`.
- Queue agents (#35, tenant scope, `QPBX.Core.Agents`, table `agent_sessions` under RLS: one row
  per period, the open one is the status now): `list_agents/1`, `get_agent/2` (an agent's `id` is
  its extension's; `number`, `name`, `status`, `reason`, `since`, `queues`), `set_agent_status/4`
  (`status` available, paused or logged_out, `reason` with a pause: `agent_statuses/0`,
  the company's `pause_reasons` in its call settings; the same again changes nothing), `toggle_agent/4` (a phone's key:
  `:login` or `{:pause, reason}`). Audit `agent.status`; `ConfigChanged` kind `agents`;
  `AgentStatusChanged`. The snapshot's `agents_out`: the extensions not to offer calls, each with
  its status. The pauses within a range of time, by reason: `agent_pauses/2`. For the lamps:
  `agent_lamps/1` (`{name, domain, on?}`), `agent_tenant_ids/0`.
- Recording rules (tenant scope, `QPBX.Core.RecordingPolicies`, table `recording_policies`):
  `recording_policies/1` (`%{tenant, extensions, routes}`; the company's default is `never`),
  `set_recording_policy/5` (`tenant`, `extension` or `route`; `always`, `never`, `on_demand`;
  nil for an extension or a route follows the company), `recording_mode_for/4` (pure: the
  extension called, the calling one, the route, the company), `recording_modes/0`.
  `plan_feature?/2` (a tenant with its plan loaded). Audit `recording_policy.update`;
  `ConfigChanged` kind `recording`; the snapshot carries them.
- Recording retention (`QPBX.Core.RecordingRetention`, 4-27): the plan limit
  `recording_retention_days` (the most; overridable per tenant in `limit_overrides`) and the
  tenant's own `tenants.recording_retention_days` (fewer, or nil for the plan's).
  And `tenants.recording_min_days`, the days they are kept at least (#98): no more than the days
  in force when set, and it wins when the plan's most is lowered later.
  `recording_retention/1` (`%{days, max, min_days, in_force}`), `set_recording_retention/3`
  (`"days"` and `"min_days"`, 1 to the most, else 3650; nil; one not given stays; audit
  `tenant.recording_retention`), `recording_retention_days/1` (the days in force for a tenant,
  nil: no time limit; Telephony's daily prune reads it).
- Fax boxes (tenant scope, `QPBX.Core.FaxBoxes`, table `fax_boxes`): a routing object and a
  destination kind (`fax_box`, `Destination`) like an IVR; `list_fax_boxes/1`,
  `get_fax_box!/2`, `create_fax_box/3`, `update_fax_box/4`, `delete_fax_box/3` (name, email
  recipients tidied and checked, `user_ids` who see its faxes besides admins, must be the
  tenant's; `retention_days`; sending: `retry_attempts` 1-10, `retry_minutes` 1-120; `allowed_senders`: who may send by email, addresses or whole domains, a public mail service's domain refused), `visible_fax_boxes/2` (all for an admin), `fax_box_number/2` (the caller ID of its faxes: a number pointed at the box, else one that reaches it through a fax or mixed extension), `fax_box_of/2` (jobs).
  Audit `fax_box.create/update/delete`; `ConfigChanged` kind `fax_boxes`; the snapshot carries
  them. The faxes themselves are `QPBX.Fax`'s. `get_tenant/1`: a tenant with its plan, or nil.
- Dial rules, who can call what (tenant scope, `QPBX.Core.DialRules`, tables `dial_rules` and
  `dial_groups`): patterns written the way people dial (`QPBX.Core.DialPattern`: digits, `X`,
  `N` 2-9, `Z` 1-9, `[2-4]`, a final `.`; separators ignored; a pattern starts with `+`, an
  international prefix (abroad: the home country excluded unless its code is written), the
  national prefix, or a local number when the rule has an area code), compiled with the
  tenant's number rule so `077XXXXXXXX` and `+4477XXXXXXXX` are one rule.
  `list_dial_rules/1`, `create_dial_rule/3` (`target_type` `tenant`, `group` or `extension`
  with `target_id`; `action` `allow` or `block`; optional `name`; `time_condition_id`: the rule
  holds only while that time condition of the tenant is open, which cannot be deleted while
  used (#88); `pins`, an allow rule's, at most 20, each `name` and `pin` (4 to 10 digits, not too
  easy, stored as an Argon2 hash, never shown; the list given replaces it, an entry kept by its
  `id` without a `pin`)), `update_dial_rule/4`,
  `delete_dial_rule/3`; permission groups `list_dial_groups/1`, `create_dial_group/3`,
  `update_dial_group/4` (`extension_ids` replace the list; an extension joining leaves its other
  group), `delete_dial_group/3` (with its rules); `dial_presets/1` ("mobiles only" when the
  platform's number classes have mobile prefixes at home) and `apply_dial_preset/6`
  (names given in the user's language); `dial_decision/4` (pure, on the snapshot's compiled
  rules at a time, now by default: a rule whose time condition is closed is passed over; an
  allowing rule comes with its PINs' names and hashes; the extension's own rules, then its group's, then everyone's; at the first level with
  a match the most exact pattern (`DialPattern.specificity/1`), a block over an equal allow; no
  match: blocked, an outside number goes out only when a rule allows it; presets include "allow
  all outside numbers", and companies made before that rule each got one, `+.` named "All
  outside numbers"). Audit `dial_rule.create/update/delete`, `dial_group.create/update/delete`;
  `ConfigChanged` kind `dial_rules`; the snapshot carries them compiled (`dial_rules`).
- Incoming call rules, who can call in (tenant scope, `QPBX.Core.InboundRules`, table
  `inbound_rules`): `list_inbound_rules/1`, `get_inbound_rule!/2`, `change_inbound_rule/3`,
  `create_inbound_rule/3`, `update_inbound_rule/4`, `delete_inbound_rule/3`. A rule is for the
  company (`did_id` nil) or one of its numbers (deleted with it), matches `number` (a
  `DialPattern`), `private` or `everyone` (one of each per place), and `allow`s, `block`s or
  `send`s to a destination (`Destination` fields, checked like a number's). `inbound_decision/3`
  (pure, on the snapshot's `inbound_rules`; caller `:private` or E.164): the most exact pattern
  across the number's and the company's rules (the number's on a tie, then a block), else the
  private rule for a private caller, else the everyone rule (the number's first); nil: allowed.
  Audit `inbound_rule.create/update/delete`; `ConfigChanged` kind `inbound_rules`.
- Call parking (tenant scope, `QPBX.Core.Parking`, `QPBX.Core.ParkingLot`, one row per tenant,
  defaults until saved: number 70, slots 71 to 78, 45 seconds): `parking/1`,
  `change_parking/2`, `save_parking/3` (the park number not a slot; none of its numbers an
  extension's or a ring group's), `parking_slots/1`. `Dialable` keeps extensions and ring groups
  off parking's numbers while parking is on. Audit `parking.update`; `ConfigChanged` kind
  `parking`; the snapshot carries it.
- Call settings (tenant scope, `QPBX.Core.CallSettings`, #71, one row per tenant, defaults until
  saved): the times and tries of a company's calls that no object of its own holds (voicemail,
  wake-up calls, click-to-call, paging and intercom, the recording before connecting, menus,
  conference PINs, queue waits, call-backs after an emergency call), its queue agents' `pause_reasons`
  (9 at most; a period keeps the reason it had), its limits on faxes by email and its outside-line
  prefix (#87: `outside_prefix`, one or two digits not starting with 0, none by default, refused
  while a number of the company starts with it; `outside_prefix_only`, outside numbers need it):
  `call_settings/1`,
  `change_call_settings/2`, `save_call_settings/3` (within `CallSettings.range/1`). Audit
  `call_settings.update`; `ConfigChanged` kind `call_settings`; the snapshot carries them.
- Feature codes (tenant scope, `QPBX.Core.FeatureCodes`, table `feature_codes` holding only a
  tenant's changes): `feature_codes/1` (name => code, defaults merged), `feature_code_defaults/0`,
  `feature_code_names/0`, `feature_code_suffix?/1` (takes digits after it),
  `save_feature_codes/3` (`{:ok, codes}` or `{:error, %{name => message}}`: `*` or `#` then digits
  or `*`, 2 to 6 characters, none the start of another; an empty one is the default). Audit
  `feature_codes.update`; `ConfigChanged` kind `feature_codes`; the snapshot carries them.
  `listen` (`*30`), `whisper` (`*31`) and `barge` (`*32`) take an extension after them (#51);
  `wakeup` (`*68`) a time or `0`, or nothing (#52).
- IVR menus (tenant scope, `QPBX.Core.Ivr`): `list_ivrs/1`, `get_ivr!/2`, `change_ivr/2`,
  `create_ivr/3` (up to the plan's `max_ivrs`), `update_ivr/4`, `delete_ivr/3`. A greeting
  (`prompt_id`, a tenant prompt, or `system_prompt`, a system prompt's path, not both; Core
  does not check either: Telephony plays only the tenant's own prompt and the offered system
  ones), `options` an embedded list of `key` (`0`-`9`, `*`, `#`, each once) and a destination
  (another IVR nests a menu; a list given replaces the saved one), `direct_dial`,
  `timeout_seconds` (1 to 30), `attempts` (1 to 5, times the menu plays), a wrong-key message
  (`invalid_prompt_id` or `invalid_system_prompt`, like the greeting), `connect_with` (`ring`
  or `music`), `timeout_*` and `invalid_*` destinations.
  Audit `ivr.create/update/delete`; `ConfigChanged` kind `ivrs`.
- Announcements (tenant scope, `QPBX.Core.Announcement`, #48): `list_announcements/1`,
  `get_announcement!/2`, `change_announcement/2`, `create_announcement/3`,
  `update_announcement/4`, `delete_announcement/3`. A `name` (unique in the tenant), a
  recording (`prompt_id`, required; not checked here, as an IVR's), `skippable` (any key ends
  it), and the `next_*` destination (none: the call ends). Audit
  `announcement.create/update/delete`; `ConfigChanged` kind `announcements`; the snapshot
  carries them (`announcements`).
- AI voice agents (tenant scope, `QPBX.Core.VoiceAgent`, table `voice_agents` under RLS, #68):
  `list_voice_agents/1`, `get_voice_agent!/2`, `change_voice_agent/2`, `create_voice_agent/3`,
  `update_voice_agent/4`, `delete_voice_agent/3`. A `name` (unique in the tenant), its SIP address
  (`sip_user`, `host`, `port`, none: the transport's usual one, `VoiceAgent.port/1`), `transport`
  (`tls`, which needs a host name, `tcp`, `udp`), `srtp` (required or off), an optional
  `username` and `password` (encrypted; an empty password keeps it, nil or no username removes
  it), `answer_seconds` and the `fallback_*` destination. Portal and API save through
  `QPBX.Telephony.create_voice_agent/3` and `update_voice_agent/4`, which check the host first.
  Audit `voice_agent.create/update/delete`; `ConfigChanged` kind `voice_agents`; in the snapshot.
- The company phonebook (tenant scope, `QPBX.Core.Contact`, table `contacts` under RLS, #50):
  `list_contacts/1`, `get_contact!/2`, `change_contact/2`, `create_contact/3`,
  `update_contact/4`, `delete_contact/3`. `name` (required), `company`, `numbers` (up to five,
  E.164, blanks and repeats dropped; the first is the main number), `speed_dial` (a short number,
  unique in the tenant and in the shared dialling space, `Dialable` kind `:contact`). Audit
  `contact.create/update/delete`; `ConfigChanged` kind `contacts`; the snapshot carries
  `contacts: %{names: %{e164 => name}, speed_dials: %{short => main e164}}`
  (`Contacts.of/1`; a number in two contacts names the older one).
- Locations, for emergency calls (tenant scope, `QPBX.Core.Location`, table `locations` under
  RLS, `QPBX.Core.Locations`, #58): `list_locations/1`, `get_location!/2`, `change_location/2`,
  `create_location/3`, `update_location/4`, `delete_location/3`. `name` (required, unique),
  `is_default` (one per tenant: a new default clears the old), the civic address of RFC 4119
  and 5139 (`country`, two letters, required; `region`, `county`, `city`, `district`, `street`,
  `house_number`, `house_suffix`, `floor`, `room`, `postcode`, `extra`), `latitude` and
  `longitude` (both or neither), `callback_number` (one of the tenant's DIDs), `networks`
  (addresses and prefixes, canonical). An extension's `location_id` (`update_extension/4`); a
  device's own, `set_device_location/4` (tenant admin) or `set_my_device_location/4` (a user, on
  their own extension's devices only); `device_registered/3` (Edge, from Kamailio's reports:
  the device login's registration address, nil once gone, sets its `network_location_id` to the
  location whose network holds it). `device_location/1`: `{location, source}`, the network's,
  else the device's own, else its extension's, else the default (`:network`, `:device`,
  `:extension`, `:default`; `{nil, nil}`). Audit `location.create/update/delete`,
  `device.location`, `device.network_location`; each change publishes `LocationChanged`.
  `login_location(tid, login)`: the same for a device by its SIP login (call control).
  `unlocated(scope)`: with no default location, the extensions without one, the devices
  without their own, their network's or their extension's, and the numbers no location calls
  back from (`%{extensions, devices, numbers}`; a default: all empty; #60).
  `number_locations(scope)` (platform: every assigned number; tenant: its own) and
  `number_location(scope, id)` (`{:ok, row}` or `{:error, :not_found}`): each number's carrier
  address (#62), `%{id, number, tenant_id, location, source}`, the location whose call-back
  number it is (`callback`), else the default (`default`), else none. A location's create,
  update or delete puts the numbers whose address moved in `LocationChanged.numbers`
  (`Core.NumberLocations.by_number/1` before and after).
  `Location.one_line/1`: the address on one line.
- Time conditions and holidays (tenant scope, `QPBX.Core.TimeCondition`, `QPBX.Core.Holiday`):
  `list_time_conditions/1`, `get_time_condition!/2`, `change_time_condition/2`,
  `create_time_condition/3`, `update_time_condition/4`, `set_time_condition_override/4`
  (`"closed"`, `"open"`, nil for the schedule), `toggle_time_condition/3` (by `code`: closed now
  on, or back to the schedule), `delete_time_condition/3`; `list_holidays/1`,
  `change_holiday/1`, `create_holiday/3` (`ends_on` defaults to `starts_on`),
  `delete_holiday/3`. `rules` an embedded list of `days` (1 Monday to 7 Sunday), `from`, `to`
  (HH:MM; `to` at or before `from` ends the next day); a list given replaces the saved one.
  `time_condition_open?/4` (condition, holidays, now in UTC, time zone) is pure: the override,
  then holidays (local dates, when `use_holidays`), then the rules in local time. Audit
  `time_condition.create/update/override/delete`, `holiday.create/delete`; `ConfigChanged`
  kind `time_conditions`.
- Outbound routes (tenant scope): `list_routes/1`, `get_route!/2`, `change_route/2`,
  `create_route/3`, `update_route/4`, `delete_route/3`; `trunk_ids` is the failover order.
- Number rules: `number_rule/1` (the one in force), `put_number_rule/3` and `reset_number_rule/2`
  (the platform's default, or a tenant's own, which cannot change its `country_code`: calls there
  are calls at home for its plan, and it decides its emergency routes; a tenant in another country
  than the platform's cannot reset either, `:other_country`), `put_tenant_number_rule/4` and
  `reset_tenant_number_rule/3` (the platform, for a tenant, its country included).
- Countries (`QPBX.Core.Countries`): `number_format_of/1` (a country's calling code, prefixes and
  special numbers, a starting point to save), `ring_tone/1` (of a number rule: the country chosen
  in `ring_tone`, else its calling code's, else ITU-T's recommended tone).
- Destination classes (`QPBX.Core.DestinationClasses`, platform): the kinds of numbers plans allow
  and cap, a list the platform edits (local, mobile, international and premium to begin with):
  `list_destination_classes/0` (cheap to costly), `get_destination_class!/1`,
  `change_destination_class/2`, `create_destination_class/3`, `update_destination_class/4` (the key
  is fixed; `home` or `abroad`, the class of numbers matching no prefix, moves from the other),
  `delete_destination_class/3` (refused while a prefix, route or plan uses it; its minute limits
  go). `risky` ones feed fraud protection, `in_new_plans` are in `new_plan/0`. `ConfigChanged` kinds
  `number_classes` and `plans`.
- Numbering: `number_rule/1` (tenant override, else the platform's; an empty one
  until the platform sets it, and `create_tenant/2` is refused until then; read outside a tenant
  scope, which cannot see the platform's row),
  `change_number_rule/2`, `put_number_rule/3`, `reset_number_rule/2`, `to_e164/2`; a rule's
  `special_numbers` (patterns: digits, `X` any digit, `*`, `#`; for example `1XX`) are sent to the carrier as dialled
  (`Numbers.special?/2`) as local calls, so they are the platform's alone: a tenant's own
  rule gets the platform's list for its country (`number_rule/1`: the platform rule's in the
  platform's own country, else `put_special_numbers/3`'s, else none) and saving ignores the field;
  platform `list_special_numbers/0`, `change_special_numbers/1`, `put_special_numbers/3` (by
  country code, in place of what it had), `delete_special_numbers/3`,
  `list_number_classes/0`, `change_number_class/1`, `create_number_class/3`,
  `delete_number_class/3` (a prefix's class is one of the platform's), `list_emergency_routes/0`,
  `change_emergency_route/1`, `create_emergency_route/3` (platform trunk only; a country code,
the platform number rule's when not given: one platform serves several countries),
  `delete_emergency_route/3`; `emergency_callers/0` (each company's country and first number,
  for FreeSWITCH's emergency fallback); `emergency_coverage/0` (`%{uncovered, routes}`: the
  countries companies are in with no enabled route, and the enabled routes with their trunk's
  name, whether it is switched on and its `emergency_location`; the countries where a company has
  a location, and per country the numbers without a carrier address; for the emergency
  warnings, #60; `clashes`: companies with an emergency number inside, made before its route);
  `emergency_numbers/1` (a tenant's country's enabled emergency numbers), `emergency_clashes/0`.
  The platform's number rule is readable inside a tenant's transaction (RLS lets every tenant
  read the row with no tenant; writing stays its own).
- Call control snapshots (internal, for `QPBX.Telephony` only): `telephony_tenant/1`,
  `telephony_platform/0`, `telephony_dids/0`, `extension_addresses/1` (`{id, number,
  sip_domain}`), `extension_at/2` (SIP domain and extension number to `%{tenant_id,
  extension_id, number}`, for `QPBX.Edge`'s registration reports).
- `QPBX.Core.Numbers` (pure): `to_e164/2`, `display/2`, `classify/3`, `select_route/2`,
  `carrier_number/2`.
- `QPBX.Core.IP`: IP addresses for every area: `parse/1` (strict), `address?/1`,
  `to_string/1`, `parse_cidr/1` (canonical prefix), `in_cidr?/2`, `in_range?/2`.
- `QPBX.Core.Formats`: the one email check (`email?/1`, `validate_email/3`) and the one short
  number check (2 to 6 digits, not starting with 0: `short_number?/1`,
  `validate_short_number/2`) for every area.
- Inside Core: `Owned` (`owned?/3`, `validate/5`) is the one check that an id a tenant typed
  is that tenant's row; `Changes.insert/update/save/delete` are the audited writes.
- `QPBX.Core.Reservations` (#9): the names no two organizations may share in any cell of a directory (slugs,
  domains, numbers, MACs, emails, key and token hashes; the list is `@sources`). `write/3` (with the actor, whose organization a refusal counts against) and `delete/2`
  go around every write of one: in a directory's cell a new name is reserved first, outside any
  transaction, and one given up is released after the commit; when the write answers with an error, the ones
  newly reserved for it are; elsewhere they only run the write. Refused, it is the changeset error of a name
  taken here, or "cannot be saved" when the directory does not answer or is at a limit (`refusal/1`:
  `:taken`, `:unavailable`, `:limited`; `:directory_unavailable` from single sign-on and SCIM). What the write
  would refuse is checked first, in the function given to `write/3` (`refers/2`: foreign keys): it runs in a
  directory's cell and on the directory only. On the directory itself `write/3` writes a reseller's or its admin's names only while no
  cell has them (`beside_cells/2`) and refuses every new company and number, which are made in a cell; `shared/1` tells which of some names they have. Those of copied ones are not the cell's. Also the behaviour the directory
  implements (`member?/0`, `directory?/0`, `managed?/0`, `beside_cells/2`, `reserve/3`, `release/2`), set by `config :qpbx, QPBX.Core.Reservations`.
  Never call a guarded function inside a transaction: the request would hold it open.
- `with_tenant/2`: run a function with row-level security scoped to one tenant; a function
  returning `{:error, _}` rolls the transaction back and gets its error back.
- Scopes: `scope_for/1` (`QPBX.Core.Scope`: `:platform` or `:tenant`); scoped reads
  `list_users/1` (tenant scope) or `list_users/2` (platform scope and a tenant), `my_tenant/1`,
  `list_my_sessions/1`.
- `effective_limits/1`: plan limits merged with the tenant's overrides; nil = unlimited. Plan
  limits include `max_concurrent_calls_per_extension` and the outbound minute caps per
  destination class and period (`minutes_<class>_per_<hour|day|month>`,
  `Plan.class_minutes_limit/2`), used by call admission, and `sip_trace_days` (how long SIP
  traces are kept; nil there means 7 days, not unlimited) and `fax_pages_per_month` (fax pages
  sent; nil unlimited) and `reach_calls_per_month` (`QPBX.Reach`). `max_users` and `max_api_keys` start at 1,000
  and 100 in a new plan: disabled users and expired keys count, a company over a lowered limit keeps what it has.
  How many of a kind a company has against its plan: `Core.PlanLimit`.
- An IVR option's `opt_out`: whoever presses it is not called again by Reach.
- `locales/0`: language codes offered by the installation (`config :qpbx, :locales`).
- `voice_languages/0`: language codes with voice prompts (`config :qpbx, :voice_languages`); a
  tenant's `voice_language` is one of them, or nil for its `locale`.
- `sip_base_domain/0`: tenant SIP domains are `<slug>.<base>` (`QPBX_SIP_BASE_DOMAIN` in prod).

**Events emitted:** `QPBX.Events.SessionsRevoked` (whenever sessions end),
`SipCredentialsChanged`, `TenantsChanged`, `ConfigChanged` (every telephony configuration
write, after its commit). **Events consumed:** none.

**Keys:** `QPBX.Core.KeyProvider` (`master_key/0`, `wrap/2`, `unwrap/2`, `from_env/1`): the
master key local, or wrapped by a key service (`KeyProvider.Aws`, `.Gcp`, `.Azure`, `.Transit`
for HashiCorp Vault or OpenBao) and unwrapped at start-up; the vault loads its key then. A
service's refusal stops the app with the reason. Direct PKCS#11 is left out: an HSM is reached
through Vault/OpenBao or a cloud's HSM-backed key service.

**TLS:** `QPBX.Core.TLS.client_opts/2` (a verified connection the app opens, post-quantum key
exchange first), `cacerts/1` (the system's authorities plus an optional PEM file), `groups/0`.

**A cell's app servers (cells step 6):** `Cluster` connects the nodes in `QPBX_APP_NODES`
(`qpbx@<inside address>`, Erlang distribution on ports 9100-9105 and epmd, `rel/env.sh.eex`;
over mutual TLS 1.3 with the cell's own certificate in `/etc/qpbx/dist`, made once with the
cell's secrets, its authority's key not kept) every 5 s, so PubSub spans the cell. `Leader` runs what must run once per cell (call control,
Kamailio's workers, webhooks, alert sources; the application passes them): every app server
starts it, the one that registers the `:global` name runs the children, the others monitor it
and register when it goes. `Leader.run/4` applies a function on the leader (here on a single
server or before an election), `cast/3` without waiting, `leader?/0`; `start_child/1` (through `run/4`)
starts a child that chose not to start before (`:ignore`). When two halves of a cut
cluster meet again, `:global` keeps one registration and kills the other process; its children
stop with it. The name can also go without a word (a leader that starts anew just as the link comes back
registers on the other side too, over the one there, before `:global` compares the halves), so each looks
every 2 s: one without the name ends its children and waits, and one that finds the name free takes it.

**Gotchas:**
- New tenant tables get `QPBX.Repo.RLS.enable/1` in their migration, and every tenant-facing
  function takes a `Scope` and runs through `Scope.run/2` (keep the explicit tenant filter too).
- The DB user must not be a superuser, or RLS is silently bypassed. In production the app's
  role has no schema rights and cannot change `audit_logs` rows; migrations run as `qpbx_owner`.
- `Scope.run/2` runs in a transaction for both scope kinds; `{:error, _}` from the function
  rolls back. Platform rows (`tenant_id` NULL: shared trunks, unassigned DIDs, the default
  number rule) are invisible inside a tenant scope, so reads of them happen outside it.
- Audit entries drop `password`, `hashed_password`, `totp_secret`, `recovery_codes`, `ha1` and `push_token`; add new secret fields to
  `@secret_fields` in `audit.ex`.
- Plan limit names are `QPBX.Core.Plan.limits/0`; overrides are validated against it. every non-platform table carries `tenant_id`; queries are tenant-scoped.

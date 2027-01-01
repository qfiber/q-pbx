# Notify (`QPBX.Notify`)

**Purpose:** account emails (setup link, new voicemail) and the notification service: alerts,
who hears of them and how (portal bell, email, shared recipients, alert webhooks),
preferences, the delivery log; mobile push.

**Account emails:** `deliver_setup_link(account, url, kind)` (`setup_link`, or `setup_link_moved` for someone whose sign-in in a cell it replaces; worker `SetupLinkEmail`; the job holds
the link encrypted with the master key, never as text) and
`deliver_voicemail(vm)` (worker `VoicemailEmail`; the job holds the storage key, never the
audio, decrypted while the email is built), `deliver_fax(fax)` (worker `FaxEmail`, one job per
recipient, the PDF attached the same way; template kind `fax_received`, placeholders `box`,
`sender`, `pages`, `at`), `deliver_fax_report(report)` (worker `FaxReportEmail`, to whoever sent
a fax; kind `fax_report`, placeholders `to`, `status` (sent / not sent, in the email's
language), `pages`, `attempts`, `reason` (how the call ended, in words), `at`),
`deliver_fax_refusal(refusal)` (worker `FaxRefusedEmail`, to a proven sender whose emailed document
was not faxed; one kind for each reason, `fax_refused_<reason>`, placeholders `to` and the `address`
or `file` it is about). Queue `notify`.

**Email texts** (`QPBX.Notify.EmailTemplates`, platform table `email_templates`): every email
(`email_kinds/0`: `setup_link`, `setup_link_moved`, `voicemail`, `fax_received`, `fax_report`, `fax_refused_*`, `alert_raised`, `alert_repeated`,
`alert_resolved`, `test`) is a subject and plain text with placeholders in braces
(`email_placeholders/1`; `email_required/1` must stay, e.g. the setup link's `{url}`). A
platform admin rewords one per language (`save_email_template/4`, audit
`email_template.update`; refused with unknown or missing placeholders, a subject on more than
one line, or a link with a one-time token, the setup link's `{url}` or an alert's `{acknowledge_url}`, not alone on its line;
a text saved before that rule is still sent, unless its link is inside another address: then the built-in text goes out,
`email_templates_not_used/0`) or puts it back (`reset_email_template/3`, `email_template.reset`). Unreworded ones
are the built-in text (`EmailTexts`), translated (`email_template/2` gives the one in use;
`list_email_templates/0` all). `render_email/4` fills it in; the HTML part is the branded
layout (in a cell of a directory the texts are the directory's: both changes answer `{:error, :directory}`;
`shared_settings/0`, `apply_shared_settings/1` and `own_shared_settings/0` copy them; `QPBX.Notify.EmailLayout`: tables and inline styles; the logo, a PNG sent inside the
email as `cid:qpbx-logo` by `Mail.body/2`; a heading, the subject or an alert's title under its
severity; a colour strip for alerts; the first link alone on a line, or after a short
"Label:", as a button; a footer with why the person gets it and the portal's address; the
language's direction). Emails carry no credit.

**Alerts** (`QPBX.Notify.Alerts`; tables `alerts`, `alert_rules`, `notification_preferences`,
`alert_channels`, `notifications`, all but `alert_rules` under row-level security):
- Alert words (`QPBX.Notify.AlertText`): sources give the title and message as untranslated
  sentences with values (`AlertText.put/3`, domain `alerts` in `priv/gettext_notify`); the
  English text stays in `title` and `message` (webhooks, the API), the sentences in
  `data.i18n`; `alert_text/2` gives `{title, message}` in a language (emails, pushes and the
  portal use it), values isolated; an alert without sentences keeps its words. A phone-offline
  alert for a tenant deleted meanwhile is skipped.
- `raise_alert` answers `{:ok, nil}` and raises nothing for a company that moved to another cell (#10).
- `raise_alert(%{kind, key, title, message, tenant_id?, user_id?, data?, category?,
  severity?})`: kinds in `QPBX.Notify.Catalogue` (category, severity, audience). An open
  alert with the same key (per tenant, or platform) is the same alert: the repeat is counted
  (`count`), and recipients hear of repeats at most every 15 minutes ("37 more since 14:02"),
  and not at all once it is acknowledged, or for a condition (`Catalogue.condition?/1`: trunk
  down, service down, phone offline, disk, certificate, backups, job backlog, a failed upgrade,
  a release available), which is the same state seen again (after a restart, say), not news.
  Upgrades (`qpbx upgrade`, through `QPBX.Release`): `upgrade_failed` (critical, key
  `upgrade_failed`) when an upgrade was rolled back, `release_available` (info, key
  `release_available:<version>`) from automatic updates set to notify or security; an upgrade
  that passes resolves both. Operating system updates (`ServerUpdatesWaiting`, #72):
  `os_security_update` (security) and `os_updates` (operations: a restart, or the weekly notice),
  both warnings to the platform's admins and recorded resolved: the platform's pages show the state.
  `resolve_alert_key(tenant_id, key)`: the problem went away.
- `brute_force` and `sip_attack` end by themselves (`Alerts.Blocked`, every 5 minutes), acknowledged or not, with "back to normal" as others: a
  sign-in address when its block ends (`data.until`), the rest a day after the last repeat, since a ban by Kamailio comes again at once when the phone
  goes on.
- Severity follows the last `raise_alert`. Worse than before: told again as `raised` at once, to those who get that severity, and open
  again if it was acknowledged before. Not within `alert_repeat_minutes` of the last time it was told as severe, unless it was
  acknowledged as less meanwhile; and not once it was acknowledged as severe. Better: only shown. Resolving and
  acknowledging reach those told at its worst (`Alerts.Told`, column `told_at`), an Alertmanager webhook with the severity told last.
- States: open, acknowledged, resolved. Acknowledging tells webhooks only; resolving tells
  everyone told of the alert ("back to normal").
- People: the kind's audience (`:platform_admins`, `:tenant_admins` of its tenant and of its
  reseller, `:user`; a reseller's admins by default in the portal only, email where they ticked it,
  from the reseller's sender and naming the company; none while it is suspended); each person's channels per category (`portal`, `email`; default both). A person's
  email carries warning and critical alerts, and usage reports (thresholds, the monthly summary)
  at any severity; other info stays in the portal. Categories platform
  admins made mandatory always reach the defaults. Quiet hours (local hours in the person's
  time zone: their setting, else the tenant's, else UTC) hold back email except for critical
  alerts. At most 20 emails an hour to one address, of which only those as severe or worse count, and 60 critical ones (`alert_emails_per_hour` if that is more). Each company's
  alerts count by themselves, and so do the platform's own; all companies' together may be ten times as many. Emails to the platform's people and channels
  count apart from those to the recipients of companies and resellers. Held-back emails are logged `skipped`
  (`quiet_hours`, `rate_cap`). The portal entry is always made. Who is told and how lives in
  `QPBX.Notify.Alerts.Delivery`.
- Cells of a directory (`QPBX.Notify.CellAlerts`, #9):
  - **In a cell** `alerts_for_directory/0` gives the heartbeat its open alerts of no company whose audience has platform admins, not
    tests, the notices of the last day and those over within the last 3 minutes: one of a key, 20 at most, by severity and then the open ones first. The cell sends each
    language's text itself; the directory translates only the words around it. `open_for_directory/0`: the ids of all that are open
    (2,000 at most).
  - **On the directory** `follow_cells/1` raises them as `cell_alert` or `cell_notice`, titled "Cell a: ..." and beginning "Cell a says: ...",
    with the cell's category and severity, keyed `cell:<cell id>:<key>`, and resolves those whose id the cell lists no more. What is open
    there and not here is counted in one `cell_more` alert, as severe as the worst of them can be (critical when an alert of the list could not be
    read). At most 200 of a cell are open here, of which only those as severe or worse count. When it lists 2,000 ids, one it did not name for a day is over. A cell not heard of is
    `cell_silent` (health, critical, a condition), over only when the cell was heard since or is removed.
  - **How often:** one that comes back is open here at once, and told again `alert_repeat_minutes` after the last time, a critical one after 5
    minutes; what came and went meanwhile nobody hears of. In an hour 20 of a cell are told, and as many emails about it as to any address; only alerts as
    severe or worse count, each as the worst it was ever told as. Critical ones: 60, and 60 emails (more if the platform's limit is). Repeats counted in the cell (not once acknowledged there) are told by the usual rule.
  - **Acknowledged and resolved in the cell only:** here `{:error, :in_its_cell}` (`cell_alert?/1`), and the email's button leads to its own page there
    (`/platform/alerts/:id`), which, as its rows do, opens the same alert in the cell, for `cell_more` the cell's list. `alert_history/4` leaves them out: the cell gives
    them itself. An alert's words in every language, as a cell gives them here and for the directory's pages: `alert_texts/1`.
  - **In the cell** email of what `alerts_for_directory/0` has skips the accounts copied from the directory while it tells them
    (`Core.directory_tells_alerts?/0`); the rest the cell tells them itself, and "back to normal" to those it wrote to. `tell_held_alerts/1`: what was left to a
    directory that is out of reach, worst first; one over the limit of emails is tried again with the next failed heartbeat while it is open. The portal's list there keeps them all.
  - Those over for 90 days are deleted nightly (`CellAlerts.Prune`). Other alerts are kept.
- Shared recipients and alert webhooks (`alert_channels`, of a tenant or the platform): by
  category and minimum severity. Webhooks go through `QPBX.Integrations.request/3` (HTTPS
  only, public addresses), signed like event webhooks (`x-qpbx-signature`), retried 30 s
  doubling to 6 h apart for `webhook_retry_hours` (24), then dead; formats `generic` (`alert.raised |
  acknowledged | resolved`, the alert) and `alertmanager` (Alertmanager's webhook body; no
  acknowledgements).
- Email (`AlertEmail`): the recipient's language, an acknowledge link
  `/alerts/ack/<notification id>.<token>` (the token only in the email, its SHA-256 stored),
  "back to normal" when resolved. A permanent SMTP refusal is a hard bounce: `bounced`, not
  retried. Other failures are retried (10 attempts), then `dead`. Each attempt keeps the error
  in plain words (`AlertEmail.readable/1`) and the raw reason as `detail`.
- Every notification (one recipient, one channel, one event) is a row: status pending, sent,
  failed, dead, bounced, skipped; attempts logged.

**Push** (`QPBX.Notify.Push`, a behaviour; the provider and the gateway's address are platform
settings): `gateway` (`Push.Gateway`, the Meow relay's protocol) or `none`. As with the FreePBX
Meow Push module, each tenant is its own PBX to the relay: its own token
(`QPBX.Core.PushSettings`, made in the Meow licence portal for its SIP domain), sent only to the
gateway host it was saved for. Public: `push_enabled?/0`, `push_ready?/1` (a tenant can wake
phones), `push_wake/1` (`%{tenant_id, extension, call_token, caller_number, caller_name}` →
`{:ok, %{sent, failed, removed}}`), `push_cancel/1` (`%{tenant_id, extension, call_token,
reason}`, reasons `answered_elsewhere`, `caller_gone`, `timeout`), `push_test/1` (a tenant's
token: `:ok` or `{:error, plain words | :off | :no_token}`). Errors `:off`, `:no_token`,
`:paused` (`Push.Breaker`: 5 failures in a row pause requests for 30 s), `{:status, code}`, the
HTTP client's. UnifiedPush (#28, `Push.WebPush`): wake-ups and cancels also go straight to the
extension's devices with an address (`Core.device_push_targets/2`; numbers joined by ", " for a
ring group), with or without a provider: the relay's own message (`v`, `type`, `callToken`,
`callerNumber`, `callerName` or `reason`, `sipDomain`, `extension` = the device's SIP login,
`sentAt`), encrypted for the phone (RFC 8291 `aes128gcm`, no VAPID) and posted through
`Integrations.request/3` (HTTPS, public addresses, 3 s) with `Urgency: high`, `TTL: 30`. A 404
or 410 drops the device's address (`Core.device_push_gone/2`). The format for app developers is in `docs/PUSH.md`. `push_ready?/1` is true with
either way; `push_wake/1` adds both ways' counts and returns the relay's error only when no phone
was reached directly. `Push.Fields` holds the message fields' rules for both senders.
Notification pushes are a person's third channel (`push`, in
`Catalogue.default_channels/0`): only users with an extension of a tenant with a token, only
when an alert is raised, only personal notices (missed call, voicemail) and warning or critical
alerts (`Catalogue.person_push?/2`), only when `push_notifications` is on; a `push` notification
row (address `<extension>@<domain>`) and the `PushNotification` job (queue `notify`, 3
attempts; `skipped` when push was switched off, has no token or is paused).

**Push gateway protocol** (what `Push.Gateway` sends; the gateway is a separate service):
`POST <url>`, `Authorization: Bearer <tenant's token>`, JSON, 3 s at most, no redirects. Wake
`{extension, callToken, callerNumber, callerName?}`; cancel `{extension, callToken, cancel}`
(as the FreePBX module sends them); notification `{extension, notification: {id, kind, title,
body}}` (title at most 120, body 500 characters; not in the relay yet). The answer: 202 `{sent,
failed, removed}`. The check posts `{}`: 400 means the token was accepted. Values are filtered
to the gateway's character sets (`Push.Gateway` moduledoc).

**Brands:** every email carries its company's brand (`QPBX.Core.brand/1`): the logo, the `{product}`
placeholder (every kind has it), the support contacts in the footer; links go to its own domain, else its
reseller's, once the certificate is issued (`QPBX.Core.portal_url/1`), else the platform's address. `send_test_email/3` takes a company's id or a
reseller. `delete_reseller/2` removes its logo files too. Logos of resellers and companies:
`put_brand_logo/4` (a PNG or WebP upload checked by
`QPBX.Core.check_logo/1`, stored in the `brand` area, set on the reseller, the old file removed;
`nil` back to the platform's) and `brand_logo/2` (`{:ok, type, bytes}` or `:error`), served at
`/brand/:id/:theme`. For `QPBX.Directory`, a reseller copied from one: `copy_brand_logo/3`,
`remove_copied_reseller/1`, and `delete_logos/1` of files nobody has any more.

**Sending email:** every email goes through `QPBX.Notify.Mail` (`deliver/1`, `sender/0`): the
SMTP server and sender saved on the platform settings page, else the installation's, read at
each send, over TLS with the server's certificate checked against the system's authorities by
name and the key exchange post-quantum first (`QPBX.Core.TLS.client_opts/1`; the installation's
mailer the same, `config/runtime.exs`).
Values in an email (`EmailTemplates.render/4`) are isolated (FSI/PDI) in right-to-left
languages or when they hold right-to-left text; a link stays bare (it may become the button);
`{at}` is shown the company's way (`Core.DateStyle`, by `tenant_id`) in the `timezone` value (the tenant's: `deliver_voicemail/1`,
`deliver_fax/1` and `deliver_fax_report/1` take a `tenant_id`, `timezone/1`), named
("2026-12-03 10:53 IST"); the heading and paragraphs are `dir="auto"`, or `rtl` in an Arabic email when they have Arabic in them.
`send_test_email/3` sends one now (a tenant's own server with its `tenant_id`) and returns `:ok` or
`{:error, plain words}`. A tenant's own email server (#17): every email job carries its
`tenant_id` (setup links a tenant user's); `Mail.deliver/2` and `Mail.sender/1` use the tenant's
server and sender (`{tenant name, mail_from}`) when `QPBX.Core.tenant_mail/1` gives one, else
its reseller's (`QPBX.Core.reseller_mail/1`, `{product name, mail_from}`), else the platform's
server with the reseller's product name on the platform's address,
resolving its host with `Integrations.resolve_public/1` and connecting to that address (the name
kept for SNI and the certificate check), else the platform's;
a private address reads "The mail server's address is inside a private network".
`installation_email/0` gives the installation's values (the page's hints).

**Scoped API** (`QPBX.Notify.Inbox`): `list_alerts/3` (filters state, category, severity; a
tenant its own, the platform all), `alert_history/4` (the open ones first and by place, for the pages over several cells; a reseller
those its companies' admins are told of), `get_alert/2`, `acknowledge_alert/3`, `resolve_alert/3`,
`acknowledge_by_token/1`, `send_test_notification/3`, `list_notifications/2`,
`unread_count/1`, `mark_read/2` (an id or `:all`), `my_preference/1`, `save_my_preference/2`,
`list_alert_channels/1`, `change_alert_channel/2`, `create_alert_channel/3` (`{:ok, channel,
secret}`; email: nil), `update_alert_channel/4`, `delete_alert_channel/3`,
`list_alert_deliveries/2` and `resend_notification/3` (a company's and a reseller's: only what went to their own accounts and
recipients; an email to an address that had its emails of the hour: `{:error, :too_many_emails}`, 429 in the API), `mandatory_categories/0`,
`set_mandatory_categories/3` (platform). Changes are audited.

**Alert sources** (`QPBX.Notify.Sources`, started by the application; off in tests):
`actions/1` maps each bus event to alerts to raise or resolve (pure, one test per source; the
rules by subject in `Sources.Security`, `Sources.Health`, `Sources.Usage`, `Sources.Personal`):
`EdgeBanned` (failed SIP logins against a tenant's domain: its `brute_force`; floods,
scanners, rate bans: one platform `sip_attack` alert, repeats grouped; information, since a
ban that worked needs no one), `EdgeAlert` (an office IP spared: `office_ip_limit`, a warning,
the phones there need a look), `FraudAlert` (`fraud_block` or `unusual_activity`), `LoginAlert` (`login_new_ip`,
`failed_2fa` to the person, platform admins included; failures on an account and blocked
addresses: `brute_force`), `FaxMailForged` (`fax_mail_forged`, one alert per claimed sender),
`HealthChanged` (FreeSWITCH, Kamailio, PostgreSQL: `service_down`;
disk, certificate, backups, job backlog; `emergency`: `emergency_gap`, category `emergency`,
critical, a condition, for platform admins, #60; ok again resolves), `TrunkStatusChanged`
(`trunk_down`, resolved when up), `UsageThresholdReached` (severity info, warning from 90%,
critical at 100% with "emergency numbers still work"), `LimitReached`, `UsageSummary`,
`RecordingStorageChecked` (`recording_storage`, warning, from the platform's `recording_storage_percent`, and
`recording_storage_full`, critical, over the plan: conditions for the company's and the platform's admins, #98),
`WebhookDeadLettered`, `WakeupEvent` (`failed`: `wakeup_failed` for the company's admins,
operations, warning, keyed by the extension; that extension's next `confirmed` resolves it, #52),
`AgentChangeEvent` (`proposed`: `agent_change` for the company's admins, operations, warning,
keyed by the change; its decision resolves it, #66), `CallEvent` missed and `VoicemailReceived` (to the user of the
extension), `CallEvent` emergency (`emergency_call`, category `emergency`, critical, for the
company's admins and its shared recipients and alert webhooks of that category; a notice, one
per call, keyed by the call; names the caller, the number dialled, the time in the company's
zone, the location and the call-back number, #59), `ExtensionRegistration` (a device unregistered for `phone_offline_minutes`, default 15,
raises `device_offline`; registered again resolves; and `Sources.Network`: a phone registering
from a new public address while others of its tenant last seen at the old one have not raises
`address_changed` naming them, operations, warning, for its admins; resolved when the last of
them registers again; both are phone alerts, `Catalogue.phone?/1`, which a person may switch off,
`phone_alerts` in their preference, unless the category is mandatory), `CallQuality` (3 poor legs of a tenant's
calls within 15 minutes raise `poor_call_quality` for its admins, health, warning; later ones are
its repeats). Crash loops: `QPBX.Notify.CrashWatch`, a
logger handler, counts crash reports per kind of process; 3 within 5 minutes (these counts and times are the platform's limits) raise
`crash_loop` (not database connections: a PostgreSQL restart drops them all at once, and a
database that stays down is the health alert). A health alert open from before an app restart
is resolved by the health checker's first good result after it. Notices (`Catalogue.notice?/1`: logins, usage, missed calls, voicemail) are
recorded resolved. Audience `:account`: the person in the alert's data (users or platform
admins).

**Gotchas (push):** the relay does not take the `notification` request yet: keep
`push_notifications` off until it and the app do. Call control does the wake-up itself
(`QPBX.Telephony.PushWake`).

**Events emitted:** `AlertChanged` (raised, repeated, acknowledged, resolved),
`NotificationsChanged` (a person's portal list changed: the bell). **Consumed** (the sources):
`EdgeBanned`, `EdgeAlert`, `FaxMailForged`, `FraudAlert`, `LoginAlert`, `HealthChanged`,
`ServerUpdatesWaiting`, `TrunkStatusChanged`, `WebhookDeadLettered`, `WakeupEvent`,
`AgentChangeEvent`, `UsageThresholdReached`, `UsageSummary`, `LimitReached`, `CallEvent`,
`VoicemailReceived`, `ExtensionRegistration`, `CallQuality`.

**Gotchas:** texts use their own Gettext backend `QPBX.Notify.Gettext`
(`priv/gettext_notify`). The mailer is `QPBX.Notify.Mailer`; no other area sends email
directly. Links use `config :qpbx, :portal_url`.

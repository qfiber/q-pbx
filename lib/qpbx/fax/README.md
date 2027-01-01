# Fax (`QPBX.Fax`)

**Purpose:** the faxes fax boxes receive and send: the receive job, the sending side (checks,
the document, retries, the report), document conversion, the fax inbox, retention and the
plan's fax storage and pages. The fax box itself is a
routing object in Core (`QPBX.Core.FaxBox`, a destination like an IVR); this area keeps what
arrives.

**Public API:**
- `tenant_file_keys/1`: every stored file of a tenant's faxes (documents and originals), for
  `QPBX.Telephony.delete_tenant/2`.
- `received/1` (call control, `QPBX.Telephony.Call.FaxCall`, when `rxfax` ends or the caller
  hangs up): tenant_id, box_id, path (the TIFF in the private temporary folder, or nil),
  caller, number, call_id, duration and FreeSWITCH's `fax_*` variables. Queues `ReceiveJob`
  (Oban queue `fax`) with a record id chosen up front, so a retry never logs a fax twice.
- `list(scope, viewer, filters, opts)`: newest first; `viewer` `:tenant` (an API key) or a
  user: admins see every box, users the boxes naming them (`QPBX.Core.visible_fax_boxes/2`).
  Filters `box`, `status` (received, sent, queued, failed).
- Sending (`QPBX.Fax.Sending`; call control places the call, `QPBX.Telephony.send_fax/1`):
  `submit(scope, attrs, actor, opts)`: `"to"` (to E.164 by the tenant's rules), `"fax_box_id"`
  (`QPBX.Core.fax_box_number/2` is the caller ID; an actor that is a tenant user may use only the boxes
  `QPBX.Core.visible_fax_boxes/2` gives them, else `:fax_box`), `"document"` (PDF, TIFF, JPEG or PNG by its first bytes,
  up to the platform's `fax_upload_mb`, 20 MB) or `"documents"` (up to 20 JPEG or PNG images, the same in all; a mix with a PDF or
  TIFF is refused), `"filename"`; images are made one PDF at once (a page each,
  `Converter.images_to_pdf/1`), which is what is stored; opts `sent_by`, `report_email`. Stores the original encrypted, logs the fax
  `direction: "out"`, `status: "queued"`, audits `fax.send`. Errors `:fax_box`, `:number`,
  `:document_type`, `:too_large`, `:no_fax` (the plan). `count_of/2` and `waiting/1` serve a company's move (`Telephony.AtWork`). `prepare(fax_id)` before each try (`{:error, :moving}` while its company is paused to move):
  the fax TIFF in the temporary folder with its pages, or `{:error, :page_limit}` (the plan's
  `fax_pages_per_month`, counting sent faxes this calendar month, UTC). `outcome(fax_id,
  result)` after each try: `:sent`, or `:busy`/`:no_answer`/`:failed` tried again while the
  box's `retry_attempts` last (`{:retry, seconds}`, `retry_minutes` apart), or `:refused`
  (final); at the end the report to `report_email` (`QPBX.Notify.deliver_fax_report/1`) and
  `FaxSent`. `document_kind/1` (`:pdf`, `:tiff`, `:image`).
- Sending by email (`QPBX.Fax.ByMail`, the rules; `QPBX.Fax.MailDoor`, the SMTP session Postfix
  passes on, on 127.0.0.1:`mail_port`; started by the application with call control's
  `send_fax/1` as `queue`): `mail_domain(tenant)` is the domain faxes are mailed to
  (`<number>@fax.<SIP domain>`), or nil when this server takes no mail. A company that moves to another cell, or is gone there, is answered 450, so that the sender tries again. Taken: a message whose
  sender is proven (`QPBX.Fax.MailCheck`: SPF or DKIM for From's domain; with DKIM alone, only for
  the addresses its signed To and Cc name, within five days of its Date) and is on a fax box's
  `allowed_senders` (the box naming the exact address wins, then the first by name that has the
  domain). What that proves is the domain, not
  the person. So where only the exact address is allowed (not its domain), SPF counts only when
  the envelope sender is that same address, which providers check against who signed in far more
  often than From; otherwise a signature must prove it. A provider that lets its customers write
  any From and any envelope still cannot be told apart. With one PDF or TIFF, or up to 20 images; at most 20 recipients, `message_mb` (10 MB; the sending server is told when it is more), and
  the company's faxes an hour per sender and per box (its call settings, 30 and 100 until
  changed; a message with more recipients than that is refused for good). Then `submit/4`, the report to the sender. The same message
  again (its sender and Message-ID, `message_key`) is not a second fax, also once the fax is gone: its
  hash stays 11 days (`QPBX.Fax.MailSeen`, table `fax_mail_seen`), longer than a signature is taken. A message that becomes no fax:
  a proven sender is told why by email (`QPBX.Notify.deliver_fax_refusal/1`; the server that brought
  it hears 250), anyone else is refused with an SMTP reply, 5xx for good, 4xx to try again later. One
  address without a number stops the whole message.
- Abuse (`QPBX.Fax.MailGuard`, table `fax_mail_log`, two days): `mail_settings/0`,
  `change_mail_settings/2`, `update_mail_settings/2` (the platform's, one row `fax_mail_settings`,
  audit `fax_mail_settings.update`): replies to one sender in a day, refused messages in an hour
  before `QPBX.Firewall.block/5` for scope `mail`, and for how long. An address that brought a fax
  in the last day is never blocked.
- `list/4` filters: `box`, `status`, `after` and `before` (`DateTime`s; the combined calls and
  faxes export uses them).
- `get/3`, `document/3` (the PDF, decrypted), `delete/3` (audited `fax.delete`).
- `enforce_quota/1` (the plan's `fax_storage_gb`: oldest documents go, records stay),
  `prune/0` (daily, `Prune`: each box's `retention_days`).

**Receive job:** `Converter.tiff_to_pdf/1` (behaviour; production `Converter.Tiff2Pdf`:
`tiff2pdf` from libtiff-tools under `timeout 120` and `prlimit` (`--as=512M`, `--fsize=200M`,
`--nproc=1`: no child processes), its own OS process, and on a server in the AppArmor sandbox
`qpbx-convert` stacked on the app's profile (no network; of the app's files only the fax files
in `/run/qpbx-media`; `TMPDIR` set there); tests a fake; `to_fax_tiff/2` for sending:
ghostscript `-dSAFER` to TIFF G3 204x196 A4 under 1 GB, at most 100 pages (more:
`{:error, :too_many_pages}`), a TIFF made a PDF first, pages counted with `tiffinfo`; `images_to_pdf/1`: Pillow
(`python3 -I priv/fax/images_to_pdf.py`, package `python3-pil`) under the same limits: each
image upright by its EXIF orientation, a landscape one turned to portrait, transparency on
white, grey (Ghostscript dithers it at fax resolution), at most 50 megapixels) → `QPBX.Storage.put("faxes", pdf)` → `Record` (table `faxes`: status
`received` or `failed`, remote number and station id, local number, pages, duration, result
code and text, ECM) → `QPBX.Notify.deliver_fax/1` to the box's recipients (received ones only)
→ `FaxReceived` event (webhook `fax.received`). A call that brought no page is logged as
failed with FreeSWITCH's reason. A converter error fails the job (Oban retries; nothing is
logged half-way).

**Mail check:** `priv/fax/mail_check.py` (Debian's `python3-dkim`, `python3-spf`,
`python3-publicsuffix2`), run like the converters (`QPBX.Fax.Limited`, which passes none of the
app's environment: a program parsing a stranger's mail never sees the master key, the database
password or the Erlang cookie). Its answer may name only files in its own folder. A message it cannot read (nested too deep, over 500 parts) is
refused; one that runs it out of time or kills it is answered 451 and counts against the address that
brought it, the server's own failures and DNS do not. The package puts a copy at
`/usr/lib/qpbx/fax-mail-check`, the path that enters its AppArmor sandbox (`qpbx-mailcheck`: DNS,
and of the app's files only that message). Its tests run in CI and by hand
(`scripts/test/mail_check_test.py`); Elixir's tests use a fake (`config :qpbx, QPBX.Fax,
mail_check: ...`).

**Events emitted:** `QPBX.Events.FaxReceived`, `QPBX.Events.FaxSent` (`faxes`, version 1),
`QPBX.Events.FaxMailForged` (an allowed sender's name on mail nothing proved theirs).
**Consumed:** none.

**Gotchas:** a mailed message and its attachments live in a folder of their own in the temporary
folder for the second the check takes; AppArmor does not let the app list the folder around it
(`Path.wildcard/1` there finds nothing and says nothing). Microsoft's DKIM signatures leave out To, so
its customers pass by SPF: mail forwarded through another server on the way is refused. the TIFF lives in the temporary folder FreeSWITCH writes (`/run/qpbx-media`) until
the job converts it. A fax box's users must be the tenant's (checked in Core). The plan's `fax`
feature gates calls (routing refuses with `FACILITY_NOT_SUBSCRIBED`) and sending; received pages
are not counted against `fax_pages_per_month`. A sent fax's `received_at` is when it was queued
(the column is the fax's time either way). JPEG and PNG are not accepted yet.

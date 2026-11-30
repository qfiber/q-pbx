# Fax (`QPBX.Fax`)

**Purpose:** the faxes fax boxes receive (sending comes in 4-13): the receive job, document
conversion, the fax inbox, retention and the plan's fax storage. The fax box itself is a
routing object in Core (`QPBX.Core.FaxBox`, a destination like an IVR); this area keeps what
arrives.

**Public API:**
- `received/1` (call control, `QPBX.Telephony.Call.FaxCall`, when `rxfax` ends or the caller
  hangs up): tenant_id, box_id, path (the TIFF in the private temporary folder, or nil),
  caller, number, call_id, duration and FreeSWITCH's `fax_*` variables. Queues `ReceiveJob`
  (Oban queue `fax`) with a record id chosen up front, so a retry never logs a fax twice.
- `list(scope, viewer, filters, opts)`: newest first; `viewer` `:tenant` (an API key) or a
  user: admins see every box, users the boxes naming them (`QPBX.Core.visible_fax_boxes/2`).
  Filters `box`, `status`.
- `get/3`, `document/3` (the PDF, decrypted), `delete/3` (audited `fax.delete`).
- `enforce_quota/1` (the plan's `fax_storage_gb`: oldest documents go, records stay),
  `prune/0` (daily, `Prune`: each box's `retention_days`).

**Receive job:** `Converter.tiff_to_pdf/1` (behaviour; production `Converter.Tiff2Pdf`:
`tiff2pdf` from libtiff-tools under `timeout 120` and `prlimit --as=512M`, its own OS process;
tests a fake) → `QPBX.Storage.put("faxes", pdf)` → `Record` (table `faxes`: status
`received` or `failed`, remote number and station id, local number, pages, duration, result
code and text, ECM) → `QPBX.Notify.deliver_fax/1` to the box's recipients (received ones only)
→ `FaxReceived` event (webhook `fax.received`). A call that brought no page is logged as
failed with FreeSWITCH's reason. A converter error fails the job (Oban retries; nothing is
logged half-way).

**Events emitted:** `QPBX.Events.FaxReceived` (`faxes`, version 1). **Consumed:** none.

**Gotchas:** the TIFF lives in the temporary folder FreeSWITCH writes (`/run/qpbx-media`) until
the job converts it. A fax box's users must be the tenant's (checked in Core). The plan's `fax`
feature gates calls (routing refuses with `FACILITY_NOT_SUBSCRIBED`), not the pages.

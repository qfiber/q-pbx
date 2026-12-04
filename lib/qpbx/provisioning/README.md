# Provisioning (`QPBX.Provisioning`)

**Purpose:** phones fetch their configuration over HTTPS, built from the database on each
request (no files on disk). Grandstream first (spec, phase 5); other brands as templates later.

**How a phone gets its config:** the phone asks `https://<portal>/prov/cfg<mac>.xml` (the portal's
own name and certificate; `QPBX.Web.ProvisioningController`). Only a MAC registered on a device
gets one. A device that gets a MAC (`QPBX.Core.Provisioned`) keeps its SIP password encrypted
(its config must carry it), gets its own fetch password (`prov_secret`, encrypted) and a 7-day
window in which it may fetch without it: a factory-reset phone knows no password yet. The config
sets that password on the phone; its first fetch with it (HTTP Basic over HTTPS) closes the
window, and from then on a fetch without it gets 401 with a challenge. A password reset of the
device keeps the fetch password and the window (the next config carries the new SIP password).

**Public API:**
- `fetch(%{mac, password, ip, user_agent, base_url})`: `{:ok, xml}`, `{:error, :not_found}` (no
  such MAC, or a device whose SIP password was never kept: its MAC was set before provisioning
  existed) or `{:error, :unauthorized}`.
- `fetches(scope, device_id, limit \\ 20)`: a device's latest fetches, its organization only.

**Fetch log (`provisioning_logs`, row-level security; tenant NULL for an unknown MAC):** every
fetch with its result: `ok`, `first_fetch`, `password_needed`, `wrong_password`, `unknown_mac`,
`no_password`. The web layer refuses more than 30 fetches a minute from one address or 6 for one
MAC (429) before this, and does not log those (a flood would fill the table).

**Templates:** `Grandstream` writes the P-value XML (`<gs_provision>`, `cfg<mac>.xml`), which
the phone applies without a reboot. shortcut: only the config server path (P237) so far; the
account, NAT, time and key settings come with task 5-2.

**Events:** none yet.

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
- `fetches(scope, device_id, limit \\ 20)`: a device's latest fetches, its organization only;
  `last_fetches(scope, device_ids)`: the latest of each (the extension page's status column).
- `provision_now(scope, device_id)`: tells a provisioned, registered phone to fetch its settings
  now (`QPBX.Edge.check_sync/2`); `:ok` or `{:error, :no_mac | :not_registered | :not_found |
  {:refused, codes}}`. The portal's "Provision now" and `POST /v1/devices/{id}/provision` (202;
  422 without a MAC, 409 not registered or refused).

**Fetch log (`provisioning_logs`, row-level security; tenant NULL for an unknown MAC):** every
fetch with its result: `ok`, `first_fetch`, `password_needed`, `wrong_password`, `unknown_mac`,
`no_password`. The web layer refuses more than 30 fetches a minute from one address or 6 for one
MAC (429) before this, and does not log those (a flood would fill the table).

**Templates:** `Grandstream` writes the P-value XML (`<gs_provision>`, `cfg<mac>.xml`), which
the phone applies without a reboot: account 1 is the device's extension (its login and kept
password) on the organization's SIP domain over TLS 5061 with SRTP offered, NAT keep-alive every
20 s, registration every 5 minutes (a TLS phone does not notice Kamailio restarting), the
organization's voicemail code and MWI, and the config server with the phone's own
password. P-values checked against a GRP2612G's exported configuration (firmware 1.0.9.78);
the module lists them. The organization's time zone as a POSIX rule (P64, `PosixTz` from the
system tzdata, written the way the phone writes its own), English organizations' language (P1362).
Keys (`Core.DeviceKey`, positions 1 to 6): a device whose keys were never set keeps the phone's
own; once set, all six are written (BLF on an extension, key 1 the line, the rest none), so a key
cleared in the portal is cleared on the phone. Found by exporting a GRP2612G's configuration
before and after one change each. shortcut: keys 7 to 16 (another P range), key labels and the
Arabic language code are not set yet (not confirmed by an export). P4428=1 lets the phone accept
"Provision now" (NOTIFY check-sync) unauthenticated: by default it answers 401.

**Events:** none yet.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="priv/static/images/logo-dark.svg">
    <img src="priv/static/images/logo.svg" alt="Q-PBX" width="420">
  </picture>
</p>

<p align="center">
  A multi-tenant cloud PBX with fax built in, and an API for everything.<br>
  <a href="https://q-pbx.org">Website</a> ·
  <a href="docs/INSTALL.md">Install</a> ·
  <a href="docs/MIGRATION.md">Migration</a> ·
  <a href="docs/PHONES.md">Phones</a> ·
  <a href="docs/STATUS.md">Status</a> ·
  <a href="docs/SPEC.md">Spec</a> ·
  <a href="docs/DEVELOPING.md">Developing</a>
</p>

---

Most PBX systems make you fight them: config spread over dozens of pages, a reload after every
change, and troubleshooting that ends with a pcap and a guess. Q-PBX aims to be free, secure
and easy to run, on a small server that doesn't cost much.

FreeSWITCH carries the media and fax, Kamailio sits at the SIP edge, and an Elixir/Phoenix
control plane with PostgreSQL drives both. You run it on your own Debian 13 server.

> [!WARNING]
> **Beta.** Runs real phone service in production, and the features for version 1.0 are in. It is
> still being hardened: keep backups, and expect an upgrade to break something now and then.

## Screenshots

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/dashboard-dark.webp">
    <img src="docs/images/dashboard.webp" alt="The dashboard: live calls, calls today, outbound minutes, phones online and the latest calls" width="880">
  </picture>
</p>

| | |
| --- | --- |
| <img src="docs/images/call-flow.webp" alt="The call-flow editor with office hours, a menu and where each key leads"><br>**Call flow**: drag and drop where a number's calls go | <img src="docs/images/queue-live.webp" alt="A queue's live page with waiting callers and agents"><br>**Queues**: who is waiting and what each agent is doing, live |
| <img src="docs/images/call-detail.webp" alt="One call's path and audio quality"><br>**Call diagnosis**: a call's path, audio quality and SIP messages | <img src="docs/images/call-reports.webp" alt="Call reports by day and by hour"><br>**Reports**: calls by day and hour, missed calls, talk time |
| <img src="docs/images/extensions.webp" alt="The list of extensions with their phones"><br>**Extensions**: each with its phones, and which are online | <img src="docs/images/dashboard-arabic.webp" alt="The dashboard in Arabic, right to left"><br>**Arabic**: the whole portal, right to left |

The organization and its calls are made up.

## Requirements

| | |
| --- | --- |
| OS | **Debian 13 (trixie)**, amd64, a fresh install |
| Server | 2 vCPU and 2 GB RAM or more for real use (200 encrypted calls at once in our tests, 150 if all are recorded); 1 vCPU and 1 GB to try it ([benchmarks](https://q-pbx.org/benchmarks/)) |
| Network | A public IP, a domain with a wildcard record (`*.pbx.example.com`) |
| Ports | TCP 80, 443 · SIP UDP/TCP 5060, TLS 5061 · RTP UDP 16384–32768 |
| Email | An SMTP account (setup links, alerts, voicemail) |

## Install

On a fresh Debian 13 server (which has no curl until you install it), one command installs everything (Kamailio, FreeSWITCH,
PostgreSQL, nginx, the app and its voice prompts; nothing to build, no containers):

```sh
sudo apt install -y curl
curl -fsSL https://github.com/qfiber/q-pbx/releases/latest/download/install.sh | sudo bash
```

It asks for your domain, your email and where the master key is kept, checks DNS, verifies the
release signature and prints your admin setup link; the rest is set on the welcome page at the
first sign-in. [`docs/INSTALL.md`](docs/INSTALL.md) has
the details, unattended installs and building from source. `sudo qpbx upgrade` updates the server later
and rolls itself back if a health check fails.

## Features

**Calling**
- Extensions with several devices, forwarding, follow-me, DND, call waiting
- IVR menus, time conditions and holidays, ring groups, call parking, feature codes
- A drag-and-drop call-flow editor for each number
- Trunks by IP or registration, carrier failover, outbound routes, emergency routes
- Recording per organization, route or extension, encrypted at rest; search, and retention per plan
- Voicemail to email, message lights, busy lamps (BLF)
- Call queues: position and expected wait announced, callers called back in their
  turn, agents who log in, log out and pause, a live page per queue, reports by queue and agent
- Conference rooms with PINs, controlled and recorded live from the portal; paging and intercom
- Voice prompts in English, Arabic and Hebrew
- Desk phones set themselves up from the server: the account over TLS, busy-lamp keys with
  labels, voicemail, the company phonebook and the time zone; "Provision now" sends a change at
  once. Grandstream GRP26xx phones, HT801/HT802 adapters and the Alcatel SP2503G, and (built
  from the makers' guides, not yet tested on real phones) Yealink phones and DECT bases, Fanvil,
  Poly VVX and Edge E, Cisco multiplatform, Snom phones and DECT bases, and Unify OpenStage and
  OpenScape
- Dial rules (who may call what) and incoming rules (who may call in)

**Fax**
- Fax boxes: received faxes land as PDF in the portal and by email
- Send PDF, TIFF or phone photos from the portal or the API; T.38 per trunk
- Email to fax: a PDF, TIFF or image mailed to a number's fax address, from senders the box allows
- Extensions can take voice, fax or both, with fax-tone detection

**Multi-tenant and safe**
- Organizations (tenants) separated in Kamailio, FreeSWITCH and PostgreSQL (row-level security); two organizations
  can both have extension 101
- Plans with limits on calls, minutes and destinations; fraud bursts get blocked, emergency
  calls go through
- Kamailio bans brute force and scanners; FreeSWITCH never faces the internet
- 2FA for admins (an authenticator app, or passkeys and security keys), encrypted secrets (master key optionally in AWS KMS, Google Cloud KMS, Azure Key Vault, or Vault or OpenBao), default-deny firewall
- Single sign-on with OpenID Connect, and users kept in step with the directory (SCIM)
- The audit log and the server's own logs copied to an outside log server
- Post-quantum key exchange (hybrid ML-KEM) first on the portal, SIP over TLS and SSH; phones
  without it fall back to the classic one

**API and integrations**
- `/v1` REST API with OpenAPI docs and an in-browser explorer
- Signed webhooks with retries, a live event stream, click-to-call
- Alerts by email, webhook (also Alertmanager format) and in the portal
- An MCP server for AI agents (Claude Code, Claude Desktop, Cursor): they find calls, explain why
  one failed and why a phone does not register; with a key that may write they change routing,
  while changes to who may call where wait for an admin's approval
- Reach: calls your software asks for through the API, answered by the company's own menu,
  within calling hours, with their results as webhooks
- AI voice agents as a destination: a number or menu key sent to an outside agent over SIP
  (TLS and SRTP), with a fallback when it does not answer
- Push wake-up for the Meow mobile apps, compatible with the FreePBX module, or over UnifiedPush

**Running it**
- Changes apply on the next call: no reload, no "apply config" button
- Each call's path, step by step (menus, keys pressed, who was rung), and call reports by day,
  hour, number and extension
- Per-call troubleshooting: the SIP ladder, pcap export, audio quality, hints in plain words
- Nightly encrypted backups to S3-compatible storage or SFTP; one command rebuilds a server
  from them, to the latest state or any point in time
- One server, or a cell of several across two sites with failover ([docs/CLUSTER.md](docs/CLUSTER.md))
- Imports an organization from a FreePBX 15–17 or 3CX 20 backup, or a FusionPBX domain, SIP passwords included
- Bulk import of extensions (with their phones and voicemail) and numbers from CSV
- Resellers with their own brand, domain and limits; monthly statements for them and for
  organizations, as CSV or through the API, for your accounting system
- Portal in English and Arabic (right-to-left)

## Coming after 1.0

More phones checked on real hardware, a flow builder and CRM links, many cells under one portal with
organizations moving between them, upgrading a cell one server at a time, and ARM servers.
[`docs/STATUS.md`](docs/STATUS.md) tracks the plan task by task.

## License

Copyright (C) 2026 qFiber. Licensed under the [GNU AGPL v3](LICENSE): if you run a modified
version for users over a network, you must offer them its source. qFiber also offers commercial
terms. Contributors sign the [CLA](CLA.md); see [CONTRIBUTING.md](CONTRIBUTING.md).

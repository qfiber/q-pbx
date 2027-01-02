# Installing Q-PBX on Debian 13

> Q-PBX runs real phone service in production. Keep backups, and try your phones and your carrier
> before you move an organization to it: registration trunks were tested with simulated carriers, and
> fax through an ATA with one fax machine. Report what you find.

This guide installs one Q-PBX server: Kamailio, FreeSWITCH, PostgreSQL, nginx and the Q-PBX app.
Everything runs natively under systemd; there is no Docker on the server.

## What you need

- **A server** with a fresh Debian 13 (amd64), nothing else installed: 1 vCPU, 1 GB of RAM and
  15 GB of free disk at least (2 vCPU and 2 GB or more for real use), a public IP address, and SSH as a
  user with sudo.
- **A domain whose DNS records you can set.** For the domain `pbx.example.com`, create a wildcard
  record before you install:

  | Type | Name | Value |
  | --- | --- | --- |
  | A | `*.pbx.example.com` | the server's public IP address |

  Every name Q-PBX uses is under it: the portal (`portal.pbx.example.com`), the address phones
  connect to (`sip.pbx.example.com`), phone provisioning (`provisioning.pbx.example.com`) and one
  for each organization (tenant), `<organization>.pbx.example.com`. Check it with any made-up
  name: `dig +short test123.pbx.example.com` must print the server's address. The domain itself
  (`pbx.example.com`) may point elsewhere, such as a website.

  If your DNS provider has no wildcard records, create one A record for each of these names
  instead. The installer lists these three and which are missing, and stops until they are there:

  | Type | Name | Value |
  | --- | --- | --- |
  | A | `portal.pbx.example.com` (or the portal name you choose) | the server's public IP address |
  | A | `sip.pbx.example.com` | the same |
  | A | `provisioning.pbx.example.com` | the same |

  After that, **every new organization needs its own record before you create it** (and
  `fax.<organization>.pbx.example.com` to send faxes by email): without it its phones cannot
  connect and it gets no certificate.
- **Open ports** at your provider, router or virtual machine host (Q-PBX manages the server's own firewall).
  Towards the server, on the same port numbers:

  | Port | For | From |
  | --- | --- | --- |
  | TCP 443 | Portal, API and phone provisioning | Anyone who uses them |
  | TCP 80 | Let's Encrypt's check, and leading browsers to 443 | Anywhere |
  | UDP and TCP 5060 | SIP: phones and carriers | Your phones and carriers |
  | TCP 5061 | SIP over TLS | Your phones and carriers |
  | UDP 16384-32768 | Audio of calls, and faxes | Your phones and carriers |
  | TCP 25 | Only to send faxes by email | Anywhere |
  | TCP 22 | SSH | Your own address only |

  From the server, if you limit that too: DNS (53), time (UDP 123), TCP 80 and 443 (updates, certificates,
  push), your mail server's port (often 587), and SIP and audio to your phones and carriers on any port.

  Behind a router or cloud that translates addresses (NAT), give the installer the public address
  (`QPBX_PUBLIC_IP`; it asks when the server has private addresses only) and forward these ports to
  the server without changing their numbers. The public address must be a fixed one (a new one: change the
  answer in `/etc/qpbx-install/answers.env` and run the installer again). For what the server sends, keep its source ports ("static port" in
  OPNsense and pfSense). Phones on the server's own network get its private address for calls and sound, but the names must
  lead them to it: answer the names with the private address in the local DNS, or turn on NAT
  reflection. A single server and IPv4 only, not a cell. A registration trunk whose registrar is on
  the private network is given the public address too. A carrier on a private line, where the router
  has another address: enter that address on its trunk (**Our address for this carrier**), and forward
  the SIP and audio ports from that line to the server as well.
- **An SMTP account** for outgoing email (invitations, alerts, voicemail). It is set on the welcome
  page after the install; the installer prints your own setup link, so it is not needed before.
- Optional, for backups (also set on the welcome page): S3-compatible object storage (AWS S3,
  Backblaze B2, Wasabi, Hetzner, your own MinIO or Garage; a bucket that exists) or an SFTP server.
- Only for the `wildcard` certificate mode (one certificate for every organization; an answers
  file option): a DNS provider that
  [acme.sh](https://github.com/acmesh-official/acme.sh/wiki/dnsapi) supports (Cloudflare, Route 53
  and many others), with an API token.

## 1. Install

On the server, install curl (a fresh Debian 13 has none), then run the installer:

```sh
sudo apt install -y curl
curl -fsSL https://github.com/qfiber/q-pbx/releases/latest/download/install.sh | sudo bash
```

It installs everything Q-PBX needs from Debian 13 and the signed release: Kamailio, FreeSWITCH,
PostgreSQL, nginx, the Q-PBX app, the voice prompts, the firewall, certificates and backups.
Nothing has to be built and no container tool is needed (Podman is only for building from
source). Post-quantum TLS uses Debian 13's own OpenSSL 3.5. To keep a copy of the script first:
`curl -fsSLO …/install.sh && sudo bash install.sh`.

The installer checks the machine, then asks three things: the domain, your email (the first
administrator) and where the master key that encrypts every secret is kept. With a key service
(AWS KMS, Google Cloud KMS, Azure Key Vault, or your own HashiCorp Vault or OpenBao) it asks
only what that service needs (on AWS, `none` for the access key uses the server's instance
role), shows the master key once to keep off the server (the way back if the service is lost;
with `--yes` it is written to `/root/qpbx-master-key` instead, to copy off and delete), and the
server keeps only a copy the service wrapped; `none` keeps it in
a root-only file on the server. The addresses allowed to reach SSH are taken from your SSH
session (asked only when it cannot be seen, as from a provider's web console). Everything else
has a default: certificates from Let's Encrypt over HTTP, automatic updates as a notice at 03:00,
the server's time zone. The mail server, the country and backups are set on the welcome page at
the first sign-in. It checks the DNS records, downloads the release, checks its signature, and
installs everything. It takes 10 to 20 minutes, shows each part as it starts, and ends with a
setup link.

Certificate modes: `wildcard` (Let's Encrypt over DNS, covers every organization's domain; needs your
DNS provider's acme.sh plugin and token), `per_host` (Let's Encrypt over HTTP: one
certificate for the portal and SIP names, and one for each organization once its name points at
the server: checked every 5 minutes, and until then the organization's page says what to point
where; no DNS token), `external` (your own certificate, see below) or `selfsigned` (for a test server
only; phones and browsers will warn).

With `external` you get and renew the certificate yourself, with any tool or authority. Put it on the server as
two PEM files: the certificate followed by its intermediate ones (`QPBX_CERT_FILE`), and its key without a
passphrase (`QPBX_CERT_KEY_FILE`). It must cover the portal's name, the SIP name and
`provisioning.<domain>`; with `*.<domain>` it covers every organization too, otherwise each gets a certificate from
Let's Encrypt over HTTP, as own domains always do. The installer checks all this before it changes anything. After each renewal run

```sh
sudo qpbx certificate /path/to/fullchain.pem /path/to/privkey.pem
```

for example as your tool's deploy hook. It checks the new one, puts it in use without ending calls, and copies it to the other
servers of a cell; a certificate it refuses leaves the one in use. Server health warns before it expires. To move
an installed server to it, set these three answers in `/etc/qpbx-install/answers.env` and run the installer with the
version it has (below); Let's Encrypt's certificate for these names is then no longer renewed.

An organization or reseller can add a domain of its own later (Integrations > Domain, or the
reseller's setup): in every mode but `selfsigned` its certificate follows once the domain points
at the server, over HTTP, so TCP 80 must be open.

The answers are kept in `/etc/qpbx-install/answers.env` (readable by root only). If the
installer stops, fix the cause and run it again: it asks nothing it already knows.

To repair an installed server, run the installer with the version it has (`sudo qpbx status` shows
it), when there are no calls:

```sh
curl -fsSL https://github.com/qfiber/q-pbx/releases/latest/download/install.sh | sudo bash -s -- --version v1.3.0
```

It puts back what is missing or changed and leaves the rest. Without `--version` it installs the
newest release, with none of the checks, snapshot or rollback of `sudo qpbx upgrade`: use that to
update.

Without questions (for automation), put the answers in a file and pass it:

```sh
sudo bash install.sh --answers my-answers.env --yes
# or: curl -fsSL https://github.com/qfiber/q-pbx/releases/latest/download/install.sh | sudo bash -s -- --answers my-answers.env --yes
```

with `KEY=value` lines: `QPBX_DOMAIN` (the base of the organizations' addresses: each one is
`<organization>.<domain>`), `QPBX_PORTAL_HOST` and `QPBX_SIP_HOST` (the address for managing the
system and the one phones connect to; default `portal.<domain>` and `sip.<domain>`; they may
be under another domain), `QPBX_ADMIN_EMAIL`, `QPBX_ADMIN_NAME`,
`QPBX_MANAGEMENT_IPS` (comma separated; allowed SSH only, as firewall entries with scope SSH),
`QPBX_CERT_MODE`, `QPBX_CERT_FILE` and `QPBX_CERT_KEY_FILE` (external), `QPBX_ACME_EMAIL`,
`QPBX_ACME_DNS_PROVIDER` and `QPBX_ACME_DNS_ENV` (wildcard), `QPBX_SMTP_HOST`, `QPBX_SMTP_PORT`,
`QPBX_SMTP_USERNAME`, `QPBX_SMTP_PASSWORD`, `QPBX_MAIL_FROM`, `QPBX_BACKUP_TYPE` (`none`,
`sftp`, `s3`), `QPBX_BACKUP_HOST` (sftp), `QPBX_BACKUP_S3_ENDPOINT` (`host` or `host:port`),
`QPBX_BACKUP_S3_BUCKET`, `QPBX_BACKUP_S3_REGION`, `QPBX_BACKUP_S3_ACCESS_KEY`,
`QPBX_BACKUP_S3_SECRET_KEY`, `QPBX_BACKUP_S3_PATH_STYLE` (`yes` for MinIO, Garage or an address),
`QPBX_BACKUP_S3_CA_FILE` (a store with its own certificate authority), `QPBX_BACKUP_PASSWORD`,
`QPBX_AUTO_UPDATES` (`off`, `notify`, `security`, `all`), `QPBX_UPDATE_HOUR`, `QPBX_COUNTRY` (two
letters, such as `GB`, or a calling code for a country the installer does not know; the way
numbers are dialled, the ring tone), `QPBX_TIMEZONE` (what new companies start with; both are
changed later in the portal, and without a country the portal asks for the number format before
the first company),
`QPBX_SERVICE_IP` (an extra address of the server for SIP and audio, such as a provider's
reserved IP your carrier already knows; add it to the server's network settings first),
`QPBX_PUBLIC_IP` (behind NAT: the public IPv4 address that leads to the server; `none`: no NAT),
`QPBX_RTP_PORT_MIN` and `QPBX_RTP_PORT_MAX` (the UDP ports of calls' audio, 16384 and 32768; between
10000 and 32768, at least 2000 of them; [changing them](#the-audio-ports) later) and
`QPBX_FAX_MAIL_PER_MINUTE` (new connections one address may open in a minute to send faxes by email;
30; run the installer again after changing it), and where the master key is kept:
`QPBX_KEY_STORE` (`none`, `aws` with `QPBX_KMS_REGION`, `QPBX_KMS_KEY_ID`,
`QPBX_AWS_ACCESS_KEY_ID`, `QPBX_AWS_SECRET_ACCESS_KEY`; `google` with `QPBX_GCP_KEY` and
`QPBX_GCP_CREDENTIALS_FILE`; `azure` with `QPBX_AZURE_KEY_URL`, `QPBX_AZURE_TENANT_ID`,
`QPBX_AZURE_CLIENT_ID`, `QPBX_AZURE_CLIENT_SECRET`; `vault` with `QPBX_VAULT_ADDR`,
`QPBX_VAULT_MOUNT` (`transit`), `QPBX_VAULT_KEY`, `QPBX_VAULT_ROLE_ID`, `QPBX_VAULT_SECRET_ID`,
`QPBX_VAULT_CA_FILE`). `--version
v0.1.0` installs a given release instead of the latest.

**Backups:** every night the database (with continuous WAL archiving, so a restore reaches any
point in time) and the files are backed up, encrypted, to S3-compatible storage or an SFTP
server. Turn them on in the welcome page's Backups step (or Platform > Server health > Backups):
an S3-compatible store (an endpoint, a bucket that exists, an access key and its secret; this
server writes under `<bucket>/<domain>/`) or an SFTP server (the page shows this server's SSH
key: let the account log in with it first). The page makes up the backup password and shows it
once; the server then sets up the repositories and runs the first backups, without the playbook.
`--answers` with `QPBX_BACKUP_TYPE` still turns them on during the install.

**Keep a copy of `/etc/qpbx-install/answers.env` somewhere off the server.** It holds the backup
password and the storage settings: with it, a lost server comes back.

### The audio ports

Another service behind the same public address may need a UDP port inside 16384-32768. Give Q-PBX a
smaller range: set both answers in `/etc/qpbx-install/answers.env`, for example

```sh
QPBX_RTP_PORT_MIN="23000"
QPBX_RTP_PORT_MAX="32768"
```

then run the installer with the version the server has (the command for repairing, above) when there are no calls: FreeSWITCH restarts.
`qpbx upgrade` alone does not read the answers again, but keeps the range. Then change the
forwarded ports at your router or provider. Platform > Server health shows the range in use.

## Restore

On a fresh Debian 13 machine (the DNS records pointed at it, or about to be), with the answers
file of the server to bring back:

```sh
sudo bash install.sh --restore --answers answers.env
```

It installs the same way, takes the secrets, voicemail, recordings and faxes from the latest
file backup and the database from its backups up to the last archived change, and starts
everything. Phones, trunks and accounts are as they were. `--time "2026-12-01 18:00:00+00"`
brings back the state at that moment instead (the newest file backup taken before it).

On a running server, `sudo qpbx restore` puts its data back from its backups (for example
`sudo qpbx restore --time "2026-12-01 18:00:00+00"` after a mistake). It asks you to type
`restore` first: everything since then is lost, and calls in progress end.

## 2. Set up your account

Open the setup link the installer printed (valid for 48 hours), choose a password and set up
two-factor authentication (an authenticator app). You are now a platform administrator at
`https://portal.pbx.example.com/platform`. The first sign-in opens the welcome page: accept the
license and terms, then set the country, outgoing email, whether emergency calls are recorded (off: it may break the
law in some countries), backups, updates and sign-in protection
(each step can be skipped and changed later). Link expired or lost? Get a new one on the server
(see [Locked out](#locked-out)).

## 3. First steps in the portal

There are two portals: the platform's (`/platform`: plans, organizations, trunks, numbers) and each
organization's own (`/app`: its extensions, phones and call flows). Extensions are made in the second.

Extensions that call each other (no carrier needed):

1. Platform, **Plans**: a plan sets what an organization may do (extensions, concurrent calls,
   destinations, minutes, fax, recording).
2. Platform, **Organizations**: create one with a plan and its first administrator (they get a setup
   link by email; the page shows it too).
3. As that administrator, in the organization's portal: **Extensions**, with a device each (the portal
   shows the SIP login and password once).
4. Point a phone at `sip.pbx.example.com` (UDP or TCP 5060, TLS 5061) with the device's login,
   password and the organization's SIP domain. `*43` is an echo test.

Calls to and from outside:

1. Platform, **Trunks**: your SIP carrier, by IP address or by registration.
2. Platform, **Numbers**: add your phone numbers (DIDs) on a trunk and give them to the organization.
3. In the organization's portal: **Outbound routes**, and where each number's calls go (the call-flow
   editor on each number).

The API reference and its explorer are at `https://portal.pbx.example.com/v1/docs` (the
OpenAPI document at `/v1/openapi.json`); API keys are made in the portal.

## Locked out

**SSH times out.** Only the addresses given at the installer's "Addresses allowed to reach SSH"
may connect; a changed address is the usual cause. The portal is not limited by them: sign in at
`https://portal.pbx.example.com/platform`, open **Firewall** and add an entry with your current
public address, kind Allow, scope SSH. It applies within seconds. Remove the old address after.

Without the portal, open the server's console at your hosting provider and run, as root, with
your address in place of `203.0.113.4`:

```sh
qpbx rpc 'QPBX.Firewall.create_entry(%{level: "platform", kind: "allow", scope: "ssh", cidr: "203.0.113.4", reason: "my address"}, {:system, "cli"})'
```

If your address changes often, allow your provider's range. `0.0.0.0/0` (and `::/0` for IPv6)
opens SSH to the whole internet: switch to SSH keys and turn password login off first.

**The administration pages answer "Not Found".** Once the firewall has an Allow entry with scope
Admin pages, only those addresses reach them. The same command with `scope: "admin"` adds yours.

**Forgotten password, or the setup link expired** (links last 48 hours, and a newer one cancels
the older). Get a new setup link on the server, as root (it lets its holder choose your password,
so keep it to yourself):

```sh
qpbx eval 'QPBX.Release.setup_link("you@example.com")'
```

**Lost the authenticator app.** Sign in with one of the recovery codes shown when you set it up,
then set up the app again on My account. Without them, another platform admin can reset your
two-factor (Platform admins). If you are the only one, as root:

```sh
qpbx eval 'QPBX.Release.reset_two_factor("you@example.com")'
```

The app, recovery codes and passkeys are removed; the next sign-in sets two-factor up again.

**"Too many failed sign-ins".** Five failed sign-ins from one address block it for an hour, five
more for 24 hours (Platform > Limits changes these); ten wrong two-factor codes refuse that step
for 15 minutes. To lift a block at once, as root, with the blocked address:

```sh
qpbx eval 'QPBX.Release.unblock_sign_in("203.0.113.4")'
```

## Common problems

**The installer stops.** It says why, and every detail is in `/etc/qpbx-install/install.log`.
Fix the cause and run it again: it asks nothing it already knows. The usual causes: the DNS
records do not point at the server yet (it lists which), or the machine is not a fresh Debian 13.

**The browser warns about the certificate, or the portal does not open.** Let's Encrypt checks
each name over port 80: TCP 80 and 443 must be open at your provider and the names must point at
this server. Run the installer again once they do.

**Phones do not register.** Check the provider's firewall lets UDP and TCP 5060, TCP 5061 and UDP
16384-32768 in. Phones use `sip.pbx.example.com` with the device's login and password and the
organization's SIP domain (`<organization>.pbx.example.com`); each organization needs its DNS
record (or the wildcard). Too many wrong passwords ban the phone's address for a while: Security >
SIP and fax email protection shows the bans and lifts them. A phone that registers but has no
audio is almost always the audio ports (UDP 16384-32768) closed at the provider.

**No email arrives** (invitations, alerts, voicemail). Set the mail server on the welcome page's
Email step (or Administration > Settings) and send its test email; the page shows the server's
answer if it fails.

**The dashboard keeps opening the welcome page.** It does until someone presses Finish on its last
step.

**Where to look.** Platform > Server health shows the services, certificates, backups and disk;
`sudo qpbx status` the version and the last upgrade; `journalctl -u qpbx` the app's log.

## Updating

On the server:

```sh
sudo qpbx status     # the version, the last upgrade and its result, the newest release
sudo qpbx upgrade    # to the newest release (--version v1.3.0 for a given one)
```

Before it starts, `qpbx upgrade` checks the disk space, that the database, FreeSWITCH and
Kamailio are healthy, that backups are not failing, the release's signature and that the
release can be reached straight from your version (it says which one to install first if not).
It saves the database and `/etc/qpbx`, waits up to 10 minutes for calls to end (`--drain
MINUTES`), installs, and checks that everything works (services, the portal, SIP, FreeSWITCH,
the database). If anything fails, it puts the previous version back (and the database as it
was, if it changed), and the platform administrators get an alert. `sudo qpbx rollback` goes
back to the version before the last upgrade by hand.

**You can skip versions.** Any 1.x version upgrades straight to any later 1.x, for example v1.1.0 to
v1.4.9: each release is whole and brings every database change since yours. A new major version
(2.0) may ask for a certain 1.x first; `qpbx upgrade` then says which, and changes nothing. A single
server only: for a cell, see [More than one server](#more-than-one-server) below.

**Phones after an upgrade.** When the upgrade restarts the phone connections (Kamailio), phones on TCP
or TLS must connect again, and calls do not reach them until they do. `qpbx upgrade` waits up to 5 minutes for
the phones that were registered before and names the ones still missing. A phone returns when it next
registers, or at once when restarted. Platform > SIP and fax email protection sets the longest time between two
registrations (an hour by default); 300 seconds brings phones that were set up by hand back within minutes.

**Automatic updates** (the welcome page's Updates step, or Administration > Settings > Updates): off, notify (an alert when a release is out), security releases only, or
every release, at a chosen hour. They run the same `qpbx upgrade` with its checks and rollback.

With `QPBX_SERVICE_IP` set and a version before v0.1.0-pre.82, `qpbx upgrade` tests SIP on the
wrong address and puts the old version back. Run the installer again instead, once, when no call
is active (it keeps your answers but has no automatic rollback, so check your backups first):
`curl -fsSL https://github.com/qfiber/q-pbx/releases/latest/download/install.sh | sudo bash`.

Keep backups: a rollback undoes an upgrade, not a lost disk.

## More than one server

(A directory of several cells gets its second server with Ansible, not these commands: `docs/DIRECTORY.md`, The standby.)

An installed server can grow into a cell without reinstalling: a second full server that takes over
when the first fails, and a small witness (1 GB of memory is enough) whose vote decides which one is
right when they lose sight of each other. Best in three places. You need two more fresh Debian 13
servers, an S3-compatible store for recordings, voicemail and faxes (both servers use them), UDP
51820 open between all three (WireGuard: everything between them goes through it) and TCP 22 on the
first server open to the others. Do it when there are no calls: the services restart.

On the first server, for each of the others (it asks for the S3 store once):

```sh
sudo qpbx cluster invite 198.51.100.7 --roles full
sudo qpbx cluster invite 203.0.113.9 --roles witness
```

Each prints a command to run on that server, good for 24 hours and from that address only. Whoever
has it can join, so keep it private. The second server waits for the witness; then the first
installs both. `sudo qpbx cluster status` shows every server and which database is the primary.
Other roles (`edge`, `media`, `app`, `data`) and DNS for two servers: `docs/CLUSTER.md`.

After that, run every `qpbx cluster` command and the installer on the first server only: it holds the
list of servers, their settings and the key it installs them with. Keep a copy of
`/etc/qpbx-install` off it, somewhere private. Turn backups on before the first invitation: in a cell
the portal cannot (add `QPBX_BACKUP_*` to `/etc/qpbx-install/answers.env` and run the installer
again). Not there yet: `qpbx upgrade`. To update a cell, run the new release's `install.sh` on the
first server when there are no calls; it updates every server, without a snapshot or rollback.

A master key in a key service: the first server hands its wrapped copy to every server with the app,
which unwraps it at each start. So each must reach the service: allow its address where the key's policy or your
firewall names addresses, and without an AWS access key (instance role) give every such server a role that may
use the key.

**Taking a server out, or replacing a failed one.** On the first server, at a quiet hour:

```sh
sudo qpbx cluster remove NAME          # as qpbx cluster status names it
sudo qpbx cluster remove NAME --lost   # it is gone for good and does not answer
```

New calls go to the others, its calls get 10 minutes to end (`--drain MINUTES`), the database moves
to the other server and its services stop. Then invite its replacement, a fresh server, as above:
until it has joined, nothing takes over when another server fails. The removed machine still holds a
copy of the data and the installation's secrets: erase it. If the removal stops halfway, run it again.
The first server cannot be removed.

<a id="after-a-server-you-cannot-erase"></a>
**After a server you cannot erase** (a failed one the provider keeps, a stolen one). It is no longer let
into the cell, but its disk holds keys that work from anywhere until you replace them:

1. The S3 store of the files and the backups: make new access keys at the provider and delete the old
   ones. Put the new ones in `/etc/qpbx-install/answers.env` on the first server
   (`QPBX_STORAGE_S3_*`, `QPBX_BACKUP_S3_*`) and run the installer again. For backups over SFTP: take
   the key out of the target's `authorized_keys`, delete `/etc/qpbx-backup/id_ed25519*` on every server,
   run the installer again, authorize the new key it prints, and run it once more (backups are off until then).
2. The login of a key service, if the master key is in one: a new access key (or secret) at the provider, the
   old one deleted; the new one in `/etc/qpbx-install/answers.env`, then the installer again. With an instance
   role: take it off the lost server. Until then whoever has the disk can still get the master key.
3. The certificates: ask your certificate authority to revoke them. For new ones with new keys, delete
   on the first server their folders (`sudo sh -c 'rm -rf /var/lib/qpbx-acme/*_ecc /etc/qpbx/tls/tenants/*
   /etc/qpbx/tls/.acme-installed*'`, on one line), then run the installer again.
4. The key that signs sign-ins and voicemail links, and the token of `/health/details` (a monitor that
   uses it needs the new one). On the first server, then run the installer again; everyone signs in anew:

   ```sh
   sudo python3 -c 'import json; p = "/etc/qpbx/secrets.json"; d = json.load(open(p)); d.pop("secret_key_base"); d.pop("health_token"); json.dump(d, open(p, "w"))'
   ```
5. What its copy of the database holds: the carriers' passwords (at the carrier, then on the trunk), the
   phones', the mail server's, the keys of webhooks, API clients and other services, and people's portal
   passwords and two-factor (the master key opens the second factors; one in a key service only until step 2 is done).

The master key cannot be changed yet. It opens only what somebody has a copy of: that disk, and backups
or files read with the old keys.

**The whole cell lost, or its data put back to an earlier time.** Turn off every old server that still
runs (two installations must not write to the same backups), then restore on one fresh machine as in
[Restore](#restore), with `--time` for an earlier moment. It comes back as a single server with
everything, its files still in the S3 store. Point the DNS records at it and invite the others again
(fresh machines).

## From source (developers)

Only for working on Q-PBX itself: the installer above needs none of this. Instead of a
release, you can build the packages and run the Ansible playbook from a workstation (Linux or macOS with `git`, `rsync`, `ansible-core` and `podman` or `docker`; on
Debian: `sudo apt install git rsync ansible-core podman`):

```sh
git clone https://github.com/qfiber/q-pbx.git && cd q-pbx
packaging/freeswitch/build-in-container.sh   # FreeSWITCH, about 10 minutes
packaging/app/build-in-container.sh          # the app, qpbx-fwd and the voice prompts
cp -r ansible/inventories/example ansible/inventories/mypbx
```

Set the server's address and SSH user in `ansible/inventories/mypbx/hosts.yml`, the settings in
`group_vars/qpbx/main.yml` (your own address must be in `qpbx_management_ips`, or the playbook
stops before touching the firewall), and the secrets in `group_vars/qpbx/vault.yml` (from
`vault.yml.example`, encrypted with `ansible-vault encrypt`). Then:

```sh
cd ansible
ansible-galaxy collection install -r requirements.yml
ansible-playbook -i inventories/mypbx site.yml --ask-vault-pass
ssh debian@203.0.113.10 \
  "sudo qpbx eval 'QPBX.Release.create_platform_admin(\"you@example.com\", \"Your Name\")'"
```

To rebuild a server from its backups, point the inventory at a fresh Debian 13 machine and run
`ansible-playbook -i inventories/mypbx restore.yml -e qpbx_restore_confirm=yes` (add
`-e "qpbx_restore_target_time=2026-12-01 18:00:00+00"` for a point in time).

## More

- [`DEVELOPING.md`](DEVELOPING.md): architecture, every setting (nginx behind a CDN, the master
  key in AWS KMS, ModSecurity), and running it locally for development.
- [`STATUS.md`](STATUS.md): what is built and what is not, task by task.
- Problems and questions: [GitHub issues](https://github.com/qfiber/q-pbx/issues).

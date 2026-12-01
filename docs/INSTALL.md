# Installing Q-PBX on Debian 12

> **Pre-alpha.** Q-PBX is not complete in any way, shape or form. Features are missing, things
> change from one commit to the next, there is no upgrade path between versions yet, and nothing
> here has been hardened by real-world use. Install it to try it, test it and give feedback, on a
> server you can throw away. Do not use it for real phone service.

This guide installs one Q-PBX server: Kamailio, FreeSWITCH, PostgreSQL, nginx and the Q-PBX app,
from packages built from this repository, with Ansible. Everything runs natively under systemd;
there is no Docker on the server.

## What you need

- **A server** with a fresh Debian 12 (amd64), nothing else installed: 4 vCPU and 4 GB of RAM
  to try it (8 vCPU and 16 GB for real use), a public IP address, and SSH as a user with sudo.
- **A domain** for the server, for example `pbx.example.com`, with DNS records pointing at the
  server's address for the domain itself and for `*.pbx.example.com` (a wildcard). The portal
  is `portal.pbx.example.com`, phones use `sip.pbx.example.com`, and each tenant gets its own SIP
  domain, `<tenant>.pbx.example.com`.
- **Open ports** at your provider (Q-PBX manages the server's own firewall): TCP 80 and 443
  (portal and certificates), UDP and TCP 5060 and TCP 5061 (SIP), UDP 16384-32768 (audio), and
  SSH from your own address.
- **A workstation** (Linux or macOS) with `git`, `ansible` (ansible-core; tested with 2.22) and `podman` or
  `docker`, to build the packages and run the installation.
- **An SMTP account** for outgoing email (account setup links, alerts, voicemail).
- For certificates covering every tenant domain: a DNS provider that
  [acme.sh](https://github.com/acmesh-official/acme.sh/wiki/dnsapi) supports (Cloudflare, Route 53
  and many others), with an API token.

## 1. Get the code and build the packages

```sh
git clone https://github.com/qfiber/q-pbx.git
cd q-pbx
packaging/freeswitch/build-in-container.sh   # FreeSWITCH, about 10 minutes
packaging/app/build-in-container.sh          # the app, qpbx-fwd and the voice prompts
ls out/                                      # four .deb files
```

Both scripts build inside a clean Debian 12 container and leave the packages in `out/`.
Alternatively, download the packages of a commit from the repository's **Actions** page
(workflow "Packages", artifacts at the bottom of a run) into `out/`.

## 2. Describe your server

```sh
cp -r ansible/inventories/example ansible/inventories/mypbx
```

- `ansible/inventories/mypbx/hosts.yml`: the server's address and SSH user.
- `ansible/inventories/mypbx/group_vars/qpbx/main.yml`: your domain, your own address in
  `qpbx_management_ips` (the playbook stops if the machine running it is not listed, so you
  cannot lock yourself out), the certificate mode, and email. Every other setting has a default
  in `ansible/group_vars/all/main.yml`.
- Secrets: copy `vault.yml.example` to `vault.yml` in the same folder, fill it in, and encrypt
  it:

  ```sh
  ansible-vault encrypt ansible/inventories/mypbx/group_vars/qpbx/vault.yml
  ```

Certificate modes: `wildcard` (Let's Encrypt over DNS, covers every tenant domain; needs your
DNS provider's plugin and token), `per_host` (Let's Encrypt over HTTP, only the portal and SIP
names) or `selfsigned` (for a test server only; phones and browsers will warn).

## 3. Install

```sh
cd ansible
ansible-galaxy collection install -r requirements.yml
ansible-playbook -i inventories/mypbx site.yml --ask-vault-pass
```

The first run takes 10 to 20 minutes. It hardens the server (firewall, AppArmor, automatic
security updates), installs PostgreSQL, FreeSWITCH, Kamailio, nginx and the app, gets the
certificates and starts everything. Running it again is safe: it only changes what differs.

## 4. Create the first administrator

```sh
ssh debian@203.0.113.10 \
  "sudo qpbx eval 'QPBX.Release.create_platform_admin(\"you@example.com\", \"Your Name\")'"
```

It prints a setup link. Open it, choose a password and set up two-factor authentication (an
authenticator app). You are now a platform administrator at `https://portal.pbx.example.com/platform`.

## 5. First steps in the portal

1. **Plans** (Administration): a plan sets what a tenant may do (extensions, concurrent calls,
   destinations, minutes, fax, recording).
2. **Trunks**: your SIP carrier, by IP address or by registration.
3. **Tenants**: create one with a plan; invite its administrator (they get a setup link by
   email).
4. **Numbers**: add your phone numbers (DIDs) on a trunk and give them to the tenant.
5. As the tenant administrator: **Extensions** with a device each (the portal shows the SIP
   login and password once), **Outbound routes**, and where each number's calls go (the call-flow
   editor on each number).
6. Point a phone at `sip.pbx.example.com` (UDP or TCP 5060, TLS 5061) with the device's login,
   password and the tenant's SIP domain.

The API reference and its explorer are at `https://portal.pbx.example.com/v1/docs` (the
OpenAPI document at `/v1/openapi.json`); API keys are made in the portal.

## Updating

Pull the new code, build the packages again (step 1), then run the playbook again:

```sh
ansible-playbook -i inventories/mypbx site.yml --ask-vault-pass
```

Database migrations run on their own. In pre-alpha, an update can still break things: keep
backups.

## Backups

Set `qpbx_backup_enabled: true`, `qpbx_backup_host` (an SFTP server) and `qpbx_backup_password`
(in the vault). Every night the database (with continuous WAL archiving, so a restore reaches
any point in time) and the files are backed up, encrypted. Keep the backup password somewhere
off the server too: a restore needs it. To rebuild a server from its backups, point the inventory
at a fresh Debian 12 machine and run `ansible-playbook -i inventories/mypbx restore.yml -e
qpbx_restore_confirm=yes`.

## More

- [`DEVELOPING.md`](DEVELOPING.md): architecture, every setting (nginx behind a CDN, the master
  key in AWS KMS, ModSecurity), and running it locally for development.
- [`STATUS.md`](STATUS.md): what is built and what is not, task by task.
- Problems and questions: [GitHub issues](https://github.com/qfiber/q-pbx/issues).

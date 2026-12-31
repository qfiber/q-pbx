# Certificates

Browsers and phones need a certificate to connect securely. Q-PBX gets and renews them by itself, so most installations have nothing to
do here.

## The four modes

| Mode | What it does | Choose it when |
| --- | --- | --- |
| `per_host` | Let's Encrypt, one certificate for the portal and phones and one for each organization. **The default.** | Port 80 is open to the internet |
| `wildcard` | Let's Encrypt, one certificate for every name, through your DNS provider | You have an API token for your DNS provider |
| `external` | Your own certificate, which you renew | Another tool or authority already issues your certificates |
| `selfsigned` | A certificate nobody trusts | A test server only: browsers and phones will warn |

The installer uses `per_host` without asking. For another mode, put `QPBX_CERT_MODE` in an answers file and pass it:

```sh
sudo bash install.sh --answers my-answers.env
```

## With the default mode

Each organization gets its certificate once its name points at the server. Q-PBX checks every 5 minutes. Until then, the
organization's page on the platform says which name to point where.

## With your own certificate

Put two PEM files on the server, and name them in the answers file:

```sh
QPBX_CERT_MODE=external
QPBX_CERT_FILE=/root/fullchain.pem
QPBX_CERT_KEY_FILE=/root/privkey.pem
```

- The first file is your certificate, followed by its intermediate certificates.
- The second is its key, without a passphrase.
- It must cover `portal.`, `sip.` and `provisioning.` under your domain. With `*.pbx.example.com` it covers every organization
  too. Otherwise each organization gets its own from Let's Encrypt.

After **every renewal**, run:

```sh
sudo qpbx certificate /path/to/fullchain.pem /path/to/privkey.pem
```

It checks the new certificate and puts it to use without ending calls. If something is wrong with it, the working one stays. Most tools can run this
command by themselves after a renewal.

**On a server that is already installed,** put these three lines in `/etc/qpbx-install/answers.env`. Then run the installer with the version you
have, which `sudo qpbx status` shows, at a time without calls:

```sh
curl -fsSL https://github.com/qfiber/q-pbx/releases/latest/download/install.sh | sudo bash -s -- --version v0.2.0-beta.15
```

## Common problems

| What you see | What to do |
| --- | --- |
| The browser warns about the certificate | Check that the name points at the server and that TCP 80 and 443 are open, then wait 5 minutes. |
| An organization's page says "No certificate yet" | Its name does not lead to this server. Add the DNS record the page shows. |
| "Let's Encrypt refused this organization's certificate" | Check port 80 and DNS. It is tried again within the hour. |

**Platform > Server health** shows the certificates and warns 14 days before one expires.

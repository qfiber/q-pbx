# What you need

Check these before you run the installer. Most failed installations come from DNS records or closed ports.

## Checklist

- [A server](#a-server) with a fresh Debian 13 and a public IP address
- [A domain](#a-domain) whose DNS records you can change
- [Open ports](#open-ports) at your provider
- An email account that can send mail over SMTP, for invitations, alerts and voicemail. You set it up after the installation.
- Recommended: S3-compatible storage or an SFTP server for [backups](welcome-page.md#5-backups)

## A server

| | At least | Recommended for real use |
| --- | --- | --- |
| Processor | 1 vCPU, amd64 | 2 vCPU or more |
| Memory | 1 GB | 2 GB or more |
| Free disk | 15 GB | More if you keep recordings |
| System | Debian 13, nothing else installed | The same |

You also need SSH access as a user with `sudo`.

> [!IMPORTANT]
> Behind a router that translates addresses (NAT), the installer asks for your public address. It must be a fixed one. Forward the
> [open ports](#open-ports) to the server with the same numbers, and let the router keep the source ports of what the server sends ("static
> port" in OPNsense and pfSense). For phones on the server's own network, let your local DNS answer the names below with the server's
> private address.

## A domain

Choose a name for the installation, such as `pbx.example.com`. In your DNS, create one wildcard record:

| Type | Name | Value |
| --- | --- | --- |
| A | `*.pbx.example.com` | The server's public IP address |

These names, and one for every organization, are then ready:

| Name | For |
| --- | --- |
| `portal.pbx.example.com` | The portals |
| `sip.pbx.example.com` | Phones |
| `provisioning.pbx.example.com` | Desk phones that set themselves up |
| `lakeside.pbx.example.com` | An organization called `lakeside` |

Check it with any made-up name. This must print your server's address:

```sh
dig +short test123.pbx.example.com
```

> [!WARNING]
> **Your DNS provider has no wildcard records?** Create an A record for each of the first three names instead. Every new organization
> then needs its own record **before** you create it. Without it, its phones cannot connect and it gets no certificate.

If your DNS is at a provider with a proxy, such as Cloudflare, switch the proxy off for these records. It does not carry phone calls.

## Open ports

Open these towards the server, at your hosting provider or router. Q-PBX sets up the server's own firewall itself.

| Port | For | From |
| --- | --- | --- |
| TCP 443 | Portal, API and phone provisioning | Everyone who uses them |
| TCP 80 | Certificates from Let's Encrypt | Anywhere |
| UDP and TCP 5060 | Phones and carriers | Your phones and carriers |
| TCP 5061 | Phones and carriers, encrypted | Your phones and carriers |
| UDP 16384 to 32768 | The sound of calls, and faxes | Your phones and carriers |
| TCP 22 | SSH | Your own address only |
| TCP 25 | Only to send faxes by email | Anywhere |

Another service on the same public address uses a UDP port between 16384 and 32768? Give Q-PBX
[a smaller range](../../INSTALL.md#the-audio-ports). **Server health** in the platform's portal shows the range in use.

If you also limit traffic **from** the server, allow DNS (53), time (UDP 123), TCP 80 and 443, your mail server's port (often 587), and
SIP and audio to your phones and carriers on any port.

## Next

[Run the installer](run-the-installer.md)

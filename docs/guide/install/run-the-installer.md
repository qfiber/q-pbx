# Run the installer

One command installs everything on the server. It asks three questions and takes 10 to 20 minutes.

| | |
| --- | --- |
| **Who** | Whoever has SSH and `sudo` on the server |
| **Where** | The server's command line |

## Before you start

Go through [What you need](what-you-need.md). The installer checks the DNS records and stops if they do not point at the server.

## 1. Start it

```sh
sudo apt install -y curl
curl -fsSL https://github.com/qfiber/q-pbx/releases/latest/download/install.sh | sudo bash
```

To read the script first, download it, look at it, then run it:

```sh
curl -fsSLO https://github.com/qfiber/q-pbx/releases/latest/download/install.sh
less install.sh
sudo bash install.sh
```

The installer checks the signature of everything it downloads from us, and stops if it is wrong.

## 2. Answer three questions

| Question | Answer |
| --- | --- |
| The domain | The name you made the wildcard record for, without the star: `pbx.example.com` |
| Your email | The first platform admin's |
| Where the master key is kept | `none` keeps it on this server. `aws`, `google`, `azure` or `vault` use a key service you already have. |

**The master key** encrypts every secret Q-PBX stores. With `none` it is in a file on the server that only root can read, which is
the simplest choice. A key service keeps it off the server. In that case the installer shows the key once: store it somewhere safe, because it is the way
back if you lose the service.

SSH stays open only to the address you are connected from. The installer asks for one only when it cannot tell.

## 3. Open the setup link

At the end the installer prints your portal's address and a **setup link**, which works for 48 hours. Open it and go on with
[First sign-in](first-sign-in.md).

> [!TIP]
> Copy `/etc/qpbx-install/answers.env` to a safe place off the server. With it and your backups, a lost server can be rebuilt. It holds secrets, so
> keep it private.

## Common problems

| What you see | What to do |
| --- | --- |
| It stops and lists DNS records | Point them at the server, wait until `dig +short` shows its address, and run the installer again. |
| It stops for another reason | It says why. The details are in `/etc/qpbx-install/install.log`. Fix the cause and run it again: it does not ask what it already knows. |
| The setup link has expired | On the server, as root: `qpbx eval 'QPBX.Release.setup_link("you@example.com")'` prints a new one. |
| SSH stops answering later | Your address has probably changed. In the platform's portal, open **Firewall** and allow the new one with scope SSH. |

## Good to know

- **Without questions:** put the answers in a file and run `sudo bash install.sh --answers my-answers.env --yes`. The
  [install guide on GitHub](../../INSTALL.md) lists every answer.
- **To update later,** use `sudo qpbx upgrade`, not the installer. It checks the server first and goes back by itself if something fails.

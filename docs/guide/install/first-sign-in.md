# First sign-in

The setup link opens your new account: you choose a password, then a second factor. Every account in Q-PBX
starts this way, for platform admins and for organizations.

## 1. Choose a password

Open the setup link and enter a password of at least 12 characters, twice. The link works for 48 hours. A newer link cancels the older one.

## 2. Set up two-factor authentication

Choose one:

- **An authenticator app,** such as Google Authenticator, Microsoft Authenticator or 1Password. Scan the code with the app, then enter the 6 digits it shows.
- **A passkey:** press **Set up a passkey** and use your phone, computer or a security key.

## 3. Save the recovery codes

The page shows recovery codes **only now**. Each one signs you in once if you lose your phone. Save them somewhere other than that phone, tick the box and
press **Continue**.

A platform admin now sees [the welcome page](welcome-page.md). An organization's admin sees the organization's dashboard.

## Signing in later

| Account | Address |
| --- | --- |
| Platform admin | `https://portal.pbx.example.com/platform` |
| Organization admin or user | `https://portal.pbx.example.com` |

## Common problems

| What you see | What to do |
| --- | --- |
| "This setup link is invalid or has expired" | Ask an admin for a new one. The first platform admin makes one on the server, as root: `qpbx eval 'QPBX.Release.setup_link("you@example.com")'` |
| "That code is not valid" | Wait for the app's next code. If none works, set the clock of the phone to automatic. |
| "Too many failed attempts from your network" | Wait for the time shown. On the server, as root: `qpbx eval 'QPBX.Release.unblock_sign_in("203.0.113.4")'` with your address. |
| Your phone is lost | Use a recovery code. Without one, another admin can press **Reset 2FA** next to your account. |
| The only platform admin lost phone and codes | On the server, as root: `qpbx eval 'QPBX.Release.reset_two_factor("you@example.com")'` |
| The platform pages answer "Not Found" | They are limited to certain addresses, and yours is not one of them. See **Platform > Firewall**, scope Admin pages. |

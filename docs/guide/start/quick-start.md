# Quick start

The shortest way from an empty server to a call between two extensions. No carrier or phone number is needed.
Each step links to the page with the details.

## 1. Install

1. Take a server with a fresh Debian 13 and a public IP address.
2. In your domain's DNS, point `*.pbx.example.com` at it (your own domain in place of `pbx.example.com`).
3. On the server, run:

```sh
sudo apt install -y curl
curl -fsSL https://github.com/qfiber/q-pbx/releases/latest/download/install.sh | sudo bash
```

It takes 10 to 20 minutes and ends with a setup link.
Details: [What you need](../install/what-you-need.md), [Run the installer](../install/run-the-installer.md).

## 2. Set up the platform

1. Open the setup link, choose a password and set up two-factor authentication. See [First sign-in](../install/first-sign-in.md).
2. Accept the terms and choose your country on [the welcome page](../install/welcome-page.md). The other steps can wait.
3. **Plans > New plan**: enter a name and save. See [Create a plan](../platform/create-a-plan.md).
4. **Organizations > New organization**: enter the company and its first admin, which can be you. Copy the setup link the page shows. See
   [Create an organization](../platform/create-an-organization.md).

## 3. Make two extensions

1. Open the organization's setup link in a private browser window and set up that account.
2. **Extensions**: create `101` and `102`.
3. Open each one, press **Add device**, and copy the login and password.

Details: [Add an extension](../organization/add-an-extension.md).

## 4. Call

1. Enter each login in a phone or an app. See [Connect a SIP phone or app](../phones/connect-a-phone.md).
2. Call `*43`. You should hear yourself.
3. Call `102` from `101`.

## Next: outside calls

Do these in order:

1. [Add a carrier](../platform/add-a-carrier.md)
2. [Add phone numbers](../platform/add-numbers.md)
3. [Set up emergency calls](../platform/emergency-calls.md)
4. [Choose where a number's calls go](../organization/number-routing.md)
5. [Add an outbound route](../organization/outbound-routes.md)
6. [Allow outside calls](../organization/who-can-call-what.md): **a new organization cannot call outside until you do this**
7. [The go-live checklist](../platform/go-live-checklist.md)

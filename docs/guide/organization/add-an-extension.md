# Add an extension

An extension is a short internal number, such as 101, for a person or a room. It rings every phone
and app you add to it. Extensions need no carrier and no phone number: they can call each other at once.

| | |
| --- | --- |
| **Who** | An organization's admin |
| **Where** | The organization's portal > **Extensions** |

> [!IMPORTANT]
> There is no Extensions page on the platform's portal (`/platform`), where the server is managed.
> Extensions belong to an organization, and are made in that organization's own portal (`/app`).

## Before you start

You need an organization and an account that is its admin. A platform admin creates both under
**Platform > Organizations > New organization**. The new admin gets a setup link by email, and the
page shows it too.

If you are both the platform admin and the organization's admin, open the setup link in a private browser
window. You then stay signed in to both portals.

## 1. Create the extension

1. Open **Extensions**. The form is at the bottom of the page, under **New extension**.
2. Enter a **Number**: 2 to 6 digits, not starting with 0. For example `109`.
3. Enter a **Name**. Colleagues see it when this extension calls them. For example `Front office`.
4. Press **Create**. The new extension's own page opens.

![The Extensions page, with the New extension form at the bottom](../images/extensions.webp)

## 2. Add a device

An extension has nothing to ring until it has a device: a desk phone, an app on a computer or a mobile. Each
device has its own login, so a lost phone can be removed without touching the others.

1. On the extension's page, find **Devices**.
2. Enter a **Label** that tells the devices apart: small letters and digits only, such as `desk` or `mobile`. It becomes
   part of the login: `109-desk`. Left empty, the login is `109`.
3. Choose the **Kind**: desk phone, softphone, mobile app or analog adapter (ATA).
4. For a desk phone that sets itself up, enter its **MAC**, printed on the sticker under the phone. Otherwise leave
   it empty.
5. Press **Add device**.

The login appears at the top of the devices. **Copy the password now: it is shown only once.** If you lose it, press
the key button in the device's row to make a new one.

![A new device's SIP user, password and domain, shown once](../images/device-login.webp)

## 3. Connect the phone

Enter these in the phone or app. The names differ a little between makers.

| In the phone | Value |
| --- | --- |
| User name, also called login or authentication ID | The **SIP user**, for example `109-desk` |
| Password | The **Password** |
| Domain, also called SIP server or registrar | The **SIP domain**, for example `lakeside.pbx.example.com` |
| Outbound proxy | The **Outbound proxy**, if the portal shows one |
| Transport and port | TLS and 5061 if the phone supports it, otherwise UDP or TCP and 5060 |

## Check that it works

1. The device's **Status** changes to **Online**, without reloading the page.
2. Call `*43` from the phone. This is the echo test: you hear your own voice.
3. Add a second extension with a device, and call one from the other.

If all three work, the extension is ready for internal calls.

## Common problems

| What you see | What to do |
| --- | --- |
| "must be 2 to 6 digits, not starting with 0" | Choose another number, such as `101`. |
| "is already in use" | An extension, ring group, queue, conference room, paging group, speed dial or parking place has this number. |
| "is an emergency number" | That number reaches the emergency services in your country, so it cannot be an extension. |
| "the plan allows ... extensions" | The organization's plan is full. A platform admin can raise the limit under **Platform > Plans**. |
| The device stays **Offline** | Check the user name, including the label (`109-desk`, not `109`), then the domain. Make a new password if unsure. |
| It was online, and now nothing connects | Repeated wrong passwords ban a phone for a while. A platform admin can lift it under **Platform > SIP and fax email protection > Active bans**. |
| It registers, but there is no sound | The audio ports, UDP 16384 to 32768, are closed on the way to the server. |

## Good to know

- **Many at once:** **Import from CSV**, at the top of the Extensions page, creates them from a spreadsheet.
- **On the extension's page** you also set do not disturb, forwarding, follow me and the caller ID shown on outside calls. **Voicemail** is
  a button at the top.
- **A user is not an extension.** A user signs in to the portal; an extension rings. Link the two under **Users**, and
  that person sees their own voicemail and calls.
- **Calls to outside numbers** need a carrier, a phone number and an outbound route as well.

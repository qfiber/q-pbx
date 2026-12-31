# Connect a SIP phone or app

Any standard SIP phone or app works with Q-PBX. You need the login of a device, which an organization's admin makes on the extension's page.

| | |
| --- | --- |
| **Who** | Anyone with a device's login |
| **Where** | The phone or app |

## Before you start

[Add an extension](../organization/add-an-extension.md) and a device on it. Have the **SIP user**, **Password** and **SIP domain** ready. Make one device
for each phone: two phones should not share a login.

## Settings

| Setting | Value |
| --- | --- |
| User name, login, authentication ID | The **SIP user**, such as `109-desk`. If there are several such fields, enter it in all of them. |
| Password | The device's password |
| Domain, SIP server, registrar | The **SIP domain**, such as `lakeside.pbx.example.com` |
| Outbound proxy | Empty, unless the portal shows one |
| Transport | **TLS**, or else TCP or UDP |
| Port | `5061` for TLS, `5060` for TCP and UDP |
| Media encryption (SRTP) | On, when the transport is TLS |
| Display name | Anything you like |
| STUN | Off |

> [!IMPORTANT]
> The user name is **not** just the extension number when the device has a label. It is `109-desk`, not `109`.

## Which transport?

Use **TLS** when the phone supports it: passwords and call details are then encrypted on the way. Some networks and routers also change or block plain SIP
on port 5060, and TLS avoids that.

If TLS does not connect, try TCP. When that works, the phone probably does not trust the server's certificate: update its firmware.

## Check that it works

1. The phone shows that it is registered.
2. In the portal, the device's status is **Online**.
3. Call `*43`. You should hear yourself.

If not, see [A phone does not register or has no sound](troubleshooting.md).

## Good to know

- **Desk phones** can fetch these settings by themselves. See [Desk phones that set themselves up](desk-phones.md).
- **Mobile apps** need push to ring while they are closed. See [Mobile apps and push](mobile-apps.md).

# A phone does not register or has no sound

Most phone problems have one of a few causes. Start with the symptom and check in the order given.

## The phone does not register

The device is **Offline** in the portal, or the phone shows an error.

1. **The user name.** With a label it is `109-desk`, not `109`.
2. **The domain.** It is the organization's SIP domain, such as `lakeside.pbx.example.com`, not the portal's address.
3. **The password.** If unsure, make a new one with the key button in the device's row, and enter it again.
4. **DNS.** On a computer, `ping lakeside.pbx.example.com` must show your server's address. If it does not, the organization's DNS record is missing.
5. **Ports.** 5060 (UDP and TCP) and 5061 (TCP) must be open at the server's provider.
6. **The transport.** Try TCP with port 5060. If only TLS fails, the phone does not trust the certificate: check [Certificates](../install/certificates.md) and
   update the phone.
7. **A ban.** After several wrong passwords the phone is blocked for a while. A platform admin sees and lifts it under **Platform > SIP and fax email protection >
   Active bans**.

The extension's **Registration history** shows when each phone connected and left.

> [!TIP]
> Add your office's public address under **Office IPs** in the organization's portal. Phones there are then never blocked automatically.

## The call connects, but there is no sound

| Who hears nothing | Usual cause |
| --- | --- |
| Neither side | UDP 16384 to 32768 is closed at the server's provider |
| Neither side, only on outside calls | The server is behind NAT, or the carrier blocks its audio |
| One side only | A router near the phone. Turn off **SIP ALG** in it. |
| Everyone, on every call to one phone | That phone's codecs. Allow G.711 (PCMA, PCMU). |

Call `*43` to test a single phone against the server, without anyone else involved. If you hear yourself, the phone and its network are fine.

## Calls end after about 30 seconds

The phone or its router does not pass on part of the call's messages. Turn off **SIP ALG** in the router, and use TLS.

## The phone goes offline again and again

Its router forgets the connection. Use TLS or TCP, or set the phone to register every 2 minutes.

## It can call colleagues, but not outside

This is not the phone. In the organization's portal, open **Who can call what** and use **Try a number**: it says what is missing. A new organization needs
an [outbound route](../organization/outbound-routes.md) and [a rule](../organization/who-can-call-what.md) first.

## It can call out, but nobody can reach it

- **From outside:** check [where the number's calls go](../organization/number-routing.md).
- **From inside:** check that do not disturb is off and that no forwarding is set on the extension.
- **A mobile app:** it is probably asleep. See [Mobile apps and push](mobile-apps.md).

## See what happened to a call

Open **Calls** in the organization's portal, then the call. It shows the path the call took, why it ended, and the messages exchanged with the phone and the carrier.

## Ask for help

Open an [issue on GitHub](https://github.com/qfiber/q-pbx/issues/new) with your version (`sudo qpbx status`), the phone's model and what you tried. Leave out passwords, phone
numbers and your server's address.

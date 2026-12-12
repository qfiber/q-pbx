# Waking a phone app for calls (UnifiedPush)

For developers of SIP apps. When a call comes for an extension, Q-PBX can wake the extension's
app through [UnifiedPush](https://unifiedpush.org/). The call is dialled at once (an app that is
open and registered rings now); if it reached no phone, Q-PBX waits for the extension to register
again, up to the company's wake-up wait (10 seconds unless changed, 3 to 30), and dials once more.
Meow and NovaDialer do this.

## The push address

The app gives the user its Web Push subscription as JSON, to paste on the device in the portal
(Extensions > the extension > Devices > UnifiedPush) or to send with `PUT /v1/devices/{id}/push`:

```json
{"endpoint": "https://ntfy.example.com/upAbC123?up=1", "keys": {"p256dh": "…", "auth": "…"}}
```

- `endpoint`: the UnifiedPush endpoint, `https://` only, at most 2,048 characters. It must be a
  public address: a push server on a private network needs that network in the installation's
  `qpbx_outbound_allow_cidrs`.
- `p256dh`: the app's P-256 public key, uncompressed (65 bytes), base64url without padding.
- `auth`: a 16-byte secret, base64url without padding.

A push server that answers 404 or 410 has dropped the address: Q-PBX removes it from the device,
and the user pastes the new one.

## The messages

Each message is JSON, encrypted for the app (RFC 8291, `aes128gcm` from RFC 8188, one record of
at most 4 KiB) and posted to the endpoint with `Content-Encoding: aes128gcm`, `Urgency: high` and
`TTL: 30`. There is no VAPID header. The app should drop anything that does not decrypt with its
keys, so a leaked endpoint cannot ring the phone.

A call:

```json
{"v": "1", "type": "call", "callToken": "…", "callerNumber": "+15550100", "callerName": "Ann",
 "sipDomain": "acme.pbx.example.com", "extension": "101-ann", "sentAt": "1765500000000"}
```

The wake-up is over before an INVITE reached the app (once the phone rang, SIP's CANCEL ends the
call instead):

```json
{"v": "1", "type": "cancel", "callToken": "…", "reason": "timeout",
 "sipDomain": "acme.pbx.example.com", "extension": "101-ann", "sentAt": "1765500004000"}
```

- `extension` is the device's own SIP login, for an app with several accounts to find the line.
- `callToken` ties a cancel to its call, and the INVITE carries it as `X-Meow-Push: <callToken>`.
  `callerName` may be empty.
- `reason` is `answered_elsewhere`, `caller_gone` or `timeout`.
- `sentAt` is the server's time in milliseconds since 1970, as text.

## What the app does

On `call`, register the account again at once (start the SIP service if it is not running; on
Android 12 and later, export the UnifiedPush "raise to foreground" service so that the
distributor may lend the app the right to). Q-PBX sends the call to the new registration. On
`cancel`, stop anything shown for that `callToken` (an app that never registered in time).

The server side is `QPBX.Notify.Push.WebPush` and `QPBX.Core.DevicePush`.

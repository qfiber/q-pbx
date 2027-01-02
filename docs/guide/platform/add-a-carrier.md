# Add a carrier

A trunk connects Q-PBX to your carrier, the phone company that sells you numbers and calls. You need one for calls to and from
outside. Every organization on the platform can use it.

| | |
| --- | --- |
| **Who** | A platform admin |
| **Where** | **Platform > Trunks > New trunk** |

## Before you start

Ask your carrier:

| Question | Where it goes |
| --- | --- |
| Do you recognize us by IP address, or do we register with a user name? | **Authentication** |
| The address of your SIP server, its port and transport (UDP, TCP or TLS)? | **Signalling addresses** |
| The user name and password, if we register? | **Registration user** and **password** |
| Is the login name another one than the user name (often called authentication user)? | **Login name** |
| Is the SIP domain another one than the server's address? | **SIP domain** |
| Must the caller (From) be our user name? | **Send the registration user as the caller** |
| Which codecs do you accept? | **Codecs** |
| Do you require encrypted audio (SRTP)? | **Require encrypted audio** |
| Do you support T.38 for fax? | **Fax** |
| May we show any of our numbers as the caller? | **Caller ID** |
| How do you handle emergency calls and the caller's address? | **Emergency calls** |

If the carrier recognizes you by IP address, give it your server's public address.

If your server is behind NAT and the carrier is reached over a private line, where your router has an address of its own, enter that
address under **Our address for this carrier**. Your router must forward SIP (5060, or 5061 for TLS) and the audio ports from that line to
the server. The field is there only on a server behind NAT. Leave it empty for a carrier on the internet.

## Steps

1. Press **New trunk** and give it a name, such as the carrier's.
2. Under **Authentication**, choose **By IP address** or **Registration**. For registration, enter the user and password.
   Leave **Login name** and **SIP domain** empty unless the carrier gave you others. Example: the user is `+15550100116`, the login name
   `+15550100116@carrier.example`, the domain `carrier.example`, and the server `203.0.113.20`, which goes under **Signalling addresses**.
   Tick **Send the registration user as the caller** if the carrier asks for it (voip.ms does); the caller ID then goes beside it.
3. Under **Signalling addresses**, enter the carrier's address, port and transport. If it gave you more than one, press
   **Add address** for each of the others. For calls out, the lowest **Priority** is tried first.
4. Leave **Codecs** as they are (PCMA and PCMU), unless the carrier asks for others: tick G722, G729 or opus. Tick **Require encrypted
   audio (SRTP)** only if the carrier requires it; every address must then use TLS.
5. Under **Fax**, choose **T.38 re-INVITE** if the carrier supports T.38, otherwise **G.711 passthrough**.
6. Under **Caller ID**, keep the first choice unless the carrier accepts only its own number.
7. Under **Emergency calls**, choose what the carrier told you about the caller's location.
8. Press **Save**.

![A new trunk](../images/new-trunk.webp)

## Check that it works

Go back to **Trunks**. Within a minute the status changes from **Checking** to **Up**.

| Status | Meaning |
| --- | --- |
| Up | The carrier answers, or accepted the registration |
| Down | It does not answer, or refused the registration. Hold the pointer over it to see why. |
| Checking | Not known yet |
| Disabled | **Enabled** is not ticked |

**Up** means that the connection works. Calls also need [a number](add-numbers.md) and [an outbound route](../organization/outbound-routes.md).

## Common problems

| What you see | What to do |
| --- | --- |
| **Down**, by IP address | Check the address and port. Ask the carrier whether your server's address is on its list, and whether it answers SIP OPTIONS requests. |
| **Down**, by registration | Check the user, the password and the address, and whether the carrier wants another login name or SIP domain. |
| The trunk is not saved | An address row is empty. Fill it in, or tick **Remove** next to it. |
| Calls in do not arrive | The carrier may send them from an address you have not entered. Add all its signalling addresses. |
| Calls have no sound | Open UDP 16384 to 32768 at your provider. On a private line, check **Our address for this carrier**. |
| The carrier refuses calls out | By registration, it may want your user name as the caller: tick **Send the registration user as the caller**. It may also want another number format. Change it in the [outbound route](../organization/outbound-routes.md). |

## Next

[Add phone numbers](add-numbers.md)

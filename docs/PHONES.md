# Phones that set themselves up

For company admins and whoever installs the phones. A desk phone added with its MAC fetches its
settings from Q-PBX over HTTPS: its account, voicemail, keys, the company phonebook and time zone. The
phone's language is left as it is. Change something in the portal and the phone takes it at its next fetch, or at once with
"Provision now" on the device.

## How it works

1. Add the phone as a device on its extension, with its MAC (on the sticker under the phone) and
   its model. For a DECT base, add each handset as a device with the base's MAC and the handset's
   number (see below).
2. Point the phone at `https://<portal>/prov/` (your portal's name; the device page shows it):
   on the phone's web page, by DHCP option 66, or for Yealink by Yealink's redirection service.
3. The phone fetches its settings. A new MAC may fetch without a password for 7 days; the first
   settings give the phone its own password, and from then on only that phone can fetch them. A
   phone reset to factory settings has lost that password: give the device a new password first,
   which allows 7 more days without one.

Every fetch is listed on the device (when, from where, and whether it was let in).

## DHCP option 66

On the office router, set DHCP option 66 to `https://<portal>/prov/`, then reboot or
factory-reset the phones. Grandstream and Yealink phones take an `https://` address there. The
router's other phones (from other providers) would follow it too: set it only on a network for
your phones, or per phone where the router allows.

## Grandstream

GRP26xx desk phones and HT801/HT802 analog adapters. On the phone's web page, Maintenance >
Upgrade and Provisioning, in the Config File part: Config Upgrade Via HTTPS, Config Server Path
`<portal>/prov` (no `https://`), user name and password empty. Save and Apply, then Provision.

## Yealink

T3x, T4x and T5x desk phones, and W60B and W70B DECT bases.

**By hand:** on the phone's web page, Settings > Auto Provision: Server URL
`https://<portal>/prov/`, User Name and Password empty. Confirm, then Auto Provision Now.

**Without touching the phone: Yealink RPS.** Yealink's Redirection and Provisioning Service sends
a factory-new phone to its provider at its first start. You need an RPS account (ask your Yealink
distributor). In the RPS console, add a server with the URL `https://<portal>/prov/` and no user
name or password, then add each phone's MAC (newer consoles also ask for its serial number) on
that server. Add the phones to Q-PBX first: a phone that arrives within the 7 days gets its
settings without a password. A MAC can be in only one RPS account; if another provider still holds
it, ask them, or Yealink, to release it.

**What a Yealink gets:** account 1 as the device's extension over TLS (5061) with SRTP,
registering every 2 minutes; a cell's two edges as outbound proxy and backup; the voicemail code
and message light; its keys, as many as the model has (a T31 2, a T33 12, a T42U 15, the others
16), each a line, a busy lamp on an extension with its label, or nothing; the company phonebook
as its remote phonebook, refreshed every hour and used for callers' names; the time zone and
summer time. It checks for new settings once a day as well.

**DECT bases:** add one device per handset, all with the base's MAC, each with its handset
number (1 to 10; a W60B has 8). Handset N gets account N: calls to that extension ring it and its
calls go out from it. Handsets have no keys.

The settings come from Yealink's administrator guides. They have not yet been checked on a real
Yealink: if one does not take them, its fetches on the device page show what it asked for, and an
issue with its model and firmware helps.

## Fanvil

X series (X1S, X3U, X4U, X5U, X6U, X7C, X210, X301, X303) and V61 to V65 desk phones.

**By hand:** on the phone's web page, the Auto Provision page: server address
`https://<portal>/prov`, protocol HTTPS, user name and password empty. Save, then provision now
(or reboot the phone).

**Without touching the phone: Fanvil FDPS.** Fanvil's redirection service sends a factory-new
phone to its provider. Ask Fanvil for an FDPS account; in it, add a server whose address is
`https://<portal>/prov`, assign each phone's MAC to it, then reboot or factory-reset the phone.
As with Yealink, add the phones to Q-PBX first. Fanvil phones read DHCP option 66 too; that they
take an `https://` address there is not confirmed yet.

**What a Fanvil gets:** account 1 as the device's extension over TLS 1.2 (5061) with SRTP,
registering every 2 minutes, keep-alive every 20 seconds; a cell's two edges as proxy and backup;
the voicemail code; its keys, as many as the model has (an X1S or X3SG 2, an X3U or X303 3, an X301
none, a V61 12, the others 16), each a line, a busy lamp on an extension with its label, or
nothing; the time zone and summer time. It checks for new settings once a day.

Not yet: the company phonebook on Fanvil phones (the names its settings take are not known yet), and the V66 and V67, which lay out their settings differently. The settings come from
Fanvil templates in other open-source PBXs and have not been checked on a real Fanvil.

## Poly

VVX phones (UC Software 5 and 6: VVX 150, 250, 350, 450, 201, 301, 311, 401, 411, 501, 601) and
Edge E phones (E100 to E550). Not yet: Edge B, which takes another format.

**By hand:** on the phone's web page, Settings > Provisioning Server: Server Type HTTPS, Server
Address `https://<portal>/prov`, user name and password empty. Save; the phone reboots and
fetches its settings.

**Without touching the phone:** DHCP option 66 (or option 160, which Poly phones try first) set to
`https://<portal>/prov`, or Poly's zero touch service (in Poly Lens): assign the phone's MAC to
that address there. As with the other brands, add the phones to Q-PBX first.

**What a Poly gets:** account 1 as the device's extension over TLS (5061) with SRTP offered,
registering every 2 minutes, keep-alive every 20 seconds; a cell's two edges as its first and
second server; the voicemail code and message light; its keys, as many as the model has (a VVX
150 or 201 2, a 250 4, a 301, 311 or 350 6, a 4xx or 501 12, an Edge E100 8, the others 16), each a
line, a busy lamp on an extension with its label, or nothing (changing keys reboots the phone);
the company phonebook as its contact directory; the time zone and summer time. It checks
for new settings once a day.

The phone takes its provisioning password from its first settings and reboots once to use it.
Not yet known: whether Poly phones trust the certificate of the portal (a Let's Encrypt one may
need a newer firmware). The settings come from Poly's administrator guides and have
not been checked on a real Poly.

## Cisco (multiplatform firmware)

Cisco desk phones on multiplatform firmware (MPP, "3PCC"): 6821 to 6871, 7811 to 7861 and 7832,
8811 to 8865, and the 9800 series. Phones on Cisco's enterprise (CUCM) firmware need converting to
multiplatform firmware first.

**By hand:** on the phone's web page (Admin Login, advanced), Voice > Provisioning: Profile Rule
`https://<portal>/prov/$MA.xml` (`$MA` is the phone's MAC, filled in by the phone). Submit; the
phone fetches its settings and resyncs.

**Without touching the phone:** DHCP option 160 (or 66) set to `https://<portal>/prov/$MA.xml`.
Cisco's own cloud redirect needs a service provider agreement with Cisco. As with the other
brands, add the phones to Q-PBX first.

**What a Cisco gets:** line 1 as the device's extension over TLS (5061) with SRTP offered,
registering every 2 minutes, keep-alive every 20 seconds; a cell's two edges as its outbound
proxy and the alternate; the voicemail code; its line keys, as many as the model has (a 6821 or
7821 2, a 6841 to 6861, 7841 or 9841 4, a 6871 or 9851 6, an 8800 or 9861 10, a 7861 16), each the
line, a busy lamp on an extension with its label (a press calls it), or nothing; the company
phonebook as a directory; the time zone and summer time. It checks for new settings once a day,
with its own provisioning password from then on.

Not yet known: whether Cisco phones trust the certificate of the portal (a Let's Encrypt one may
need a newer firmware), and whether the 9800 series takes the directory. The settings come from
Cisco's administration and provisioning guides and have not been checked on a real Cisco.

## Snom

D series desk phones (D120 to D865) and M series DECT bases (M300, M700, M900).

**By hand:** on the phone's web page, Advanced > Update: Setting URL `https://<portal>/prov/`.
Save and reboot; the phone fetches its settings.

**Without touching the phone:** Snom's redirection service (SRAPS, free for Snom customers):
add the phone's MAC and give it a provisioning profile with the URL `https://<portal>/prov/`. A
DECT base also takes it from DHCP option 66. As with the other brands, add the phones to Q-PBX
first.

**What a desk phone gets:** its first identity as the device's extension over TLS (5061) with
SRTP offered, registering every 2 minutes, keep-alive every 20 seconds; a cell's two edges as its
outbound proxies; the voicemail code; its function keys, as many as the model has (a D120 to
D150 2, a D717 3, a D713 4, a D315 or D712 5, a D375 12, the others 16), each the line, a busy
lamp on an extension with its label (a press picks up a call ringing there), or nothing; the
company phonebook as its remote directory (firmware 10.1.178 or later), refreshed hourly; the
time zone as Snom's code for it. It checks for new settings once a day, with its own
provisioning password from then on.

**A DECT base:** add each handset as a device with the base's MAC and its handset number. Each
handset gets its extension on its own slot over TLS with SRTP; slots without a handset are
switched off. Pair the handsets with the base as usual. No phonebook or keys for handsets yet.

Not yet known: whether Snom phones trust the certificate of the portal (a Let's Encrypt one may
need a newer firmware), and which login a desk phone sends when it fetches its settings. The
settings come from Snom's documentation and other open-source PBXs' templates and have not been
checked on a real Snom.

## Unify (Siemens) OpenStage and OpenScape Desk Phone IP

OpenStage 15, 40, 60 and 80 and OpenScape Desk Phone IP 35G and 55G (and CP phones), on SIP
firmware (not HFA). These phones do not download a file: they talk to a provisioning service
(Unify calls it DLS), and Q-PBX answers as one.

**By hand:** on the phone's menu or web page (Admin), Network > Update service (DLS): DLS address
your portal's name, DLS port 443. The phone contacts Q-PBX and takes its settings.

**Without touching the phone:** DHCP option 43 for the vendor class `OptiIpPhone`, with
sub-option 1 `Siemens`, 3 `sdlp://<portal>:443` (and 2, the voice VLAN, if you use one). As with
the other brands, add the phones to Q-PBX first.

**What it gets:** the device's extension as its account over TLS (5061), registering every 2
minutes; a cell's first edge as its outbound proxy; the voicemail code; its keys, as many as the
model has (an OpenStage 40 6, a 60 8, an 80 9), each a busy lamp on an extension with its label
(a press picks up a call ringing there) or nothing (line keys stay as they are); the time zone.
These phones send no password of their own, so Q-PBX gives the SIP password only once, at the
phone's first contact after it was added; for a phone that was reset, give the device a new
password, which lets it take it again.

Not yet known: whether these phones connect with the TLS settings Q-PBX accepts (only recent
firmware, V3R5, is likely to), the settings for SRTP and for summer time. The setting names come
from another open-source PBX that drove these phones; Unify's developer guide could not be had,
and nothing has been checked on a real phone yet.

## Alcatel

The SP2503G (made on Fanvil's design, with the same file format), set by hand to `https://<portal>/prov` on its web page (Auto Provision).

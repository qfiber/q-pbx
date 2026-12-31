# Desk phones that set themselves up

A desk phone can fetch its settings from Q-PBX: its account, voicemail, keys, the company phonebook and the time zone. You enter one address
in the phone, and no passwords.

| | |
| --- | --- |
| **Who** | An organization's admin, and whoever installs the phones |
| **Where** | The extension's page > **Devices**, then the phone |

## Which phones

| Brand | Models |
| --- | --- |
| Grandstream | GRP26xx, and HT801 and HT802 adapters |
| Yealink | T3x, T4x and T5x, and W60B and W70B DECT bases |
| Fanvil | X series and V61 to V65 |
| Poly | VVX and Edge E |
| Cisco | 6800, 7800, 8800 and 9800 series, on multiplatform (MPP) firmware |
| Snom | D series, and M series DECT bases |
| Unify | OpenStage and OpenScape Desk Phone IP, on SIP firmware |

> [!NOTE]
> We have checked Grandstream on real phones. The other brands follow their makers' documentation and have not been tried on real phones yet. If one gives you
> trouble, tell us its model and firmware. You can always [enter the settings by hand](connect-a-phone.md).

Another brand works too, set up by hand.

## 1. Add the phone in the portal

Do this **before** you touch the phone:

1. Open the extension and find **Devices**.
2. Enter the phone's **MAC**, printed on the sticker under it, and its **Model**.
3. Press **Add device**.

For a DECT base, add one device for each handset, all with the base's MAC, and choose the handset's number under **DECT handset**.

## 2. Point the phone at Q-PBX

Open the phone's own web page by entering its IP address in a browser. The extension's page has your exact address under **Phones that set themselves up**. In this
table, `portal.pbx.example.com` stands for it. Leave the user name and password empty.

| Brand | Where on the phone | Enter |
| --- | --- | --- |
| Grandstream | Maintenance > Upgrade and Provisioning > Config File: via HTTPS | `portal.pbx.example.com/prov` |
| Yealink | Settings > Auto Provision > Server URL | `https://portal.pbx.example.com/prov/` |
| Fanvil | Auto Provision, protocol HTTPS | `https://portal.pbx.example.com/prov` |
| Poly | Settings > Provisioning Server, type HTTPS | `https://portal.pbx.example.com/prov` |
| Cisco | Voice > Provisioning > Profile Rule | `https://portal.pbx.example.com/prov/$MA.xml` |
| Snom | Advanced > Update > Setting URL | `https://portal.pbx.example.com/prov/` |
| Unify | Network > Update service (DLS), port 443 | `portal.pbx.example.com` |

Save, then use the phone's button to provision now, or restart it.

**For many phones,** set DHCP option 66 on the office router to `https://portal.pbx.example.com/prov/` and restart them. Cisco phones need the address from the
table, and Unify phones use option 43. Every phone on that network will follow the option, so use it only where all the phones are yours.

## 3. Check that it works

In the device's row, **Provisioning** changes from "Waiting for the phone" to "Set up", and the status to **Online**.

## Set the phone's keys

Press the keys button in the device's row. Each key can show whether a colleague is free, ringing or on a call, and calls them when pressed. Then press
**Provision now**, or the phone takes the change within a day.

## Common problems

| What you see | What to do |
| --- | --- |
| It keeps "Waiting for the phone" | The phone has not asked yet. Check the address in the phone and that the phone reaches the internet. |
| "Never fetched; the first-fetch time is over" | A new phone has 7 days to fetch its settings. Press the key button for a new password, which allows 7 more. |
| "the phone sent no password" | The phone was reset to factory settings. Press the key button for a new password, then provision again. |
| It is set up but **Offline** | See [A phone does not register or has no sound](troubleshooting.md). |

Details for each brand, with each one's own service for sending new phones to Q-PBX: [Phones on GitHub](../../PHONES.md).

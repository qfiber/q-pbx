# The two portals

Q-PBX has one portal for the server and another for each organization. When a page in this documentation is not in your menu, you are
most likely in the other portal.

| | Platform | Organization |
| --- | --- | --- |
| **Address ends in** | `/platform` | `/app` |
| **For** | Whoever runs the server | The company that uses the phones |
| **Signs in at** | `https://portal.pbx.example.com/platform` | `https://portal.pbx.example.com` |
| **Holds** | Plans, organizations, carriers, phone numbers, emergency routes, server health | Extensions, phones, users, menus, call routing, voicemail, recordings |

In these pages, `pbx.example.com` stands for your own domain.

## Which portal do I need?

| I want to | Portal |
| --- | --- |
| Add an extension or a phone | Organization > **Extensions** |
| Invite a colleague | Organization > **Users** |
| Choose where a phone number rings | Organization > **Numbers** |
| Let people call outside | Organization > **Outbound routes** and **Who can call what** |
| Connect a carrier | Platform > **Trunks** |
| Add a phone number | Platform > **Numbers** |
| Set up emergency numbers | Platform > **Numbering** |
| Create a company | Platform > **Organizations** |
| Change a company's limits | Platform > **Plans** |

## Who can sign in

- **Platform admins** sign in to the platform. They cannot open an organization's portal with that account.
- **Organization admins** set up everything in their own organization.
- **Organization users** see only their own extension: voicemail, calls and forwarding.

Each account has its own email, password and second factor.

## If you are both

In a small installation one person often has both accounts. Sign in to one of them in a normal browser window, and to the
other in a private window. You then stay signed in to both.

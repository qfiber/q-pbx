# Create an organization

An organization is one company with its own portal, extensions and users. You create it together with its first admin, who then sets up
the phones.

| | |
| --- | --- |
| **Who** | A platform admin |
| **Where** | **Platform > Organizations > New organization** |

## Before you start

- [Create a plan](create-a-plan.md).
- Set the country, on the welcome page or under **Platform > Numbering**.
- If your DNS has no wildcard record, add one for this organization now. See [What you need](../install/what-you-need.md#a-domain).

## Steps

1. Enter the **Organization name**, as people should see it.
2. Enter the **SIP domain name**: small letters, digits and hyphens, such as `lakeside`. Its phones will use
   `lakeside.pbx.example.com`. **It cannot be changed later.**
3. Choose the plan, time zone and language.
4. Under **First organization admin**, enter a name and an email. This can be you.
5. Press **Create organization**.

![The New organization page](../images/new-organization.webp)

The admin gets an email with a setup link. The page shows the same link, so you can go on when email is not set up yet.

> [!IMPORTANT]
> The new admin's account is a separate one from yours, also with the same person behind it. Extensions are added there, not here. If you are both, open the
> link in a private browser window. See [The two portals](../start/two-portals.md).

## Check that it works

1. The organization is in the list under **Organizations**.
2. Open it. If a message about its certificate shows, follow it: phones cannot connect securely before that.
3. The admin opens the setup link and sees the organization's dashboard.

## Common problems

| What you see | What to do |
| --- | --- |
| "Create a plan first." | [Create a plan](create-a-plan.md). |
| "Set the number format first." | Choose your country under **Platform > Numbering**. |
| The setup link has expired | Open the organization and press **New setup link** next to the admin. |
| The email did not arrive | Use the link on the page, then check **Platform > Settings > Outgoing email** with a test email. |

## Good to know

**Suspend** stops an organization's sign-in and calls, except emergency calls. **Delete** removes everything it has, for good.

## Next

[Add an extension](../organization/add-an-extension.md) in the organization's portal, or [Add a carrier](add-a-carrier.md) for outside calls.

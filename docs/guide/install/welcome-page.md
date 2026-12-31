# The welcome page

The platform admin's first sign-in opens seven short steps. Only the first is required. Each step saves by itself, and all the settings can be
changed later.

| | |
| --- | --- |
| **Who** | A platform admin |
| **Where** | It opens by itself at the first sign-in |

## 1. Terms

![The welcome page's first step, the terms](../images/welcome.webp)

Read the license and the terms of use, tick the box and press **Accept and continue**. Nothing else in the platform opens before that. In short:

- Q-PBX is free software under the AGPL-3.0, without any warranty.
- You run the server and are responsible for it: the law on calls and recordings, security and backups.
- Emergency calls depend on your carrier, network and settings. **You must test them.**

Every platform admin accepts the terms once, and again if they change.

## 2. Region and language

Choose your country under **Fill in for a country**. It sets how numbers are dialled and the ring tone callers hear.
Also set the time zone and language that new organizations start with.

> [!IMPORTANT]
> Do not skip the country. You cannot create an organization without it.

## 3. Email

Enter your mail server, its port, a login and the sender's address, then press **Send test email**. Invitations, alerts and voicemail all go
through it. If the test fails, the page shows the mail server's answer.

## 4. Emergency calls

This step only decides whether emergency calls may be **recorded**. Leave it off unless you know that your country's law allows it.

It does not make emergency numbers work. You do that after adding a carrier: [Set up emergency calls](../platform/emergency-calls.md).

## 5. Backups

Choose an S3-compatible store or an SFTP server. Every night the database and files are encrypted and stored there.

1. Enter the store's details. For SFTP, the page shows a key: add it to the authorized keys of the account there.
2. **Save the backup password somewhere off this server.** It is shown only once, and nothing can be restored without it.
3. Press **Turn backups on**. The first backup starts at once.

## 6. Updates

Choose what happens when a new release is out: nothing, a notice, security releases only, or every release at an hour you choose.

## 7. Security

- Choose the human check on the sign-in pages. The built-in one uses no outside service.
- Add a **second platform admin**, so that one lost phone does not lock everybody out.
- If your office has a fixed address, allow the admin pages from there only.

Press **Finish**. Until someone does, or presses **Skip the rest**, the dashboard keeps opening this page.

## Where to change it later

| Setting | Place |
| --- | --- |
| Country and number format | **Platform > Numbering** |
| Email, emergency recording, updates, sign-in check | **Platform > Settings** |
| Backups | **Platform > Server health > Backups** |
| Admins | **Platform > Platform admins** |

## Next

[Create a plan](../platform/create-a-plan.md)

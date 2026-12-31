# Go-live checklist

Go through this list before a company depends on the system. Each line says how to check it, not only what to set.

## The server

- **Health:** everything on **Platform > Server health** is OK.
- **Backups:** the last run on **Server health > Backups** succeeded, and the backup password is stored off the server.
- **Answers file:** a copy of `/etc/qpbx-install/answers.env` is off the server, in a safe place.
- **Email:** a test email from **Platform > Settings** arrived.
- **Second admin:** there are at least two platform admins, or the recovery codes are in a safe place.
- **Alerts:** you get them where you will see them. Check **Notifications**.

## Emergency calls

- **Every emergency number** of your country is under [Emergency routes](emergency-calls.md), with no red warning.
- **The trunk** that carries them is **Up**.
- **Each organization** has a [default location](../organization/locations.md) with a correct address.
- **A test** was made the way the carrier told you.
- **Users know** where emergency calls may not work.

## Calls

Make each of these calls with a real phone, and listen for sound both ways:

- from one extension to another
- from a mobile to each phone number, during opening hours and outside them
- from an extension to a mobile, checking which number it shows
- to an extension nobody answers, checking that voicemail takes it
- a fax each way, if you use fax

## Protection against misuse

- **Plans** have limits on calls at once and on international minutes.
- **Premium prefixes** are [listed](number-formats.md), and premium is not allowed.
- **Who can call what** allows only what people need.
- **Fraud protection:** unless you change it, 20 calls abroad within 10 minutes block an organization's costly calls for a day. Check that this suits you, under **Platform > Fraud protection**.
- **Office addresses** are listed under **Office IPs** in the organization's portal, so that one wrong password does not block a whole office.

## The law

- **Recording:** people are told where the law requires it, and recordings are kept only as long as needed.
- **Emergency calls and numbering** follow your country's rules.

## Moving from another system

Keep the old system running until every check above has passed, and move the numbers last.

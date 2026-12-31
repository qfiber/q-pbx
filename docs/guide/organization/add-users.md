# Add users

A user is a person who can sign in to the organization's portal. Someone who only uses a phone needs an extension, not a user account.

| | |
| --- | --- |
| **Who** | An organization's admin |
| **Where** | The organization's portal > **Users** |

## Two roles

| Role | Can do |
| --- | --- |
| Organization admin | Everything in the organization's portal |
| Organization user | Their own extension only: voicemail, calls, forwarding, do not disturb |

Give the admin role only to people who need it, and to at least two of them.

## Steps

1. Under **Invite a user**, enter a name and an email.
2. Choose the role.
3. Choose their **Extension**, if they have one. Without it, a user has nothing to see.
4. Press **Invite**.

They get an email with a link, valid for 48 hours, to choose a password and set up two-factor authentication. See [First sign-in](../install/first-sign-in.md).

## Changes later

Each row in the list has what you need:

| To | Use |
| --- | --- |
| Give someone another extension | The **Extension** list in their row |
| Send a new invitation, or let them choose a new password | **New setup link** |
| Help someone who lost their phone | **Reset 2FA** |
| End their sessions on every computer | **Sign out everywhere** |
| Stop someone signing in, and keep the account | **Disable** |
| Remove the account | **Remove** |

Removing a user does not remove the extension: the phone still works. When someone leaves, also give their extension's devices a new password or remove them.

## Good to know

If your company uses Microsoft Entra ID, Google or another identity provider, people can sign in with that account. See **Single sign-on** in the portal.

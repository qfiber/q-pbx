# Single sign-on (#92)

A company's people sign in to the portal with their work account, through its own OpenID Connect
provider: Microsoft Entra ID, ADFS, Google, Okta, Keycloak or another. The provider does the
second factor for them. Phones are not affected: devices keep their SIP passwords.

## Set it up

An organization admin opens **Single sign-on** (`/app/single-sign-on`):

1. Copy the redirect address shown there and register a *web application* with it at the provider.
2. Fill in the issuer address, client ID, client secret and the company's email domains, and save.
   Saving reads the provider's endpoints; its address must be public and HTTPS.
3. Give people the sign-in link shown (`/sso/<company>`). The company's own address and a browser
   that has used it once also show the button on the login page.

| Provider | Issuer address | Groups |
| --- | --- | --- |
| Entra ID | `https://login.microsoftonline.com/<tenant id>/v2.0` (not `common`) | Token configuration > add groups claim; the values are object IDs. Past 200 groups per person choose "Groups assigned to the application" |
| ADFS | `https://<server>/adfs` | A rule sending group names as `groups`, and the email address or UPN |
| Google | `https://accounts.google.com` | Not sent. Only accounts of the company's own Workspace are let in |
| Okta | `https://<company>.okta.com` | A groups claim in the application's OpenID Connect settings |
| Keycloak | `https://<server>/realms/<realm>` | A group membership mapper named `groups` |

The redirect address changes when the portal gets an own domain: register the new one then.

## Rules

- A provider opens accounts of its own company only. A person is matched by the provider's ID for
  them; the first time by email, which must be in the listed domains and not marked unverified.
  Changing the issuer or client ID matches everyone by email again.
- No account yet: one is made as an organization user (can be switched off).
- **Roles from groups**, when admin groups are set, are applied at each sign-in; the last admin is
  never demoted. With user groups set, anyone in neither list is refused.
- **Users sign in this way only**: organization users' passwords and setup links stop working.
  Admins keep their password and second factor, the way in when the provider is down. Without it,
  both ways work.
- Only the company's own admins set this up, in the portal: not its reseller, not an API key (who
  sets the provider can sign in as anyone in the company).
- Every sign-in, refusal (with its reason) and change is in the audit log.

## Directory sync (SCIM 2.0)

On the same page, once single sign-on is set up, **Directory sync** makes a token (shown once) for
the directory, which then adds, changes, disables and removes users by itself:

| Directory | Where | Settings |
| --- | --- | --- |
| Entra ID | Enterprise application > Provisioning > Automatic | Tenant URL as shown on the page with `?aadOptscim062020` added, the token as Secret Token; turn group provisioning off |
| Okta | Application > Provisioning > SCIM | The base address, unique identifier `userName`, HTTP Header with the token; push of new users, profile updates |
| Others | | `<portal>/scim/v2`, a bearer token |

- Someone disabled in the directory is signed out at once and cannot sign in, by password either.
  An admin can do the same on **Users** (`active` in `PATCH /v1/users/:id`).
- The directory reaches only users whose email is in the company's domains; one the company already
  had with that email is taken over. The last admin who can sign in is never disabled or removed.
- It never sets a role: groups do, at sign-in. No email is sent to users it adds.
- Phones are not affected: a disabled person's devices keep working until an admin removes them.
- Turned on without **Create an account at the first sign-in**, only people the directory sent come in.
- `/scim/v2/Users` (GET with `attribute eq "value"`, POST, PUT, PATCH, DELETE),
  `ServiceProviderConfig`, `ResourceTypes`, `Schemas`; `Groups` is always empty. Limited to the
  platform's API requests a minute.

## Limits

- Without directory sync, someone disabled at the provider cannot sign in again, but a session
  already open lasts until it ends. Disable them on **Users**.
- Platform and reseller admins sign in with a password. ID tokens signed with RS256 or ES256.

## Steps

| Step | What | State |
| --- | --- | --- |
| S-1 | Sign-in with OpenID Connect, as above | Done 2026-12-24, checked with Keycloak in the lab |
| S-2 | SCIM 2.0: the directory creates, changes and disables users | Done 2026-12-24, checked with the requests Entra ID and Okta document; not yet from those services |

Done when: a person of a real provider (Keycloak in the lab) signs in, gets their role from a group,
and loses their session at once when the directory disables them: `lab/done-when/sso.mjs`.

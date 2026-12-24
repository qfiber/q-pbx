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

## Limits

- Someone disabled at the provider cannot sign in again, but a session already open lasts until it
  ends by itself. Sign them out on **Users**. SCIM will do it at once.
- Platform and reseller admins sign in with a password. ID tokens signed with RS256 or ES256.

## Steps

| Step | What | State |
| --- | --- | --- |
| S-1 | Sign-in with OpenID Connect, as above | Done 2026-12-24, tested against a simulated provider; a real one still to try |
| S-2 | SCIM 2.0: the directory creates, changes and disables users (and their extensions) | Open |

Done when: a person of a real provider (Keycloak in the lab) signs in, gets their role from a group,
and loses their session at once when the directory disables them.

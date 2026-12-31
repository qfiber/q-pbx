# Add phone numbers

These are the numbers people call from outside, also called DIDs. You get them from your carrier, add them here and give each to an
organization. An extension such as 101 is not one of them: it is made in the organization's portal.

| | |
| --- | --- |
| **Who** | A platform admin |
| **Where** | **Platform > Numbers** |

## Before you start

[Add a carrier](add-a-carrier.md), and have the numbers it gave you.

## Steps

1. Under **Add a number**, enter the **Number** in full, with a plus and the country code: `+12125550110`.
2. Choose the **Carrier trunk** it comes in on.
3. Choose the **Organization** that gets it. You can also leave it unassigned and choose later in the list.
4. Leave **Reseller** and **Backup of** empty, unless you need them.
5. Press **Add**.

![The Numbers page on the platform](../images/platform-numbers.webp)

The organization's admin now sees the number under **Numbers** in their own portal and chooses where it rings. **Until they do, calls to
it are refused.** See [Choose where a number's calls go](../organization/number-routing.md).

## Many at once

Press **Import from CSV** at the top of the page.

## Backup numbers

A backup number comes from another carrier and stands in when the first carrier fails. Choose the main number under **Backup of**: calls to both then go to
the same place. Ask the main number's carrier to forward to the backup number when Q-PBX does not answer.

## Common problems

| What you see | What to do |
| --- | --- |
| The number is refused | Write it in full: plus, country code, number, and no leading zero after the country code. |
| Callers hear that the number does not exist | Check that it is in the list exactly as the carrier has it, on the right trunk, and that an organization has it. |
| Calls are refused | The organization has not yet chosen where the number rings. |

## Next

[Set up emergency calls](emergency-calls.md)

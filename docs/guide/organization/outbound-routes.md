# Outbound routes

An outbound route says which carrier takes a call to an outside number. Without one, outside calls cannot go out. Most organizations need a
single route.

| | |
| --- | --- |
| **Who** | An organization's admin |
| **Where** | The organization's portal > **Outbound routes** |

> [!IMPORTANT]
> Three things must allow an outside call: the **plan**, a **route**, and a rule under [Who can call what](who-can-call-what.md). A new organization has no
> route and no rule, so set up both.

## One route for everything

1. Under **New route**, enter a name, such as `All calls`.
2. Choose a **Destination class**. For a route that takes every number, choose Local.
3. Leave **Number prefixes** empty: the route then takes every number.
4. Under **Trunks**, choose your carrier as **Trunk 1**. If you have a second carrier, choose it as **Trunk 2**: it is tried when the first one fails.
5. Press **Save**.

![A new outbound route](../images/outbound-route.webp)

## Several routes

Use more than one when some calls should go through another carrier, for example a cheaper one for calls abroad.

- Enter the prefixes a route is for, with the country code: `+44, +33`.
- Routes are tried from the lowest **Position**. Put the special ones first, and the route for everything last.

## If the carrier wants another number format

Q-PBX sends numbers in full: `+12125550142`. If your carrier wants something else, use **Number changes**:

| The carrier wants | Digits to remove | Prefix to add |
| --- | --- | --- |
| `+12125550142` | 0 | empty |
| `12125550142` (no plus) | 1 | `1` |
| `0012125550142` | 0 | `00` |
| `2125550142` (national) | 1 | empty |
| `02079460123` for `+442079460123` | 2 | `0` |

As soon as you fill in either field, the plus is dropped. The digits to remove are counted after it. A route like this suits numbers of one country only: give
it that country's prefix, and add a second route for calls abroad.

Ask your carrier for an example of a number as it expects it, and compare it with a test call.

## Check that it works

1. Open **Who can call what** and enter an outside number under **Try a number**. The answer names the route and the trunk that would carry it, or what stops it.
2. Call a mobile and check that you hear each other.

## Which number people see

The called person sees the extension's **Outside caller ID**, set on the extension's page. If it is empty, they see the organization's first number. Some
carriers only let you show their own number.

## Next

[Who can call what](who-can-call-what.md)

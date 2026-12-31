# Number formats and destination classes

The number format lets people dial the way they are used to. Destination classes sort outside numbers into kinds, so that a plan can allow
local calls and refuse premium ones.

| | |
| --- | --- |
| **Who** | A platform admin |
| **Where** | **Platform > Numbering** |

## The number format

Choose your country under **Fill in for a country** and press **Save**. That is all most installations need. For the United Kingdom, for example:

| Field | Value | Meaning |
| --- | --- | --- |
| Country code | `44` | |
| National prefix | `0` | `020 7946 0123` is a number in the country |
| International prefixes | `00` | `00 1 212...` is a number abroad |

An organization in another country sets its own under **Number format** in its portal, or you do it for the organization on its page.

## Destination classes

Q-PBX comes with four: **Local**, **Mobile**, **International** and **Premium**. At first it can only tell home from abroad:

- every number in your country is **Local**
- every other number is **International**

> [!WARNING]
> Until you list the prefixes, **your country's premium numbers count as local**, and organizations can call them. List at least those before you go live.

Under **Prefixes**, add a line for each prefix that is something else:

1. **Prefix:** with a plus and the country code, such as `+447`.
2. **Class:** such as Mobile.
3. **Note:** optional.
4. Press **Add**.

The longest matching prefix decides: with `+44` as Local and `+447` as Mobile, `+447700900123` is a mobile number. Your carrier's price list or your
country's numbering plan has the prefixes.

You can add kinds of your own, such as satellite, under **Kinds of numbers**. A new kind has to be ticked in the plans that may call it.

## Special numbers

Short numbers that only exist inside a country, such as directory enquiries, are sent to the carrier as dialled. List your own country's in the number format, and
those of others under **Special numbers in other countries**. `X` stands for any digit: `1XX`.

Emergency numbers do not belong here. They have [their own page](emergency-calls.md).

## Check that it works

In an organization's portal, open **Who can call what** and enter a number under **Try a number**. The answer names the kind of number when the plan refuses it.

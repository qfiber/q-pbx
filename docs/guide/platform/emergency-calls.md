# Set up emergency calls

Emergency numbers such as 112 or 911 do not work until you say which carrier takes them. Do this before anybody relies on
the phones.

| | |
| --- | --- |
| **Who** | A platform admin, then each organization's admin |
| **Where** | **Platform > Numbering > Emergency routes** |

> [!WARNING]
> **You are responsible for emergency calls on your system.** They depend on your carrier, your network and these settings. Test
> them with your carrier, and tell your users where they may not work: in a power cut, for example, or on a phone away from its usual address.

## Before you start

[Add a carrier](add-a-carrier.md), then ask it:

1. Do you accept emergency calls from us, and to which numbers?
2. Do you take the number exactly as dialled, such as `112`? Q-PBX sends it that way.
3. How do you learn the caller's address?
4. How can we test without calling the real emergency service?

## 1. Add the numbers

Under **Emergency routes**, for each emergency number of your country:

1. Enter the **Country code** without a plus, such as `44`.
2. Enter the **Number**, such as `999`.
3. Choose the **Trunk**.
4. Press **Add**.

![Emergency routes on the Numbering page](../images/emergency-routes.webp)

Add **every** number of your country, not just one: the general number, and police, ambulance and fire where they have their own. A
route serves the organizations whose number format has that country code. For organizations in several countries, repeat this for each country.

## 2. Say how the address is sent

Open the trunk and find **Emergency calls**:

| What the carrier says | Choose |
| --- | --- |
| "Send the location with the call" (NG911, NG112, PIDF-LO) | **Sent with the call** |
| "We keep an address for each number" (E911, E112) | **Kept by the carrier for each number** |
| "We do not use it" | **Not sent** |

If the carrier keeps an address for each number, you must also give it those addresses. **Platform > Numbers** has them as a file:
**Addresses for emergency calls (CSV)**.

## 3. Give each organization a location

Each organization's admin adds its addresses. See [Locations and emergency addresses](../organization/locations.md).
Without one, an emergency call goes out but carries no address.

## Check that it works

1. The **Numbering** page shows no red warning "Emergency calls may not go out". The same check is on **Platform > Server health**.
2. In the organization's portal, open **Who can call what** and enter the number under **Try a number**. It must say that it is an
   emergency number and always allowed.
3. Make a real test **the way your carrier told you**. Some have a test number that reads your address back. If yours does, add
   it here as an emergency number too, and remove it after the test.

> [!CAUTION]
> Do not call the real emergency number to test, unless the carrier or the emergency service has agreed to it.

## How emergency calls are treated

- They go out whatever the plan, limits, dial rules and suspension say.
- They show the extension's outside number, or else the organization's first number, so the organization needs at least one phone number.
- For an hour after the call, the service calling back reaches the phone that called first.
- The organization's admins get an alert. Nobody can listen to the call or end it from the portal.
- They are not recorded, unless you turned that on.

## Common warnings

| Warning | What to do |
| --- | --- |
| "Companies in country +... have no emergency route" | Add that country's numbers. |
| "goes through trunk ..., which is down" | Emergency calls cannot go out. Repair the trunk at once, or choose another. |
| "which sends no location, though companies there have locations" | Set how the trunk carries it (step 2). |
| "Company ... has ... inside, also an emergency number" | An extension has that number. Its phones reach the emergency service, not the extension. Give the extension another number. |

## Next

[Number formats and destination classes](number-formats.md), or straight to the [go-live checklist](go-live-checklist.md)

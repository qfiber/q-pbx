# Mobile apps and push

Mobile phones put apps to sleep, and a sleeping app cannot ring. With push, Q-PBX wakes the app when a call comes, waits a moment for it to
connect, and rings it.

| | |
| --- | --- |
| **Who** | An organization's admin, with the person's phone at hand |
| **Where** | The extension's page > **Devices**, then the app |

## Which way?

| App | Way |
| --- | --- |
| NovaDialer or Meow on Android | **UnifiedPush**, described here. Q-PBX wakes the phone directly, and nothing has to be set up on the platform. |
| Meow through its push gateway | A platform admin turns on **Mobile push** under **Platform > Settings**. The organization's admin then follows the **Mobile app** page. |
| Any other SIP app | No push from Q-PBX. It rings only while it is connected, so allow it to run in the background. |

## Set up UnifiedPush

**On the phone**

1. [Connect the app](connect-a-phone.md) and check that it registers. Add its device with the kind **Mobile app**.
2. Install a UnifiedPush distributor, such as ntfy, and open it once.
3. Get the push address from the app:
   - **NovaDialer:** in the settings of **Push Wake-Up**, choose **UnifiedPush**, turn on **Encrypted Web Push** and save. On the Push Wake-Up card, tap **Copy URL**.
   - **Meow:** **Settings > Waking up for calls**, choose **UnifiedPush**, then tap **Push address for your PBX**.

**In the portal**

4. Open the extension. In the device's row, press the **bell** button.
5. Paste what you copied, and press **Save**.

> [!IMPORTANT]
> The text must start with `{"endpoint":` and contain `keys`. An address that starts with `https://` is not enough. In NovaDialer it means that
> **Encrypted Web Push** was off when you copied it.

## Check that it works

Close the app, wait a minute and call the extension. The phone should ring within a few seconds. The app's own **Test** button does not
test the way from Q-PBX.

A desk phone on the same extension rings at once. The app joins it as soon as it has woken, and whichever answers first takes the call.

## Common problems

| What you see | What to do |
| --- | --- |
| "That is not a push address" | Copy it again, as described above. |
| It rings when open, not when closed | In Android's settings, let the app **and** the distributor run without battery limits. |
| It worked, then stopped | The app was reinstalled or the address changed. Copy and save the new one. |
| It rings too late | Raise the time Q-PBX waits for the phone, on the organization's **Mobile app** page. |

## Emergency calls

An app does not know where the phone is. For emergency calls, use the mobile phone's own network.

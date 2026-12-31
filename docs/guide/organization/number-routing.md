# Choose where a number's calls go

When someone calls one of your phone numbers, Q-PBX has to know what should ring. Until you choose, calls to the number are
refused.

| | |
| --- | --- |
| **Who** | An organization's admin |
| **Where** | The organization's portal > **Numbers** |

## Before you start

The number must be in your list. If it is not, ask your platform admin: numbers are added on the platform. See
[Add phone numbers](../platform/add-numbers.md).

## The quick way: one destination

1. Open **Numbers** and find the number.
2. Under **Calls go to**, choose what kind of destination it is, then which one.
3. Press **Save**. The next call goes there.

| Destination | Use it for |
| --- | --- |
| An extension | One person or phone |
| Straight to an extension's voicemail | A line that only takes messages |
| A ring group | Several phones ringing for one team |
| A queue | Callers waiting for the next free person |
| A time condition | One place when open, another when closed |
| An IVR menu | "For sales, press 1" |
| An announcement, then somewhere else | A recording everyone hears first |
| An AI voice agent | An outside voice assistant |
| A fax box | A fax number |
| A conference room | A number people call to join a meeting |
| An outside number | Sending calls to a mobile, for example |

What you choose must exist first. If the list is empty, a link leads to where you create it.

## The visual way: the call flow

Press **Call flow** next to a number to see its whole path as a tree: the opening hours, the menu, and what each key does.

![The call flow of a number](../images/call-flow.webp)

Drag an item from the list onto a branch, or click the item and then the branch. Each change is saved at once.

## A typical setup

1. The number goes to a **time condition**, such as Office hours.
2. When open, it goes to an **IVR menu**.
3. The menu's keys go to a **queue**, a **ring group** and an **extension**.
4. When closed, it goes to a **voicemail**.

Build it from the end: first the extensions, then the groups, then the menu, then the hours. Each step can then choose what already exists.

## Check that it works

Call the number from a mobile. If it does not ring where you expect, open **Calls**, then the call: its path shows every step it took.

## Common problems

| What you see | What to do |
| --- | --- |
| The caller is refused at once | The number has no destination, or a rule under **Who can call in** blocks the caller. |
| The call is not under **Calls** at all | It did not reach the organization. Ask the platform admin to check the number and its trunk. |
| It rings, then ends | Nobody answered and there is nowhere to go next. Turn on voicemail for the extension, or choose where a group's unanswered calls go. |

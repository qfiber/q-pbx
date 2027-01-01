# Move an organization to another cell

A cell is one Q-PBX installation under a shared directory. Move an organization when its cell gets too full, or is to be closed. It keeps its
address, numbers, users, passwords, phones, recordings, voicemail and call records.

| | |
| --- | --- |
| **Who** | A platform admin |
| **Where** | On the directory: **Platform > Organizations**, then **Move** next to the organization |

## Before you start

- Both cells run the same version of Q-PBX.
- The organization's plan is in the new cell. Its reseller, if it has one, is allowed there.
- The new cell has a trunk for the organization's outside calls, and a route for emergency calls in its country.
- You can change the DNS records of your domain.

## Copy it

1. Press **Move** next to the organization, choose the new cell and press **Start copying**. The organization works as always meanwhile. With many recordings
   this can take hours.
2. Add the DNS records that the page lists under **For you to do**, with a lifetime (TTL) of 60 seconds. For now they lead to the **old** cell.
3. Wait until the state is **Copied, works in the old cell** and nothing is listed under **Before it can be switched**. The new cell gets the certificate by itself.

Wait at least an hour after the start before you switch: by then every phone registers each minute, and finds the new cell fast.

## Switch it

1. Under **Switch**, choose the new cell's trunk that takes the place of each trunk listed.
2. Choose when it begins, or leave the time empty to begin now. Take a quiet hour: calls are refused during the pause, except emergency calls.
3. Press **Switch**. The old cell waits for the organization's calls to end, then pauses it for the last changes.
4. When the state is **Moved**, change the DNS records to the **new** cell, as the page now shows. Phones find it within a minute or two.

> [!IMPORTANT]
> Keep the page open during the switch. Until you change the DNS records, phones and people still go to the old cell, which refuses them. A phone has
> no service until it registers in the new cell, not even for emergency calls.

If anything fails before the state is **Moved**, the organization goes on in the old cell, and the page gives the reason. Press **Switch** to try again, or **Cancel the move**.

## Check that it works

1. **Its phones** on the page counts the phones online in the new cell, and names those still missing.
2. Call one of its numbers from outside, and call out from one of its phones.
3. Its people sign in again, at the same address and with the same password.

## Afterwards

- Give the new cell's address to the carriers listed under **For you to do**.
- A phone set up by hand that has the old cell's name as its server must be changed.
- The old cell keeps a locked copy for 7 days (**Platform > Limits**), then deletes it. **Remove it now** deletes it earlier. Backups of the old cell
  hold the organization until they expire.

## Common problems

| What you see | What to do |
| --- | --- |
| "Its plan is not in the new cell." | Wait a few minutes: plans are copied from the directory. Then check under **Platform > Cells** that the cell takes the directory's settings. |
| "The new cell has no certificate for its address yet." | Check that the DNS records exist and lead to the old cell. The reason is shown below the message. |
| "The last try did not switch it" | Read the reason. Often its calls did not end in time: choose a quieter hour, or tick **End its calls after the wait**. |
| "An IP trunk in the new cell already has the address of one of its carriers." | The organization has its own trunk to a carrier that the new cell uses too. Remove one of the two trunks, or let the organization use the cell's trunk. |
| "The cell it came from still has a copy of it." | The organization moved before, and that cell keeps its copy for some days. Press **Remove it now** on the page of the earlier move, and start again once it is gone. |
| Calls still come to the old cell | A DNS record or a carrier still has the old address. |

## Next

Nothing else has to be changed: the month's statement counts the organization once, over both cells.

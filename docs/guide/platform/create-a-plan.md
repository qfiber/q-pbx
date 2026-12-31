# Create a plan

A plan says what an organization may use: how many extensions, how many calls at once and where it may call. Every organization
needs one, also when it is your own company.

| | |
| --- | --- |
| **Who** | A platform admin |
| **Where** | **Platform > Plans > New plan** |

## Steps

1. Press **New plan** and enter a name, such as `Business`.
2. Fill in the limits that matter to you. **An empty limit means unlimited**, and 0 means none.
3. Under **Allowed destination classes**, tick the kinds of numbers these organizations may call.
4. Under **Features**, tick what they get: fax, recording, own brand and so on.
5. Press **Create plan**.

> [!TIP]
> For your own company, a name, the destination classes and the features are enough.

## Destination classes

| Class | Numbers | Ticked in a new plan |
| --- | --- | --- |
| Local | Your own country | Yes |
| Mobile | Mobile numbers, once their prefixes are listed | Yes |
| International | Other countries | Yes |
| Premium | Costly numbers, once their prefixes are listed | No |

If no class is ticked, the organization can call no outside number at all. Emergency numbers always work, whatever the plan says.

Q-PBX does not know your country's mobile and premium prefixes until you list them. Until then they count as local.
See [Number formats and destination classes](number-formats.md).

## Good to know

- A change to a plan applies at once to every organization on it.
- One organization can have its own limits: open it under **Organizations**. Its own values win over the plan's.
- If accounts are ever misused, limits on calls at once and on international minutes keep the bill small. Set them before you go live.
- The organization's admins get a warning as the monthly minutes run out: at 50, 80, 90 and 100% unless you change it.

## Next

[Create an organization](create-an-organization.md)

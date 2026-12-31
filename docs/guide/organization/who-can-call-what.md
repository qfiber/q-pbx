# Who can call what

These rules say which outside numbers people may call. **A new organization has none, so it cannot call outside at all**, except emergency
numbers. Calls between extensions always work.

| | |
| --- | --- |
| **Who** | An organization's admin |
| **Where** | The organization's portal > **Who can call what** |

## Allow outside calls

For most companies one of the buttons next to **Quick start** is enough:

1. Under **Add a rule**, leave **For** on **Everyone**.
2. Next to **Quick start**, press **Allow all outside numbers**.
3. If nobody needs to call other countries, also press **Block calls abroad**.

The rules apply from the next call.

![The Who can call what page](../images/dial-rules.webp)

> [!TIP]
> Allow only what people need. If a phone's password is ever stolen, these rules limit where the thief can call.

## Write your own rule

1. **For:** everyone, a group or one extension.
2. **Allowed** or **Blocked**.
3. **Numbers:** a pattern, written the way you dial it.
4. Press **Add the rule**.

| In a pattern | Means |
| --- | --- |
| `X` | Any digit |
| `Z` | 1 to 9 |
| `N` | 2 to 9 |
| `[2-5]` | One of those digits |
| `.` at the end | Anything after |

The page shows examples of what your pattern matches while you type.

## Which rule wins

1. The extension's own rules first.
2. Then its group's.
3. Then everyone's.

Among those, the most exact pattern wins. The order in which you add them does not matter. A number that no rule allows is blocked.

**Example:** everyone may call all outside numbers except abroad, and the export team may call abroad. Allow all and block abroad for everyone, then make a
group **Export**, add its extensions, and allow abroad for that group.

## Check that it works

Under **Try a number**, choose who is calling, enter a number and read the answer:

| Answer | What to do |
| --- | --- |
| "allowed ... It goes out on the route ..." | Nothing. The call works. |
| "blocked, as no rule allows it" | Add a rule. |
| "not allowed by the plan" | A platform admin has to allow that kind of number in the plan. |
| "but no outbound route carries it" | [Add an outbound route](outbound-routes.md). |
| "is an emergency number: always allowed" | Nothing. No rule can block it. |

## Good to know

A rule can apply only during certain hours, or ask for a PIN before the call goes out.

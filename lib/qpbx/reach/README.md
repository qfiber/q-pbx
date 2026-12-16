# Reach (`QPBX.Reach`)

**Purpose:** calls the system places for a company whose own software asks for them; whoever
answers gets one of the company's IVR menus (#40). The company records and builds the menu
itself; nothing here speaks or knows what the call is about. This area keeps the calls (table
`reach_calls`), checks what is asked and records what came of it. Telephony places them
(`QPBX.Telephony.reach_call/3`); as with faxes, Telephony uses this area and not the other way.

**Public API:**
- `submit(scope, attrs, actor)` (through `QPBX.Telephony.reach_call/3`, which also refuses
  emergency numbers and a recording that is not the company's): `number` (as dialled or E.164),
  `ivr_id`, and optionally `from_number` (one of the company's numbers; default its first),
  `prompt_id` (played instead of the menu's greeting), `ring_seconds` (10 to 120, default 45),
  `external_id` (the company's reference; unique among its calls not done). `{:error, :no_reach}`
  without the plan's `reach` feature. Audited `reach.call`.
- `waiting(id)`, `step(id, type, data)`, `open(before)`: for call control (`placed`, `answered`,
  `key`, `connected`, `ended`). A step of a call that is done does nothing.

`status`: waiting, ringing, answered, done. `outcome` once done: `answered`, `no_answer`, `busy`,
`failed` (a carrier or server failure) or `refused` (a dial rule, no route, the plan, fraud
protection); `reason` is the cause or the rule.

**Events emitted:** `ReachEvent` (webhooks and stream `reach.placed|answered|key|connected|ended`).

**Gotchas:**
- `connected` names the extension or outside number; a ring group or a queue is `other`, as in
  `call.answered`.
- No calling hours, do-not-call list, retries or pacing yet: #44. No list in the portal or API: #45.
- Lab check: `lab/done-when/reach.py <vm-ip> <backup-ip>`; call suite section `reach`.

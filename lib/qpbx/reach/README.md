# Reach (`QPBX.Reach`)

**Purpose:** calls the system places for a company whose own software asks for them; whoever
answers gets one of the company's IVR menus (#40). The company records and builds the menu
itself; nothing here speaks or knows what the call is about. This area keeps the calls (table
`reach_calls`), checks what is asked and records what came of it. Telephony places them
(`QPBX.Telephony.reach_call/3`); as with faxes, Telephony uses this area and not the other way.

**Public API:**
- `submit(scope, attrs, actor)` (through `QPBX.Telephony.reach_call/3`, which also refuses
  emergency numbers and a recording that is not the company's): `number` (as dialled or E.164),
  `ivr_id`, and optionally `from_number` (one of the company's numbers; default the settings',
  else its first), `prompt_id` (played instead of the menu's greeting), `ring_seconds` (10 to 120;
  default the settings'), `time_zone` (the called number's), `external_id` (the company's
  reference; unique among its calls not done), `test` (below). One the rules refuse now is returned done.
  `{:error, :no_reach}` without the plan's `reach` feature. Audited `reach.call`.
- `list(scope, filters, timezone, opts)` (`Reach.Search`: days, number, menu, status, outcome,
  reference; pages by offset or keyset), `get/2`, `summary/2` (waiting, in progress, today's and
  its answered), `cancel(scope, id, actor)`: gives up one waiting to be placed, also between tries
  (`{:error, :not_waiting}` once it is being dialled). Audited `reach.cancel`.
- `settings/1`, `change_settings/2`, `put_settings/3` (audited `reach.settings`), `plan?/1`: the
  company's rules (below).
- `list_opt_outs/1`, `change_opt_out/1`, `add_opt_out/4`, `remove_opt_out/3` (audited
  `reach.opt_out`, `reach.opt_out_removed`): numbers never called again, added by a menu key
  (`opt_out` on an IVR option, on any call in the menu), in the portal or through the API.
- For call control: `due_tenants/1` (none that is paused to move), `dialling/0`, `dialling/1` (one company's, those in progress too), `take/4`, `month/2`, `put_back/1`
  (`QPBX.Telephony.ReachPlacer`); `waiting(id)`, `step(id, type, data)`, `open(before)` (`placed`,
  `answered`, `key`, `connected`, `ended`). A step of a call that is done does nothing.

`status`: waiting, ringing, answered, done. `outcome` once done: `answered`, `no_answer`, `busy`,
`failed` (a carrier or server failure), `opted_out`, `cancelled`, or `refused`: `reason` is then
`outside_hours`, `waited_too_long`, `number_limit`, `monthly_limit`, `not_in_plan`, or the dial
rule or cause (no route, the plan's minutes, fraud protection).

**Rules (#44, `Reach.Settings`, `Reach.Rules`, `Reach.Queue`; tables `reach_settings`,
`reach_opt_outs`):** calling hours and the company's holidays on the clock of the person called
(the call's `time_zone`, else the settings', else the company's); outside them a call waits until
they open, or is refused (`outside_hours`); none waits longer than `max_wait_hours`; tries to one
number in a period; calls at once and started per minute; more tries after the outcomes chosen;
the plan's `reach_calls_per_month` (a call counts once, its retries with it). Defaults: every day
9 to 20, waiting up to 24 hours, 3 tries to a number in 24 hours, 5 at once, 30 a minute, no
retries. A waiting call is a row with `due_at`; the cell's leader looks at the due ones every
second, so they survive a restart. Handed to be dialled, `due_at` is null and the try is in
`tried_at`.

**Test calls** (`test: true`, #45): a company trying its own menu. The number is one of its
extensions (rung as an internal call) or the settings' `test_number`, the one outside number; the calling hours, the calls to one number and the retries do
not apply, everything else does, the calls a month too.

**Events emitted:** `ReachEvent` (webhooks and stream `reach.placed|answered|key|connected|ended`),
`ReachCallChanged` (anything about a call changed, for live pages).

**Gotchas:**
- `connected` names the extension or outside number; a ring group or a queue is `other`, as in
  `call.answered`.
- Between tries a call is `waiting` with its last try's `outcome`; `reach.ended` comes once, at the
  end. Refused before another try, its last try's outcome stays, `reason` says the rule.
- Checked when asked for and again when due: settings changed meanwhile apply to waiting calls.
- `tried_outcomes` has one outcome for each `tried_at`, none yet for the try going on.
- Nothing prunes the calls, as nothing prunes call records.
- Lab checks: `lab/done-when/reach.py <vm-ip> <backup-ip>`, the rules `reach-rules.py <vm-ip>`, the portal `reach-list.mjs <vm-ip>`; call suite section `reach`.

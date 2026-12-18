#!/usr/bin/env python3
"""#52 lab check: wake-up calls with real phones.

A throwaway tenant: 101 dials *68 and types a time two minutes ahead; at that time its phone
rings from the company's number, hears the message and presses 1: confirmed, in its call record
and as events. 102's wake-up (set through Telephony, as the portal does) rings a phone that never
answers: tried 4 times (the waits between tries cut short here), then failed with an alert.
101's next one snoozed with 5 waits the company's snooze minutes (#71). `*680` cancels.

usage: wakeup.py <vm-ip>
"""
import datetime
import os
import sys
import time
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"wk-{RUN}"
ZONE = "Asia/Jerusalem"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "wk-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
'''

S = app(CLEANUP + f'''
alias QPBX.Core
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "{ZONE}", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ["101", "102"], into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Room " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, tenant: t.id}}))
''')
SCOPE = f'%QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}'

do, ua = lab.sipua(SSH)


def wakeup(n):
    return app(f'''
w = QPBX.Repo.get_by(QPBX.Telephony.Wakeup, extension_id: "{S["exts"][n]["id"]}")
IO.puts("JSON" <> Jason.encode!(w && Map.take(w, [:at, :daily, :next_at, :tries, :calling_at, :last_result])))''')


def wait_rung(name, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if do(cmd="seen", name=name)["seen"]:
            return True
        time.sleep(2)
    return False


def soon(minutes):
    return (datetime.datetime.now(ZoneInfo(ZONE)) + datetime.timedelta(minutes=minutes)).strftime("%H%M")


try:
    for i, (n, mode) in enumerate([("101", "answer"), ("102", "ring")]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{80 + i}", user=n, domain=S["domain"], password=S["exts"][n]["pw"], mode=mode)
        check(f"{n} registers", r["status"] == "200", r["status"])

    # *68, then the time typed after the prompt.
    at = soon(2)
    r = do(cmd="call", **{"from": "p101", "to": "*68"}, hold=True)
    time.sleep(2)
    do(cmd="dtmf", dialog=r.get("dialog"), digits=at + "#")
    time.sleep(6)
    w = wakeup("101")
    check(f"*68 then {at}: 101's wake-up set, once", r["status"] == "200" and w and w["at"][:5] == f"{at[:2]}:{at[2:]}" and not w["daily"], (r["status"], w))
    do(cmd="bye", dialog=r.get("dialog"))
    do(cmd="seen", name="p101")

    rung = wait_rung("p101", 190)
    check("at the time, 101's phone rings and answers", rung)
    time.sleep(3)
    got = do(cmd="heard", name="p101")["heard"]
    do(cmd="dtmf", dialog="p101", digits="1")
    time.sleep(6)
    w = wakeup("101") or {}
    check("the message is heard; 1 confirms (a once one: nothing more to place)", got > 20 and w.get("last_result") == "confirmed" and w.get("next_at") is None, (got, w))

    rows = app(f'''
rows = Enum.find_value(1..30, fn _ ->
  rows = QPBX.Telephony.search_cdrs({SCOPE}, %{{"leg" => "all"}}, "{ZONE}", limit: 20)
  (Enum.any?(rows, &(&1.destination == "101" and &1.answered_at != nil)) && rows) || (Process.sleep(1000); nil)
end) || []
IO.puts("JSON" <> Jason.encode!(for r <- rows, do: Map.take(r, [:caller_number, :destination, :disposition, :leg])))''')
    check("the wake-up call is in the call records, to 101", any(r["destination"] == "101" for r in rows), rows)

    # 5 snoozes for the company's minutes (#71), changed with no restart.
    app(f'''
{{:ok, _}} = QPBX.Core.save_call_settings({SCOPE}, %{{wakeup_snooze_minutes: 3}}, {{:system, "lab"}})
{{:ok, _}} = QPBX.Telephony.set_wakeup({SCOPE}, "{S["exts"]["101"]["id"]}", %{{"at" => "{soon(1)[:2]}:{soon(1)[2:]}"}}, {{:system, "lab"}})
IO.puts("JSON1")''')
    do(cmd="seen", name="p101")
    rung = wait_rung("p101", 130)
    time.sleep(3)
    do(cmd="dtmf", dialog="p101", digits="5")
    pressed = datetime.datetime.now(datetime.timezone.utc)
    time.sleep(6)
    w = wakeup("101") or {}
    wait = w.get("next_at") and (datetime.datetime.fromisoformat(w["next_at"].replace("Z", "+00:00")) - pressed).total_seconds()
    check("5 snoozes it for the company's 3 minutes", rung and w.get("last_result") == "snoozed" and wait and 150 < wait < 200, (rung, w, wait))
    app(f'''
w = QPBX.Repo.get_by(QPBX.Telephony.Wakeup, extension_id: "{S["exts"]["101"]["id"]}")
QPBX.Telephony.cancel_wakeup({SCOPE}, w.id, {{:system, "lab"}})
IO.puts("JSON1")''')

    # 102: a phone that never answers.
    app(f'''
{{:ok, _}} = QPBX.Telephony.set_wakeup({SCOPE}, "{S["exts"]["102"]["id"]}", %{{"at" => "{soon(1)[:2]}:{soon(1)[2:]}"}}, {{:system, "lab"}})
IO.puts("JSON1")''')
    tries = []
    for attempt in range(1, 5):
        rung = wait_rung("p102", 200)
        end = time.time() + 120
        while time.time() < end:
            w = wakeup("102") or {}
            if w.get("calling_at") is None:
                break
            time.sleep(3)
        tries.append((rung, w.get("tries"), w.get("last_result")))
        if w.get("next_at"):
            # The 5 minutes between tries, cut short.
            app(f'''
import Ecto.Query
QPBX.Repo.update_all(from(w in QPBX.Telephony.Wakeup, where: w.extension_id == ^"{S["exts"]["102"]["id"]}"), set: [next_at: DateTime.utc_now() |> DateTime.truncate(:second)])
IO.puts("JSON1")''')
    check("102 not answering: rung 4 times, then failed", [t[0] for t in tries] == [True] * 4 and tries[-1][2] == "failed", tries)

    alert = app(f'''
a = QPBX.Repo.get_by(QPBX.Notify.Alerts.Alert, key: "wakeup:{S["exts"]["102"]["id"]}")
IO.puts("JSON" <> Jason.encode!(a && %{{kind: a.kind, state: a.state, title: a.title}}))''')
    check("the company's admins get an alert", alert and alert["kind"] == "wakeup_failed" and alert["state"] == "open", alert)

    # *680 cancels.
    app(f'''
{{:ok, _}} = QPBX.Telephony.set_wakeup({SCOPE}, "{S["exts"]["101"]["id"]}", %{{"at" => "06:00"}}, {{:system, "lab"}})
IO.puts("JSON1")''')
    r = do(cmd="call", **{"from": "p101", "to": "*680"}, hold=True)
    time.sleep(5)
    check("*680 cancels 101's wake-up", wakeup("101") is None, wakeup("101"))
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

#!/usr/bin/env python3
"""#37 lab check: the queue reports of real calls, against the same calls' records.

A throwaway tenant with phones 101 (a caller), 102 and 103 (the agents) and 104 (another caller),
and queue 600 (longest idle, offers ring 6 seconds, a rest of 2 seconds after a call). 102 does
not answer 101; 103 does, and they talk. 104 hangs up while waiting. 102 pauses for lunch and
goes on. The report (API, and the CSV's numbers come from the same function) says so, and its
talk time is the one in the call records.

usage: queue-reports.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"qr-{RUN}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "qr-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ~w(101 102 103 104), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, q}} = Core.create_queue(s, %{{name: "Support", number: "600", ring_seconds: 6, wrapup_seconds: 2, target_seconds: 5,
  members: [%{{extension_id: exts["102"].id}}, %{{extension_id: exts["103"].id}}]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, queue: q.id, admin: u.id, tenant: t.id}}))
''')


def report():
    return app(f'''
s = QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}"))
{{:ok, r}} = QPBX.Telephony.queue_report(s, %{{"queue_id" => "{S["queue"]}"}})
IO.puts("JSON" <> Jason.encode!(r))
''')


def records():
    """The queue's calls in the call records: the caller's legs and the answered agent legs."""
    return app(f'''
import Ecto.Query
rows = QPBX.Repo.all(from c in QPBX.Telephony.Cdr, where: c.tenant_id == ^"{S["tenant"]}", order_by: c.started_at,
  select: map(c, [:leg, :destination, :disposition, :billsec, :call_uuid]))
IO.puts("JSON" <> Jason.encode!(rows))
''')


do, ua = lab.sipua(SSH)
calls = []
try:
    for i, n in enumerate(["101", "102", "103", "104"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"],
               password=S["exts"][n]["pw"], mode="ring")
        check(f"{n} registers", r["status"] == "200", r["status"])

    r = do(cmd="call", **{"from": "p101"}, to="600", wait=10, hold=True)
    calls.append(r.get("dialog"))
    check("101 waits in the queue", r["status"] == "200", r["status"])
    for _ in range(60):
        if do(cmd="seen", name="p103")["seen"]:
            break
        time.sleep(0.3)
    do(cmd="answer", name="p103")
    time.sleep(7)
    do(cmd="mode", name="p102", mode="busy")
    r = do(cmd="call", **{"from": "p104"}, to="600", wait=10, hold=True)
    calls.append(r.get("dialog"))
    time.sleep(3)
    do(cmd="bye", dialog=calls[1])
    do(cmd="bye", dialog=calls[0])
    do(cmd="call", **{"from": "p102"}, to="*462", wait=10, hold=False)
    time.sleep(5)
    do(cmd="call", **{"from": "p102"}, to="*462", wait=10, hold=False)

    # The call records arrive a few seconds after the calls.
    legs = []
    for _ in range(30):
        rows = records()
        legs = [x for x in rows if x["leg"] == "b" and x["disposition"] == "answered"]
        if legs and len([x for x in rows if x["leg"] == "a" and x["destination"] == "600"]) == 2:
            break
        time.sleep(1)
    r = report()
    total, agents = r["total"], {a["number"]: a for a in r["agents"]}
    callers = [x for x in rows if x["leg"] == "a" and x["destination"] == "600"]
    check("as many calls as the call records have to 600: 2", total["calls"] == 2 == len(callers), total)
    check("one answered, not in time (the target is 5 s)", total["answered"] == 1 and total["in_time"] == 0, total)
    check("…after about 9 s (6 s ringing 102, then 3 s)", 8 <= total["average_answer_seconds"] <= 13, total["average_answer_seconds"])
    check("one hung up while waiting, after about 3 s", total["abandoned"] == 1 and 2 <= total["average_abandon_seconds"] <= 6, total["average_abandon_seconds"])
    a103, a102 = agents["103"], agents["102"]
    check("103 took one call, its talk time the call record's",
          a103["taken"] == 1 and len(legs) == 1 and a103["talk_seconds"] == legs[0]["billsec"] > 0,
          f'{a103["talk_seconds"]} s, the record {legs}')
    check("…with the queue's rest of 2 s, nothing missed", a103["wrapup_seconds"] == 2 and a103["missed"] == 0, a103)
    check("102 missed at least the first call and took none", a102["taken"] == 0 and a102["missed"] >= 1, a102)
    check("102 paused once for lunch, about 5 s",
          [(p["reason"], p["count"]) for p in a102["pauses"]] == [("lunch", 1)] and 4 <= a102["paused_seconds"] <= 12, a102)
    now_day = [d for d in r["days"] if d["answered"] + d["abandoned"] + d["overflow"]]
    check("both on one day and in the hours of the day", len(now_day) == 1 and sum(h["answered"] + h["abandoned"] for h in r["hours"]) == 2, now_day)
finally:
    for d in calls:
        try:
            do(cmd="bye", dialog=d)
        except Exception:  # noqa: BLE001 - a call the server already ended
            pass
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

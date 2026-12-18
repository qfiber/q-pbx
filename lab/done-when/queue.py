#!/usr/bin/env python3
"""#34 lab check: a call queue with real phones.

A throwaway tenant with phones 101 (the caller), 102 and 103 (the agents) and 104, and queue
600 (longest idle, offers ring 8 seconds, no rest after a call, a longest wait of 25 seconds). 101 dials 600 and waits,
answered by the queue; 102, first in the queue's order, rings first and does not answer; 103
rings next and answers, and 101 and 103 talk. Then, both agents busy, the longest wait (12
seconds) sends the next caller to the overflow, extension 104. A caller hanging up while waiting
is abandoned. Each wait is a `queue_calls` row.

usage: queue.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"qu-{RUN}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "qu-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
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
{{:ok, q}} = Core.create_queue(s, %{{name: "Support", number: "600", ring_seconds: 8, max_wait_seconds: 25, wrapup_seconds: 0,
  members: [%{{extension_id: exts["102"].id}}, %{{extension_id: exts["103"].id}}],
  overflow_type: "extension", overflow_id: exts["104"].id}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, queue: q.id, admin: u.id}}))
''')


def rows():
    return app(f'''
import Ecto.Query
rows = QPBX.Repo.all(from c in QPBX.Telephony.QueueCall, where: c.queue_id == ^"{S["queue"]}", order_by: c.joined_at,
  select: %{{outcome: c.outcome, agent: c.agent_extension_id, waited: fragment("extract(epoch from ? - ?)", c.left_at, c.joined_at)}})
IO.puts("JSON" <> Jason.encode!(rows))
''')


def rang(phone, seconds):
    """Seconds until `phone` gets an INVITE (None: not within `seconds`)."""
    start = time.time()
    while time.time() - start < seconds:
        if do(cmd="seen", name=phone)["seen"]:
            return round(time.time() - start, 1)
        time.sleep(0.3)
    return None


do, ua = lab.sipua(SSH)
calls = []
try:
    for i, n in enumerate(["101", "102", "103", "104"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"],
               password=S["exts"][n]["pw"], mode="ring")
        check(f"{n} registers", r["status"] == "200", r["status"])

    r = do(cmd="call", **{"from": "p101"}, to="600", wait=10, hold=True)
    calls.append(r.get("dialog"))
    check("101 dials queue 600 and is answered by the queue (waiting)", r["status"] == "200", r)
    t102 = rang("p102", 5)
    check("102, first in the queue's order, rings first", t102 is not None, t102)
    check("…103 not yet", not do(cmd="seen", name="p103")["seen"])
    t103 = rang("p103", 15)
    check("102 not answering (8 s), then 3 s later 103 rings", t103 is not None and t103 > 8, t103)
    check("…and 102 does not ring at the same time", not do(cmd="seen", name="p102")["seen"])
    do(cmd="answer", name="p103")
    time.sleep(2)
    got = rows()
    check("103 answers: the wait is recorded as answered by 103",
          len(got) == 1 and got[0]["outcome"] == "answered" and got[0]["agent"] == S["exts"]["103"]["id"], got)

    # 103 is talking; 102 refuses its calls: the next caller waits, then hangs up.
    do(cmd="mode", name="p102", mode="busy")
    r = do(cmd="call", **{"from": "p104"}, to="600", wait=10, hold=True)
    calls.append(r.get("dialog"))
    do(cmd="bye", dialog=r.get("dialog"))
    time.sleep(1)
    got = rows()
    check("a caller hanging up while waiting: abandoned", len(got) == 2 and got[1]["outcome"] == "abandoned", got)

    do(cmd="bye", dialog=calls[0])
    do(cmd="mode", name="p103", mode="busy")
    app(f'''
s = QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}"))
{{:ok, _}} = QPBX.Core.update_queue(s, QPBX.Core.get_queue!(s, "{S["queue"]}"), %{{max_wait_seconds: 12}}, {{:system, "lab"}})
IO.puts("JSON1")
''')
    do(cmd="seen", name="p104")
    r = do(cmd="call", **{"from": "p101"}, to="600", wait=10, hold=True)
    calls.append(r.get("dialog"))
    t104 = rang("p104", 20)
    check("no agent answering: after the longest wait (12 s) the call goes to 104", t104 is not None and t104 >= 11, t104)
    got = rows()
    check("…recorded as overflow after about 12 s", len(got) == 3 and got[2]["outcome"] == "overflow" and 11 <= float(got[2]["waited"]) <= 15, got)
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

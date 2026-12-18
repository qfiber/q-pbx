#!/usr/bin/env python3
"""#35 lab check: queue agents with real phones.

A throwaway tenant with phones 101 (the caller), 102 and 103 (the agents), and queue 600 (longest
idle, 102 first). 102 watches its own lamps, `*45102` (logged in) and `*46102` (paused). It pauses
for lunch with `*462`: its pause lamp lights and a caller reaches 103 while 102 stays silent. It
goes on with `*46102` (what its lamp key dials): the lamp goes off and the next caller rings 102.
It logs out with `*45` and is skipped again, pausing is refused meanwhile, and it logs back in.
103 cannot change 102. The company's own pause reasons (#71) are the digits after `*46` from the
next call. The lamps light again after Kamailio restarts. Each change is a period in
`agent_sessions`.

usage: agents.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"ag-{RUN}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "ag-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ~w(101 102 103), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, q}} = Core.create_queue(s, %{{name: "Support", number: "600", ring_seconds: 8, max_wait_seconds: 60, wrapup_seconds: 0,
  members: [%{{extension_id: exts["102"].id}}, %{{extension_id: exts["103"].id}}]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, queue: q.id, tenant: t.id}}))
''')


def periods(number):
    return app(f'''
import Ecto.Query
rows = QPBX.Repo.all(from a in QPBX.Core.AgentSession, where: a.extension_id == ^"{S["exts"][number]["id"]}", order_by: a.started_at,
  select: [a.status, a.reason, is_nil(a.ended_at)])
IO.puts("JSON" <> Jason.encode!(rows))
''')


def rang(phone, seconds):
    """Whether `phone` gets an INVITE within `seconds`."""
    end = time.time() + seconds
    while time.time() < end:
        if do(cmd="seen", name=phone)["seen"]:
            return True
        time.sleep(0.3)
    return False


def lamp(name, seconds=1):
    """The state of lamp `name` in the last NOTIFY 102 got about it (kept for the next question)."""
    time.sleep(seconds)
    for n in do(cmd="notifies", name="p102")["notifies"]:
        for known in ("*45102", "*46102"):
            if known in (n.get("peer") or ""):
                shown[known] = n["state"]
    return shown.get(name)


shown = {}


def dial(phone, code):
    """Dials a feature code and waits for its prompt to end; the call's status."""
    r = do(cmd="call", **{"from": phone}, to=code, wait=10, hold=True)
    time.sleep(2)
    return r["status"]


def queue_call(expected, silent):
    """101 calls the queue: `expected` rings, `silent` does not."""
    do(cmd="seen", name="p102"), do(cmd="seen", name="p103")
    r = do(cmd="call", **{"from": "p101"}, to="600", wait=10, hold=True)
    got = rang(expected, 5)
    quiet = not rang(silent, 1)
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])
    time.sleep(1)
    return got and quiet


do, ua = lab.sipua(SSH)
try:
    for i, n in enumerate(["101", "102", "103"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"],
               password=S["exts"][n]["pw"], mode="ring")
        check(f"{n} registers", r["status"] == "200", r["status"])

    r = do(cmd="subscribe", **{"from": "p102"}, target="*45102", event="dialog")
    got = lamp("*45102", 5)
    check("102 watches its login lamp: lit (logged in)", r["status"] in ("200", "202") and got == "confirmed", (r, got))
    r = do(cmd="subscribe", **{"from": "p102"}, target="*46102", event="dialog")
    got = lamp("*46102", 5)
    check("…and its pause lamp: off", r["status"] in ("200", "202") and got in ("idle", "terminated", None), (r, got))

    check("102 dials *462 (pause, lunch): answered", dial("p102", "*462") == "200")
    got = lamp("*46102")
    check("…its pause lamp lights", got == "confirmed", shown)
    check("a caller: 103 rings, the paused 102 does not", queue_call("p103", "p102"))

    dial("p102", "*46102")
    got = lamp("*46102")
    check("102 presses the lamp's key (*46102): the lamp goes off", got == "terminated", shown)
    check("…and the next caller rings 102, not 103", queue_call("p102", "p103"))

    dial("p102", "*45")
    got = lamp("*45102")
    check("102 logs out with *45: its login lamp goes off", got == "terminated", shown)
    check("a caller: 103 rings, the logged-out 102 does not", queue_call("p103", "p102"))
    dial("p102", "*46")
    check("pausing while logged out changes nothing", periods("102")[-1] == ["logged_out", None, True], periods("102"))
    r = dial("p103", "*45102")
    check("103 cannot log 102 in", r != "200" and periods("102")[-1][0] == "logged_out", r)
    dial("p102", "*45102")
    got = lamp("*45102")
    check("102 logs back in: the lamp lights", got == "confirmed", shown)
    got = periods("102")
    check("every change is a period, the last one open",
          got == [["paused", "lunch", False], ["available", None, False], ["logged_out", None, False], ["available", None, True]], got)

    app(f"""s = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}
{{:ok, _}} = QPBX.Core.save_call_settings(s, %{{pause_reasons: ["School run"]}}, {{:system, "lab"}})
IO.puts("JSON1")""")
    time.sleep(1)
    r = dial("p102", "*461")
    got = periods("102")[-1]
    check("the company's own reasons: *461 is its first one", r == "200" and got == ["paused", "School run", True], (r, got))
    r = dial("p102", "*462")
    check("…and *462, no longer one, changes nothing", r != "200" and periods("102")[-1] == got, r)
    dial("p102", "*461")

    lab.run(SSH, "sudo systemctl restart kamailio")
    time.sleep(3)
    do(cmd="register", name="p102")
    do(cmd="notifies", name="p102")
    shown.clear()
    lit = False
    end = time.time() + 100
    while not lit and time.time() < end:
        do(cmd="subscribe", **{"from": "p102"}, target="*45102", event="dialog")
        lit = lamp("*45102", 5) == "confirmed"
    check("after Kamailio restarts the lamp is lit again within about a minute", lit)
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

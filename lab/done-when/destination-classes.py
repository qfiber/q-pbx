#!/usr/bin/env python3
"""#70 lab check: a kind of number the platform added itself, with real calls.

A "satellite" class is added with a prefix. A company's plan refuses it until it is ticked, then
caps its minutes; a plan with nothing ticked lets nothing out; a class in use cannot be deleted.
Everything is removed after.

usage: destination-classes.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

SSH = lab.ssh_to(sys.argv[1])
SLUG = f"dcl-{RUN}"


def app(code):
    return lab.app(SSH, "alias QPBX.Core\na = {:system, \"lab\"}\np = %Core.Scope{kind: :platform}\n" + code)


CLEANUP = '''
for t <- Core.list_tenants(), String.starts_with?(t.slug, "dcl-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "dcl-"), do: Core.delete_trunk(p, old, a)
for c <- Core.list_number_classes(), c.class == "labsat", do: Core.delete_number_class(p, c.id, a)
import Ecto.Query
QPBX.Repo.delete_all(from x in "plans", where: like(x.name, "dcl-%"))
for c <- Core.list_destination_classes(), c.key == "labsat", do: {:ok, _} = Core.delete_destination_class(p, c, a)
'''

S = app(CLEANUP + f'''
{{:ok, _}} = Core.create_destination_class(p, %{{key: "labsat", name: "Lab satellite", position: 9}}, a)
{{:ok, _}} = Core.create_number_class(p, %{{prefix: "+8816", class: "labsat"}}, a)
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}"}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Etc/UTC", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e}} = Core.create_extension(s, %{{number: "101", name: "101"}}, a)
{{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "127.0.0.38", port: 5098}}]}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "out", prefixes: [], destination_class: "labsat", trunk_ids: [trunk.id]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw, plan: plan.id, tenant: t.id, classes: plan.allowed_destination_classes}}))
''')


def plan(attrs):
    app(f'{{:ok, _}} = Core.update_plan(Core.get_plan!("{S["plan"]}"), {attrs}, a)\nIO.puts("JSON1")')
    time.sleep(1)


def call(number):
    r = do(cmd="call", **{"from": "p101", "to": number})
    time.sleep(1.5)  # the phone hangs up a second after the answer; its usage is written
    return r["status"]


SAT, HOME = "+881612345678", "+97221234567"
do, ua = lab.sipua(SSH)
try:
    check("a new plan allows what is marked for new plans", "labsat" not in S["classes"] and "local" in S["classes"], S["classes"])
    r = do(cmd="phone", name="p101", ip="127.0.0.101", user="101", domain=S["domain"], password=S["pw"], mode="answer")
    check("101 registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="c", ip="127.0.0.38", port=5098, mode="answer")

    st = call(SAT)
    check("the added kind is refused until the plan ticks it", st == "403", st)
    plan('%{allowed_destination_classes: ["local", "labsat"], class_minutes: %{"minutes_labsat_per_day" => 1}}')
    st = call(SAT)
    check("ticked: the call goes out", st == "200", st)
    used = app(f'IO.puts("JSON" <> Jason.encode!(Enum.map(QPBX.Repo.query!("select class, sum(seconds)::int from call_usage where tenant_id = $1 group by 1", [Ecto.UUID.dump!("{S["tenant"]}")]).rows, & &1)))')
    check("its minutes are counted under its own kind", any(c == "labsat" and n > 0 for c, n in used), used)
    plan('%{class_minutes: %{"minutes_labsat_per_day" => 0}}')
    st, other = call(SAT), call(HOME)
    check("its minutes used up: refused, other kinds go on", st == "403" and other == "200", f"{st} {other}")
    plan("%{allowed_destination_classes: []}")
    st = call(HOME)
    check("a plan with nothing ticked lets nothing out", st == "403", st)
    kept = app('c = Enum.find(Core.list_destination_classes(), &(&1.key == "labsat"))\nIO.puts("JSON" <> Jason.encode!(match?({:error, _}, Core.delete_destination_class(p, c, a))))')
    check("a kind in use cannot be deleted", kept is True, kept)
finally:
    ua.stdin.close()
    ua.terminate()
    left = app(CLEANUP + 'IO.puts("JSON" <> Jason.encode!(Enum.map(Core.list_destination_classes(), & &1.key)))')
    check("unused, it is deleted", "labsat" not in left, left)

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

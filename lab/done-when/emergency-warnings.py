#!/usr/bin/env python3
"""#60 lab check: warnings for what could stop emergency calls.

A throwaway company in country +999 (a code no real company has, so the lab's others do not
matter) and a platform trunk to an address nobody answers (also carrying, while this runs, a route
for each country the lab's companies are in that has none). No route for +999: warned. A route
112 on the trunk, switched off: warned (switched off), and the `emergency` health check raises
the critical alert `emergency_gap`; switched on again: the route's warning goes, but the trunk
monitor finds nobody answering and warns that it is down. Pointed at the lab's test carrier,
which answers: no warning, the health check ok and the alert resolved.

usage: emergency-warnings.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"ew-{RUN}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "ew-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "ew-") do
  for e <- Core.list_emergency_routes(), e.trunk_id == old.id, do: Core.delete_emergency_route(p, e.id, a)
  Core.delete_trunk(p, old, a)
end
'''

# Ours only: the lab's other companies and routes may have warnings of their own.
STATE = '''
mine = Enum.filter(QPBX.Web.EmergencyWarnings.list(), fn
  {:no_routes, cc} -> cc == "999"
  {_, r} -> r.country_code == "999"
  {_, r, _} -> r.country_code == "999"
end)
health = QPBX.Web.Health.current().components[:emergency]
alert = Enum.find(QPBX.Notify.list_alerts(%Core.Scope{kind: :platform}, %{}, 200), &(&1.key == "health:emergency"))
IO.puts("JSON" <> Jason.encode!(%{
  warnings: Enum.map(mine, &(&1 |> elem(0) |> to_string())),
  texts: Enum.map(mine, &QPBX.Web.EmergencyWarnings.text/1),
  health: health && to_string(health.status),
  alert: alert && %{state: alert.state, severity: alert.severity, kind: alert.kind}
}))
'''


def state():
    return app("alias QPBX.Core\n" + STATE)


def wait(cond, secs):
    end = time.time() + secs
    while True:
        s = state()
        if cond(s) or time.time() > end:
            return s
        time.sleep(5)


S = app(CLEANUP + f'''
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}", max_extensions: 5}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "UTC", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "E"}}, "tenant_admin", a)
{{:ok, _}} = Core.put_tenant_number_rule(p, t.id, %{{country_code: "999"}}, a)
{{:ok, tr}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "127.0.0.39", port: 5099}}]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{trunk: tr.id}}))
''')

TRUNK = f'Core.get_trunk!(p, "{S["trunk"]}")'


def trunk(attrs):
    app(f'''
alias QPBX.Core
p = %Core.Scope{{kind: :platform}}
{{:ok, _}} = Core.update_trunk(p, {TRUNK}, {attrs}, {{:system, "lab"}})
IO.puts("JSON{{}}")''')


do, ua = lab.sipua(SSH)
try:
    s = state()
    check("a company in +999 with no emergency route: warned", s["warnings"] == ["no_routes"], s["texts"])

    # The lab's own companies may have no route either (the server-wide check would stay red):
    # one on the throwaway trunk for each of their countries while this runs.
    app(f'''
alias QPBX.Core
p = %Core.Scope{{kind: :platform}}
for cc <- ["999" | Core.emergency_coverage().uncovered] |> Enum.uniq() do
  {{:ok, _}} = Core.create_emergency_route(p, %{{number: "112", country_code: cc, trunk_id: "{S["trunk"]}"}}, {{:system, "lab"}})
end
IO.puts("JSON{{}}")''')
    trunk("%{enabled: false}")
    s = state()
    check("the route's trunk switched off: warned", s["warnings"] == ["trunk_off"] and "switched off" in s["texts"][0], s["texts"])
    s = wait(lambda s: s["alert"] and s["alert"]["state"] == "open", 60)
    check("the health check raises the critical alert emergency_gap",
          s["health"] == "error" and s["alert"] == {"state": "open", "severity": "critical", "kind": "emergency_gap"}, s)

    trunk("%{enabled: true}")
    s = state()
    check("switched on again: the switched-off warning goes", "trunk_off" not in s["warnings"], s["texts"])
    s = wait(lambda s: s["warnings"] == ["trunk_down"], 90)
    check("nobody answers at its address: the trunk monitor's down warning", s["warnings"] == ["trunk_down"], s["texts"])

    # The lab's test carrier answers OPTIONS: the trunk comes up.
    do(cmd="carrier", name="EW", ip="127.0.0.30", port=5090, mode="answer")
    trunk('%{addresses: [%{host: "127.0.0.30", port: 5090}]}')
    s = wait(lambda s: s["warnings"] == [] and s["alert"] and s["alert"]["state"] == "resolved", 120)
    check("the trunk back up: no warning, the health check ok, the alert resolved",
          s["warnings"] == [] and s["health"] == "ok" and s["alert"]["state"] == "resolved", s)
finally:
    ua.stdin.close()
    app(CLEANUP + '\nIO.puts("JSON{}")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if passed == len(results) else 1)

#!/usr/bin/env python3
"""#58 lab check: a device takes the location of the office network it registers from.

A throwaway tenant with extension 101 and its phone, and three locations: "Office" (network
127.0.0.20), "Branch" (127.0.0.21) and "Home", the default, with none. The phone registers from
the office's address and is at the office; it unregisters and is home (the default); it
registers from the branch's address and is at the branch. Each move publishes `LocationChanged`
(counted from the audit log's `device.network_location` entries).

usage: locations.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"loc-{RUN}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "loc-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "L"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e}} = Core.create_extension(s, %{{number: "101", name: "Dana"}}, a)
{{:ok, d, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
{{:ok, _}} = Core.create_location(s, %{{name: "Office", country: "IL", networks: ["127.0.0.20"]}}, a)
{{:ok, _}} = Core.create_location(s, %{{name: "Branch", country: "IL", networks: ["127.0.0.21/32"]}}, a)
{{:ok, _}} = Core.create_location(s, %{{name: "Home", country: "IL", is_default: true}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, tenant: t.id, device: d.id, pw: pw}}))
''')


def where():
    return app(f'''
d = QPBX.Repo.get!(QPBX.Core.Device, "{S['device']}")
{{l, src}} = QPBX.Core.device_location(d)
moves = Enum.count(QPBX.Core.list_audit_logs(tenant_id: "{S['tenant']}"), &(&1.action == "device.network_location"))
IO.puts("JSON" <> Jason.encode!(%{{name: l && l.name, source: src, moves: moves}}))
''')


time.sleep(6)  # Kamailio takes the new domain and login (one reload per 5 s at most)
do, ua = lab.sipua(SSH)
try:
    w = where()
    check("before it registers: the default, Home", (w["name"], w["source"]) == ("Home", "default"), w)

    r = do(cmd="phone", name="office", ip="127.0.0.20", user="101", domain=S["domain"], password=S["pw"])
    time.sleep(1)
    w = where()
    check("registered from the office network: at the Office", r["status"] == "200" and (w["name"], w["source"]) == ("Office", "network"), f"{r['status']} {w}")

    do(cmd="unregister", name="office")
    time.sleep(1)
    w = where()
    check("unregistered: back to the default", (w["name"], w["source"]) == ("Home", "default"), w)

    r = do(cmd="phone", name="branch", ip="127.0.0.21", user="101", domain=S["domain"], password=S["pw"])
    time.sleep(1)
    w = where()
    check("registered from the branch's network: at the Branch", r["status"] == "200" and (w["name"], w["source"]) == ("Branch", "network"), f"{r['status']} {w}")
    check("each move audited (three)", w["moves"] == 3, w["moves"])
    do(cmd="unregister", name="branch")
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + 'IO.puts("JSON{}")')

failed = results.count(False)
print(f"\n{len(results) - failed} passed, {failed} failed.")
sys.exit(1 if failed else 0)

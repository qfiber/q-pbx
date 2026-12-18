#!/usr/bin/env python3
"""#26 lab check: a deleted device that keeps registering, and a failing device on an
allowlisted address. Phones run on the lab server (lab/tools/sipua_daemon.py), two per address.

1. 127.0.0.50: a device is deleted and keeps registering with its old login, from a new port
   each time (as a TLS phone reconnecting), past the address limit: only its ports are banned,
   the other phone on the address registers, and the alert names the login.
2. 127.0.0.51, on the platform SIP allowlist: a device with a wrong password is banned by its
   port, the ban stays (no lifting), and the other phone on the address registers.

usage: deleted-device.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = "deleted-device"
A, B = "127.0.0.50", "127.0.0.51"


def app(code):
    return lab.app(SSH, code)


def bans(ip):
    return app(f'IO.puts("JSON" <> Jason.encode!(for b <- QPBX.Edge.list_bans(), b.ip == "{ip}", do: b.key))')


def cleanup():
    app(f'''
a = {{:system, "lab"}}
for t <- QPBX.Core.list_tenants(), t.slug == "{SLUG}", do: {{:ok, _, _}} = QPBX.Telephony.delete_tenant(t, a)
for e <- QPBX.Firewall.list_entries(level: "platform"), e.cidr in ["{B}/32", "{B}"], do: QPBX.Firewall.delete_entry(e, a)
for b <- QPBX.Edge.list_bans(), b.ip in ["{A}", "{B}"], do: QPBX.Edge.lift_ban(b.key, a)
IO.puts("JSON1")
''')


cleanup()
s = app(f'''
alias QPBX.Core
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "Deleted device", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
s = %Core.Scope{{kind: :tenant, tenant_id: t.id}}
pw = for n <- ~w(301 302 303 304), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "D" <> n}}, a)
  {{:ok, d, pw}} = Core.add_device(s, e, %{{label: "desk", kind: "desk_phone"}}, a)
  {{n, %{{pw: pw, device: d.id, ext: e.id}}}}
end
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, tid: t.id, pw: pw}}))
''')
dom, pw = s["domain"], s["pw"]
limits = app('s = QPBX.Edge.get_settings(); IO.puts("JSON" <> Jason.encode!([s.auth_failures_port, s.auth_failures_ip]))')
time.sleep(8)  # Kamailio reloads the credentials

do, ua = lab.sipua(SSH)
try:
    def phone(name, ip, n, password=None):
        return do(cmd="phone", name=name, ip=ip, user=f"{n}-desk", domain=dom,
                  password=password or pw[n]["pw"])["status"]

    # 1. Two phones on one address; 301's device is deleted and goes on registering.
    check("301 and 302 register from one address", phone("a301", A, "301") == "200" and phone("a302", A, "302") == "200")
    app(f'''
s = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{s["tid"]}"}}
{{:ok, _}} = QPBX.Core.delete_device(s, "{pw["301"]["device"]}", {{:system, "lab"}})
IO.puts("JSON1")
''')
    time.sleep(8)
    tries = limits[1] + 5
    got = []
    for i in range(tries):  # paced under the flood limit (requests per address in 2 s)
        got.append(phone(f"gone{i}", A, "301"))
        time.sleep(0.2)
    check(f"the deleted device is refused ({tries} times, a new port each)", "200" not in got, " ".join(sorted(set(got))))
    time.sleep(25)  # the app reads Kamailio's bans every 20 s
    held = bans(A)
    check("the address is not banned as a whole", A not in held, held)
    check("…the other phone on it registers", do(cmd="register", name="a302")["status"] == "200")
    check("…its ports past the address limit are banned instead", any(k.startswith(A + "|") for k in held), held)
    note = app(f'''
import Ecto.Query
a = QPBX.Repo.one(from a in QPBX.Notify.Alerts.Alert, where: a.key == "sip_auth:{A}", order_by: [desc: a.inserted_at], limit: 1)
IO.puts("JSON" <> Jason.encode!(a && a.message))
''')
    check("the alert names the deleted login", note is not None and "301-desk" in note, note)

    # 2. An allowlisted address: a phone with a wrong password is banned by its port only.
    app(f'''
{{:ok, _}} = QPBX.Firewall.create_entry(%{{level: "platform", kind: "allow", scope: "sip", cidr: "{B}/32", reason: "lab #26"}}, {{:system, "lab"}})
IO.puts("JSON1")
''')
    time.sleep(10)  # Kamailio reloads its address list
    check("303 registers from the allowlisted address", phone("b303", B, "303") == "200")
    check("…and 304 with a wrong password does not", phone("b304", B, "304", "wrong-password") != "200")
    got = [do(cmd="register", name="b304")["status"] for _ in range(limits[0] + 2)]
    check("…until its port is banned (no answer)", got[-1] == "timeout", " ".join(got))
    time.sleep(45)  # two rounds of the app's ban reader
    held = bans(B)
    check("the allowlisted address keeps the port ban, not lifted, and no address ban",
          len(held) == 1 and held[0].startswith(B + "|"), held)
    lifted = lab.run(SSH, "sudo journalctl -u qpbx --since '-2min' --no-pager | grep -c 'lifting Kamailio ban of 127.0.0.51' || true").stdout.strip()
    check("…no ban churn in the app's log", lifted == "0", lifted)
    check("…the other phone on it registers", do(cmd="register", name="b303")["status"] == "200")
finally:
    ua.stdin.close()
    ua.terminate()
    cleanup()

print(f"{sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)

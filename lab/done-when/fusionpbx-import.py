#!/usr/bin/env python3
"""#78 lab check: a FusionPBX domain's export imported, and its phones and numbers working.

The export `priv/migration/fusionpbx-export.sh` wrote on the lab FusionPBX for the sample
domain (`lab/tools/fusionpbx_sample.py`) is imported into a throwaway company. The report
carries extensions, voicemail, phones (MAC, model, busy-lamp keys), numbers, blocked numbers,
contacts and hold music, and names every part of the export it leaves for later (ring groups,
IVRs, time conditions, the queue, the conference, paging, recordings). Each phone registers
with its FusionPBX password; a number goes to its extension; the phone in do not disturb is not
rung.

usage: fusionpbx-import.py <vm-ip> [export.tar.gz]
"""
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
EXPORT = sys.argv[2] if len(sys.argv) > 2 else f"{lab.LAB}/mig/fusionpbx-dental-export.tar.gz"
SSH = lab.ssh_to(VM)
SLUG = f"fusion-{RUN}"
ON_SERVER = "/var/lib/qpbx/fusionpbx-lab-export.tar.gz"
LATER = {"ring_group", "ivr", "time_condition", "queue", "conference", "paging", "prompt"}


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "fusion-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
p = %Core.Scope{kind: :platform}
for old <- Core.list_trunks(p), String.starts_with?(old.name, "fusion-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, {:system, "lab"})
  Core.delete_trunk(p, old, {:system, "lab"})
end
'''

with open(EXPORT, "rb") as f:
    subprocess.run(SSH + [f"sudo tee {ON_SERVER} >/dev/null && sudo chown qpbx {ON_SERVER}"], stdin=f, check=True)

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
plan = Enum.find(Core.list_plans(), &(&1.name == "fusion-lab")) || elem(Core.create_plan(%{{name: "fusion-lab",
  max_extensions: 20, max_queues: 5, max_conferences: 5, max_ivrs: 10}}, a), 1)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "192.0.2.97"}}]}}, a)
for n <- ~w(+97235551000 +97235551001 +97235551002),
  do: {{:ok, _}} = Core.create_did(p, %{{number: n, trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, %{{items: items}}}} = QPBX.Migration.fusionpbx_import(s, "{ON_SERVER}", a)
{{:ok, e}} = QPBX.Migration.FusionPBX.Export.read("{ON_SERVER}")
secrets = for x <- QPBX.Migration.FusionPBX.Parse.parse(e).extensions, into: %{{}}, do: {{x.number, x.secret}}
phones = for x <- Core.list_extensions(s), d <- x.devices, d.mac, do: %{{number: x.number, mac: d.mac, model: d.model, keys: length(d.keys)}}
items = for i <- items, do: %{{kind: i.kind, name: i.name, status: i.status, notes: i.notes}}
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, items: items, secrets: secrets, phones: phones}}))
''')

items = S["items"]
for i in items:
    print(f"  {i['kind']:<14} {i['status']:<8} {i['name']}  {'; '.join(n for n in i['notes'] if 'password' not in n)}")


def item(kind, start):
    return next((i for i in items if i["kind"] == kind and i["name"].startswith(start)), None)


skipped = [(i["kind"], i["name"]) for i in items if i["status"] == "skipped" and i["kind"] not in LATER]
check("nothing skipped but what a later version carries (ring groups, IVRs, ...)", skipped == [], skipped)
check("every part left for later is named in the report",
      {i["kind"] for i in items if i["status"] == "skipped"} >= {"ring_group", "ivr", "time_condition", "queue"})
for kind, name in [("extension", "101"), ("extension", "108"), ("did", "035551001"), ("blocked", "0599999999"),
                   ("contact", "Lab Services"), ("prompt", "calm")]:
    got = item(kind, name)
    check(f"{kind} {name} imported", (got or {}).get("status") in ("new", "partial"), got)
macs = {p["number"]: p for p in S["phones"]}
check("phones with their MACs and models (101 a Yealink with two busy-lamp keys)",
      macs.get("101", {}).get("model") == "Yealink T46U" and macs["101"]["keys"] == 2, S["phones"])

do, ua = lab.sipua(SSH)
calls = []


def dial(phone, to):
    r = do(cmd="call", **{"from": phone}, to=to, wait=10, hold=True)
    if r.get("dialog"):
        calls.append(r["dialog"])
    return r


def hang_up():
    while calls:
        try:
            do(cmd="bye", dialog=calls.pop())
        except Exception:  # noqa: BLE001 - a call the server already ended
            pass
    time.sleep(1)


def rang(name, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if do(cmd="seen", name=name)["seen"]:
            return True
        time.sleep(0.3)
    return False


try:
    for i, n in enumerate(sorted(S["secrets"])):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"],
               password=S["secrets"][n], mode="ring")
        check(f"{n} registers with its FusionPBX password", r["status"] == "200", r["status"])

    dial("p101", "+97235551001")
    check("the number 03-555-1001 rings 105, as in FusionPBX", rang("p105", 10))
    hang_up()

    dial("p101", "104")
    check("104, in do not disturb in FusionPBX, is not rung", not rang("p104", 5))
    hang_up()
finally:
    hang_up()
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + f'\nFile.rm("{ON_SERVER}")\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

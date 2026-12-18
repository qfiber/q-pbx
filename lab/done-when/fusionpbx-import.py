#!/usr/bin/env python3
"""#78 and #79 lab check: a FusionPBX domain's export imported, its phones and its call routing.

The export `priv/migration/fusionpbx-export.sh` wrote on the lab FusionPBX for the sample
domain (`lab/tools/fusionpbx_sample.py`) is imported into a throwaway company. The report
carries extensions, voicemail, phones (MAC, model, busy-lamp keys), numbers, blocked numbers,
contacts, recordings and hold music, ring groups, IVRs, time conditions and the call flow, and
names what it leaves for later (the queue, the conference, paging). Each phone registers with
its FusionPBX password; a number goes to its extension; the phone in do not disturb is not
rung. The main number follows FusionPBX's path: the call flow (day), the time condition (not a
holiday; open or closed by the clock in Jerusalem), the main menu, key 1 to the ring group,
nobody answering, voicemail.

usage: fusionpbx-import.py <vm-ip> [export.tar.gz]
"""
import datetime
import os
import subprocess
import sys
import time
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
EXPORT = sys.argv[2] if len(sys.argv) > 2 else f"{lab.LAB}/mig/fusionpbx-dental-export.tar.gz"
SSH = lab.ssh_to(VM)
SLUG = f"fusion-{RUN}"
ON_SERVER = "/var/lib/qpbx/fusionpbx-lab-export.tar.gz"
LATER = {"queue", "conference", "paging"}
MAIN = "+97235551000"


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
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, tenant: t.id, items: items, secrets: secrets, phones: phones}}))
''')

items = S["items"]
for i in items:
    print(f"  {i['kind']:<14} {i['status']:<8} {i['name']}  {'; '.join(n for n in i['notes'] if 'password' not in n)}")


def item(kind, start):
    return next((i for i in items if i["kind"] == kind and i["name"].startswith(start)), None)


skipped = [(i["kind"], i["name"]) for i in items if i["status"] == "skipped" and i["kind"] not in LATER]
check("nothing skipped but what a later version carries (queue, conference, paging)", skipped == [], skipped)
check("every part left for later is named in the report",
      {i["kind"] for i in items if i["status"] == "skipped"} == LATER)
for kind, name in [("extension", "101"), ("extension", "108"), ("did", "035551001"), ("blocked", "0599999999"),
                   ("contact", "Lab Services"), ("prompt", "calm"), ("prompt", "Main Menu"), ("ring_group", "600"),
                   ("ring_group", "602"), ("ivr", "Main menu"), ("ivr", "Billing menu"), ("holiday", "Business hours"),
                   ("time_condition", "Business hours"), ("time_condition", "Night mode")]:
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


def path_texts():
    """Each call's path on the tenant, oldest first, as the portal words it."""
    return app(f'''
import Ecto.Query
rows = QPBX.Repo.all(from p in QPBX.Telephony.CallPath, where: p.tenant_id == ^"{S["tenant"]}", select: p.steps)
rows = rows |> Enum.sort_by(&hd(&1)["at"]) |> Enum.map(fn steps -> for st <- steps, do:
  st |> QPBX.Web.CallPathParts.text() |> String.replace(~r/[\\x{{2066}}\\x{{2069}}]/u, "") end)
IO.puts("JSON" <> Jason.encode!(rows))
''')


def open_now():
    """FusionPBX's hours for the sample: Sunday to Thursday 08:00-17:00, Friday 08:00-13:00."""
    now = datetime.datetime.now(ZoneInfo("Asia/Jerusalem"))
    minute = now.hour * 60 + now.minute
    day = now.isoweekday() % 7  # Sunday 0
    return (day <= 4 and 480 <= minute < 1020) or (day == 5 and 480 <= minute < 780)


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

    is_open = open_now()
    r = dial("p105", MAIN)
    time.sleep(3)
    if is_open:
        do(cmd="dtmf", dialog=calls[-1], digits="1")
        check("key 1 in the main menu rings the front desk ring group (101 and 102)",
              rang("p101", 10) and rang("p102", 2))
        time.sleep(33)
    else:
        time.sleep(5)
    hang_up()
    path = (path_texts() or [[]])[-1]
    expected = ["Came in on +97235551000", "Time condition Night mode: open",
                "Time condition Business hours: open",
                f"Time condition Business hours (2): {'open' if is_open else 'closed'}",
                "Menu Main menu" if is_open else "Menu Closed"]
    check(f"the main number follows FusionPBX's path ({'open' if is_open else 'closed'} now)",
          path[:5] == expected, path)
    if is_open:
        check("…key 1, the ring group, nobody answering, then 101's voicemail",
              "Pressed 1" in path and "Ring group Front desk" in path and "Voicemail of 101" in path, path)
finally:
    hang_up()
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + f'\nFile.rm("{ON_SERVER}")\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

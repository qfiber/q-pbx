#!/usr/bin/env python3
"""#91 lab check: a 3CX 20 backup imported, its phones and its call routing with real calls.

The sample 3CX backup (trimmed, its passwords replaced) is posted to the API through nginx (a dry run, then the import) into a
throwaway company that has the sample's three numbers. Nothing but the trunk is skipped; phones
register with their 3CX passwords; a number rings its ring group; the main menu's number follows
its hours by the clock (Tuesday to Saturday always, Monday 09:00-17:00, else 101's voicemail).

usage: threecx-import.py <vm-ip>
"""
import datetime
import json
import os
import sys
import time
import urllib.request
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
BACKUP = f"{HERE}/../../test/fixtures/migration/3cx-20.zip"
SSH = lab.ssh_to(VM)
SLUG = f"threecx-{RUN}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "threecx-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "threecx-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
for k <- Core.list_api_keys(p), k.name == "threecx-lab", do: Core.revoke_api_key(p, k.id, a)
'''

S = app(CLEANUP + f'''
plan = Enum.find(Core.list_plans(), &(&1.name == "threecx-lab")) || elem(Core.create_plan(%{{name: "threecx-lab",
  max_extensions: 20, max_queues: 5, max_ivrs: 5}}, a), 1)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "192.0.2.98"}}]}}, a)
for n <- ~w(+97235550100 +97235550101 +97235550102),
  do: {{:ok, _}} = Core.create_did(p, %{{number: n, trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, _, token}} = Core.create_api_key(p, %{{name: "threecx-lab", scopes: ~w(read write admin)}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, tenant: t.id, token: token}}))
''')


def post(query):
    with open(BACKUP, "rb") as f:
        body = f.read()
    req = urllib.request.Request(
        f"https://{VM}/v1/tenants/{S['tenant']}/threecx-import{query}", data=body, method="POST",
        headers={"Authorization": f"Bearer {S['token']}", "Content-Type": "application/zip"})
    with urllib.request.urlopen(req, context=lab.insecure_tls(), timeout=60) as r:
        return json.load(r)["data"]["items"]


do, ua = lab.sipua(SSH)
calls = []


def dial(phone, to):
    r = do(cmd="call", **{"from": phone}, to=to, wait=10, hold=True)
    if r.get("dialog"):
        calls.append(r["dialog"])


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


def last_path():
    """The last call's path, as the portal words it."""
    return app(f'''
import Ecto.Query
rows = QPBX.Repo.all(from p in QPBX.Telephony.CallPath, where: p.tenant_id == ^"{S["tenant"]}", select: p.steps)
steps = Enum.max_by(rows, &hd(&1)["at"], fn -> [] end)
IO.puts("JSON" <> Jason.encode!(for st <- steps, do:
  st |> QPBX.Web.CallPathParts.text() |> String.replace(~r/[\\x{{2066}}\\x{{2069}}]/u, "")))
''')


try:
    dry = post("")
    items = post("?apply=true")
    for i in items:
        print(f"  {i['kind']:<14} {i['status']:<8} {i['name']}  {'; '.join(n for n in i['notes'] if 'PIN' not in n)}")
    check("the dry run says what the import does",
          [(i["kind"], i["name"], i["status"]) for i in dry] == [(i["kind"], i["name"], i["status"]) for i in items])
    skipped = [i["kind"] for i in items if i["status"] == "skipped"]
    check("only the trunk is skipped", skipped == ["trunk"], skipped)

    phones = [i["name"].split()[0] for i in items if i["kind"] == "extension"]
    for i, n in enumerate(phones):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{91 - i}", user=n, domain=S["domain"],
               password=f"Fixture-{n}", mode="ring")
        check(f"{n} registers with its 3CX password", r["status"] == "200", r["status"])

    dial("p105", "9035550100")
    check("9 and 035550100 rings the front desk's first phone (101)", rang("p101", 10))
    hang_up()

    now = datetime.datetime.now(ZoneInfo("Asia/Jerusalem"))
    is_open = now.isoweekday() in range(2, 7) or (now.isoweekday() == 1 and 9 <= now.hour < 17)
    dial("p105", "9035550101")
    time.sleep(3)
    if is_open:
        do(cmd="dtmf", dialog=calls[-1], digits="1")
        check("key 1 in the menu rings the queue's agents (102 and 103)", rang("p102", 10) and rang("p103", 3))
    hang_up()
    time.sleep(2)
    path = last_path()
    check(f"the menu's number follows its hours ({'open' if is_open else 'closed'} now)",
          any("Main menu (802) hours" in s and s.endswith("open" if is_open else "closed") for s in path)
          and any(("Menu Main menu" if is_open else "Voicemail of 101") in s for s in path), path)
finally:
    hang_up()
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

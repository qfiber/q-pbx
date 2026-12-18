#!/usr/bin/env python3
"""#75 and #77 lab check: a real FreePBX 16 or 17 backup imported, and its calls on the company.

The backup `lab/tools/freepbx_sample.py` made (FreePBX's own Backup module) is imported into a
throwaway company. The report leaves out only what has no equivalent here (FreePBX's route for
any number, the queue's join announcement, trunks and routes). The phones register with their
FreePBX passwords; then a queue call reaches an agent, two phones meet in the conference room
with the PIN the report gives, a page reaches the desks but not the one in do not disturb, and
the main number follows the day/night switch, by day and after its code at night. The routes'
patterns are the company's dial rules: a mobile number goes through them, a number abroad no
route took is blocked (no rule allows it). On FreePBX 16 its chan_sip extension
(109) registers with its password too.

usage: freepbx-import.py <vm-ip> [backup.tar.gz]
"""
import glob
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
BACKUP = sys.argv[2] if len(sys.argv) > 2 else sorted(glob.glob(f"{lab.LAB}/mig/freepbx-17*-sample.tar.gz"))[-1]
SSH = lab.ssh_to(VM)
SLUG = f"fpbx-{RUN}"
ON_SERVER = "/var/lib/qpbx/freepbx-lab-sample.tar.gz"
MAIN = "+97235551000"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "fpbx-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
p = %Core.Scope{kind: :platform}
for old <- Core.list_trunks(p), String.starts_with?(old.name, "fpbx-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, {:system, "lab"})
  Core.delete_trunk(p, old, {:system, "lab"})
end
'''

with open(BACKUP, "rb") as f:
    subprocess.run(SSH + [f"sudo tee {ON_SERVER} >/dev/null && sudo chown qpbx {ON_SERVER}"], stdin=f, check=True)

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
plan = Enum.find(Core.list_plans(), &(&1.name == "fpbx-lab")) || elem(Core.create_plan(%{{name: "fpbx-lab",
  max_extensions: 20, max_queues: 5, max_conferences: 5, max_ivrs: 10}}, a), 1)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "192.0.2.98"}}]}}, a)
for n <- ~w(+97235551000 +97235551001 +97235551002),
  do: {{:ok, _}} = Core.create_did(p, %{{number: n, trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, %{{items: items}}}} = QPBX.Migration.freepbx_import(s, "{ON_SERVER}", a)
{{:ok, b}} = QPBX.Migration.FreePBX.Backup.read("{ON_SERVER}")
secrets = for e <- QPBX.Migration.FreePBX.Parse.parse(b).extensions, into: %{{}}, do: {{e.number, e.secret}}
items = for i <- items, do: %{{kind: i.kind, name: i.name, status: i.status, notes: i.notes}}
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, tenant: t.id, admin: u.id, items: items, secrets: secrets}}))
''')

items = S["items"]
for i in items:
    print(f"  {i['kind']:<14} {i['status']:<8} {i['name']}  {'; '.join(n for n in i['notes'] if 'password' not in n)}")


def item(kind, start):
    return next((i for i in items if i["kind"] == kind and i["name"].startswith(start)), None)


skipped = [(i["kind"], i["name"]) for i in items if i["status"] == "skipped" and i["kind"] not in ("trunk", "other")
           and (i["kind"], i["name"]) != ("route", "Emergency")]
check("nothing skipped but FreePBX's route for any number (trunks and routes are the platform's)",
      skipped == [("did", "any number")], skipped)
check("FreePBX's users (portal accounts) named as not carried over", item("other", "8 FreePBX users") is not None)
queue = item("queue", "700") or {"notes": []}
check("the queue's only note beside its agents: the join announcement",
      [n for n in queue["notes"] if not n.startswith("agents who")] == ["its join announcement is not carried over"],
      queue["notes"])
for kind, name in [("conference", "800"), ("paging", "900"), ("time_condition", "Night mode"),
                   ("time_condition", "Holiday check"), ("inbound_rule", "035551000"), ("blocked", "0599999999"),
                   ("contact", "Lab Services"), ("parking", "parking 70")]:
    check(f"{kind} {name} imported", (item(kind, name) or {}).get("status") in ("new", "partial"), item(kind, name))

conf = item("conference", "800") or {"notes": []}
pin = next((m.group(1) for n in conf["notes"] if n.startswith("its PIN") and (m := re.search(r"new PIN: (\d+)", n))), "1234")
night = next((n for n in (item("time_condition", "Night mode") or {"notes": []})["notes"] if n.startswith("day/night")), "")
code = re.search(r"\*28(\d+)", night).group(1) if night else "?"


def try_number(number):
    """What 101 dialling `number` would meet ("try a number": the same rules as a real call)."""
    return app(f'''
s = QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}"))
[e] = for e <- QPBX.Core.list_extensions(s), e.number == "101", do: e
r = QPBX.Telephony.explain_dial(s, e.id, "{number}")
IO.puts("JSON" <> Jason.encode!(%{{result: r.result, rule: r[:rule] && r.rule.name}}))
''')


got = try_number("0521234567")
check("a mobile number (route Israel) goes through the dial rules", got["result"] != "blocked", got)
got = try_number("+442079460123")
check("a number abroad no route took is blocked: no rule allows it",
      got == {"result": "blocked", "rule": None}, got)


def path_texts():
    """The newest call's path on the tenant, as the portal words it."""
    return app(f'''
import Ecto.Query
rows = QPBX.Repo.all(from p in QPBX.Telephony.CallPath, where: p.tenant_id == ^"{S["tenant"]}", select: p.steps)
rows = rows |> Enum.sort_by(&hd(&1)["at"]) |> Enum.map(fn steps -> for st <- steps, do:
  st |> QPBX.Web.CallPathParts.text() |> String.replace(~r/[\\x{{2066}}\\x{{2069}}]/u, "") end)
IO.puts("JSON" <> Jason.encode!(rows))
''')


def members():
    return app('''
alias QPBX.Telephony.ESL.Connection
lines = for %{host: h} <- QPBX.Telephony.media_servers(), {:ok, out} <- [Connection.api(h, "conference list")],
  line <- String.split(out, "\\n", trim: true), not String.starts_with?(line, "+OK"), not String.starts_with?(line, "-ERR"), do: line
IO.puts("JSON" <> Jason.encode!(lines))
''')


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


def heard(who, listener):
    do(cmd="heard", name=listener)
    do(cmd="audio", dialog=who, seconds=2)
    time.sleep(0.3)
    return do(cmd="heard", name=listener)["heard"]


def rang(names, seconds):
    end = time.time() + seconds
    while time.time() < end:
        got = [n for n in names if do(cmd="seen", name=n)["seen"]]
        if got:
            return got
        time.sleep(0.3)
    return []


try:
    for i, n in enumerate(n for n in ["101", "102", "103", "104", "105", "106", "107", "109"] if n in S["secrets"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"],
               password=S["secrets"][n], mode="ring")
        what = " (a chan_sip extension in FreePBX)" if n == "109" else ""
        check(f"{n} registers with its FreePBX password{what}", r["status"] == "200", r["status"])

    r = dial("p101", "700")
    check("101 calls queue 700: the queue answers", r["status"] == "200", r["status"])
    agents = rang(["p105", "p106", "p107"], 20)
    check("an agent of the queue rings (105 logged in, 106, 107)", len(agents) == 1, agents)
    if agents:
        do(cmd="answer", name=agents[0])
        time.sleep(2)
        check("…answers and hears the caller", heard(calls[-1], agents[0]) > 80)
    hang_up()

    for p in ("p102", "p103"):
        do(cmd="mode", name=p, mode="answer")
    for p in ("p102", "p103"):
        r = dial(p, "800")
        time.sleep(3.5)
        do(cmd="dtmf", dialog=r.get("dialog"), digits=pin + "#")
    time.sleep(3)
    check("102 and 103 meet in conference 800 with the PIN from the report", len(members()) == 2, members())
    hang_up()

    for p in ("p102", "p103", "p104"):
        do(cmd="mode", name=p, mode="auto")
        do(cmd="seen", name=p)
    r = dial("p101", "900")
    check("101 pages group 900", r["status"] == "200", r["status"])
    time.sleep(4)
    got = [p for p in ("p102", "p103", "p104") if do(cmd="seen", name=p)["seen"]]
    check("the page reaches 102 and 103, not 104 (do not disturb in FreePBX)", got == ["p102", "p103"], got)
    hang_up()

    dial("p101", MAIN)
    time.sleep(4)
    hang_up()
    day = (path_texts() or [[]])[-1]
    check("the main number goes through day/night, open by day", "Time condition Night mode: open" in day, day)
    r = do(cmd="call", **{"from": "p101"}, to=f"*28{code}", wait=10)
    time.sleep(2)
    dial("p101", MAIN)
    time.sleep(4)
    hang_up()
    night_path = (path_texts() or [[]])[-1]
    check(f"after *28{code} (night) it goes to the night destination",
          "Time condition Night mode: closed" in night_path and "Heard the announcement Closed" in night_path, night_path)
finally:
    hang_up()
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + f'\nFile.rm("{ON_SERVER}")\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

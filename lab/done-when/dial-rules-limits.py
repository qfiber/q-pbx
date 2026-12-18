#!/usr/bin/env python3
"""#88 lab check: dial rules by time and PIN with real calls, and a FreePBX route's limits imported.

A throwaway company: a rule allowing abroad only while its time condition is open (its hours
set around the server's clock, then away from it): refused after hours, allowed within them. A
rule with a PIN: the phone types the right one (the call reaches the carrier, the audit log names
whose PIN) and a wrong one (refused, no call out). Then the lab FreePBX 17 backup, its route
given a PIN, a time group and prepended digits, imported into another company: each carried over.
Everything is removed after.

usage: dial-rules-limits.py <vm-ip> [freepbx-backup.tar.gz]
"""
import glob
import io
import json
import os
import subprocess
import sys
import tarfile
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

SSH = lab.ssh_to(sys.argv[1])
SLUG = f"drl-{RUN}"
MIG = os.path.expanduser("~/.local/share/qpbx-lab/mig")
BACKUP = sys.argv[2] if len(sys.argv) > 2 else sorted(glob.glob(f"{MIG}/freepbx-17*-sample.tar.gz"))[-1]
ON_SERVER = "/var/lib/qpbx/drl-freepbx.tar.gz"


def app(code):
    return lab.app(SSH, "alias QPBX.Core\na = {:system, \"lab\"}\np = %Core.Scope{kind: :platform}\n" + code)


CLEANUP = '''
for t <- Core.list_tenants(), String.starts_with?(t.slug, "drl-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "drl-"), do: Core.delete_trunk(p, old, a)
import Ecto.Query
QPBX.Repo.delete_all(from x in "plans", where: like(x.name, "drl-%"))
'''


def limited(path):
    """The backup with its first route given a PIN, a time group and prepended digits."""
    out = io.BytesIO()
    with tarfile.open(path) as src, tarfile.open(fileobj=out, mode="w:gz") as dst:
        for m in src.getmembers():
            data = src.extractfile(m).read() if m.isfile() else None
            if m.name == "modulejson/Core.json":
                doc = json.loads(data)
                route = next(r for r in doc["configs"]["Routing"] if r.get("emergency_route") != "YES")
                route.update(password="4831", time_group_id=77)
                route["patterns"][0]["prepend_digits"] = "1010"
                data = json.dumps(doc).encode()
            elif m.name == "modulejson/Timeconditions.json":
                doc = json.loads(data)
                doc["configs"]["tables"].setdefault("timegroups_details", []).append(
                    {"timegroupid": 77, "time": "08:00-18:00|mon-fri|*|*"})
                data = json.dumps(doc).encode()
            if data is not None:
                m.size = len(data)
                dst.addfile(m, io.BytesIO(data))
            else:
                dst.addfile(m)
    return out.getvalue()


S = app(CLEANUP + f'''
classes = Enum.map(Core.list_destination_classes(), & &1.key)
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}", allowed_destination_classes: classes, max_extensions: 20, max_ivrs: 10, max_queues: 5, max_conferences: 5}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e}} = Core.create_extension(s, %{{number: "101", name: "101"}}, a)
{{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
{{:ok, out}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "127.0.0.38", port: 5098}}]}}, a)
for {{cls, pre}} <- [{{"local", ["+972"]}}, {{"international", []}}],
  do: {{:ok, _}} = Core.create_route(s, %{{name: cls, prefixes: pre, destination_class: cls, trunk_ids: [out.id]}}, a)
{{:ok, tc}} = Core.create_time_condition(s, %{{name: "Office", code: 7, rules: [%{{days: Enum.to_list(1..7), from: "00:00", to: "00:00"}}]}}, a)
{{:ok, abroad}} = Core.create_dial_rule(s, %{{pattern: "00.", action: "allow", name: "Abroad in office hours", time_condition_id: tc.id}}, a)
{{:ok, _}} = Core.create_dial_rule(s, %{{pattern: "05XXXXXXXX", action: "allow", name: "Mobiles with a PIN", pins: [%{{name: "Dana", pin: "4831"}}]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw, tc: tc.id, tenant: t.id}}))
''')


def hours(around_now):
    """The time condition's hours: two hours around the company's clock now, or away from it."""
    return app(f'''
tc = Core.get_time_condition!(%Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}, "{S["tc"]}")
now = DateTime.now!("Asia/Jerusalem")
h = if {str(around_now).lower()}, do: now.hour, else: rem(now.hour + 12, 24)
from = Time.new!(rem(h + 23, 24), 0, 0) |> Calendar.strftime("%H:%M")
to = Time.new!(rem(h + 1, 24), 59, 0) |> Calendar.strftime("%H:%M")
{{:ok, _}} = Core.update_time_condition(%Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}, tc, %{{rules: [%{{days: Enum.to_list(1..7), from: from, to: to}}]}}, a)
IO.puts("JSON" <> Jason.encode!([from, to]))
''')


time.sleep(8)  # Kamailio takes the new domain and login (one reload per 5 s at most)
do, ua = lab.sipua(SSH)
try:
    r = do(cmd="phone", name="p101", ip="127.0.0.101", user="101", domain=S["domain"], password=S["pw"], mode="answer")
    check("101 registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="out", ip="127.0.0.38", port=5098, mode="answer")

    def abroad():
        r = do(cmd="call", **{"from": "p101", "to": "00441234567890", "wait": 10})
        time.sleep(1.5)
        seen = do(cmd="seen", name="out")["seen"]
        return r.get("status"), (seen or [{}])[-1].get("ruri", "")

    span = hours(False)
    time.sleep(2)
    st, ruri = abroad()
    check(f"abroad after hours ({span[0]}-{span[1]} away from now) is refused", st != "200" and ruri == "", f"{st} {ruri}")
    span = hours(True)
    time.sleep(2)
    st, ruri = abroad()
    check(f"abroad within its hours ({span[0]}-{span[1]}) goes out", st == "200" and "441234567890" in ruri, f"{st} {ruri}")

    def with_pin(digits):
        r = do(cmd="call", **{"from": "p101", "to": "0521234567", "wait": 10, "hold": True})
        if r.get("dialog"):
            time.sleep(3.5)  # the answer, a second, then the prompt
            do(cmd="dtmf", dialog=r["dialog"], digits=digits)
            time.sleep(4)
            do(cmd="bye", dialog=r["dialog"])
        time.sleep(1)
        seen = do(cmd="seen", name="out")["seen"]
        return r.get("status"), (seen or [{}])[-1].get("ruri", "")

    st, ruri = with_pin("4831#")
    check("the right PIN: the call reaches the carrier", st == "200" and "521234567" in ruri, f"{st} {ruri}")
    st, ruri = with_pin("1111#")
    check("a wrong PIN: no call out", ruri == "", f"{st} {ruri}")
    used = app(f'''import Ecto.Query
rows = QPBX.Repo.all(from l in QPBX.Core.AuditLog, where: l.tenant_id == ^"{S["tenant"]}" and l.action in ["dial_rule.pin_used", "call.blocked"], select: {{l.action, l.changes}})
IO.puts("JSON" <> Jason.encode!(for {{act, ch}} <- rows, do: [act, ch["pin_of"], ch["rule"]]))''')
    check("the audit log names whose PIN let the call out", ["dial_rule.pin_used", "Dana", "Mobiles with a PIN"] in used, used)
    check("…and the refused one", any(u[0] == "call.blocked" and u[2] == "Mobiles with a PIN" for u in used), used)
finally:
    ua.stdin.close()
    ua.terminate()

subprocess.run(SSH + [f"sudo tee {ON_SERVER} >/dev/null && sudo chown qpbx {ON_SERVER}"], input=limited(BACKUP), check=True)
imp = app(f'''
plan = Enum.find(Core.list_plans(), &(&1.name == "{SLUG}"))
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}-fpbx", slug: "{SLUG}-fpbx", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}-fpbx@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
trunk = Enum.find(Core.list_trunks(p), &(&1.name == "{SLUG}"))
{{:ok, home}} = Core.create_route(s, %{{name: "IL", prefixes: ["+972"], destination_class: "local", trunk_ids: [trunk.id]}}, a)
{{:ok, %{{items: items}}}} = QPBX.Migration.freepbx_import(s, "{ON_SERVER}", a)
File.rm("{ON_SERVER}")
route = Enum.find(items, &(&1.kind == :route and &1.status != :skipped))
tc = Enum.find(Core.list_time_conditions(s), &(&1.name == "#{{route.name}} hours"))
rules = Core.list_dial_rules(s)
home = Core.get_route!(s, home.id)
IO.puts("JSON" <> Jason.encode!(%{{
  routes: for(i <- items, i.kind == :route, do: [i.name, i.status, i.notes]),
  tc: tc && Enum.map(tc.rules, &[&1.days, &1.from, &1.to]),
  timed: tc != nil and rules != [] and Enum.all?(rules, &(&1.time_condition_id == tc.id)),
  pins: Enum.map(rules, fn r -> Enum.map(r.pins, & &1.name) end),
  route: [home.strip_digits, home.add_prefix]}}))
''')
first = next((r for r in imp["routes"] if r[1] != "skipped"), None)
check("the route with a PIN, a time group and prepended digits imports whole", first is not None and first[1] == "new", imp["routes"])
check("…its time group as a time condition", imp["tc"] == [[[1, 2, 3, 4, 5], "08:00", "18:00"]] and imp["timed"] is True, imp)
check("…its PIN on its rules", imp["pins"] and all(p == ["Route PIN 1"] for p in imp["pins"]), imp["pins"])
check("…its prepended digits on the company's route", imp["route"] == [4, "10100"], imp["route"])

left = app(CLEANUP + 'IO.puts("JSON" <> Jason.encode!(Enum.count(Core.list_tenants(), &String.starts_with?(&1.slug, "drl-"))))')
check("the throwaway companies are removed", left == 0, left)

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

#!/usr/bin/env python3
"""#87 lab check: the outside-line prefix with real calls, and from a FreePBX backup.

A throwaway company with prefix 9 (required): its phone dials 9 and a mobile number, and the test
carrier gets the mobile number; the same number without 9 is refused; 100 and 9100 both reach the
emergency route's carrier; an extension starting with 9 is refused. Then the lab FreePBX 17
backup, its routes changed to strip 9 (its 900 paging group taken out, as it would clash),
imported into another company: the prefix is set. Everything is removed after.

usage: outside-prefix.py <vm-ip> [freepbx-backup.tar.gz]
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
SLUG = f"opx-{RUN}"
MIG = os.path.expanduser("~/.local/share/qpbx-lab/mig")
BACKUP = sys.argv[2] if len(sys.argv) > 2 else sorted(glob.glob(f"{MIG}/freepbx-17*-sample.tar.gz"))[-1]
ON_SERVER = "/var/lib/qpbx/opx-freepbx.tar.gz"


def app(code):
    return lab.app(SSH, "alias QPBX.Core\na = {:system, \"lab\"}\np = %Core.Scope{kind: :platform}\n" + code)


CLEANUP = '''
for t <- Core.list_tenants(), String.starts_with?(t.slug, "opx-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "opx-") do
  for e <- Core.list_emergency_routes(), e.trunk_id == old.id, do: Core.delete_emergency_route(p, e.id, a)
  Core.delete_trunk(p, old, a)
end
'''


def strip_9(path):
    """The backup with every route pattern stripping 9 and no paging group."""
    out = io.BytesIO()
    with tarfile.open(path) as src, tarfile.open(fileobj=out, mode="w:gz") as dst:
        for m in src.getmembers():
            data = src.extractfile(m).read() if m.isfile() else None
            if m.name == "modulejson/Core.json":
                doc = json.loads(data)
                for r in doc["configs"]["Routing"]:
                    if r.get("emergency_route") != "YES":
                        for pt in r["patterns"]:
                            pt["match_pattern_prefix"] = "9"
                data = json.dumps(doc).encode()
            elif m.name == "modulejson/Paging.json":
                doc = json.loads(data)
                doc["configs"]["data"] = []
                data = json.dumps(doc).encode()
            if data is not None:
                m.size = len(data)
                dst.addfile(m, io.BytesIO(data))
            else:
                dst.addfile(m)
    return out.getvalue()


S = app(CLEANUP + f'''
plan = Enum.find(Core.list_plans(), &(&1.name == "fpbx-lab")) || elem(Core.create_plan(%{{name: "fpbx-lab",
  max_extensions: 20, max_queues: 5, max_conferences: 5, max_ivrs: 10}}, a), 1)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, _}} = Core.create_dial_rule(s, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, a)
{{:ok, e}} = Core.create_extension(s, %{{number: "101", name: "101"}}, a)
{{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
{{:ok, out}} = Core.create_trunk(p, %{{name: "{SLUG}-out", auth_mode: "ip", addresses: [%{{host: "127.0.0.38", port: 5098}}]}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "out", prefixes: ["+972"], destination_class: "local", trunk_ids: [out.id]}}, a)
{{:ok, em}} = Core.create_trunk(p, %{{name: "{SLUG}-em", auth_mode: "ip", addresses: [%{{host: "127.0.0.39", port: 5099}}]}}, a)
for r <- Core.list_emergency_routes(), r.number == "100", do: Core.delete_emergency_route(p, r.id, a)
{{:ok, _}} = Core.create_emergency_route(p, %{{number: "100", trunk_id: em.id}}, a)
saved = Core.save_call_settings(s, %{{outside_prefix: "9", outside_prefix_only: true}}, a)
ext9 = Core.create_extension(s, %{{number: "950", name: "Nine"}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw, saved: match?({{:ok, _}}, saved),
  ext9: (case ext9 do {{:error, cs}} -> inspect(cs.errors); _ -> "made" end)}}))
''')

check("the company saves prefix 9, required", S["saved"] is True, S)
check("an extension starting with 9 is refused", "outside-line prefix" in S["ext9"], S["ext9"])

time.sleep(8)  # Kamailio takes the new domain and login (one reload per 5 s at most)
do, ua = lab.sipua(SSH)
try:
    r = do(cmd="phone", name="p101", ip="127.0.0.101", user="101", domain=S["domain"], password=S["pw"], mode="answer")
    check("101 registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="out", ip="127.0.0.38", port=5098, mode="answer")
    do(cmd="carrier", name="em", ip="127.0.0.39", port=5099, mode="answer")

    def dialled(number, carrier):
        r = do(cmd="call", **{"from": "p101", "to": number, "wait": 10})
        time.sleep(1.5)
        seen = do(cmd="seen", name=carrier)["seen"]
        return r.get("status"), (seen or [{}])[-1].get("ruri", "")

    st, ruri = dialled("90521234567", "out")
    check("9 and a mobile number goes out as that number", st == "200" and ruri.startswith(("sip:+972521234567@", "sip:0521234567@")), f"{st} {ruri}")
    st, ruri = dialled("0521234567", "out")
    check("without 9 it is refused (the company requires it)", st != "200" and ruri == "", f"{st} {ruri}")
    for n in ["100", "9100"]:
        st, ruri = dialled(n, "em")
        check(f"{n} reaches the emergency route", st == "200" and ruri.startswith("sip:100@"), f"{st} {ruri}")

    rec = app(f'''t = Enum.find(Core.list_tenants(), &(&1.slug == "{SLUG}"))
Process.sleep(5000)
r = QPBX.Repo.query!("select destination from cdrs where tenant_id = $1 and destination like '%521234567' order by inserted_at desc limit 1", [Ecto.UUID.dump!(t.id)])
IO.puts("JSON" <> Jason.encode!(r.rows))''')
    check("the call record shows the number without 9", rec and rec[0][0] == "0521234567", rec)
finally:
    ua.stdin.close()
    ua.terminate()

subprocess.run(SSH + [f"sudo tee {ON_SERVER} >/dev/null && sudo chown qpbx {ON_SERVER}"], input=strip_9(BACKUP), check=True)
imp = app(f'''
plan = Enum.find(Core.list_plans(), &(&1.name == "fpbx-lab"))
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}-fpbx", slug: "{SLUG}-fpbx", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}-fpbx@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, %{{items: items}}}} = QPBX.Migration.freepbx_import(s, "{ON_SERVER}", a)
File.rm("{ON_SERVER}")
c = Core.call_settings(s)
IO.puts("JSON" <> Jason.encode!(%{{items: for(i <- items, i.kind == :call_settings, do: [i.name, i.status]),
  prefix: c.outside_prefix, only: c.outside_prefix_only}}))
''')
check("a FreePBX backup whose routes strip 9 imports with the prefix set", imp["prefix"] == "9" and imp["only"] is True and imp["items"] == [["outside-line prefix 9", "new"]], imp)

left = app(CLEANUP + 'IO.puts("JSON" <> Jason.encode!(Enum.count(Core.list_tenants(), &String.starts_with?(&1.slug, "opx-"))))')
check("the throwaway companies are removed", left == 0, left)

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

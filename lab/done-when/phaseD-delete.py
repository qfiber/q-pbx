#!/usr/bin/env python3
"""D-7 lab check: deleting a company on a real server.

A throwaway company gets an extension with a phone login (registers over SIP), a prompt and a
voicemail greeting (encrypted files on disk) and a number. Deleted as the page and the API do
(`QPBX.Telephony.delete_tenant/2`): the files are gone from disk, the phone's REGISTER is
refused at once (Kamailio dropped the domain and login), the number is back with the platform,
unassigned, and the audit log names the company.

usage: phaseD-delete.py <vm-ip>
"""
import json, os, re, shlex, subprocess, sys, time

VM = sys.argv[1]
LAB = os.path.expanduser("~/.local/share/qpbx-lab")
SSH = ["ssh", "-o", "IdentitiesOnly=yes", "-i", f"{LAB}/id_ed25519", "-o", f"UserKnownHostsFile={LAB}/known_hosts", f"debian@{VM}"]
HERE = os.path.dirname(os.path.abspath(__file__))
SLUG = f"del-{int(time.time()):x}"
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  ({detail})" if detail else ""), flush=True)


def app(code):
    p = subprocess.run(SSH + ["sudo /usr/local/sbin/qpbx rpc " + shlex.quote(code)], capture_output=True, text=True)
    m = re.search(r"JSON(.*)$", p.stdout, re.M)
    if not m:
        raise SystemExit("app call failed:\n" + p.stdout + p.stderr)
    return json.loads(m.group(1))


def on_disk(keys):
    paths = " ".join(shlex.quote(f"/var/lib/qpbx/{k}") for k in keys)
    out = subprocess.run(SSH + [f"sudo ls {paths} 2>/dev/null | wc -l"], capture_output=True, text=True).stdout
    return int(out.strip() or 0)


def register(user, domain, password):
    p = subprocess.run([sys.executable, f"{HERE}/../tools/sip_register.py", VM, user, domain, password], capture_output=True, text=True)
    return (p.stdout.strip() or p.stderr.strip()).splitlines()[-1]


S = app(f'''
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "del-"), do: QPBX.Telephony.delete_tenant(t, {{:system, "lab"}})
a = {{:system, "lab"}}
p = %QPBX.Core.Scope{{kind: :platform}}
{{:ok, t}} = QPBX.Core.create_tenant(%{{name: "Delete check", slug: "{SLUG}", timezone: "UTC", locale: "en", plan_id: hd(QPBX.Core.list_plans()).id}}, a)
{{:ok, u}} = QPBX.Core.create_user(t, %{{email: "{SLUG}@lab.test", name: "D"}}, "tenant_admin", a)
s = QPBX.Core.scope_for(u)
{{:ok, e}} = QPBX.Core.create_extension(s, %{{number: "101", name: "E"}}, a)
{{:ok, _, pw}} = QPBX.Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
wav = File.read!("/usr/share/qpbx/sounds/en/us/callie/ivr/8000/ivr-thank_you.wav")
{{:ok, pr}} = QPBX.Telephony.upload_prompt(s, "P", wav, a)
{{:ok, _}} = QPBX.Telephony.save_mailbox(s, e.id, %{{enabled: true, pin: "739164"}}, a)
:ok = QPBX.Telephony.put_greeting(s, e.id, "unavailable", wav, a)
keys = QPBX.Telephony.TenantRemoval.file_keys(t.id)
trunk = hd(QPBX.Core.list_trunks(p))
{{:ok, d}} = QPBX.Core.create_did(p, %{{number: "+97239{int(time.time()) % 1000000:06d}", trunk_id: trunk.id, tenant_id: t.id}}, a)
IO.puts("JSON" <> Jason.encode!(%{{id: t.id, domain: t.sip_domain, pw: pw, keys: keys, prompt: pr.file_key, did: d.id}}))
''')
time.sleep(2)
check("before: the phone registers", register("101", S["domain"], S["pw"]).startswith("SIP/2.0 200"))
check("before: its prompt and greeting are on disk", on_disk(S["keys"]) == len(S["keys"]) >= 2, f"{on_disk(S['keys'])} of {len(S['keys'])}")

R = app(f'''
t = QPBX.Core.get_tenant!("{S["id"]}")
{{:ok, _, r}} = QPBX.Telephony.delete_tenant(t, {{:system, "lab"}})
d = QPBX.Repo.get!(QPBX.Core.Did, "{S["did"]}")
import Ecto.Query
audit = QPBX.Repo.exists?(from l in QPBX.Core.AuditLog, where: l.action == "tenant.delete" and fragment("?->>'slug'", l.changes) == "{SLUG}")
IO.puts("JSON" <> Jason.encode!(%{{files: r.files, gone: is_nil(QPBX.Core.get_tenant(t.id)), did_tenant: d.tenant_id, audit: audit}}))
''')
check("deleted: the company is gone, its files counted", R["gone"] and R["files"] == len(S["keys"]), f"{R['files']} files")
check("its files are gone from disk", on_disk(S["keys"]) == 0)
time.sleep(1)
reply = register("101", S["domain"], S["pw"])
check("the phone's REGISTER is refused at once", not reply.startswith("SIP/2.0 200"), reply)
check("its number is back with the platform, unassigned", R["did_tenant"] is None)
check("the audit log names the company", R["audit"])
app(f'QPBX.Repo.delete!(QPBX.Repo.get!(QPBX.Core.Did, "{S["did"]}"))\nIO.puts("JSON{{}}")')

print(f"\n{sum(results)} passed, {len(results) - sum(results)} failed.")
sys.exit(0 if all(results) else 1)

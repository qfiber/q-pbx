#!/usr/bin/env python3
"""#71 lab check: the platform's limits on a real server, each change used at once, no restart.

How long a real phone may stay registered (longer and shorter than it asks for, also after a
Kamailio restart); the largest recording and fax through nginx and the API, above and below what they
were; the largest FreePBX
backup and the rows of a CSV file; the largest email Postfix and the app take.
Restarts Kamailio. Everything is put back.

usage: platform-limits.py <vm-ip>
"""
import os
import smtplib
import subprocess
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"pl-{RUN}"
TOOLS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools")

CLEANUP = '''
alias QPBX.Core
a = {:system, "lab"}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "pl-"), do: QPBX.Telephony.delete_tenant(t, a)
{:ok, _} = Core.update_platform_limits(%{fax_upload_mb: 20, audio_upload_mb: 5, csv_rows: 2000, backup_upload_mb: 200, provisioning_requests_per_minute: 30}, a)
{:ok, _} = QPBX.Edge.update_settings(%{registration_min_seconds: 60, registration_max_seconds: 3600}, a)
{:ok, _} = QPBX.Fax.update_mail_settings(%{message_mb: 10}, a)
p = %Core.Scope{kind: :platform}
for k <- Core.list_api_keys(p), k.name == "platform-limits", do: Core.revoke_api_key(p, k.id, a)
'''

S = lab.app(SSH, CLEANUP + f'''
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Etc/UTC", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
s = %Core.Scope{{kind: :tenant, tenant_id: t.id}}
{{:ok, e}} = Core.create_extension(s, %{{number: "101", name: "Desk"}}, a)
{{:ok, d, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
{{:ok, _, key}} = Core.create_api_key(s, %{{name: "{SLUG}", scopes: ["read", "write", "admin"]}}, a)
{{:ok, _, pkey}} = Core.create_api_key(%Core.Scope{{kind: :platform}}, %{{name: "platform-limits", scopes: ["read", "write", "admin"]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{platform: pkey, domain: t.sip_domain, user: d.sip_credential.username, pw: pw, key: key, host: QPBX.Web.Endpoint.host()}}))
''')

key = S["key"]


def limits(code):
    lab.app(SSH, f'a = {{:system, "lab"}}\n{code}\nIO.puts("JSON1")')


def registered(asked):
    out = subprocess.run([sys.executable, f"{TOOLS}/sip_register.py", VM, S["user"], S["domain"], S["pw"], S["user"], str(asked)],
                         capture_output=True, text=True).stdout.split("\n")
    return int(out[1]) if "200" in out[0] else out[0]


def upload(path, body):
    req = urllib.request.Request(f"https://{S['host']}{path}", data=body, method="POST",
                                 headers={"authorization": f"Bearer {S['key']}", "content-type": "application/octet-stream"})
    try:
        return urllib.request.urlopen(req, context=lab.insecure_tls(), timeout=300).status
    except urllib.error.HTTPError as e:
        return e.code


def wav(mb):
    n = int(mb * 1_000_000) - 44
    head = b"RIFF" + (36 + n).to_bytes(4, "little") + b"WAVEfmt " + bytes.fromhex("1000000001000100401f0000803e000002001000")
    return head + b"data" + n.to_bytes(4, "little") + bytes(n)


lab.point_lab_names_at(VM)
try:
    check("a phone asking for 2 hours gets 1, one asking for 30 seconds gets 60",
          (registered(7200), registered(30)) == (3600, 60))
    limits("{:ok, _} = QPBX.Edge.update_settings(%{registration_min_seconds: 120, registration_max_seconds: 600}, a)")
    time.sleep(7)
    got = (registered(7200), registered(30))
    check("set to 120 and 600 seconds, the next registrations follow", got == (600, 120), got)
    lab.run(SSH, "sudo systemctl restart kamailio")
    time.sleep(6)
    got = (registered(7200), registered(30))
    check("…and right after a Kamailio restart", got == (600, 120), got)

    got = upload("/v1/prompts?name=six", wav(6)), upload("/v1/prompts?name=four", wav(4))
    check("a recording of 6 MB is refused, one of 4 MB taken", got[0] in (413, 422) and got[1] == 201, got)
    limits("{:ok, _} = QPBX.Core.update_platform_limits(%{audio_upload_mb: 20, fax_upload_mb: 50}, a)")
    got = upload("/v1/prompts?name=eighteen", wav(18))
    check("set to 20 MB, one of 18 MB is taken through nginx", got == 201, got)
    got = upload("/v1/faxes?to=100", b"%PDF-1.4\n" + bytes(45_000_000))
    check("set to 50 MB, a fax of 45 MB reaches the app (which only misses a fax box)", got == 400, got)

    tid = lab.app(SSH, f'IO.puts("JSON" <> Jason.encode!(Enum.find(QPBX.Core.list_tenants(), &(&1.slug == "{SLUG}")).id))')
    S["key"] = S["platform"]
    path = f"/v1/tenants/{tid}/freepbx-import"
    big = bytes(250_000_000)
    got = [upload(path, big)]
    limits("{:ok, _} = QPBX.Core.update_platform_limits(%{backup_upload_mb: 300}, a)")
    got.append(upload(path, big))
    check("a backup of 250 MB is refused at 200, and read (not a backup) once 300 is set", got[0] in (413, 422) and got[1] == 400, got)

    rows = "number,name\n" + "".join(f"{n},Ext {n}\n" for n in range(1000, 6000))
    S["key"] = key
    got = [upload("/v1/extensions/import", rows.encode())]
    limits("{:ok, _} = QPBX.Core.update_platform_limits(%{csv_rows: 10000}, a)")
    start = time.time()
    got.append(upload("/v1/extensions/import", rows.encode()))
    check("a CSV file of 5,000 rows is refused at 2,000, and checked once 10,000 is set", got == [400, 200], (got, f"{time.time() - start:.1f} s"))
    # Phone files from one address: each a different unknown MAC (404), so only the address counts.
    def fetches(n):
        codes = []
        for i in range(n):
            req = urllib.request.Request(f"https://{S['host']}/prov/cfg{int(time.time()) % 4096:03x}{i:09x}.xml")
            try:
                codes.append(urllib.request.urlopen(req, context=lab.insecure_tls(), timeout=30).status)
            except urllib.error.HTTPError as e:
                codes.append(e.code)
        return codes

    limits("{:ok, _} = QPBX.Core.update_platform_limits(%{provisioning_requests_per_minute: 10}, a)")
    got = fetches(12)
    check("phone files from one address: 10 a minute, the 11th refused (429)",
          got[:10] == [404] * 10 and got[10:] == [429, 429], got)
    limits("{:ok, _} = QPBX.Core.update_platform_limits(%{provisioning_requests_per_minute: 40}, a)")
    got = fetches(20)
    check("…set to 40, the same address fetches again at once", 429 not in got, got)

    sizes = []
    for mb in (10, 1):
        limits("{:ok, _} = QPBX.Fax.update_mail_settings(%%{message_mb: %d}, a)" % mb)
        with smtplib.SMTP(VM, 25, local_hostname="mx.limits.test", timeout=60) as s:
            s.ehlo()
            sizes.append(int(s.esmtp_features.get("size", "0")))
    check("Postfix takes what the most setting (25 MB) becomes in an email", sizes == [35_000_000] * 2, sizes)
    door = lab.run(SSH, "sudo python3 -c 'import smtplib; s=smtplib.SMTP(\"127.0.0.1\",2525); s.ehlo(); print(s.esmtp_features[\"size\"])'").stdout.strip()
    check("…and the app what is set: 1 MB of documents", door == "1400000", door)
finally:
    lab.app(SSH, CLEANUP + 'IO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

#!/usr/bin/env python3
"""#17 lab check: a company's emails through its own mail server, for real.

The lab mail catcher (lab/tools/smtp_sink.py) on the backup VM is the company's server. A
throwaway company on a plan with the `smtp` feature sets it through the API; a test email and
a new user's setup link arrive there from the company's own sender, through the real SMTP
client on the server. A server inside a private network the installation does not allow is
refused in plain words; a plan without the feature cannot save one.

usage: tenant-smtp.py <vm-ip> <backup-vm-ip>
"""
import email
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM, RX = sys.argv[1], sys.argv[2]
SSH, RX_SSH = lab.ssh_to(VM), lab.ssh_to(RX)
BASE = "https://portal.pbx.lab.test"
lab.point_lab_names_at(VM)
CTX = lab.insecure_tls()
SLUG = f"sm-{RUN}"
SMTP_PORT, MAILDIR = 2526, "/tmp/qpbx-smtp-tenant"
FROM = "pbx@company.test"

CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "sm-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
for pl <- Core.list_plans(), String.starts_with?(pl.name, "sm-"), do: QPBX.Repo.delete!(pl)
'''


def app(code):
    return lab.app(SSH, code)


def api(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(BASE + path, data=data, method=method,
                               headers={"authorization": "Bearer " + S["key"], "content-type": "application/json"})
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=30) as res:
            raw = res.read()
            return res.status, json.loads(raw) if raw else None
    except urllib.error.HTTPError as e:
        raw = e.read()
        return e.code, json.loads(raw) if raw else None


def mails(want, wait=15):
    """The messages the catcher got, once `want` of them arrived (at most `wait` s)."""
    end = time.time() + wait
    while True:
        names = lab.run(RX_SSH, f"ls {MAILDIR} 2>/dev/null").stdout.split()
        if len(names) >= want or time.time() > end:
            return [email.message_from_string(lab.run(RX_SSH, f"cat {MAILDIR}/{n}").stdout) for n in sorted(names)]
        time.sleep(0.5)


S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}", allowed_destination_classes: ["local"], features: %{{"smtp" => true}}}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "Company {RUN}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
{{:ok, _, key}} = Core.create_api_key(Core.scope_for(u), %{{name: "sm", scopes: ["read", "write", "admin"]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{key: key, tenant: t.id, name: t.name, plan: plan.id}}))
''')

with open(os.path.join(lab.TOOLS, "smtp_sink.py")) as f:
    lab.run(RX_SSH, "cat > /tmp/qpbx-smtp-sink.py", stdin=f.read())
lab.run(RX_SSH, "pkill -f 'qpbx-smtp-sink.py 2526'")  # a run cut short
sink = subprocess.Popen(RX_SSH + [f"rm -rf {MAILDIR}; exec python3 -u /tmp/qpbx-smtp-sink.py {SMTP_PORT} {MAILDIR}"])

try:
    time.sleep(1.5)
    status, body = api("PATCH", "/v1/mail-settings", {"smtp_host": RX, "smtp_port": SMTP_PORT, "mail_from": FROM})
    check("the company's server is saved through the API, in use", status == 200 and body["data"]["in_use"], status)

    status, _ = api("POST", "/v1/mail-settings/test", {"to": "boss@company.test"})
    got = mails(1)
    m = got[0] if got else {}
    check("a test email reaches the company's server, from its own sender and name",
          status == 204 and m and FROM in m["From"] and S["name"] in m["From"] and "boss@company.test" in m["To"],
          f"{status} {m and m['From']}")

    app(f'''
t = QPBX.Core.get_tenant("{S['tenant']}")
{{:ok, u}} = QPBX.Core.create_user(t, %{{email: "new-{RUN}@company.test", name: "New"}}, "tenant_user", {{:system, "lab"}})
{{:ok, _}} = QPBX.Notify.deliver_setup_link(u, "https://portal.pbx.lab.test/setup/lab")
IO.puts("JSON1")
''')
    got = mails(2)
    m = got[1] if len(got) > 1 else {}
    check("a new user's setup link goes the same way", m and FROM in m["From"] and f"new-{RUN}@company.test" in m["To"],
          m and m["From"])

    status, _ = api("PATCH", "/v1/mail-settings", {"smtp_host": "10.1.2.3"})
    status, body = api("POST", "/v1/mail-settings/test", {"to": "boss@company.test"})
    check("a server inside a private network is refused, in plain words",
          status == 502 and "private network" in json.dumps(body), f"{status} {body}")

    app(f'''
{{:ok, _}} = QPBX.Core.update_plan(QPBX.Core.get_plan!("{S['plan']}"), %{{features: %{{}}}}, {{:system, "lab"}})
IO.puts("JSON1")
''')
    status, body = api("PATCH", "/v1/mail-settings", {"smtp_host": RX})
    check("a plan without the feature cannot save one (422 not_in_plan)", status == 422 and "not_in_plan" in json.dumps(body), status)
    status, body = api("GET", "/v1/mail-settings")
    check("…and its saved server is no longer in use", status == 200 and not body["data"]["in_use"], body)
finally:
    sink.terminate()
    lab.run(RX_SSH, f"pkill -f 'qpbx-smtp-sink.py 2526'; rm -rf {MAILDIR}")
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

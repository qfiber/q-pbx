#!/usr/bin/env python3
"""Lab only: attack-style scans of a lab server, never production.

- ZAP (container ghcr.io/zaproxy/zaproxy:stable): a baseline scan of the portal (crawl, passive
  checks) and an active scan of the /v1 API from its OpenAPI description, with a throwaway
  tenant's API key.
- SIPVicious (pipx install sipvicious): svmap (what the server tells a scanner), svwar (can
  extensions be told apart from non-extensions), svcrack (a small password list against a real
  device login).

The throwaway tenant is deleted at the end. Reports go to ~/.local/share/qpbx-lab/work/scan/<time>/.
Note: addresses on the lab's management allow list are never SIP-banned, so from this machine
svcrack shows the password check, not the ban (phase2-protect.py checks bans from the server).

usage: security_scan.py <vm-ip> [--skip-zap] [--skip-sip]
"""
import json
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
PORTAL = "portal.pbx.lab.test"
OUT = os.path.join(lab.LAB, "work", "scan", time.strftime("%Y%m%d-%H%M%S"))
SV = os.path.expanduser("~/.local/bin/sipvicious_")
os.makedirs(OUT, exist_ok=True)

setup = lab.app(SSH, f'''
alias QPBX.Core
a = {{:system, "lab-scan"}}
{{:ok, t}} = Core.create_tenant(%{{name: "Scan {lab.RUN}", slug: "scan-{lab.RUN}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "scan-{lab.RUN}@x.test", name: "Scan"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e}} = Core.create_extension(s, %{{number: "201", name: "Scan"}}, a)
{{:ok, d, _pw}} = Core.add_device(s, e, %{{label: "desk", kind: "desk_phone"}}, a)
d = QPBX.Repo.preload(d, :sip_credential)
{{:ok, _k, token}} = Core.create_api_key(s, %{{name: "scan", scopes: ~w(read write calls fax admin)}}, a)
IO.puts("JSON" <> Jason.encode!(%{{id: t.id, domain: t.sip_domain, token: token, user: d.sip_credential.username}}))
''')


def zap(script, *args, auth=None):
    """One ZAP packaged scan in the container; reports land in OUT. Exit codes 1 and 2 mean
    warnings or failures were found, which is the point, not an error. `auth` goes in every
    request's Authorization header (ZAP_AUTH_HEADER_VALUE)."""
    env = ["-e", f"ZAP_AUTH_HEADER_VALUE={auth}"] if auth else []
    cmd = ["podman", "run", "--rm", "--userns=keep-id:uid=1000,gid=1000", *env,
           f"--add-host={PORTAL}:{VM}", "-v", f"{OUT}:/zap/wrk:rw,Z",
           "ghcr.io/zaproxy/zaproxy:stable", script, *args]
    return subprocess.run(cmd, capture_output=True, text=True)


def zap_summary(name):
    path = os.path.join(OUT, f"{name}.json")
    if not os.path.exists(path):
        return f"{name}: no report"
    risks = {}
    for site in json.load(open(path)).get("site", []):
        for alert in site.get("alerts", []):
            risk = alert.get("riskdesc", "?").split(" ")[0]
            risks.setdefault(risk, []).append(alert.get("alert"))
    return f"{name}: " + "; ".join(f"{r} {len(a)} ({', '.join(sorted(set(a))[:6])})" for r, a in sorted(risks.items()))


def sv(tool, *args, timeout=300):
    p = subprocess.run([SV + tool, *args], capture_output=True, text=True, timeout=timeout)
    text = p.stdout + p.stderr
    open(os.path.join(OUT, f"{tool}.txt"), "w").write(text)
    return text


try:
    if "--skip-zap" not in sys.argv:
        print("ZAP baseline (portal)...", flush=True)
        zap("zap-baseline.py", "-t", f"https://{PORTAL}/login", "-r", "portal.html", "-J", "portal.json", "-I")
        print(zap_summary("portal"), flush=True)
        print("ZAP API scan (active, /v1 with a tenant key)...", flush=True)
        zap("zap-api-scan.py", "-t", f"https://{PORTAL}/v1/openapi.json", "-f", "openapi",
            "-r", "api.html", "-J", "api.json", "-I", auth=f"Bearer {setup['token']}")
        print(zap_summary("api"), flush=True)

    if "--skip-sip" not in sys.argv:
        print("SIPVicious svmap...", flush=True)
        print(sv("svmap", "-p5060", VM).strip()[-600:], flush=True)
        print("SIPVicious svwar (extensions 100-300 on the scan tenant's domain)...", flush=True)
        out = sv("svwar", "-e100-300", "-m", "REGISTER", f"--domain={setup['domain']}", VM)
        print(out.strip()[-800:], flush=True)
        words = os.path.join(OUT, "words.txt")
        open(words, "w").write("\n".join(["1234", "0000", "password", "admin", setup["user"], "123456", "201"]) + "\n")
        print(f"SIPVicious svcrack (7 passwords against {setup['user']})...", flush=True)
        out = sv("svcrack", "-u", setup["user"], "-d", words, f"--domain={setup['domain']}", VM)
        print(out.strip()[-600:], flush=True)
finally:
    lab.app(SSH, f'''
t = QPBX.Core.get_tenant!("{setup["id"]}")
{{:ok, _, _}} = QPBX.Telephony.delete_tenant(t, {{:system, "lab-scan"}})
IO.puts("JSON{{}}")
''')
    print(f"\nReports: {OUT}", flush=True)

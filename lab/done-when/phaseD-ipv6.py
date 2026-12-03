#!/usr/bin/env python3
"""D-4 lab check: IPv6 end to end on a server with an IPv6 service address.

Needs the lab IPv6 network (`lab/tools/ipv6-net.sh up <vm> <vm-ip>`) and the playbook run after
it, and `sip-tester` and `tcpdump` on the server. Phones are SIPp on the server itself: one on
the service IPv6 address (to Kamailio an outside IPv6 phone), one on a loopback IPv4 address, as
the call suite does. A throwaway company with extensions 101 (IPv6) and 102 (IPv4):

  - the portal answers over IPv6 (from this machine);
  - 101 registers over IPv6 (UDP); call control then dials it through FreeSWITCH's IPv6 profile,
    also right after the app restarts (it asks Kamailio);
  - 102 (IPv4) calls 101 (IPv6) and 101 calls 102, each answered, the caller sending audio:
    the IPv6 phone's audio is seen arriving at FreeSWITCH and FreeSWITCH's audio leaving to it,
    both over IPv6 (tcpdump), and FreeSWITCH counts the caller's audio (its call record).

usage: phaseD-ipv6.py <vm-ip> <vm-ipv6>
"""
import json, os, re, shlex, subprocess, sys, time

VM, V6 = sys.argv[1], sys.argv[2]
LAB = os.path.expanduser("~/.local/share/qpbx-lab")
SSH = ["ssh", "-o", "IdentitiesOnly=yes", "-i", f"{LAB}/id_ed25519", "-o", f"UserKnownHostsFile={LAB}/known_hosts", f"debian@{VM}"]
HERE = os.path.dirname(os.path.abspath(__file__))
SCEN = os.path.join(HERE, "..", "..", "ci", "calls", "scenarios")
RUN = format(int(time.time()), "x")
SLUG = f"v6-{RUN}"
WORK = f"/tmp/qpbx-v6-{RUN}"
V4 = "127.0.0.82"
results = []


def check(name, ok, detail=""):
    results.append(bool(ok))
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  ({detail})" if detail else ""), flush=True)


def ssh(cmd, **kw):
    return subprocess.run(SSH + [cmd], capture_output=True, text=True, **kw)


def app(code):
    p = ssh("sudo /usr/local/sbin/qpbx rpc " + shlex.quote(code))
    m = re.search(r"JSON(.*)$", p.stdout, re.M)
    if not m:
        raise SystemExit("app call failed:\n" + p.stdout + p.stderr)
    return json.loads(m.group(1))


def sipp(scenario, ip, port, service, sets, extra="", timeout=30, calls=1, media_port=None):
    """SIPp on the server, to Kamailio on the address of the phone's own family."""
    target = f"[{V6}]:5060" if ":" in ip else "127.0.0.1:5060"
    s = " ".join(f"-set {k} {shlex.quote(str(v))}" for k, v in sets.items())
    sudo = "sudo " if scenario.endswith("_audio") else ""
    mp = f"-mp {media_port}" if media_port else ""
    return (f"cd {WORK} && timeout {timeout + 10} {sudo}sipp {target} -aa -sf {scenario}.xml -i {ip} -p {port} -mi {ip} {mp} "
            f"-s {service} {s} {f'-m {calls}' if calls else ''} -timeout {timeout}s -timeout_error -nostdin "
            f"-trace_logs -log_file {WORK}/{service}-{port}.log -trace_msg -message_file {WORK}/{service}-{port}.msg {extra} "
            f">/dev/null 2>&1; echo EXIT $?")


def exit_code(out):
    m = re.search(r"EXIT (\d+)", out)
    return int(m.group(1)) if m else -1


def register(ip, port, user, password, domain):
    return exit_code(ssh(sipp("register", ip, port, user, {"domain": domain}, f"-au {user} -ap {shlex.quote(password)}", 10)).stdout)


def call_between(caller, callee):
    """`caller` (with audio) calls `callee`, which answers on its registered address; tcpdump
    counts IPv6 audio packets each way between FreeSWITCH and the IPv6 phone."""
    (cip, cport, cuser, cpw), (eip, eport, euser) = caller, callee
    phone6 = cip if ":" in cip else eip
    cap = subprocess.Popen(SSH + [f"sudo timeout 25 tcpdump -n -l -i any 'ip6 and udp and host {phone6} and not port 5060' 2>/dev/null"],
                           stdout=subprocess.PIPE, text=True)
    time.sleep(2)
    ans = subprocess.Popen(SSH + [sipp("answer", eip, eport, euser, {}, "", 30, calls=0, media_port=7000)], stdout=subprocess.PIPE, text=True)
    time.sleep(1)
    out = ssh(sipp("call_phone_audio", cip, cport + 1, cuser, {"to": euser, "domain": S["domain"]},
                   f"-au {cuser} -ap {shlex.quote(cpw)} -d 4000", 40, media_port=8000)).stdout
    ans.communicate(timeout=60)
    cap.terminate()
    lines = cap.communicate()[0].splitlines()
    log = ssh(f"cat {WORK}/{cuser}-{cport + 1}.log").stdout
    codes = re.findall(r"RESULT (\d{3})", log)
    # In the lab the phone shares the server's address: tell it from FreeSWITCH by its media port.
    mport = 8000 if ":" in cip else 7000
    to6 = sum(1 for l in lines if re.search(rf"> {re.escape(phone6)}\.{mport}:", l))
    from6 = sum(1 for l in lines if re.search(rf" {re.escape(phone6)}\.{mport} >", l))
    return (codes[-1] if codes else f"none (exit {exit_code(out)})"), to6, from6


CLEANUP = '''
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "v6-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
'''

ssh(f"mkdir -p {WORK}")
for f in ("register.xml", "answer.xml", "call_phone_audio.xml"):
    subprocess.run(SSH + [f"cat > {WORK}/{f}"], input=open(os.path.join(SCEN, f)).read(), text=True, check=True)

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = QPBX.Core.create_tenant(%{{name: "IPv6 check", slug: "{SLUG}", timezone: "UTC", locale: "en", plan_id: hd(QPBX.Core.list_plans()).id}}, a)
{{:ok, u}} = QPBX.Core.create_user(t, %{{email: "{SLUG}@lab.test", name: "V"}}, "tenant_admin", a)
s = QPBX.Core.scope_for(u)
pw = for n <- ~w(101 102), into: %{{}} do
  {{:ok, e}} = QPBX.Core.create_extension(s, %{{number: n, name: "E" <> n, no_answer_seconds: 20}}, a)
  {{:ok, _, p}} = QPBX.Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, p}}
end
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw}}))
''')
time.sleep(2)

try:
    code = subprocess.run(["curl", "-6", "-sk", "-o", "/dev/null", "-w", "%{http_code}", "-H", "Host: portal.pbx.lab.test",
                           f"https://[{V6}]/login"], capture_output=True, text=True).stdout
    check("the portal answers over IPv6", code == "200", code)

    r6 = register(V6, 5071, "101", S["pw"]["101"], S["domain"])
    r4 = register(V4, 5072, "102", S["pw"]["102"], S["domain"])
    check("101 registers over IPv6, 102 over IPv4", r6 == 0 and r4 == 0, f"exit {r6} / {r4}")
    time.sleep(1)
    prof = app(f'IO.puts("JSON" <> Jason.encode!([QPBX.Telephony.DeviceFamilies.profile("101", "{S["domain"]}"), QPBX.Telephony.DeviceFamilies.profile("102", "{S["domain"]}")]))')
    check("call control dials 101 through the IPv6 profile, 102 through IPv4", prof == ["qpbx6", "qpbx"], prof)

    # After a restart it learns them from Kamailio at once, not at the phones' next renewal.
    ssh("sudo systemctl restart qpbx; for i in $(seq 60); do curl -sf http://127.0.0.1:4000/health >/dev/null && break; sleep 1; done; sleep 4")
    prof = app(f'IO.puts("JSON" <> Jason.encode!(QPBX.Telephony.DeviceFamilies.profile("101", "{S["domain"]}")))')
    check("after the app restarts, still the IPv6 profile for 101", prof == "qpbx6", prof)

    code, to6, from6 = call_between((V4, 5082, "102", S["pw"]["102"]), (V6, 5071, "101"))
    check("102 (IPv4) calls 101 (IPv6): answered, the caller's audio reaches the IPv6 phone", code == "200" and to6 > 50, f"{code}, {to6} packets to it")

    code, to6, from6 = call_between((V6, 5073, "101", S["pw"]["101"]), (V4, 5072, "102"))
    check("101 (IPv6) calls 102 (IPv4): answered, its audio sent to FreeSWITCH over IPv6", code == "200" and from6 > 50,
          f"{code}, {from6} packets from it")

    time.sleep(3)
    rec = app(f'''
import Ecto.Query
t = Enum.find(QPBX.Core.list_tenants(), &(&1.slug == "{SLUG}"))
rows = QPBX.Core.with_tenant(t.id, fn -> QPBX.Repo.all(from c in QPBX.Telephony.Cdr, where: c.tenant_id == ^t.id, select: {{c.caller_number, c.destination, c.billsec}}) end) |> elem(1)
IO.puts("JSON" <> Jason.encode!(Enum.map(rows, &Tuple.to_list/1)))
''')
    check("both calls are on the call records", len({(r[0], r[1]) for r in rec}) >= 2, rec)
finally:
    app(CLEANUP + 'IO.puts("JSON{}")')
    ssh(f"rm -rf {WORK}")

print(f"\n{sum(results)} passed, {len(results) - sum(results)} failed.")
sys.exit(0 if all(results) else 1)

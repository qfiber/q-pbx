#!/usr/bin/env python3
"""D-4 lab check: IPv6 end to end on a server with an IPv6 service address.

Needs the lab IPv6 network (`lab/tools/ipv6-net.sh up <vm> <vm-ip>`) and the playbook run after
it, and `sip-tester` and `tcpdump` on the server. Phones and carriers are SIPp on the server
itself: IPv6 phones on the service IPv6 address (to Kamailio an outside IPv6 phone), an IPv4
phone on a loopback address as the call suite does, and two IPv6 carriers on extra addresses
added to the server for the run (::71 an IP trunk, ::72 a registration trunk's registrar). A
throwaway company with extensions 101 (IPv6, UDP), 102 (IPv4), 103 (IPv6, TCP), 104 (IPv6, TLS):

  - the portal answers over IPv6 (from this machine);
  - 101 registers over IPv6; call control dials it through FreeSWITCH's IPv6 profile, also right
    after the app restarts (it asks Kamailio);
  - 102 calls 101 and 101 calls 102, answered, the caller's audio seen on the wire over IPv6;
  - TCP and TLS over IPv6: 103 (TCP, SIPp) and 104 (TLS, lab/tools/sip_tls_phone.py: SIPp's TLS
    client fails on Debian 13) each registered and called on their own connection by 102,
    answered; 104 offered SRTP, answered with and without it; 103 calls 102 over TCP, answered;
  - an IPv6 IP carrier: 102 calls out through it (answered, audio to the carrier over IPv6) and
    it calls the company's number (answered by 102, its audio reaching FreeSWITCH over IPv6);
  - an IPv6 registration trunk: Kamailio registers to its registrar from the service IPv6
    address with that address as the contact, and the record matches Kamailio's (no re-adds);
  - the calls are on the call records.

usage: phaseD-ipv6.py <vm-ip> <vm-ipv6>
"""
import os
import re
import shlex
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM, V6 = sys.argv[1], sys.argv[2]
SSH = lab.ssh_to(VM)
HERE = os.path.dirname(os.path.abspath(__file__))
SCEN = os.path.join(HERE, "..", "..", "ci", "calls", "scenarios")
SLUG = f"v6-{RUN}"
WORK = f"/tmp/qpbx-v6-{RUN}"
V4 = "127.0.0.82"
PREFIX = V6.rsplit(":", 1)[0]
CARRIER, REGISTRAR = f"{PREFIX}:71", f"{PREFIX}:72"
DID = f"+97239{int(time.time()) % 1000000:06d}"


def ssh(cmd, **kw):
    return lab.run(SSH, cmd, **kw)


def app(code):
    return lab.app(SSH, code)


def sipp(scenario, ip, port, service, sets=None, extra="", timeout=30, calls=1, media_port=None, transport="u1"):
    """SIPp on the server, to Kamailio on the address of its own family (5061 for TLS)."""
    kport = 5061 if transport == "l1" else 5060
    target = f"[{V6}]:{kport}" if ":" in ip else f"127.0.0.1:{kport}"
    s = " ".join(f"-set {k} {shlex.quote(str(v))}" for k, v in (sets or {}).items())
    sudo = "sudo " if scenario.endswith("_audio") else ""
    mp = f"-mp {media_port}" if media_port else ""
    return (f"cd {WORK} && timeout {timeout + 10} {sudo}sipp {target} -t {transport} -aa -sf {scenario}.xml -i {ip} -p {port} "
            f"-mi {ip} {mp} -s {service} {s} {f'-m {calls}' if calls else ''} -timeout {timeout}s -timeout_error -nostdin "
            f"-trace_logs -log_file {WORK}/{service}-{port}.log -trace_msg -message_file {WORK}/{service}-{port}.msg {extra} "
            f">/dev/null 2>&1; echo EXIT $?")


def bg(cmd):
    return subprocess.Popen(SSH + [cmd], stdout=subprocess.PIPE, text=True)


def exit_code(out):
    m = re.search(r"EXIT (\d+)", out)
    return int(m.group(1)) if m else -1


def log(service, port):
    return ssh(f"cat {WORK}/{service}-{port}.log 2>/dev/null").stdout


def result(service, port):
    codes = re.findall(r"RESULT (\d{3})", log(service, port))
    return codes[-1] if codes else "none"


def register(ip, port, user, transport="u1"):
    return exit_code(ssh(sipp("register", ip, port, user, {"domain": S["domain"]},
                              f"-au {user} -ap {shlex.quote(S['pw'][user])}", 10, transport=transport)).stdout)


def capture(host, seconds=25):
    return bg(f"sudo timeout {seconds} tcpdump -n -l -i any 'ip6 and udp and host {host} and not port 5060 and not port 5090' 2>/dev/null")


def packets(cap, host, port):
    """IPv6 audio packets to and from host.port seen by tcpdump."""
    cap.terminate()
    lines = cap.communicate()[0].splitlines()
    to = sum(1 for ln in lines if re.search(rf"> {re.escape(host)}\.{port}:", ln))
    frm = sum(1 for ln in lines if re.search(rf" {re.escape(host)}\.{port} >", ln))
    return to, frm


def call(caller, user, to, port, transport="u1", audio=True, media_port=8000, domain=None, timeout=40):
    scenario = ("call_phone_audio" if audio else "call_phone") if user else "call_carrier_audio"
    auth = f"-au {user} -ap {shlex.quote(S['pw'][user])}" if user else ""
    service = user or "carrier"
    ssh(sipp(scenario, caller, port, service, {"to": to, "domain": domain or S["domain"]},
             f"{auth} -d 4000", timeout, media_port=media_port, transport=transport))
    return result(service, port)


CLEANUP = '''
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "v6-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
p = %QPBX.Core.Scope{kind: :platform}
for t <- QPBX.Core.list_trunks(p), String.starts_with?(t.name, "v6-"), do: QPBX.Core.delete_trunk(p, t, {:system, "lab"})
'''

ssh(f"mkdir -p {WORK}")
for f in ("register.xml", "register_wait.xml", "answer.xml", "call_phone.xml", "call_phone_audio.xml", "call_carrier_audio.xml", "reg_accept.xml"):
    subprocess.run(SSH + [f"cat > {WORK}/{f}"], input=open(os.path.join(SCEN, f)).read(), text=True, check=True)
subprocess.run(SSH + [f"cat > {WORK}/sip_tls_phone.py"], input=open(os.path.join(HERE, "..", "tools", "sip_tls_phone.py")).read(),
               text=True, check=True)
ssh(f"sudo ip -6 addr add {CARRIER}/64 dev v6lab nodad; sudo ip -6 addr add {REGISTRAR}/64 dev v6lab nodad")

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, tr}} = QPBX.Core.create_trunk(p, %{{name: "v6-carrier-{RUN}", auth_mode: "ip", addresses: [%{{host: "{CARRIER}", port: 5090}}]}}, a)
{{:ok, rt}} = QPBX.Core.create_trunk(p, %{{name: "v6-reg-{RUN}", auth_mode: "registration", username: "acct{RUN}", password: "reg-secret-{RUN}", addresses: [%{{host: "{REGISTRAR}", port: 5090}}]}}, a)
{{:ok, t}} = QPBX.Core.create_tenant(%{{name: "IPv6 check", slug: "{SLUG}", timezone: "UTC", locale: "en", plan_id: hd(QPBX.Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = QPBX.Core.create_user(t, %{{email: "{SLUG}@lab.test", name: "V"}}, "tenant_admin", a)
s = QPBX.Core.scope_for(u)
pw = for n <- ~w(101 102 103 104), into: %{{}} do
  {{:ok, e}} = QPBX.Core.create_extension(s, %{{number: n, name: "E" <> n, no_answer_seconds: 20}}, a)
  {{:ok, _, p}} = QPBX.Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, p}}
end
{{:ok, _}} = QPBX.Core.create_route(s, %{{name: "v6", prefixes: [], destination_class: "local", trunk_ids: [tr.id]}}, a)
{{:ok, did}} = QPBX.Core.create_did(p, %{{number: "{DID}", trunk_id: tr.id, tenant_id: t.id}}, a)
e102 = Enum.find(QPBX.Core.list_extensions(s), &(&1.number == "102"))
{{:ok, _}} = QPBX.Core.set_did_destination(s, QPBX.Core.get_did!(s, did.id), %{{destination_type: "extension", destination_id: e102.id}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw, reg_trunk: rt.id}}))
''')
time.sleep(8)  # Kamailio reloads domains, credentials and trunks

try:
    code = subprocess.run(["curl", "-6", "-sk", "-o", "/dev/null", "-w", "%{http_code}", "-H", "Host: portal.pbx.lab.test",
                           f"https://[{V6}]/login"], capture_output=True, text=True).stdout
    check("the portal answers over IPv6", code == "200", code)

    # Phones on UDP: IPv6 and IPv4.
    r6, r4 = register(V6, 5071, "101"), register(V4, 5072, "102")
    check("101 registers over IPv6, 102 over IPv4", r6 == 0 and r4 == 0, f"exit {r6} / {r4}")
    time.sleep(1)
    dom = S["domain"]
    prof = app(f'IO.puts("JSON" <> Jason.encode!([QPBX.Telephony.DeviceFamilies.profile("101", "{dom}"), QPBX.Telephony.DeviceFamilies.profile("102", "{dom}")]))')
    check("call control dials 101 through the IPv6 profile, 102 through IPv4", prof == ["qpbx6", "qpbx"], prof)
    ssh("sudo systemctl restart qpbx; for i in $(seq 60); do sudo curl -sf http://127.0.0.1:4000/health >/dev/null && break; sleep 1; done; sleep 4")
    prof = app(f'IO.puts("JSON" <> Jason.encode!(QPBX.Telephony.DeviceFamilies.profile("101", "{dom}")))')
    check("after the app restarts, still the IPv6 profile for 101", prof == "qpbx6", prof)

    cap = capture(V6)
    time.sleep(2)
    ans = bg(sipp("answer", V6, 5071, "101", timeout=30, calls=0, media_port=7000))
    time.sleep(1)
    code = call(V4, "102", "101", 5073)
    ans.communicate(timeout=60)
    to, _ = packets(cap, V6, 7000)
    check("102 (IPv4) calls 101 (IPv6): answered, the caller's audio reaches the IPv6 phone", code == "200" and to > 50, f"{code}, {to} packets to it")

    cap = capture(V6)
    time.sleep(2)
    ans = bg(sipp("answer", V4, 5072, "102", timeout=30, calls=0, media_port=7000))
    time.sleep(1)
    code = call(V6, "101", "102", 5074)
    ans.communicate(timeout=60)
    _, frm = packets(cap, V6, 8000)
    check("101 (IPv6) calls 102 (IPv4): answered, its audio sent to FreeSWITCH over IPv6", code == "200" and frm > 50, f"{code}, {frm} packets from it")

    # TCP and TLS over IPv6: registered and called on their own connection; a TCP caller.
    phone = bg(sipp("register_wait", V6, 5075, "103", {"domain": dom}, f"-au 103 -ap {shlex.quote(S['pw']['103'])} -oocsf answer.xml",
                    40, transport="t1"))
    time.sleep(4)
    code = call(V4, "102", "103", 5077, audio=False)
    phone.communicate(timeout=70)
    check("TCP over IPv6: 103 registers and 102's call reaches it on its connection, answered", code == "200", code)

    # SIPp's TLS client fails the handshake on Debian 13 (over IPv4 too): a small TLS phone.
    phone = bg(f"python3 {WORK}/sip_tls_phone.py {V6} 104 {dom} {shlex.quote(S['pw']['104'])} 30")
    time.sleep(4)
    code = call(V4, "102", "104", 5078, audio=False)
    out = phone.communicate(timeout=60)[0]
    check("TLS over IPv6: 104 registers and 102's call reaches it on its connection, answered",
          "REGISTERED 200" in out and "ANSWERED" in out and code == "200", f"{code}; {' '.join(out.split())}")
    check("a phone on TLS is offered SRTP; answering without it, plain RTP, the call works", "OFFER srtp" in out, " ".join(out.split()))

    phone = bg(f"python3 {WORK}/sip_tls_phone.py {V6} 104 {dom} {shlex.quote(S['pw']['104'])} 30 --srtp")
    time.sleep(4)
    code = call(V4, "102", "104", 5078, audio=False)
    out = phone.communicate(timeout=60)[0]
    check("104 answers with SRTP: FreeSWITCH takes it, answered", "OFFER srtp" in out and "ANSWERED" in out and code == "200",
          f"{code}; {' '.join(out.split())}")

    ans = bg(sipp("answer", V4, 5072, "102", timeout=30, calls=0))
    time.sleep(1)
    register(V4, 5072, "102")
    register(V6, 5079, "103", transport="t1")
    code = call(V6, "103", "102", 5079, transport="t1", audio=False)
    ans.communicate(timeout=60)
    check("103 calls 102 over TCP on IPv6: answered", code == "200", code)

    # An IPv6 IP carrier: up (OPTIONS answered), then out and in.
    carrier = bg(sipp("answer", CARRIER, 5090, "carrier-in", timeout=150, calls=0, media_port=7000))
    up = False
    for _ in range(20):
        state = app('IO.puts("JSON" <> Jason.encode!(QPBX.Edge.rpc("dispatcher.list") |> elem(1)))')
        targets = [d["DEST"] for s_ in (state or {}).get("RECORDS", []) for d in s_["SET"]["TARGETS"]]
        if any(CARRIER in d["URI"] and d["FLAGS"] == "AP" for d in targets):
            up = True
            break
        time.sleep(5)
    check("the IPv6 carrier is up in Kamailio (it answers OPTIONS)", up)
    cap = capture(CARRIER)
    time.sleep(2)
    code = call(V4, "102", "027654321", 5080)
    carrier.terminate()
    to, _ = packets(cap, CARRIER, 7000)
    check("102 calls out through the IPv6 carrier: answered, the caller's audio reaches the carrier over IPv6",
          code == "200" and to > 50, f"{code}, {to} packets to it")

    cap = capture(CARRIER)
    time.sleep(2)
    ans = bg(sipp("answer", V4, 5072, "102", timeout=30, calls=0))
    time.sleep(1)
    register(V4, 5072, "102")
    code = call(CARRIER, None, DID, 5091, domain=f"[{V6}]")
    ans.communicate(timeout=60)
    _, frm = packets(cap, CARRIER, 8000)
    check("the IPv6 carrier calls the company's number: 102 answers, the carrier's audio reaches FreeSWITCH over IPv6",
          code == "200" and frm > 50, f"{code}, {frm} packets from it")

    # An IPv6 registration trunk: Kamailio registers from the service IPv6 address.
    reg = bg(sipp("reg_accept", REGISTRAR, 5090, "registrar", timeout=150, calls=1))
    app('QPBX.Edge.Registrations.sync(); IO.puts("JSON{}")')
    reg.communicate(timeout=170)
    contact = (re.findall(r"CONTACT (.*)", log("registrar", 5090)) or ["none"])[-1]
    msgs = ssh(f"grep -m1 -A1 '^REGISTER' {WORK}/registrar-5090.msg; grep -m1 '^Via' {WORK}/registrar-5090.msg").stdout
    check("the IPv6 registration trunk registers from the service IPv6 address", f"[{V6}]" in contact and V6 in msgs, contact)
    same = app(f'''
t = Enum.find(QPBX.Core.registration_trunks(), &(&1.id == "{S["reg_trunk"]}"))
rec = QPBX.Edge.Registrations.record(t)
{{:ok, dump}} = QPBX.Edge.rpc("uac.reg_dump")
cur = Enum.find(List.wrap(dump), &(&1["l_uuid"] == t.id)) || %{{}}
IO.puts("JSON" <> Jason.encode!(for {{k, v}} <- rec, to_string(cur[k]) != to_string(v), do: [k, to_string(cur[k]), to_string(v)]))
''')
    check("its record matches Kamailio's (no registration churn)", same == [], same)

    time.sleep(3)
    rec = app(f'''
import Ecto.Query
t = Enum.find(QPBX.Core.list_tenants(), &(&1.slug == "{SLUG}"))
{{:ok, rows}} = QPBX.Core.with_tenant(t.id, fn -> QPBX.Repo.all(from c in QPBX.Telephony.Cdr, where: c.tenant_id == ^t.id and c.billsec > 0, select: c.call_uuid, distinct: true) end)
IO.puts("JSON" <> Jason.encode!(length(rows)))
''')
    check("the answered calls are on the call records", rec >= 7, f"{rec} calls")
finally:
    app(CLEANUP + 'IO.puts("JSON{}")')
    ssh(f"sudo ip -6 addr del {CARRIER}/64 dev v6lab; sudo ip -6 addr del {REGISTRAR}/64 dev v6lab; rm -rf {WORK}")

print(f"\n{sum(results)} passed, {len(results) - sum(results)} failed.")
sys.exit(0 if all(results) else 1)

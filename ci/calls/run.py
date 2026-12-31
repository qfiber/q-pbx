#!/usr/bin/env python3
"""Call tests with SIPp against a real Q-PBX (Kamailio, FreeSWITCH, the app): the CI container
(ci/calls/) or the lab VM. SIPp runs on the server, on loopback addresses, so Kamailio tells
phones from carriers by source address as it does in production. Setup and checks go through
`qpbx rpc`.

Covers: registration (right and wrong password), a call between extensions, two tenants with
the same extension numbers, an extension added through the API ringing at once, an outbound
call with carrier failover, a barred destination, dial rules (blocked, then allowed by an
extension's own rule), an inbound call to a number (DID),
voicemail, the call records of all of it, and the usage alert the outbound call crosses.
With QPBX_CALLS_RECEIVER (a folder with receiver.pem and receiver.key for 127.0.0.90, whose
CA the server trusts; ci/calls/test.sh makes them): signed call and usage webhooks.

usage: run.py <ssh destination> [ssh options...] [--only section,section]
  sections: basic outbound dialrules inbound ringgroups timeconditions ivr features parking
            recording records hints trace fax push tls reach (what a section needs runs too; registration always)
  CI:  run.py debian@127.0.0.1 -p 2222 -i KEY -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
"""
import hashlib
import hmac
import json
import os
import re
import shlex
import subprocess
import sys
import threading
import time
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "lab", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

# --only a,b: run only those sections (and what they need); default: everything.
ARGS = sys.argv[1:]
ONLY = os.environ.get("QPBX_CALLS_ONLY", "")
if "--only" in ARGS:
    i = ARGS.index("--only")
    ONLY = ARGS[i + 1]
    del ARGS[i:i + 2]
SECTIONS = ["basic", "outbound", "dialrules", "inbound", "incoming", "ringgroups", "timeconditions", "ivr", "features",
            "parking", "recording", "records", "hints", "trace", "fax", "push", "tls", "reach"]
# basic creates extension 105, which ring groups and IVRs dial.
NEEDS = {"hints": ["outbound"], "records": ["basic", "outbound", "dialrules", "inbound"], "trace": ["basic"],
         "ringgroups": ["basic"], "ivr": ["basic"], "reach": ["basic"]}
SELECTED = set(ONLY.split(",")) if ONLY else set(SECTIONS)
unknown = SELECTED - set(SECTIONS)
if unknown:
    raise SystemExit(f"unknown sections: {', '.join(sorted(unknown))} (known: {', '.join(SECTIONS)})")
for name in list(SELECTED):
    SELECTED |= set(NEEDS.get(name, []))


def section_on(name):
    return name in SELECTED


SSH = ["ssh", "-o", "IdentitiesOnly=yes", *ARGS[1:], ARGS[0]]
HERE = os.path.dirname(os.path.abspath(__file__))
DID = "+9723" + str(int(time.time()))[-7:]
WORK = f"/tmp/qpbx-sipp-{RUN}"
RECEIVER = os.environ.get("QPBX_CALLS_RECEIVER")
# Lab: the fax peer (ansible/fax-peer.yml), an ssh destination such as debian@192.168.10.84.
FAX_PEER = os.environ.get("QPBX_CALLS_FAX_PEER")
# CI: the peer's and the server's SIP addresses (their containers'), and the peer's own SSH
# options; by default the SSH destinations' addresses and the server's SSH options.
FAX_PEER_IP = os.environ.get("QPBX_CALLS_FAX_PEER_IP")
FAX_PEER_SSH = os.environ.get("QPBX_CALLS_FAX_PEER_SSH")
SERVER_SIP_IP = os.environ.get("QPBX_CALLS_SERVER_IP")
HOOK = "https://127.0.0.90:8443/hook"


def ssh(cmd, **kw):
    return lab.run(SSH, cmd, **kw)


def app(code):
    return lab.app(SSH, code)


def sipp(scenario, ip, port, service, sets=None, extra="", timeout=30, calls=1):
    """SIPp command line on the server (`calls` calls; 0: until the scenario stops itself)."""
    s = " ".join(f"-set {k} {shlex.quote(str(v))}" for k, v in (sets or {}).items())
    # -aa: answer Kamailio's OPTIONS pings (carriers) instead of taking them for a call.
    # The audio scenario plays a pcap through a raw socket, which needs root.
    sudo = "sudo " if scenario.endswith("_audio") else ""
    return (f"cd {WORK} && timeout {timeout + 10} {sudo}sipp 127.0.0.1:5060 -aa -sf {scenario}.xml -i {ip} -p {port} "
            f"-mi {ip} -s {shlex.quote(service)} {s} {f'-m {calls}' if calls else ''} -timeout {timeout}s -timeout_error -nostdin "
            f"-trace_logs -log_file {WORK}/{service}-{ip}.log -trace_msg -message_file {WORK}/{service}-{ip}.msg "
            f"{extra} >/dev/null 2>&1; echo EXIT $?")


def messages(name, ip):
    """First lines of the SIP messages a SIPp instance sent and received (for failures)."""
    out = ssh(f"grep -E '^(SIP/2.0 [0-9]|[A-Z]+ sip:)' {WORK}/{name}-{ip}.msg 2>/dev/null | head -20").stdout
    return " | ".join(out.split("\n")).strip(" |")


def exit_code(out):
    m = re.search(r"EXIT (\d+)", out)
    return int(m.group(1)) if m else -1


def register(ip, port, user, password, domain):
    return exit_code(ssh(sipp("register", ip, port, user, {"domain": domain}, f"-au {user} -ap {shlex.quote(password)}", 10)).stdout)


def answer(ip, port, name, code=200, timeout=30, key=None):
    """Starts an answering SIPp in the background (it answers, and presses `key`, or refuses with
    503, one call and stops); `done/1` says whether it did."""
    scenario = "answer_key_audio" if key else {200: "answer", 180: "ring"}.get(code, "refuse")
    p = subprocess.Popen(SSH + [sipp(scenario, ip, port, name, {"k1": key} if key else {}, "", timeout, calls=0)], stdout=subprocess.PIPE, text=True)
    p.qpbx = (name, ip, {200: "ANSWERED", 180: "CANCELLED"}.get(code, "REFUSED"))
    return p


def carriers_up(ips, wait=70):
    """True once Kamailio's dispatcher lists every address as active (flags AP)."""
    for _ in range(wait // 5):
        state = app('IO.puts("JSON" <> Jason.encode!(QPBX.Edge.rpc("dispatcher.list") |> elem(1)))')
        targets = [t["DEST"] for s in (state or {}).get("RECORDS", []) for t in s["SET"]["TARGETS"]]
        if all(any(ip in d["URI"] and d["FLAGS"] == "AP" for d in targets) for ip in ips):
            return True
        time.sleep(5)
    return False


def api(method, path, body=None):
    """The /v1 API through nginx on the server, with tenant A's key: (status, JSON or None)."""
    host = S["host"]
    data = f"-d {shlex.quote(json.dumps(body))}" if body is not None else ""
    out = ssh(f"curl -sk --resolve {host}:443:127.0.0.1 -X {method} -H 'authorization: Bearer {S['key']}' "
              f"-H 'content-type: application/json' {data} -w '\n%{{http_code}}' {shlex.quote(f'https://{host}{path}')}").stdout
    body, _, status = out.rpartition("\n")
    try:
        return int(status), json.loads(body) if body else None
    except ValueError:
        return int(status or 0), None


def hooks(want, wait=15):
    """Webhook deliveries the receiver got so far (kept across calls): (type, data, signed)."""
    for _ in range(wait):
        for r in json.loads(ssh("curl -s --cacert " + f"{WORK}/ca.pem https://127.0.0.90:8443/_seen").stdout or "[]"):
            h = {k.lower(): v for k, v in r["headers"].items()}
            sig = "v1=" + hmac.new(SECRET.encode(), f"{h['x-qpbx-timestamp']}.{r['body']}".encode(), hashlib.sha256).hexdigest()
            e = json.loads(r["body"])
            HOOKS.append((e["type"], e["data"], hmac.compare_digest(sig, h.get("x-qpbx-signature", ""))))
        if all(any(t == w for t, _, _ in HOOKS) for w in want):
            break
        time.sleep(1)
    return HOOKS


def done(p):
    """0 when the answering side handled its call, 1 when it saw none (timed out)."""
    p.communicate()
    name, ip, marker = p.qpbx
    log = ssh(f"cat {WORK}/{name}-{ip}.log 2>/dev/null; rm -f {WORK}/{name}-{ip}.log").stdout
    return 0 if marker in log else 1


def call(ip, port, user, to, domain, password=None, talk_ms=1000, audio=False):
    auth = f"-au {user} -ap {shlex.quote(password)}" if password else ""
    scenario = "call_carrier" if not password else ("call_phone_audio" if audio else "call_phone")
    out = ssh(sipp(scenario, ip, port, user, {"to": to, "domain": domain},
                   f"{auth} -d {talk_ms}", 40 + talk_ms // 1000)).stdout
    log = ssh(f"cat {WORK}/{user}-{ip}.log 2>/dev/null; rm -f {WORK}/{user}-{ip}.log").stdout
    codes = re.findall(r"RESULT (\d{3})", log)
    return codes[-1] if codes else f"none (sipp exit {exit_code(out)})"


def played(sound):
    """How often FreeSWITCH has played `sound` (its log)."""
    out = ssh(f"sudo grep -c 'playback({sound})' /var/log/freeswitch/freeswitch.log || true").stdout
    return int(out.strip() or 0)


def call_keys(to, keys, slow=False):
    """A carrier call that presses `keys` once answered (one, two or three of them)."""
    v = {"to": to, "domain": "127.0.0.1"} | {f"k{i + 1}": k for i, k in enumerate(keys)}
    out = ssh(sipp(f"call_carrier_keys{len(keys)}{'slow' if slow else ''}_audio", "127.0.0.71", 5090, "carrier", v, "", 60)).stdout
    log = ssh(f"cat {WORK}/carrier-127.0.0.71.log 2>/dev/null; rm -f {WORK}/carrier-127.0.0.71.log").stdout
    codes = re.findall(r"RESULT (\d{3})", log)
    return codes[-1] if codes else f"none (sipp exit {exit_code(out)})"


ssh(f"mkdir -p {WORK}")
for f in ("register.xml", "register_wait.xml", "answer.xml", "refuse.xml", "ring.xml", "call_phone.xml", "call_phone_audio.xml", "call_carrier.xml", "call_phone_noack.xml",
          "call_carrier_keys1_audio.xml", "call_carrier_keys2_audio.xml", "call_carrier_keys3_audio.xml",
          "call_carrier_keys3slow_audio.xml", "answer_key_audio.xml"):
    subprocess.run(SSH + [f"cat > {WORK}/{f}"], input=open(os.path.join(HERE, "scenarios", f)).read(), text=True, check=True)

CLEANUP = '''
alias QPBX.Core
a = {:system, "ci"}
p = %Core.Scope{kind: :platform}
for d <- Core.list_dids(p), t = d.tenant_id && QPBX.Repo.get(Core.Tenant, d.tenant_id), t && String.starts_with?(t.slug, "sipp-"), do: Core.delete_did(p, d, a)
for t <- Core.list_tenants(), String.starts_with?(t.slug, "sipp-"), do: QPBX.Repo.delete!(t)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "sipp-"), do: Core.delete_trunk(p, old, a)
for c <- Core.list_number_classes(), c.note == "sipp", do: Core.delete_number_class(p, c.id, a)
for pl <- Core.list_plans(), String.starts_with?(pl.name, "sipp-"), do: QPBX.Repo.delete!(pl)
'''

S = app(CLEANUP + f'''
{{:ok, plan}} = Core.create_plan(%{{name: "sipp-{RUN}", outbound_minutes_per_month: 1, usage_thresholds: [50], features: %{{"recording" => true, "fax" => true}}}}, a)
{{:ok, t1}} = Core.create_trunk(p, %{{name: "sipp-T1-{RUN}", auth_mode: "ip", addresses: [%{{host: "127.0.0.71", port: 5090}}]}}, a)
{{:ok, t2}} = Core.create_trunk(p, %{{name: "sipp-T2-{RUN}", auth_mode: "ip", addresses: [%{{host: "127.0.0.72", port: 5090}}]}}, a)
{{:ok, _}} = Core.create_number_class(p, %{{prefix: "+97259", class: "premium", note: "sipp"}}, a)
make = fn slug ->
  {{:ok, t}} = Core.create_tenant(%{{name: slug, slug: slug, timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
  {{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
  {{:ok, u}} = Core.create_user(t, %{{email: slug <> "@x.test", name: "A"}}, "tenant_admin", a)
  s = Core.scope_for(u)
  pw = for n <- ~w(101 102), into: %{{}} do
    {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n, no_answer_seconds: 5}}, a)
    {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
    {{n, pw}}
  end
  {{t, s, u, pw}}
end
{{ta, sa, ua, pwa}} = make.("sipp-a-{RUN}")
{{tb, _sb, _ub, pwb}} = make.("sipp-b-{RUN}")
{{:ok, _}} = Core.create_route(sa, %{{name: "all", prefixes: [], destination_class: "local", trunk_ids: [t1.id, t2.id]}}, a)
{{:ok, e103}} = Core.create_extension(sa, %{{number: "103", name: "Away"}}, a)
{{:ok, _}} = QPBX.Telephony.save_mailbox(sa, e103.id, %{{pin: "4831"}}, ua)
e102 = Enum.find(Core.list_extensions(sa), &(&1.number == "102"))
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: t1.id, tenant_id: ta.id}}, a)
{{:ok, _}} = Core.set_did_destination(sa, Core.get_did!(sa, did.id), %{{destination_type: "extension", destination_id: e102.id}}, a)
{{:ok, _, key}} = Core.create_api_key(sa, %{{name: "sipp", scopes: ["read", "write", "admin", "calls"]}}, a)
host = QPBX.Web.Endpoint.config(:url)[:host]
IO.puts("JSON" <> Jason.encode!(%{{da: ta.sip_domain, db: tb.sip_domain, ta: ta.id, pwa: pwa, pwb: pwb, key: key, host: host}}))
''')
time.sleep(8)  # Kamailio reloads domains, credentials and trunks
HOOKS, SECRET = [], ""
if RECEIVER:
    for f in ("receiver.pem", "receiver.key", "ca.pem"):
        subprocess.run(SSH + [f"cat > {WORK}/{f}"], input=open(os.path.join(RECEIVER, f)).read(), text=True, check=True)
    subprocess.run(SSH + [f"cat > {WORK}/http_receiver.py"], input=open(os.path.join(HERE, "..", "..", "lab", "tools", "http_receiver.py")).read(), text=True, check=True)
    ssh(f"cd {WORK} && (nohup python3 -I http_receiver.py 8443 receiver.pem receiver.key >/dev/null 2>&1 &)")

A, B = S["da"], S["db"]
try:
    if RECEIVER:
        st, body = api("POST", "/v1/webhooks", {"url": HOOK, "event_types": ["call.answered", "call.ended", "usage.threshold_reached"]})
        SECRET = (body or {}).get("secret", "")
        check("API: a webhook endpoint is added (secret shown once)", st == 201 and SECRET.startswith("whsec_"), st)
    else:
        print("SKIP  webhooks (no QPBX_CALLS_RECEIVER)")

    check("a phone registers", register("127.0.0.81", 5061, "101", S["pwa"]["101"], A) == 0)
    check("a wrong password is refused", register("127.0.0.89", 5061, "101", "wrong-password", A) != 0)

    # Two tenants, the same extension numbers: each call stays in its tenant.
    for ip, user, dom, pw in [("127.0.0.82", "102", A, S["pwa"]["102"]), ("127.0.0.83", "102", B, S["pwb"]["102"])]:
        register(ip, 5061, user, pw, dom)
    if section_on("basic"):
        a102, b102 = answer("127.0.0.82", 5061, "a102", timeout=12), answer("127.0.0.83", 5061, "b102", timeout=12)
        time.sleep(1)
        r = call("127.0.0.81", 5062, "101", "102", A, S["pwa"]["101"])
        check("tenant A: 101 calls 102, answered", r == "200", r)
        ea, eb = done(a102), done(b102)
        check("…by tenant A's 102 only", ea == 0 and eb != 0, f"answer exits {ea}, {eb}")
        register("127.0.0.84", 5061, "101", S["pwb"]["101"], B)
        a102, b102 = answer("127.0.0.82", 5061, "a102", timeout=12), answer("127.0.0.83", 5061, "b102", timeout=12)
        time.sleep(1)
        r = call("127.0.0.84", 5062, "101", "102", B, S["pwb"]["101"])
        ea, eb = done(a102), done(b102)
        check("tenant B: 101 calls 102, answered by tenant B's 102 only", r == "200" and eb == 0 and ea != 0, f"{r}, answer exits {ea}, {eb}")

        # A text message, even one that looks in-dialog (a To tag), never reaches FreeSWITCH.
        msg = (f"MESSAGE sip:102@{A} SIP/2.0\r\nVia: SIP/2.0/UDP 127.0.0.86:5099;branch=z9hG4bK-m{RUN}\r\n"
               f"Max-Forwards: 70\r\nFrom: <sip:101@{A}>;tag=a1\r\nTo: <sip:102@{A}>;tag=b2\r\n"
               f"Call-ID: m-{RUN}\r\nCSeq: 1 MESSAGE\r\nContent-Type: text/plain\r\nContent-Length: 2\r\n\r\nhi")
        py = ("import socket,sys\ns=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)\ns.bind(('127.0.0.86',5099))\n"
              "s.settimeout(5)\ns.sendto(sys.stdin.buffer.read(),('127.0.0.1',5060))\nprint(s.recv(4096).split(b'\\r\\n')[0].decode())")
        got = lab.run(SSH, f"python3 -c {shlex.quote(py)}", input=msg).stdout.strip()
        check("a text message inside a call is refused at the edge (405)", got.startswith("SIP/2.0 405"), got)

        # An extension and its phone added through the API ring at once: no reload, no restart.
        st, ext = api("POST", "/v1/extensions", {"number": "105", "name": "From the API"})
        st2, dev = api("POST", f"/v1/extensions/{(ext or {}).get('data', {}).get('id')}/devices", {"label": "", "kind": "softphone"})
        pw = (dev or {}).get("sip_password", "")
        check("API: extension 105 and a phone for it created", st == 201 and st2 == 201 and pw, f"{st}, {st2}")
        time.sleep(2)
        reg = register("127.0.0.85", 5061, "105", pw, A)
        a105 = answer("127.0.0.85", 5061, "a105", timeout=12)
        time.sleep(1)
        r = call("127.0.0.81", 5062, "101", "105", A, S["pwa"]["101"])
        e = done(a105)
        check("…it registers and 101's call to it is answered", reg == 0 and r == "200" and e == 0, f"register {reg}, {r}, answer exit {e}")

        if RECEIVER:
            got = hooks(["call.answered", "call.ended"])
            calls = [(t, d) for t, d, ok in got if t.startswith("call.") and ok]
            check("webhooks: call.answered and call.ended arrive, signed", {"call.answered", "call.ended"} <= {t for t, _ in calls} and all(ok for _, _, ok in got),
                  ", ".join(sorted({t for t, _, _ in got})))

    if section_on("outbound"):
        # Outbound: the first carrier fails (503), the second answers. Kamailio pings carriers
        # (OPTIONS every 20 s) and marked them down while nothing listened; wait until both are up.
        c1, c2 = answer("127.0.0.71", 5090, "carrier1", code=503, timeout=90), answer("127.0.0.72", 5090, "carrier2", timeout=90)
        up = carriers_up(["127.0.0.71", "127.0.0.72"])
        check("Kamailio sees both carriers up (OPTIONS answered)", up, "" if up else "still down after 70 s")
        # 32 seconds: past 50% of the plan's 1 outbound minute a month (the usage alert below).
        r = call("127.0.0.81", 5062, "101", "02-765-4321", A, S["pwa"]["101"], talk_ms=32000)
        e1, e2 = done(c1), done(c2)
        ok = r == "200" and e1 == 0 and e2 == 0
        check("outbound: carrier 1 refuses (503), carrier 2 answers", ok, f"{r}, carrier exits {e1}, {e2}")
        if not ok:
            print("   carrier 1:", messages("carrier1", "127.0.0.71"), "\n   carrier 2:", messages("carrier2", "127.0.0.72"),
                  "\n   caller:", messages("101", "127.0.0.81"))

        # The usage alert that call crossed: minutes used and left.
        alerts = []
        for _ in range(10):
            alerts = app(f'''
    t = QPBX.Core.get_tenant!("{S['ta']}")
    u = hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t))
    IO.puts("JSON" <> Jason.encode!(for a <- QPBX.Notify.list_alerts(QPBX.Core.scope_for(u)), a.kind == "usage_threshold", do: a.message))
    ''')
            if alerts:
                break
            time.sleep(1)
        check("usage: the call crossed 50% of the monthly minutes, the tenant has the alert", alerts and "(50%)" in alerts[0] and "left" in alerts[0], alerts[0] if alerts else "none")
        if RECEIVER:
            u = [(d, ok) for t, d, ok in hooks(["usage.threshold_reached"]) if t == "usage.threshold_reached"]
            check("webhooks: usage.threshold_reached arrives, signed, with the minutes", u and u[0][1] and u[0][0].get("percent") == 50 and u[0][0].get("allowed") == 1,
                  str(u[0][0]) if u else "none")

        # Call admission: a premium (high-cost) number is barred, no carrier sees it.
        c1 = answer("127.0.0.71", 5090, "carrier1", timeout=6)
        r = call("127.0.0.81", 5062, "101", "0591234567", A, S["pwa"]["101"])
        check("a premium number is refused (403) and never reaches a carrier", r == "403" and done(c1) != 0, r)

    if section_on("dialrules"):
        # Dial rules: everyone may not call 02 numbers; 101's own, more exact rule allows 0276543XX.
        st, _ = api("POST", "/v1/dial-rules", {"pattern": "02XXXXXXX", "action": "block", "name": "sipp-02"})
        c1 = answer("127.0.0.71", 5090, "carrier1", timeout=6)
        # The audio caller, like a phone: the refusal's message plays as early media first.
        r = call("127.0.0.81", 5062, "101", "02-765-4321", A, S["pwa"]["101"], audio=True)
        check("dial rules: a blocked number is refused (403) and never reaches a carrier", st == 201 and r == "403" and done(c1) != 0, f"{st}, {r}")
        _, exts = api("GET", "/v1/extensions")
        e101 = next(e["id"] for e in exts["data"] if e["number"] == "101")
        st, _ = api("POST", "/v1/dial-rules", {"pattern": "0276543XX", "action": "allow", "target_type": "extension", "target_id": e101})
        _, chk = api("POST", "/v1/dial-rules/check", {"number": "027654321", "extension": "101"})
        c1, c2 = answer("127.0.0.71", 5090, "carrier1", code=503, timeout=90), answer("127.0.0.72", 5090, "carrier2", timeout=90)
        carriers_up(["127.0.0.71", "127.0.0.72"])
        r = call("127.0.0.81", 5062, "101", "027654321", A, S["pwa"]["101"])
        done(c1), done(c2)
        v = (chk or {}).get("data", {})
        check("dial rules: 101's own allow rule lets it out; the check says so", st == 201 and r == "200" and v.get("level") == "extension" and v.get("result") == "allowed",
              f"{st}, {r}, {v.get('explanation')}")
        _, rules = api("GET", "/v1/dial-rules")
        for rule in rules["data"]:
            api("DELETE", f"/v1/dial-rules/{rule['id']}")

    if section_on("inbound"):
        # Inbound: the carrier calls the number; tenant A's 102 answers.
        a102 = answer("127.0.0.82", 5061, "a102", timeout=12)
        time.sleep(1)
        r = call("127.0.0.71", 5090, "carrier", "0" + DID[4:], "127.0.0.1")
        ea = done(a102)
        check("inbound: a carrier call to the number rings tenant A's 102", r == "200" and ea == 0, f"{r}, answer exit {ea}")


        # Voicemail: 103 has a mailbox and no phone; the caller talks for a few seconds.
        r = call("127.0.0.81", 5062, "101", "103", A, S["pwa"]["101"], talk_ms=12000, audio=True)
        time.sleep(3)
        vm = app(f'''
    t = QPBX.Core.get_tenant!("{S['ta']}")
    u = hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t))
    IO.puts("JSON" <> Jason.encode!(Enum.map(QPBX.Telephony.list_voicemails(QPBX.Core.scope_for(u)), fn {{v, _}} -> v.duration end)))
    ''')
        check("voicemail: the mailbox answers and keeps the message", r == "200" and len(vm) == 1 and vm[0] >= 1, f"{r}, {vm}")

        # Other destinations for the number: straight to 103's voicemail (answered), then hang up.
        def point(dest):
            app(f'''
    t = QPBX.Core.get_tenant!("{S['ta']}")
    s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t)))
    did = Enum.find(QPBX.Core.list_dids(s), &(&1.number == "{DID}"))
    e103 = Enum.find(QPBX.Core.list_extensions(s), &(&1.number == "103"))
    {{:ok, _}} = QPBX.Core.set_did_destination(s, did, %{{destination_type: "{dest}", destination_id: e103.id}}, {{:system, "ci"}})
    IO.puts("JSON{{}}")
    ''')
            time.sleep(1)

        point("voicemail")
        r = call("127.0.0.71", 5090, "carrier", "0" + DID[4:], "127.0.0.1", talk_ms=2000)
        check("inbound: the number straight to 103's voicemail is answered", r == "200", r)
        point("hangup")
        r = call("127.0.0.71", 5090, "carrier", "0" + DID[4:], "127.0.0.1")
        check("inbound: the number set to hang up is not answered", r not in ("200", "") and not r.startswith("none"), r)

    if section_on("incoming"):
        # Incoming call rules (4-15), through the API: the number goes to 103's mailbox (answers);
        # the company blocks one caller; the number sends private callers to "hang up". The
        # caller's number is SIPp's From user.
        app(f'''
t = QPBX.Core.get_tenant!("{S['ta']}")
s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t)))
did = Enum.find(QPBX.Core.list_dids(s), &(&1.number == "{DID}"))
e103 = Enum.find(QPBX.Core.list_extensions(s), &(&1.number == "103"))
{{:ok, _}} = QPBX.Core.set_did_destination(s, did, %{{destination_type: "voicemail", destination_id: e103.id}}, {{:system, "ci"}})
IO.puts("JSON{{}}")
''')
        _, nums = api("GET", "/v1/numbers")
        did_id = next(n["id"] for n in nums["data"] if n["number"] == DID)
        st1, _ = api("POST", "/v1/incoming-rules", {"match": "number", "pattern": "0501234567", "action": "block", "name": "sipp-spam"})
        st2, _ = api("POST", "/v1/incoming-rules", {"did_id": did_id, "match": "private", "action": "send", "destination_type": "hangup"})
        _, v = api("POST", "/v1/incoming-rules/check", {"caller": "050-123-4567", "number": DID})
        v = (v or {}).get("data", {})
        time.sleep(2)
        to = "0" + DID[4:]
        allowed = call("127.0.0.71", 5090, "0521112222", to, "127.0.0.1", talk_ms=2000)
        blocked = call("127.0.0.71", 5090, "0501234567", to, "127.0.0.1")
        private = call("127.0.0.71", 5090, "anonymous", to, "127.0.0.1")
        check("incoming rules: an allowed caller reaches the number's destination (answered)", st1 == 201 and st2 == 201 and allowed == "200", f"{st1}, {st2}, {allowed}")
        check("incoming rules: the blocked caller is refused; the check names the rule",
              blocked not in ("200", "") and not blocked.startswith("none") and v.get("result") == "blocked" and "sipp-spam" in v.get("explanation", ""),
              f"{blocked}, {v}")
        check("incoming rules: a private caller is sent to hang up, not answered", private not in ("200", "") and not private.startswith("none"), private)
        time.sleep(4)
        notes = app(f'''
t = QPBX.Core.get_tenant!("{S['ta']}")
u = hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t))
rows = QPBX.Telephony.search_cdrs(QPBX.Core.scope_for(u), %{{}}, t.timezone, limit: 20)
IO.puts("JSON" <> Jason.encode!(for r <- rows, r.note, do: r.note))
''')
        check("incoming rules: the call records name the rules that decided",
              "incoming rule: sipp-spam" in notes and "incoming rule: private" in notes, str(notes))
        _, rules = api("GET", "/v1/incoming-rules")
        for rule in (rules or {}).get("data", []):
            api("DELETE", f"/v1/incoming-rules/{rule['id']}")

    # Tenant A's extensions by number (ring groups, time conditions and IVRs point at them).
    _, exts = api("GET", "/v1/extensions")
    ids = {e["number"]: e["id"] for e in (exts or {}).get("data", [])}

    if section_on("ringgroups"):
        # Ring groups (through the API): one after another; 103 has no phone (skipped), 105
        # refuses (busy), 102 answers. Nobody answering: the group's voicemail answers.
        st, rg = api("POST", "/v1/ring-groups", {
            "name": "Sales", "number": "600", "strategy": "sequential", "ring_seconds": 5,
            "members": [{"type": "extension", "extension_id": ids.get(n)} for n in ("103", "105", "102")],
            "no_answer_type": "voicemail", "no_answer_id": ids.get("103")})
        check("API: a ring group is created", st == 201, st)
        time.sleep(1)
        a105, a102 = answer("127.0.0.85", 5061, "a105", code=503, timeout=15), answer("127.0.0.82", 5061, "a102", timeout=15)
        time.sleep(1)
        r = call("127.0.0.81", 5062, "101", "600", A, S["pwa"]["101"])
        e105, e102 = done(a105), done(a102)
        check("ring group: 105 is busy, the next member 102 answers", r == "200" and e105 == 0 and e102 == 0, f"{r}, answer exits {e105}, {e102}")
        gid = (rg or {}).get("data", {}).get("id")
        app(f'''
    t = QPBX.Core.get_tenant!("{S['ta']}")
    s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t)))
    did = Enum.find(QPBX.Core.list_dids(s), &(&1.number == "{DID}"))
    {{:ok, _}} = QPBX.Core.set_did_destination(s, did, %{{destination_type: "ring_group", destination_id: "{gid}"}}, {{:system, "ci"}})
    IO.puts("JSON{{}}")
    ''')
        time.sleep(1)
        r = call("127.0.0.71", 5090, "carrier", "0" + DID[4:], "127.0.0.1", talk_ms=2000)
        check("ring group: a number pointed at it, nobody answers, the voicemail answers", r == "200", r)

    if section_on("timeconditions"):
        # Time conditions (through the API): open all week (00:00 to 00:00 runs round the clock) to
        # 103's voicemail, closed hangs up. *285 from a phone closes it; the number is then refused.
        st, tc = api("POST", "/v1/time-conditions", {
            "name": "Office", "code": 5, "rules": [{"days": [1, 2, 3, 4, 5, 6, 7], "from": "00:00", "to": "00:00"}],
            "open_type": "voicemail", "open_id": ids.get("103"), "closed_type": "hangup"})
        tcid = (tc or {}).get("data", {}).get("id")
        check("API: a time condition is created", st == 201, st)
        app(f'''
    t = QPBX.Core.get_tenant!("{S['ta']}")
    s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t)))
    did = Enum.find(QPBX.Core.list_dids(s), &(&1.number == "{DID}"))
    {{:ok, _}} = QPBX.Core.set_did_destination(s, did, %{{destination_type: "time_condition", destination_id: "{tcid}"}}, {{:system, "ci"}})
    IO.puts("JSON{{}}")
    ''')
        time.sleep(1)
        r = call("127.0.0.71", 5090, "carrier", "0" + DID[4:], "127.0.0.1", talk_ms=2000)
        check("time condition: open, the number goes to the open destination (voicemail answers)", r == "200", r)
        r = call("127.0.0.81", 5062, "101", "*285", A, S["pwa"]["101"], talk_ms=2000)
        st, now = api("GET", f"/v1/time-conditions/{tcid}")
        check("time condition: *285 from a phone closes it now", r == "200" and (now or {}).get("data", {}).get("override") == "closed",
              f"{r}, {(now or {}).get('data', {}).get('override')}")
        time.sleep(1)
        r = call("127.0.0.71", 5090, "carrier", "0" + DID[4:], "127.0.0.1")
        check("time condition: closed, the number goes to the closed destination (hung up)", r not in ("200", "") and not r.startswith("none"), r)

    if section_on("ivr"):
        # IVR (through the API): key 1 rings 102, key 2 opens a menu whose key 1 rings 102 too, and
        # with direct dial 105 typed rings 105. Each call is answered by the menu, so the proof is
        # the phone that rings.
        st, sub = api("POST", "/v1/ivrs", {"name": "Sales menu", "system_prompt": "ivr/ivr-thank_you.wav",
                                           "invalid_system_prompt": "ivr/ivr-im_sorry.wav",
                                           "options": [{"key": "1", "type": "extension", "id": ids.get("102")}]})
        st2, main = api("POST", "/v1/ivrs", {
            "name": "Main", "system_prompt": "ivr/ivr-thank_you_for_calling.wav", "direct_dial": True, "timeout_seconds": 5,
            "options": [{"key": "1", "type": "extension", "id": ids.get("102")},
                        {"key": "2", "type": "ivr", "id": (sub or {}).get("data", {}).get("id")}],
            "timeout_type": "hangup"})
        check("API: two IVR menus are created, one inside the other", st == 201 and st2 == 201, f"{st}, {st2}")
        app(f'''
    t = QPBX.Core.get_tenant!("{S['ta']}")
    s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t)))
    did = Enum.find(QPBX.Core.list_dids(s), &(&1.number == "{DID}"))
    {{:ok, _}} = QPBX.Core.set_did_destination(s, did, %{{destination_type: "ivr", destination_id: "{(main or {}).get("data", {}).get("id")}"}}, {{:system, "ci"}})
    IO.puts("JSON{{}}")
    ''')
        time.sleep(1)
        for keys, slow, phone, ip, label in [
                (["1"], False, "a102", "127.0.0.82", "key 1 rings 102"),
                (["2", "1"], False, "a102", "127.0.0.82", "key 2 opens the inner menu, its key 1 rings 102"),
                (["2", "9", "1"], True, "a102", "127.0.0.82", "a wrong key in the inner menu replays the inner menu; its key 1 rings 102"),
                (["1", "0", "5"], False, "a105", "127.0.0.85", "105 typed rings 105 (direct dial)")]:
            sorry = played("ivr/ivr-im_sorry.wav")
            a = answer(ip, 5061, phone, timeout=30)
            time.sleep(1)
            r = call_keys("0" + DID[4:], keys, slow=slow)
            e = done(a)
            # The wrong key must have been heard as one: the inner menu's own message played once.
            heard = played("ivr/ivr-im_sorry.wav") - sorry
            ok = r == "200" and e == 0 and heard == (1 if slow else 0)
            check(f"IVR: {label}", ok, f"{r}, answer exit {e}, wrong-key message played {heard}")

        # Hold music: a prompt marked for it; the menu connects with music. Mid-call, the caller's
        # channel has the music exported for hold and as the sound while the next phone rang.
        app(f'''
    t = QPBX.Core.get_tenant!("{S['ta']}")
    u = hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t))
    s = QPBX.Core.scope_for(u)
    wav = <<"RIFF", 16_036::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16, 1::little-16, 8000::little-32, 16_000::little-32, 2::little-16, 16::little-16, "data", 16_000::little-32>> <> :binary.copy(<<0>>, 16_000)
    {{:ok, p}} = QPBX.Telephony.upload_prompt(s, "Hold", wav, u)
    :ok = QPBX.Telephony.set_hold_music(s, p.id, u)
    main = Enum.find(QPBX.Core.list_ivrs(s), &(&1.name == "Main"))
    {{:ok, _}} = QPBX.Core.update_ivr(s, main, %{{connect_with: "music"}}, {{:system, "ci"}})
    IO.puts("JSON{{}}")
    ''')
        time.sleep(1)
        import threading
        got = {}
        a = answer("127.0.0.82", 5061, "a102", timeout=30)
        time.sleep(1)
        th = threading.Thread(target=lambda: got.update(r=call_keys("0" + DID[4:], ["1"])))
        th.start()
        time.sleep(9)
        vars_ = app('''
    alias QPBX.Telephony.ESL.Connection
    rows = for %{host: h} <- QPBX.Telephony.media_servers(), {:ok, list} <- [Connection.api(h, "show channels as json")], r <- Jason.decode!(list)["rows"] || [], do: r
    row = Enum.find(rows, &(&1["cid_num"] == "carrier"))
    get = fn v -> with {:ok, out} <- Connection.api(row["uuid"], "uuid_getvar #{row["uuid"]} #{v}"), do: String.trim(out) end
    IO.puts("JSON" <> Jason.encode!(%{hold: get.("hold_music"), ring: get.("transfer_ringback")}))
    ''')
        th.join()
        e = done(a)
        ok = got.get("r") == "200" and e == 0 and "hold-" in str(vars_.get("hold")) and vars_.get("hold") == vars_.get("ring")
        check("hold music: the menu connects with it, and it is set for hold", ok, f"{got.get('r')}, answer exit {e}, {vars_}")

    if section_on("features"):
        # Feature codes from 101's phone: do not disturb on and off, forwarding on and off, each
        # said back and saved on the extension.
        def ext101():
            st, body = api("GET", "/v1/extensions")
            return next((e for e in (body or {}).get("data", []) if e["number"] == "101"), {})

        r1 = call("127.0.0.81", 5062, "101", "*78", A, S["pwa"]["101"], talk_ms=2000)
        on = ext101().get("dnd")
        r2 = call("127.0.0.81", 5062, "101", "*79", A, S["pwa"]["101"], talk_ms=2000)
        off = ext101().get("dnd")
        check("feature codes: *78 and *79 turn do not disturb on and off", (r1, r2, on, off) == ("200", "200", True, False), f"{r1}, {r2}, {on}, {off}")
        r1 = call("127.0.0.81", 5062, "101", "*720501234567", A, S["pwa"]["101"], talk_ms=2000)
        fwd = ext101().get("forward_always")
        r2 = call("127.0.0.81", 5062, "101", "*73", A, S["pwa"]["101"], talk_ms=2000)
        check("feature codes: *72 with a number forwards all calls, *73 stops", r1 == "200" and fwd == "+972501234567" and ext101().get("forward_always") is None and r2 == "200", f"{r1}, {fwd}, {r2}")

        # Pickup: the number rings 102, which never answers; 101 dials **102 and gets the call.
        app(f'''
    t = QPBX.Core.get_tenant!("{S['ta']}")
    s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t)))
    did = Enum.find(QPBX.Core.list_dids(s), &(&1.number == "{DID}"))
    e102 = Enum.find(QPBX.Core.list_extensions(s), &(&1.number == "102"))
    {{:ok, _}} = QPBX.Core.update_extension(s, e102, %{{no_answer_seconds: 20}}, {{:system, "ci"}})
    {{:ok, _}} = QPBX.Core.set_did_destination(s, did, %{{destination_type: "extension", destination_id: e102.id}}, {{:system, "ci"}})
    IO.puts("JSON{{}}")
    ''')
        time.sleep(1)
        import threading
        for code, label in [("**102", "**102 picks up the call ringing 102"), ("*8", "*8 picks up a call ringing any extension")]:
            ring = answer("127.0.0.82", 5061, "a102", code=180, timeout=30)
            time.sleep(1)
            got = {}
            th = threading.Thread(target=lambda: got.update(r=call("127.0.0.71", 5090, "carrier", "0" + DID[4:], "127.0.0.1", talk_ms=8000)))
            th.start()
            time.sleep(3)
            r = call("127.0.0.81", 5062, "101", code, A, S["pwa"]["101"], talk_ms=3000)
            th.join()
            e = done(ring)
            check(f"pickup: {label}", r == "200" and got.get("r") == "200" and e == 0, f"picker {r}, caller {got.get('r')}, ringing phone cancelled {e == 0}")

    if section_on("parking"):
        # Call parking: a carrier call answered by 102 is transferred to 70 (the API's transfer, as a
        # phone's would) and lands in slot 71; 101 dials 71 and takes it. A second one parked in 72
        # is not taken: after the timeout it rings 102 again.
        st, _ = api("PATCH", "/v1/parking", {"timeout_seconds": 12})

        def park(to, picker=None):
            a = answer("127.0.0.82", 5061, "a102", timeout=40)
            time.sleep(1)
            got = {}
            th = threading.Thread(target=lambda: got.update(r=call("127.0.0.71", 5090, "carrier", "0" + DID[4:], "127.0.0.1", talk_ms=30000)))
            th.start()
            time.sleep(3)
            _, live = api("GET", "/v1/calls/live")
            cid = next((c["call_id"] for c in (live or {}).get("data", []) if c.get("answered")), None)
            st, _ = api("POST", f"/v1/calls/{cid}/transfer", {"to": to})
            e = done(a)
            time.sleep(1)
            _, parked = api("GET", "/v1/parking/calls")
            return th, got, st, e, (parked or {}).get("data", [])

        th, got, st, e, parked = park("70")
        check("parking: a call transferred to 70 waits in slot 71, parked by 102", st == 204 and e == 0 and [(p["slot"], p["parker"]) for p in parked] == [("71", "102")], f"{st}, 102 released {e == 0}, {parked}")
        r = call("127.0.0.81", 5062, "101", "71", A, S["pwa"]["101"], talk_ms=3000)
        _, left = api("GET", "/v1/parking/calls")
        th.join()
        check("parking: 101 dials 71 and takes the call; the slot is free again", r == "200" and got.get("r") == "200" and (left or {}).get("data") == [], f"{r}, caller {got.get('r')}, {left}")

        th, got, st, e, parked = park("72")
        back = answer("127.0.0.82", 5061, "a102", timeout=40)
        t0 = time.time()
        e2 = done(back)
        th.join()
        check("parking: not taken from 72, it rings 102 again after the timeout", st == 204 and [p["slot"] for p in parked] == ["72"] and e2 == 0, f"{st}, {parked}, 102 rang again {e2 == 0} after {time.time() - t0:.0f} s")

    if section_on("recording"):
        # Recording: "always" for the company; a carrier call answered by 102 leaves an MP3 recording,
        # listed and playable through the API. Then "on demand": *1 pressed by the caller starts one,
        # and the API starts one on another call.
        def recordings():
            _, body = api("GET", "/v1/recordings")
            return (body or {}).get("data", [])

        def audio_head(rid):
            out = ssh(f"curl -sk --resolve {S['host']}:443:127.0.0.1 -H 'authorization: Bearer {S['key']}' "
                      f"https://{S['host']}/v1/recordings/{rid}/audio | head -c 3 | od -An -tx1").stdout
            return out.split()

        def wait_count(n, secs=20):
            for _ in range(secs):
                got = recordings()
                if len(got) >= n:
                    return got
                time.sleep(1)
            return recordings()

        # The number rings 102 (an earlier section may have pointed it elsewhere; run alone with
        # --only, nothing points it back).
        app(f'''
    t = QPBX.Core.get_tenant!("{S['ta']}")
    s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t)))
    did = Enum.find(QPBX.Core.list_dids(s), &(&1.number == "{DID}"))
    e102 = Enum.find(QPBX.Core.list_extensions(s), &(&1.number == "102"))
    {{:ok, _}} = QPBX.Core.set_did_destination(s, did, %{{destination_type: "extension", destination_id: e102.id}}, {{:system, "ci"}})
    IO.puts("JSON{{}}")
    ''')
        # The suite has run long enough for 102's registration to expire: register it again.
        register("127.0.0.82", 5061, "102", S["pwa"]["102"], A)
        st, _ = api("PUT", "/v1/recording-rules", {"target_type": "tenant", "mode": "always"})
        # The caller sends audio (a call with no audio at all leaves nothing to record); "#" is just
        # a key the number ignores.
        a = answer("127.0.0.82", 5061, "a102", timeout=40)
        time.sleep(1)
        r = call_keys("0" + DID[4:], ["#"])
        done(a)
        got = wait_count(1)
        head = audio_head(got[0]["id"]) if got else []
        mp3 = head[:3] == ["49", "44", "33"] or head[:1] == ["ff"]
        check("recording: always, a call answered by 102 is recorded as MP3 and listed",
              st == 200 and r == "200" and len(got) == 1 and got[0]["duration"] >= 8 and got[0]["size"] > 4096 and mp3,
              f"{st}, {r}, {[(g['duration'], g['size']) for g in got]}, head {head}")

        api("PUT", "/v1/recording-rules", {"target_type": "tenant", "mode": "on_demand"})
        time.sleep(1)
        a = answer("127.0.0.82", 5061, "a102", timeout=40)
        time.sleep(1)
        r = call_keys("0" + DID[4:], ["*", "1", "5"])
        done(a)
        got = wait_count(2)
        check("recording: on demand, *1 pressed during the call starts one", r == "200" and len(got) == 2, f"{r}, {len(got)} recordings")

        a = answer("127.0.0.82", 5061, "a102", timeout=40)
        time.sleep(1)
        res = {}
        th = threading.Thread(target=lambda: res.update(r=call_keys("0" + DID[4:], ["#"])))
        th.start()
        # After the caller's key (3 s in), not at the same moment.
        time.sleep(5)
        _, live = api("GET", "/v1/calls/live")
        cid = next((c["call_id"] for c in (live or {}).get("data", []) if c.get("answered")), None)
        st, body = api("POST", f"/v1/calls/{cid}/recording", {"action": "start"})
        th.join()
        done(a)
        got = wait_count(3)
        check("recording: on demand, the API starts one on a live call", st == 200 and (body or {}).get("data", {}).get("recording") is True and len(got) == 3,
              f"{st}, {body}, {len(got)} recordings")
        api("PUT", "/v1/recording-rules", {"target_type": "tenant", "mode": "never"})

    if section_on("records"):
        # Call records of all of the above, in tenant A.
        time.sleep(6)
        cdrs = app(f'''
    t = QPBX.Core.get_tenant!("{S['ta']}")
    u = hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t))
    rows = QPBX.Telephony.search_cdrs(QPBX.Core.scope_for(u), %{{}}, t.timezone, limit: 50)
    IO.puts("JSON" <> Jason.encode!(Enum.map(rows, &[&1.direction, &1.disposition, &1.note])))
    ''')
        want = [["internal", "answered"], ["outbound", "answered"], ["outbound", "failed"], ["inbound", "answered"]]
        pairs = [c[:2] for c in cdrs]
        check("call records: internal, outbound, refused and inbound calls are there", all(w in pairs for w in want) and len(cdrs) >= 5, str(pairs))
        check("call records: the blocked call names its dial rule", any(c[2] == "dial rule: sipp-02" for c in cdrs), str([c for c in cdrs if c[2]]))

    if section_on("hints"):
        # Troubleshooting hints (4-11), each case made for real.
        def hints_of(cid, want=None, wait=15):
            """A call's hints; with `want`, waited for (each leg's record arrives on its own)."""
            for _ in range(wait):
                _, tr = api("GET", f"/v1/calls/{cid}/trace")
                h = [(x["level"], x["key"]) for x in ((tr or {}).get("data") or {}).get("hints", [])]
                if want is None or want in h:
                    return h
                time.sleep(1)
            return h

        def newest(query, wait=15):
            """The newest matching call's id (call records arrive a few seconds after a call)."""
            for _ in range(wait):
                _, recs = api("GET", "/v1/calls?" + query)
                cid = ((recs or {}).get("data") or [{}])[0].get("call_uuid")
                if cid:
                    return cid
                time.sleep(1)
            return None

        def ladder_of(cid):
            _, tr = api("GET", f"/v1/calls/{cid}/trace")
            return [f"{m['from']}->{m['to']} {m['label']}" for m in ((tr or {}).get("data") or {}).get("messages", [])]

        # One-way audio: the carrier's caller sends audio, 102 answers and sends none. The number
        # rings 102 (earlier sections point it elsewhere; with --only they may not point it back).
        app(f'''
    t = QPBX.Core.get_tenant!("{S['ta']}")
    s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t)))
    did = Enum.find(QPBX.Core.list_dids(s), &(&1.number == "{DID}"))
    e102 = Enum.find(QPBX.Core.list_extensions(s), &(&1.number == "102"))
    {{:ok, _}} = QPBX.Core.set_did_destination(s, did, %{{destination_type: "extension", destination_id: e102.id}}, {{:system, "ci"}})
    IO.puts("JSON{{}}")
    ''')
        time.sleep(1)
        register("127.0.0.82", 5061, "102", S["pwa"]["102"], A)
        a = answer("127.0.0.82", 5061, "a102", timeout=40)
        time.sleep(1)
        r = call_keys("0" + DID[4:], ["#"])
        done(a)
        time.sleep(6)
        # The newest answered inbound call is an earlier one until this call's record arrives.
        h = []
        for _ in range(20):
            h = hints_of(newest("direction=inbound&disposition=answered"))
            if ("problem", "one_way") in h:
                break
            time.sleep(1)
        check("hints: one-way audio (102 sent none) is explained", r == "200" and ("problem", "one_way") in h, f"{r}, {h}")

        # The answer never confirmed: 101 calls 102 and never sends the ACK; FreeSWITCH gives up.
        a = answer("127.0.0.82", 5061, "a102", timeout=60)
        time.sleep(1)
        out = ssh(sipp("call_phone_noack", "127.0.0.81", 5062, "101", {"to": "102", "domain": A},
                       f"-au 101 -ap {shlex.quote(S['pwa']['101'])} -nd", 20)).stdout
        done(a)
        time.sleep(40)
        cid = newest("direction=internal&extension=102")
        h = hints_of(cid)
        _, probs = api("GET", "/v1/calls?problems=1")
        flagged = cid in [c["call_uuid"] for c in (probs or {}).get("data", [])]
        check("hints: no ACK, the 32-second drop, is explained; the call is among the calls with problems",
              ("problem", "no_ack") in h and flagged, f"{h}, flagged {flagged}, sipp exit {exit_code(out)}, ladder {ladder_of(cid)}")

        # The carrier that refused with 503 before the next one answered (the failover call above).
        cid = newest("direction=outbound&disposition=answered")
        h = hints_of(cid, ("warning", "refused_server"))
        check("hints: the first carrier's 503, recovered by the next trunk", ("warning", "refused_server") in h,
              f"{h}, call {cid}, ladder {ladder_of(cid)}")

        # The wrong password tried at the start, in 101's registration history.
        _, exts = api("GET", "/v1/extensions")
        e101 = next(e["id"] for e in exts["data"] if e["number"] == "101")
        _, regs = api("GET", f"/v1/extensions/{e101}/registrations")
        reg_results = [a["result"] for d in (regs or {}).get("data", []) for a in d["attempts"]]
        check("registrations: 101's history shows the wrong password and the successful logins",
              "wrong_password" in reg_results and "registered" in reg_results, str(reg_results[:12]))

    if section_on("trace"):
        # Troubleshooting: the SIP ladder and audio of an answered call between two phones (4-10):
        # 101 calls 102 (the first call of the run; one with two legs).
        _, recs = api("GET", "/v1/calls?direction=internal&disposition=answered&extension=102")
        cid = next((c["call_uuid"] for c in (recs or {}).get("data", []) if c["caller_number"] == "101" and c["destination"] == "102"), None)
        _, tr = api("GET", f"/v1/calls/{cid}/trace")
        tr = (tr or {}).get("data") or {}
        labels = [m["label"] for m in tr.get("messages", [])]
        names = [p["name"] for p in tr.get("parties", [])]
        audio = [ln.get("audio") for ln in tr.get("legs", [])]
        check("trace: an answered call's SIP ladder (INVITE ... 200 OK ... BYE) between the phones and Q-PBX",
              "INVITE" in labels and any(ln.startswith("200") for ln in labels) and "BYE" in labels and "Q-PBX" in names and len(names) >= 3,
              f"{len(labels)} messages, parties {names}")
        check("trace: each leg's media facts (codec, packet counts) are kept", audio and all(a and a.get("codec") for a in audio), json.dumps(audio)[:400])
        # Binary: only its status and its first bytes (the pcap magic number).
        out = ssh(f"curl -sk --resolve {S['host']}:443:127.0.0.1 -H 'authorization: Bearer {S['key']}' "
                  f"https://{S['host']}/v1/calls/{cid}/trace?format=pcap | head -c 4 | od -An -tx1").stdout.split()
        check("trace: the pcap download", out == ["d4", "c3", "b2", "a1"] or out == ["a1", "b2", "c3", "d4"], str(out))

    if section_on("reach"):
        # Reach: calls asked for through the API; the person called is the carrier at 127.0.0.71.
        app(f'''
{{:ok, _}} = QPBX.Core.update_plan(QPBX.Core.get_plan!(QPBX.Core.get_tenant!("{S['ta']}").plan_id),
  %{{outbound_minutes_per_month: nil, features: %{{"recording" => true, "fax" => true, "reach" => true}}}}, {{:system, "ci"}})
IO.puts("JSON{{}}")''')
        st, group = api("POST", "/v1/ring-groups", {"name": "Reach desk", "strategy": "all", "ring_seconds": 15,
                                                     "members": [{"type": "extension", "extension_id": ids.get("102")}]})
        st2, menu = api("POST", "/v1/ivrs", {"name": "Reach menu", "system_prompt": "ivr/ivr-thank_you.wav", "options": [
            {"key": "1", "type": "ring_group", "id": (group or {}).get("data", {}).get("id")}, {"key": "2", "type": "hangup"}]})
        check("reach: a ring group and its menu made through the API", st == 201 and st2 == 201, f"{st}, {st2}")
        # Whatever time it is here, and all to one number.
        st, _ = api("PATCH", "/v1/reach/settings", {"rules": [], "calls_per_number": None})
        check("reach: its settings through the API", st == 200, st)
        time.sleep(1)

        def reached(ref, wait=40):
            """Asks for a call and waits for its result: the stored call."""
            code, _ = api("POST", "/v1/reach/calls", {"number": "0521234567", "ivr_id": menu["data"]["id"],
                                                        "ring_seconds": 10, "external_id": ref})
            for _ in range(wait // 2):
                time.sleep(2)
                row = app(f'''
c = QPBX.Repo.get_by(QPBX.Reach.Call, tenant_id: "{S['ta']}", external_id: "{ref}")
IO.puts("JSON" <> Jason.encode!(c && %{{status: c.status, outcome: c.outcome, reason: c.reason, keys: Enum.map(c.keys, & &1["key"])}}))''')
                if row and row["status"] == "done":
                    break
            return code, row

        person, a = answer("127.0.0.71", 5090, "person", timeout=110, key="1"), answer("127.0.0.82", 5061, "a102", timeout=110)
        carriers_up(["127.0.0.71"])
        code, row = reached("ci-1")
        e, e2 = done(person), done(a)
        check("reach: answered, key 1 rings the group and 102 answers", code == 202 and e == 0 and e2 == 0, f"{code}, {row}, exits {e}, {e2}")
        check("reach: its result: answered, with the key", row and row["outcome"] == "answered" and row["keys"] == ["1"], str(row))
        person = answer("127.0.0.71", 5090, "person", timeout=110, key="2")
        carriers_up(["127.0.0.71"])
        _, row = reached("ci-2")
        e = done(person)
        check("reach: key 2 ends the call, and the result has it", e == 0 and row and row["keys"] == ["2"], f"{row}, exit {e}")
        # Another name: the files of "person" are root's (its scenario plays audio).
        person = answer("127.0.0.71", 5090, "unanswered", code=180, timeout=110)
        carriers_up(["127.0.0.71"])
        _, row = reached("ci-3")
        check("reach: never answered: no_answer", done(person) == 0 and row and row["outcome"] == "no_answer", str(row))

    if section_on("tls"):
        # TLS key exchange post-quantum first, classic for clients without it: the portal (nginx),
        # SIP over TLS (Kamailio) and the app's own connections (QPBX.Core.TLS), with the server's
        # OpenSSL as the other side.
        sip = ssh("ss -Hltn 'sport = :5061' | awk '{print $4}' | head -1").stdout.strip()

        def group(target, name, offer):
            out = ssh(f"echo | timeout 8 openssl s_client -connect {target} -servername {name} -groups {offer} 2>&1").stdout
            m = re.search(r"Negotiated TLS1.3 group: (\S+)|Peer Temp Key: (\w+)", out)
            return (m.group(1) or m.group(2)) if m else out[-200:]

        for what, target in [("the portal", "127.0.0.1:443"), ("SIP over TLS", sip)]:
            got = group(target, S["host"], "X25519MLKEM768:X25519")
            check(f"tls: {what} takes the post-quantum key exchange (X25519MLKEM768)", got == "X25519MLKEM768", got)
            got = group(target, S["host"], "X25519:P-256")
            check(f"tls: {what} falls back to X25519 for a client without it", got == "X25519", got)

        # The app as a client, against test servers on the machine: the group their trace shows. Each takes a
        # free port, which its trace names once it listens.
        servers = {"pq": ("X25519MLKEM768:X25519", "X25519MLKEM768"), "classic": ("X25519:P-256", "ecdh_x25519")}
        ssh(f"cd {WORK} && openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout tk.pem "
            "-out tc.pem -subj /CN=t -days 1 2>/dev/null; "
            # setsid: they outlive this ssh command (their input must stay open meanwhile).
            + " ".join(f"setsid sh -c 'sleep 60 | openssl s_server -accept 127.0.0.1:0 -cert tc.pem -key tk.pem "
                       f"-groups {groups} -trace > {f}.trace 2>&1' </dev/null >/dev/null 2>&1 &"
                       for f, (groups, _) in servers.items()))

        def in_trace(f, awk):  # up to 10 s for it to be there
            return ssh(f"cd {WORK} && for i in $(seq 50); do v=$(awk '{awk}' {f}.trace); [ -n \"$v\" ] && break; sleep 0.2; done; "
                       "echo \"$v\"").stdout.strip()

        for f, (_, want) in servers.items():
            port = in_trace(f, '/^ACCEPT/{n=split($2,a,":"); print a[n]; exit}')
            said = app("opts = Keyword.merge(QPBX.Core.TLS.client_opts(\"t\"), verify: :verify_none, active: false)\n"
                       f"said = with {{:ok, s}} <- :ssl.connect(~c\"127.0.0.1\", {port or 0}, opts, 5000), do: :ssl.close(s)\n"
                       "IO.puts(\"JSON\" <> Jason.encode!(inspect(said)))")
            got = in_trace(f, "/ServerHello/{on=1} on&&/key_share/{k=1} k&&/NamedGroup/{print $2; exit}")
            check(f"tls: the app's own connections get {want} from a {f} server", got == want, f"{got}, port {port}, {said}")

    if section_on("fax") and not FAX_PEER:
        print("SKIP  fax (no QPBX_CALLS_FAX_PEER)")
    elif section_on("fax"):
        # Fax receiving (4-12): the fax peer (another FreeSWITCH, ansible/fax-peer.yml) sends a
        # 2-page fax with txfax to the number, as a carrier; the fax box receives it (rxfax),
        # keeps it as PDF and queues its email.
        peer_ip = FAX_PEER_IP or FAX_PEER.split("@")[-1]
        server_ip = SERVER_SIP_IP or ARGS[0].split("@")[-1]
        peer_ssh = shlex.split(FAX_PEER_SSH) if FAX_PEER_SSH else ARGS[1:]

        def peer(cmd):
            return subprocess.run(["ssh", "-o", "IdentitiesOnly=yes", *peer_ssh, FAX_PEER, cmd], capture_output=True, text=True)

        app(f'''
{{:ok, _}} = QPBX.Core.create_trunk(%QPBX.Core.Scope{{kind: :platform}}, %{{name: "sipp-PEER-{RUN}", auth_mode: "ip", addresses: [%{{host: "{peer_ip}", port: 5060}}]}}, {{:system, "ci"}})
IO.puts("JSON{{}}")
''')
        time.sleep(8)  # Kamailio reloads trunks
        st, box = api("POST", "/v1/fax-boxes", {"name": f"sipp-{RUN}", "email_recipients": ["fax@example.test"]})
        box_id = ((box or {}).get("data") or {}).get("id")
        _, nums = api("GET", "/v1/numbers")
        did_id = next(n["id"] for n in nums["data"] if n["number"] == DID)
        st2, _ = api("PUT", f"/v1/numbers/{did_id}/destination", {"destination_type": "fax_box", "destination_id": box_id})
        tif = f"/var/lib/fax-peer/out/sipp-{RUN}.tif"
        ps = "/Helvetica findfont 36 scalefont setfont 72 700 moveto (Q-PBX fax test page 1) show showpage " \
             "72 700 moveto (Q-PBX fax test page 2) show showpage"
        peer(f"sudo -u fax-peer gs -q -dNOPAUSE -dBATCH -sDEVICE=tiffg3 -r204x196 -sPAPERSIZE=a4 -sOutputFile={tif} -c {shlex.quote(ps)}")
        dial = (f"originate {{origination_caller_id_number=+97221234567,fax_ident=+97221234567,fax_header=Q-PBX-test}}"
                f"sofia/peer/{'0' + DID[4:]}@{server_ip}:5060 &txfax({tif})")
        esl = ('import socket,sys\n'
               'pw=open("/etc/fax-peer/esl-password").read().strip()\n'
               's=socket.create_connection(("127.0.0.1",8021),5); s.recv(4096)\n'
               's.sendall(("auth "+pw+"\\n\\n").encode()); s.recv(4096)\n'
               's.sendall(("bgapi "+sys.argv[1]+"\\n\\n").encode()); print(s.recv(4096).decode())\n')
        sent = peer(f"sudo python3 -c {shlex.quote(esl)} {shlex.quote(dial)}").stdout.strip().replace("\n", " ")
        got = {}
        for _ in range(150):
            _, faxes = api("GET", "/v1/faxes")
            got = ((faxes or {}).get("data") or [{}])[0]
            if got.get("status"):
                break
            time.sleep(1)
        peer(f"sudo rm -f {tif}")
        check("fax: a 2-page fax from a carrier (the fax peer) is received into the fax box",
              st == 201 and st2 == 200 and got.get("status") == "received" and got.get("pages") == 2 and got.get("fax_box_id") == box_id,
              f"{st}, {st2}, {got}, sent {sent}")
        out = ssh(f"curl -sk --resolve {S['host']}:443:127.0.0.1 -H 'authorization: Bearer {S['key']}' "
                  f"https://{S['host']}/v1/faxes/{got.get('id')}/document | head -c 5").stdout
        queued = app(f'''
import Ecto.Query
n = QPBX.Repo.aggregate(from(j in Oban.Job, where: j.worker == "QPBX.Notify.FaxEmail" and fragment("?->>'fax_id' = ?", j.args, ^"{got.get('id')}")), :count)
IO.puts("JSON" <> Jason.encode!(n))
''')
        check("fax: kept as a PDF, and its email to the box's recipient is queued", out == "%PDF-" and queued == 1, f"{out!r}, {queued} email jobs")

        # Fax sending (4-13): a 2-page PDF through the API from the fax box to a number routed to
        # the fax peer (a route before the catch-all); the peer receives 2 pages (rxfax).
        app(f'''
p = %QPBX.Core.Scope{{kind: :platform}}
a = {{:system, "ci"}}
peer = Enum.find(QPBX.Core.list_trunks(p), &(&1.name == "sipp-PEER-{RUN}"))
t = QPBX.Core.get_tenant("{S['ta']}")
{{:ok, _}} = QPBX.Core.update_plan(QPBX.Core.get_plan!(t.plan_id), %{{outbound_minutes_per_month: 1000}}, a)
sa = %QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}
{{:ok, _}} = QPBX.Core.create_route(sa, %{{name: "fax-peer", prefixes: ["+9723999"], position: -1, destination_class: "local", trunk_ids: [peer.id]}}, a)
IO.puts("JSON{{}}")
''')
        before = set(peer("sudo ls /var/lib/fax-peer/in").stdout.split())
        ps = "/Helvetica findfont 36 scalefont setfont 72 700 moveto (Q-PBX sent page 1) show showpage " \
             "72 700 moveto (Q-PBX sent page 2) show showpage"
        ssh(f"gs -q -dNOPAUSE -dBATCH -sDEVICE=pdfwrite -sOutputFile={WORK}/send.pdf -c {shlex.quote(ps)}")
        host = S["host"]
        sent_url = f"https://{host}/v1/faxes?to=039990077&fax_box_id={box_id}"

        def send_fax(path, ctype):
            # Through the API to the peer; the record and the pages the peer got.
            before = set(peer("sudo ls /var/lib/fax-peer/in").stdout.split())
            out = ssh(f"curl -sk --resolve {host}:443:127.0.0.1 -X POST -H 'authorization: Bearer {S['key']}' "
                      f"-H 'content-type: {ctype}' --data-binary @{path} {shlex.quote(sent_url)}").stdout
            fax_id = ((json.loads(out or "{}")).get("data") or {}).get("id")
            sent = {}
            for _ in range(180):
                _, r = api("GET", f"/v1/faxes/{fax_id}")
                sent = (r or {}).get("data") or {}
                if sent.get("status") in ("sent", "failed"):
                    break
                time.sleep(1)
            new = sorted(set(peer("sudo ls /var/lib/fax-peer/in").stdout.split()) - before)
            pages = peer(f"sudo tiffinfo /var/lib/fax-peer/in/{new[-1]} 2>/dev/null | grep -c 'TIFF Directory'").stdout.strip() if new else "0"
            return out, sent, new, pages

        out, sent, new, pages = send_fax(f"{WORK}/send.pdf", "application/pdf")
        check("fax: a 2-page PDF sent through the API reaches the far fax machine (the fax peer) with 2 pages",
              sent.get("status") == "sent" and sent.get("pages") == 2 and sent.get("remote_number") == "+97239990077" and pages == "2",
              f"{out[:200]!r}, {sent}, peer got {new} ({pages} pages)")

        # Images (4-24): a landscape JPEG photo becomes one portrait page (Pillow on the server,
        # under the app's AppArmor profile).
        photo = "/Helvetica findfont 48 scalefont setfont 60 300 moveto (Q-PBX photo, landscape) show showpage"
        ssh(f"gs -q -dNOPAUSE -dBATCH -sDEVICE=jpeg -r100 -g1100x700 -sOutputFile={WORK}/photo.jpg -c {shlex.quote(photo)}")
        out, sent, new, pages = send_fax(f"{WORK}/photo.jpg", "image/jpeg")
        check("fax: a JPEG photo sent through the API reaches the fax peer as one page",
              sent.get("status") == "sent" and sent.get("pages") == 1 and pages == "1",
              f"{out[:200]!r}, {sent}, peer got {new} ({pages} pages)")
        peer("sudo sh -c 'rm -f /var/lib/fax-peer/in/*'")

        # Extension call types (4-14): the number goes to an extension without phones; fax only
        # takes the peer's fax without listening, mixed hears its tone in the first seconds.
        def peer_fax(name):
            _, before = api("GET", "/v1/faxes?status=received")
            seen = {f["id"] for f in (before or {}).get("data", [])}
            tif = f"/var/lib/fax-peer/out/{name}.tif"
            peer(f"sudo -u fax-peer gs -q -dNOPAUSE -dBATCH -sDEVICE=tiffg3 -r204x196 -sPAPERSIZE=a4 -sOutputFile={tif} -c {shlex.quote(ps)}")
            d = dial.replace(f"sipp-{RUN}.tif", f"{name}.tif")
            peer(f"sudo python3 -c {shlex.quote(esl)} {shlex.quote(d)}")
            new = {}
            for _ in range(90):
                _, r = api("GET", "/v1/faxes")
                new = next((f for f in (r or {}).get("data", []) if f["direction"] == "in" and f["id"] not in seen and f.get("status")), {})
                if new:
                    break
                time.sleep(1)
            peer(f"sudo rm -f {tif}")
            return new

        st, ext = api("POST", "/v1/extensions", {"number": "150", "name": "Fax line", "call_type": "fax", "fax_box_id": box_id})
        ext_id = ((ext or {}).get("data") or {}).get("id")
        st2, _ = api("PUT", f"/v1/numbers/{did_id}/destination", {"destination_type": "extension", "destination_id": ext_id})
        got = peer_fax(f"ext-fax-{RUN}")
        check("fax: a fax-only extension receives the peer's fax into its box (2 pages)",
              st == 201 and st2 == 200 and got.get("status") == "received" and got.get("pages") == 2 and got.get("fax_box_id") == box_id,
              f"{st}, {st2}, {got}")
        st, _ = api("PATCH", f"/v1/extensions/{ext_id}", {"call_type": "mixed"})
        got = peer_fax(f"ext-mixed-{RUN}")
        check("fax: a mixed extension hears the fax tone and receives the fax (2 pages)",
              st == 200 and got.get("status") == "received" and got.get("pages") == 2,
              f"{st}, {got}")

        # One CSV of calls and faxes (4-24): this run's sent faxes and calls are in it, oldest first.
        # Days are the tenant's, not this machine's, and a run may cross its midnight.
        now = datetime.now(ZoneInfo("Asia/Jerusalem"))
        first, last = (now - timedelta(days=1)).date(), now.date()
        csv = ssh(f"curl -sk --resolve {host}:443:127.0.0.1 -H 'authorization: Bearer {S['key']}' "
                  f"'https://{host}/v1/history/export?from={first}&to={last}'").stdout
        rows = [r.split(",") for r in csv.strip().splitlines()[1:]]
        times = [r[0] for r in rows]
        check("history: calls and faxes in one CSV, oldest first (sent faxes included)",
              csv.startswith("time,type,direction") and any(r[1:3] == ["fax", "out"] for r in rows)
              and any(r[1:3] == ["fax", "in"] for r in rows) and any(r[1] == "call" for r in rows)
              and times == sorted(times),
              f"{len(rows)} rows: {csv[:300]!r}")

    if section_on("push") and not RECEIVER:
        print("SKIP  push (no QPBX_CALLS_RECEIVER)")
    elif section_on("push"):
        # Waking a mobile app (4-17, as the FreePBX Meow Push module): extension 160 has an app
        # and no phone registered. The HTTPS receiver stands in for the push gateway. A call to
        # 160: the wake-up goes out with the tenant's token, the first dial finds no contact
        # (480), the "app" registers (SIPp, its INVITE answered by -oocsf), and the call rings it
        # with X-Meow-Push.
        pw160 = app(f'''
a = {{:system, "ci"}}
{{:ok, _}} = QPBX.Core.update_platform_settings(%{{push_provider: "gateway", push_url: "https://127.0.0.90:8443/push"}}, a)
t = QPBX.Core.get_tenant!("{S['ta']}")
s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t)))
{{:ok, _}} = QPBX.Core.put_push_settings(s, %{{push_token: "meow_pbx_ci", wait_seconds: 10}}, a)
{{:ok, e}} = QPBX.Core.create_extension(s, %{{number: "160", name: "App", push_wake: true}}, a)
{{:ok, _, pw}} = QPBX.Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
IO.puts("JSON" <> Jason.encode!(pw))
''')
        seen_url = f"curl -s --cacert {WORK}/ca.pem https://127.0.0.90:8443/_seen"
        ssh(seen_url)
        time.sleep(2)
        out = {}
        caller = threading.Thread(target=lambda: out.update(r=call("127.0.0.81", 5062, "101", "160", A, S["pwa"]["101"], talk_ms=1000)))
        started = time.time()
        caller.start()
        wakes = []
        for _ in range(20):
            wakes = [r for r in json.loads(ssh(seen_url).stdout or "[]") if r["path"] == "/push"]
            if wakes:
                break
            time.sleep(0.25)
        woken_after = time.time() - started
        time.sleep(1)  # the app takes a moment to start
        phone = subprocess.Popen(SSH + [sipp("register_wait", "127.0.0.86", 5061, "160", {"domain": A},
                                              f"-au 160 -ap {shlex.quote(pw160)} -oocsf answer.xml", 30)],
                                 stdout=subprocess.PIPE, text=True)
        phone.qpbx = ("160", "127.0.0.86", "ANSWERED")
        caller.join(60)
        answered = done(phone)
        token = ssh(f"grep -o 'X-Meow-Push: qpbx-[0-9a-f-]*' {WORK}/160-127.0.0.86.msg | head -1").stdout.strip()
        wake = json.loads(wakes[0]["body"]) if wakes else {}
        auth = {k.lower(): v for k, v in (wakes[0]["headers"] if wakes else {}).items()}.get("authorization")
        check("push: a call to an app extension sends the wake-up with the tenant's token and a call token",
              wake.get("extension") == "160" and wake.get("callToken", "").startswith("qpbx-") and auth == "Bearer meow_pbx_ci"
              and "sipDomain" not in wake and woken_after < 3, f"{wake}, {auth}, after {woken_after:.1f} s")
        check("push: the app registers while the call waits; it rings with X-Meow-Push and answers",
              out.get("r") == "200" and answered == 0 and token == "X-Meow-Push: " + wake.get("callToken", "?"),
              f"{out.get('r')}, answer exit {answered}, {token!r}")
        app('''
{:ok, _} = QPBX.Core.update_platform_settings(%{push_provider: "none"}, {:system, "ci"})
IO.puts("JSON{}")
''')

finally:
    app(CLEANUP + '\nIO.puts("JSON{}")')
    ssh(f"pkill -f 'http_receiver.py 8443'; rm -rf {WORK}")

failed = results.count(False)
print(f"\n{len(results) - failed} passed, {failed} failed.")
sys.exit(1 if failed else 0)

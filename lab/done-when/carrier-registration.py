#!/usr/bin/env python3
"""#16, #106 and #116 lab check: carriers Q-PBX registers with, as strict as voip.ms (`lab/tools/strict_carrier.py`),
one over UDP, one over TLS with SRTP, and one that knows its customer by a number at a domain that is not its address, with
another login, on the lab server's own loopback addresses.

With each: registered (over TLS with a TLS Contact), a call out accepted (a higher CSeq after the challenge, the
account in From, the caller ID in P-Asserted-Identity), audio both ways, hung up by either side, a busy one, a
cancelled one (every ACK, CANCEL and BYE with the right CSeq), a call in to the registered Contact.

usage: carrier-registration.py <vm-ip>      (about a minute; the lab CA must exist: lab/tools/lab-ca.sh)
"""
import json
import os
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

SSH = lab.ssh_to(sys.argv[1])
SLUG, HOST, ACCOUNT, PASSWORD = f"strict-{RUN}", "strict.lab.test", f"1000_{RUN}", os.urandom(8).hex()
UDP, TLS, IMS, DIR = ("127.0.0.91", 5570), ("127.0.0.92", 5571), ("127.0.0.94", 5572), "/tmp/qpbx-strict"
DIDS = {"udp": "+97248009116", "tls": "+97248009117", "ims": "+97248009118"}
CALLED = {"udp": "0501230016", "tls": "0521230106", "ims": "0541230116"}
NUMBER, DOMAIN = "+15550100116", "ims.strict.test"  # the domain in no DNS


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "strict-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "strict-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
'''


def install():
    """The simulator, with a certificate for HOST by the lab CA, on the server."""
    with tempfile.TemporaryDirectory() as tmp:
        ca = f"{lab.LAB}/lab-ca"
        subprocess.run(f"openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN={HOST} -keyout key.pem -out c.csr && "
                       f"printf 'subjectAltName=DNS:{HOST}' > ext && openssl x509 -req -in c.csr -CA '{ca}/ca.pem' -CAkey '{ca}/ca.key' "
                       f"-set_serial {time.time_ns()} -days 2 -extfile ext -out cert.pem", shell=True, check=True, cwd=tmp, stderr=subprocess.DEVNULL)
        files = [os.path.join(lab.TOOLS, f) for f in ("srtp.py", "strict_carrier.py")] + [f"{tmp}/cert.pem", f"{tmp}/key.pem"]
        tar = subprocess.run(["tar", "-c", "--transform=s,.*/,,", "-P"] + files, capture_output=True, check=True).stdout
        subprocess.run(SSH + [f"rm -rf {DIR}; mkdir -m 700 {DIR} && tar -x -C {DIR}; sudo sed -i '/{HOST}/d' /etc/hosts; "
                              f"echo '{TLS[0]} {HOST}' | sudo tee -a /etc/hosts >/dev/null"], input=tar, check=True)


def carrier(at, transport, account=ACCOUNT, more=""):
    p = subprocess.Popen(SSH + [f"cd {DIR} && exec python3 -u strict_carrier.py {at[0]} {at[1]} {account} {PASSWORD} {transport} {more}"],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def do(**cmd):
        p.stdin.write(json.dumps(cmd) + "\n")
        p.stdin.flush()
        return json.loads(p.stdout.readline())

    return do, p


def rules(do, name):
    time.sleep(1)
    seen = do(cmd="seen")
    check(f"{name}: no rule broken", seen["seen"] and not seen["wrong"], seen)


def audio(ua, do, dialog, name, secure):
    ua(cmd="heard", name="p101")
    ua(cmd="audio", dialog=dialog, seconds=2)
    a, back = do(cmd="audio"), ua(cmd="heard", name="p101")["heard"]
    check(f"{name}: audio both ways{', encrypted at the carrier' if secure else ''}",
          a["heard"] > 50 and a["tone"] > 0.5 and back > 50 and a["secure"] == secure, f"{a}, phone heard {back}")


def with_carrier(ua, do, kind):
    secure, number, account = kind == "tls", CALLED[kind], f"{NUMBER}@{DOMAIN}>" if kind == "ims" else f"{ACCOUNT}@"
    r = ua(cmd="call", **{"from": "p101"}, to=number, hold=True, wait=12)
    invite = do(cmd="invite")["invite"] or ""
    check(f"{kind}: a call out is answered", r["status"] == "200", r["status"])
    rules(do, f"{kind}: the call out")
    if r["status"] != "200":
        return
    asserted = [ln for ln in invite.split("\r\n") if ln.startswith(("P-Asserted-Identity", "From"))]
    check(f"{kind}: the account in From, the caller ID in P-Asserted-Identity",
          any(ln.startswith("From") and f"sip:{account}" in ln for ln in asserted)
          and any(ln.startswith("P-A") and DIDS["udp"] in ln for ln in asserted), asserted)
    audio(ua, do, r["dialog"], kind, secure)
    ua(cmd="bye", dialog=r["dialog"])
    time.sleep(1)
    check(f"{kind}: the phone hangs up, the carrier takes the BYE", do(cmd="audio")["ended"])
    rules(do, f"{kind}: hanging up")

    r = ua(cmd="call", **{"from": "p101"}, to=number, hold=True, wait=12)
    check(f"{kind}: the carrier hangs up", r["status"] == "200" and do(cmd="bye")["status"] == "200", r["status"])
    rules(do, f"{kind}: the carrier's BYE")

    do(cmd="mode", mode="busy")
    r = ua(cmd="call", **{"from": "p101"}, to=number, wait=12)
    check(f"{kind}: a busy number", r["status"] == "486", r["status"])
    rules(do, f"{kind}: the busy call's ACK")

    do(cmd="mode", mode="ring")
    stop = threading.Timer(2, lambda: app('QPBX.Telephony.ESL.Connection.bgapi("127.0.0.1", "hupall"); IO.puts("JSON{}")'))
    stop.start()
    ua(cmd="call", **{"from": "p101"}, to=number, wait=12)
    stop.join()
    time.sleep(1)
    seen = do(cmd="seen")
    check(f"{kind}: a ringing call cancelled, no rule broken", any(s.startswith("CANCEL") for s in seen["seen"]) and not seen["wrong"], seen)
    do(cmd="mode", mode="answer")

    r = do(cmd="call", to=DIDS[kind])
    check(f"{kind}: a call in to the registered Contact is answered", r["status"] == "200", r)
    if r["status"] == "200":
        audio(ua, do, "p101", f"{kind}, in", secure)
        check(f"{kind}, in: the carrier hangs up", do(cmd="bye")["status"] == "200")


agents = []
try:
    install()
    trunk = ', auth_mode: "registration", username: "%s", password: "%s", from_account: true' % (ACCOUNT, PASSWORD)
    S = app(CLEANUP + f'''
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = Core.create_dial_rule(%Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All"}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e}} = Core.create_extension(s, %{{number: "101", name: "Ext 101"}}, a)
{{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
{{:ok, u1}} = Core.create_trunk(p, %{{name: "{SLUG}-udp"{trunk}, addresses: [%{{host: "{UDP[0]}", port: {UDP[1]}}}]}}, a)
{{:ok, t1}} = Core.create_trunk(p, %{{name: "{SLUG}-tls"{trunk}, srtp: true, addresses: [%{{host: "{HOST}", port: {TLS[1]}, transport: "tls"}}]}}, a)
{{:ok, i1}} = Core.create_trunk(p, %{{name: "{SLUG}-ims", auth_mode: "registration", username: "{NUMBER}", auth_username: "{NUMBER}@{DOMAIN}", domain: "{DOMAIN}",
  password: "{PASSWORD}", from_account: true, addresses: [%{{host: "{IMS[0]}", port: {IMS[1]}}}]}}, a)
for {{tr, prefix, did}} <- [{{u1, "+97250", "{DIDS['udp']}"}}, {{t1, "+97252", "{DIDS['tls']}"}}, {{i1, "+97254", "{DIDS['ims']}"}}] do
  {{:ok, _}} = Core.create_route(s, %{{name: tr.name, prefixes: [prefix], destination_class: "mobile", trunk_ids: [tr.id]}}, a)
  {{:ok, d}} = Core.create_did(p, %{{number: did, trunk_id: tr.id, tenant_id: t.id}}, a)
  {{:ok, _}} = Core.set_did_destination(s, d, %{{destination_type: "extension", destination_id: e.id}}, a)
end
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw}}))
''')
    udp, p1 = carrier(UDP, "udp")
    tls, p2 = carrier(TLS, "tls")
    ims, p4 = carrier(IMS, "udp", NUMBER, f"{NUMBER}@{DOMAIN} {DOMAIN}")
    ua, p3 = lab.sipua(SSH)
    agents = [p1, p2, p4, p3]
    udp(cmd="mode", from_account=True), ims(cmd="mode", from_account=True)
    tls(cmd="mode", from_account=True, srtp=True)
    # Kamailio registers on a timer, up to 30 s after the trunk was made.
    until = time.time() + 75
    while time.time() < until and not all(c(cmd="contact")["contact"] for c in (udp, tls, ims)):
        time.sleep(1)
    c = udp(cmd="contact")["contact"]
    check("udp: registered", c, c)
    c = ims(cmd="contact")["contact"]
    check("ims: registered, the number at its domain with its own login", c, c or ims(cmd="seen"))
    c = tls(cmd="contact")["contact"] or ""
    check("tls: registered, to be called over TLS", c.endswith(":5061;transport=tls"), c)
    r = ua(cmd="phone", name="p101", ip="127.0.0.93", user="101", domain=S["domain"], password=S["pw"], mode="answer")
    check("the phone registers", r["status"] == "200", r["status"])
    udp(cmd="seen"), tls(cmd="seen"), ims(cmd="seen")
    with_carrier(ua, udp, "udp")
    with_carrier(ua, tls, "tls")
    with_carrier(ua, ims, "ims")
finally:
    for a in agents:
        a.stdin.close()
    lab.run(SSH, f"rm -rf {DIR}; sudo sed -i '/{HOST}/d' /etc/hosts")
    app(CLEANUP + '\nIO.puts("JSON{}")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if passed == len(results) else 1)

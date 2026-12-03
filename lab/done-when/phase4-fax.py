#!/usr/bin/env python3
"""Phase 4 done-when, condition 2: 20 consecutive 5-page faxes each way succeed.

The fax peer (a second FreeSWITCH on the backup VM, ansible/fax-peer.yml) is a carrier on an IP
trunk. In: the peer sends a 5-page fax (txfax) to the tenant's number, which goes to a fax box,
20 times in a row; each must arrive as received with 5 pages. Out: a 5-page PDF sent through
the API to a number routed to the peer, 20 times in a row; each must end as sent with 5 pages,
and the peer must hold a 5-page TIFF for it. One failure fails the condition.

usage: phase4-fax.py <vm-ip> <fax-peer-ip> [count]   (about 40 minutes for 20 each way)
"""
import json, os, re, shlex, ssl, subprocess, sys, tempfile, time, urllib.error, urllib.request

VM, PEER = sys.argv[1], sys.argv[2]
COUNT = int(sys.argv[3]) if len(sys.argv) > 3 else 20
LAB = os.path.expanduser("~/.local/share/qpbx-lab")
SSH = ["ssh", "-o", "IdentitiesOnly=yes", "-i", f"{LAB}/id_ed25519", "-o", f"UserKnownHostsFile={LAB}/known_hosts"]
BASE = f"https://{VM}"
RUN = format(int(time.time()), "x")
SLUG = f"fax4-{RUN}"
DID = "+97239876500"
CTX = ssl.create_default_context()
CTX.check_hostname, CTX.verify_mode = False, ssl.CERT_NONE  # the portal's self-signed lab certificate
results = []


def check(name, ok, detail=""):
    ok = bool(ok)
    results.append(ok)
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  ({detail})" if detail else ""), flush=True)


def on(host, cmd):
    # Exit 255 is ssh's own failure (no connection: the command did not run), so trying again
    # cannot send a fax twice; the lab's bridged network drops a connection now and then.
    for attempt in range(5):
        p = subprocess.run(SSH + ["-o", "ConnectTimeout=10", f"debian@{host}", cmd], capture_output=True, text=True)
        if p.returncode != 255:
            return p
        print(f"  (ssh to {host} failed, trying again: {p.stderr.strip()[:120]})", flush=True)
        time.sleep(3)
    return p


def app(code):
    p = on(VM, "sudo /usr/local/sbin/qpbx rpc " + shlex.quote(code))
    m = re.search(r"JSON(.*)$", p.stdout, re.M)
    if not m:
        raise SystemExit("app call failed:\n" + p.stdout + p.stderr)
    return json.loads(m.group(1))


def api(method, path, body=None, ctype="application/json"):
    data = body if isinstance(body, bytes) else (json.dumps(body).encode() if body is not None else None)
    r = urllib.request.Request(BASE + path, data=data, method=method,
                               headers={"authorization": "Bearer " + S["key"], "content-type": ctype,
                                        "accept": "application/json", "host": "portal.pbx.lab.test"})
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=30) as res:
            return res.status, json.loads(res.read() or b"null")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"null")


CLEANUP = '''
p = %QPBX.Core.Scope{kind: :platform}
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "fax4-") do
  for d <- QPBX.Core.list_dids(p), d.tenant_id == t.id, do: QPBX.Core.delete_did(p, d, {:system, "lab"})
  QPBX.Repo.delete!(t)
end
for tr <- QPBX.Core.list_trunks(p), String.starts_with?(tr.name, "fax4-"), do: QPBX.Core.delete_trunk(p, tr, {:system, "lab"})
'''

S = app(CLEANUP + f'''
alias QPBX.Core
a = {{:system, "lab"}}
p = %Core.Scope{{kind: :platform}}
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}", features: %{{"fax" => true}}, outbound_minutes_per_month: 10000}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, tr}} = Core.create_trunk(p, %{{name: "fax4-peer-{RUN}", auth_mode: "ip", addresses: [%{{host: "{PEER}", port: 5060}}]}}, a)
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: tr.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "to the peer", prefixes: ["+9723999"], destination_class: "local", trunk_ids: [tr.id]}}, a)
{{:ok, _, key}} = Core.create_api_key(s, %{{name: "fax", scopes: ["read", "write", "admin"]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{did: did.id, key: key}}))
''')
time.sleep(8)  # Kamailio reloads trunks


def pages_ps(label):
    return " ".join(f"/Helvetica findfont 36 scalefont setfont 72 700 moveto ({label} page {n}) show "
                    f"72 600 moveto (Q-PBX phase 4 done-when) show showpage" for n in range(1, 6))


ESL = ('import socket,sys\n'
       'pw=open("/etc/fax-peer/esl-password").read().strip()\n'
       's=socket.create_connection(("127.0.0.1",8021),5); s.recv(4096)\n'
       's.sendall(("auth "+pw+"\\n\\n").encode()); s.recv(4096)\n'
       's.sendall(("bgapi "+sys.argv[1]+"\\n\\n").encode()); print(s.recv(4096).decode())\n')

inbound, outbound = [], []
try:
    st, box = api("POST", "/v1/fax-boxes", {"name": "Done-when", "email_recipients": []})
    box_id = ((box or {}).get("data") or {}).get("id")
    st2, _ = api("PUT", f"/v1/numbers/{S['did']}/destination", {"destination_type": "fax_box", "destination_id": box_id})
    check("a fax box with the number pointed at it (API)", st == 201 and st2 == 200, f"{st}, {st2}")

    # In: the peer sends, the box receives.
    tif = f"/var/lib/fax-peer/out/dw-{RUN}.tif"
    on(PEER, f"sudo -u fax-peer gs -q -dNOPAUSE -dBATCH -sDEVICE=tiffg3 -r204x196 -sPAPERSIZE=a4 -sOutputFile={tif} -c {shlex.quote(pages_ps('In'))}")
    seen = set()
    for i in range(1, COUNT + 1):
        dial = (f"originate {{origination_caller_id_number=+97221234567,fax_ident=+97221234567,fax_header=Q-PBX-done-when}}"
                f"sofia/peer/{'0' + DID[4:]}@{VM}:5060 &txfax({tif})")
        t0 = time.time()
        t1 = time.time()
        sent = on(PEER, f"sudo python3 -c {shlex.quote(ESL)} {shlex.quote(dial)}")
        if os.environ.get("DEBUG") or "+OK" not in sent.stdout:
            print(f"  (send: exit {sent.returncode} in {time.time() - t1:.1f} s, {sent.stdout.strip()[:80]!r}, {sent.stderr.strip()[:120]!r})", flush=True)
        got = {}
        while time.time() - t0 < 240:
            _, r = api("GET", "/v1/faxes?status=received&limit=5")
            got = next((f for f in (r or {}).get("data", []) if f["id"] not in seen), {})
            if got:
                seen.add(got["id"])
                break
            time.sleep(2)
        ok = got.get("status") == "received" and got.get("pages") == 5
        if not ok:
            _, r = api("GET", "/v1/faxes?status=received&limit=5")
            print(f"  (the API's newest received: {[(f['id'][:8], f['id'] in seen, f.get('received_at')) for f in (r or {}).get('data', [])]})", flush=True)
        inbound.append((ok, time.time() - t0, got.get("pages")))
        print(f"  in  {i:2}: {'ok' if ok else 'FAILED'} {got.get('pages')} pages in {time.time() - t0:.0f} s", flush=True)
    on(PEER, f"sudo rm -f {tif}")
    check(f"{COUNT} consecutive 5-page faxes in (the peer to the fax box) all received with 5 pages",
          len(inbound) == COUNT and all(o for o, _, _ in inbound), f"{sum(o for o, _, _ in inbound)}/{COUNT}")

    if os.environ.get("IN_ONLY"):
        raise SystemExit(0)
    # Out: a 5-page PDF through the API to the peer.
    with tempfile.TemporaryDirectory() as d:
        subprocess.run(["gs", "-q", "-dNOPAUSE", "-dBATCH", "-sDEVICE=pdfwrite", f"-sOutputFile={d}/out.pdf", "-c", pages_ps("Out")], check=True)
        pdf = open(f"{d}/out.pdf", "rb").read()
    on(PEER, "sudo sh -c 'rm -f /var/lib/fax-peer/in/*'")
    for i in range(1, COUNT + 1):
        before = set(on(PEER, "sudo ls /var/lib/fax-peer/in").stdout.split())
        t0 = time.time()
        st, r = api("POST", f"/v1/faxes?to=039990077&fax_box_id={box_id}", pdf, "application/pdf")
        fid = ((r or {}).get("data") or {}).get("id")
        sent = {}
        while time.time() - t0 < 300:
            _, r = api("GET", f"/v1/faxes/{fid}")
            sent = (r or {}).get("data") or {}
            if sent.get("status") in ("sent", "failed"):
                break
            time.sleep(2)
        new = sorted(set(on(PEER, "sudo ls /var/lib/fax-peer/in").stdout.split()) - before)
        pages = on(PEER, f"sudo tiffinfo /var/lib/fax-peer/in/{new[-1]} 2>/dev/null | grep -c 'TIFF Directory'").stdout.strip() if new else "0"
        ok = st == 201 and sent.get("status") == "sent" and sent.get("pages") == 5 and pages == "5"
        outbound.append((ok, time.time() - t0, pages))
        print(f"  out {i:2}: {'ok' if ok else 'FAILED'} {sent.get('status')}, {sent.get('pages')} pages, the peer got {pages}, "
              f"{time.time() - t0:.0f} s, tries {sent.get('attempts')}", flush=True)
    on(PEER, "sudo sh -c 'rm -f /var/lib/fax-peer/in/*'")
    check(f"{COUNT} consecutive 5-page faxes out (API to the peer) all sent, the peer holding 5 pages each",
          len(outbound) == COUNT and all(o for o, _, _ in outbound), f"{sum(o for o, _, _ in outbound)}/{COUNT}")
    for name, runs in (("in", inbound), ("out", outbound)):
        if runs:
            secs = [s for _, s, _ in runs]
            print(f"\nFaxes {name}: {sum(o for o, _, _ in runs)}/{len(runs)} succeeded; {min(secs):.0f} to {max(secs):.0f} s each, {sum(secs) / len(secs):.0f} s on average")
finally:
    app(CLEANUP + '\nIO.puts("JSON{}")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

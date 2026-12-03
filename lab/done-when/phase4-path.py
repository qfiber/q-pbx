#!/usr/bin/env python3
"""Phase 4 done-when, condition 1: a full call path (number, time condition, IVR, ring group,
recording) works and appears correctly in the call records and webhooks.

A carrier (127.0.0.40:5094, an IP trunk) calls the tenant's number. The number goes to a time
condition (open all week), which goes to an IVR; the caller presses 1, which rings a ring group
(both members at once); 201 answers; recording is "always" for both members. Everything but
the tenant, phones and carrier is made through the API. Then: the call records (the carrier's
leg answered, to the number; the leg to 201), the recording (MP3, linked to the call), and the
webhooks on the receiver on the backup VM (call.started, call.answered, call.ended for that
call, signed, in order).

usage: phase4-path.py <vm-ip> <receiver-vm-ip>
"""
import hashlib, hmac, json, os, re, shlex, ssl, subprocess, sys, time, urllib.error, urllib.request

VM, RX = sys.argv[1], sys.argv[2]
LAB = os.path.expanduser("~/.local/share/qpbx-lab")
HERE = os.path.dirname(os.path.abspath(__file__))
SSH = ["ssh", "-o", "IdentitiesOnly=yes", "-i", f"{LAB}/id_ed25519", "-o", f"UserKnownHostsFile={LAB}/known_hosts"]
BASE = f"https://{VM}"  # the portal by address, its name in Host (no /etc/hosts entry needed)
PORT = 18444
RUN = format(int(time.time()), "x")
SLUG = f"path-{RUN}"
DID = "+97239876543"
CTX = ssl.create_default_context()
CTX.check_hostname, CTX.verify_mode = False, ssl.CERT_NONE  # the portal's self-signed lab certificate
results = []


def check(name, ok, detail=""):
    ok = bool(ok)
    results.append(ok)
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  ({detail})" if detail else ""), flush=True)


def app(code):
    p = subprocess.run(SSH + [f"debian@{VM}", "sudo /usr/local/sbin/qpbx rpc " + shlex.quote(code)], capture_output=True, text=True)
    m = re.search(r"JSON(.*)$", p.stdout, re.M)
    if not m:
        raise SystemExit("app call failed:\n" + p.stdout + p.stderr)
    return json.loads(m.group(1))


def api(method, path, body=None, raw=False):
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(BASE + path, data=data, method=method,
                               headers={"authorization": "Bearer " + S["key"], "content-type": "application/json", "accept": "application/json",
                                        "host": "portal.pbx.lab.test"})
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=15) as res:
            out = res.read()
            return res.status, (out if raw else json.loads(out or b"null"))
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"null")


CLEANUP = f'''
p = %QPBX.Core.Scope{{kind: :platform}}
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "path-") do
  for d <- QPBX.Core.list_dids(p), d.tenant_id == t.id, do: QPBX.Core.delete_did(p, d, {{:system, "lab"}})
  QPBX.Repo.delete!(t)
end
for tr <- QPBX.Core.list_trunks(p), String.starts_with?(tr.name, "path-"), do: QPBX.Core.delete_trunk(p, tr, {{:system, "lab"}})
'''

S = app(CLEANUP + f'''
alias QPBX.Core
a = {{:system, "lab"}}
p = %Core.Scope{{kind: :platform}}
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}", max_extensions: 10, features: %{{"recording" => true}}}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
ext = for n <- ~w(201 202), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "desk", kind: "desk_phone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, tr}} = Core.create_trunk(p, %{{name: "path-A-{RUN}", auth_mode: "ip", addresses: [%{{host: "127.0.0.40", port: 5094}}]}}, a)
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: tr.id, tenant_id: t.id}}, a)
{{:ok, _, key}} = Core.create_api_key(s, %{{name: "path", scopes: ["read", "write", "admin"]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, ext: ext, did: did.id, key: key}}))
''')
time.sleep(8)  # Kamailio reloads trunks, domains and credentials

subprocess.run(["sh", os.path.join(HERE, "..", "tools", "lab-ca.sh"), RX], capture_output=True, check=True)
for name, src in [("qpbx-receiver.py", os.path.join(HERE, "..", "tools", "http_receiver.py")),
                  ("qpbx-receiver.pem", f"{LAB}/lab-ca/receiver.pem"), ("qpbx-receiver.key", f"{LAB}/lab-ca/receiver.key")]:
    subprocess.run(SSH + [f"debian@{RX}", f"umask 077; cat > /tmp/{name}"], input=open(src).read(), text=True)
rx = subprocess.Popen(SSH + [f"debian@{RX}", f"exec python3 -u /tmp/qpbx-receiver.py {PORT} /tmp/qpbx-receiver.pem /tmp/qpbx-receiver.key"])
subprocess.run(SSH + [f"debian@{VM}", "cat > /tmp/qpbx-sipua.py"], input=open(os.path.join(HERE, "..", "tools", "sipua_daemon.py")).read(), text=True)
ua = subprocess.Popen(SSH + [f"debian@{VM}", "python3 -u /tmp/qpbx-sipua.py"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)


def do(**cmd):
    ua.stdin.write(json.dumps(cmd) + "\n")
    ua.stdin.flush()
    return json.loads(ua.stdout.readline())


def seen_hooks():
    out = subprocess.run(SSH + [f"debian@{RX}", f"curl -s --cacert /tmp/qpbx-receiver.pem https://{RX}:{PORT}/_seen"], capture_output=True, text=True).stdout
    return json.loads(out or "[]")


try:
    time.sleep(1)
    E = S["ext"]
    # The path, through the API: recording, ring group, IVR, time condition, the number.
    st1, _ = api("PUT", "/v1/recording-rules", {"target_type": "extension", "target_id": E["201"]["id"], "mode": "always"})
    st2, _ = api("PUT", "/v1/recording-rules", {"target_type": "extension", "target_id": E["202"]["id"], "mode": "never"})
    st3, rg = api("POST", "/v1/ring-groups", {
        "name": "Support", "number": "600", "strategy": "all", "ring_seconds": 20,
        "members": [{"type": "extension", "extension_id": E[n]["id"]} for n in ("201", "202")],
        "no_answer_type": "hangup"})
    st4, ivr = api("POST", "/v1/ivrs", {
        "name": "Main", "system_prompt": "ivr/ivr-thank_you_for_calling.wav", "timeout_seconds": 10,
        "options": [{"key": "1", "type": "ring_group", "id": (rg or {}).get("data", {}).get("id")}],
        "timeout_type": "hangup"})
    st5, tc = api("POST", "/v1/time-conditions", {
        "name": "Open", "rules": [{"days": [1, 2, 3, 4, 5, 6, 7], "from": "00:00", "to": "00:00"}],
        "open_type": "ivr", "open_id": (ivr or {}).get("data", {}).get("id"), "closed_type": "hangup"})
    st6, _ = api("PUT", f"/v1/numbers/{S['did']}/destination",
                 {"destination_type": "time_condition", "destination_id": (tc or {}).get("data", {}).get("id")})
    check("through the API: recording (201 always, 202 never), a ring group, an IVR, a time condition, the number to it",
          [st1, st2, st3, st4, st5, st6] == [200, 200, 201, 201, 201, 200], [st1, st2, st3, st4, st5, st6])

    types = ["call.started", "call.ringing", "call.answered", "call.ended"]
    st, body = api("POST", "/v1/webhooks", {"url": f"https://{RX}:{PORT}/hook", "event_types": types})
    secret = (body or {}).get("secret", "")
    check("a webhook endpoint on the receiver", st == 201, st)
    seen_hooks()

    for i, n in enumerate(("201", "202")):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{41 + i}", user=f"{n}-desk", domain=S["domain"], password=E[n]["pw"])
        check(f"phone {n} registers", r["status"] == "200", r["status"])
    do(cmd="mode", name="p202", mode="ring")  # 202 rings and never answers: 201 takes it
    do(cmd="carrier", name="A", ip="127.0.0.40", port=5094, mode="busy")
    time.sleep(1)

    # The carrier calls the number in national form; the IVR answers; 1; the ring group; 201.
    t0 = time.time()
    r = do(cmd="call", **{"from": "A", "to": "0" + DID[4:], "hold": True})
    check("the carrier's call to the number is answered (the time condition is open, the IVR answers)", r.get("status") == "200", r.get("status"))
    time.sleep(2)
    do(cmd="dtmf", dialog=r.get("dialog"), digits="1")
    time.sleep(4)
    do(cmd="audio", dialog=r.get("dialog"), seconds=6)  # the caller talks to 201 (recorded)
    got201, got202 = do(cmd="seen", name="p201"), do(cmd="seen", name="p202")
    check("pressing 1 rings the ring group: both members ring", len(got201.get("invites", got201) if isinstance(got201, dict) else got201) >= 1
          and len(got202.get("invites", got202) if isinstance(got202, dict) else got202) >= 1, f"{got201}, {got202}")
    do(cmd="bye", dialog=r.get("dialog"))
    took = time.time() - t0

    # Call records (written at hangup by FreeSWITCH, imported in batches).
    call = None
    for _ in range(30):
        st, body = api("GET", f"/v1/calls?number={DID[4:]}")
        rows = (body or {}).get("data", [])
        a = [c for c in rows if c.get("leg") == "a" and c.get("direction") == "inbound"]
        if a:
            call = a[0]
            break
        time.sleep(1)
    check("call record: the carrier's leg, inbound to the number, answered",
          call and call.get("destination", "").endswith(DID[4:]) and call.get("disposition") == "answered" and call.get("billsec", 0) >= 8,
          call and {k: call.get(k) for k in ("caller_number", "destination", "disposition", "billsec")})
    cid = call and call.get("call_uuid")
    st, body = api("GET", "/v1/calls?leg=all&limit=100")
    legs = [c for c in (body or {}).get("data", []) if c.get("call_uuid") == cid]
    check("call record: the leg to 201 answered, the leg to 202 not answered (201 took it first)",
          any(c.get("leg") == "b" and c.get("destination") == "201" and c.get("disposition") == "answered" for c in legs)
          and any(c.get("leg") == "b" and c.get("destination") == "202" and c.get("disposition") == "no_answer" for c in legs),
          [(c.get("leg"), c.get("destination"), c.get("disposition")) for c in legs])

    # The recording: linked to the call, MP3, the talk in it.
    rec = None
    for _ in range(30):
        st, body = api("GET", "/v1/recordings")
        rec = next((x for x in (body or {}).get("data", []) if x.get("call_id") == cid), None)
        if rec:
            break
        time.sleep(1)
    head = b""
    if rec:
        st, head = api("GET", f"/v1/recordings/{rec['id']}/audio", raw=True)
    check("recording: 201's rule (always) applies, linked to the call, MP3, as long as the talk",
          rec and rec.get("duration", 0) >= 5 and (head[:3] == b"ID3" or head[:1] == b"\xff"),
          rec and {k: rec.get(k) for k in ("duration", "size", "to")})

    # Webhooks: this call's steps, in order, signed.
    time.sleep(2)
    hooks = [(json.loads(x["body"]), x) for x in seen_hooks() if x["path"] == "/hook"]
    mine = [e for e, _ in hooks if e.get("data", {}).get("call_id") == cid]
    steps = [e["type"] for e in mine]
    order = [t for t in steps if t in ("call.started", "call.answered", "call.ended")]
    check("webhooks: call.started, call.ringing (the ring group), call.answered, call.ended, in order",
          steps == ["call.started", "call.ringing", "call.answered", "call.ended"], steps)
    ended = next((e for e in mine if e["type"] == "call.ended"), {})
    check("webhooks: call.ended says answered, with the talk time of the call record",
          ended.get("data", {}).get("disposition") == "answered" and abs(ended.get("data", {}).get("billsec", -99) - (call or {}).get("billsec", 0)) <= 1,
          ended.get("data"))

    def valid(x):
        h = {k.lower(): v for k, v in x["headers"].items()}
        mac = hmac.new(secret.encode(), f'{h["x-qpbx-timestamp"]}.{x["body"]}'.encode(), hashlib.sha256).hexdigest()
        return hmac.compare_digest("v1=" + mac, h["x-qpbx-signature"])

    check("webhooks: every delivery signed", hooks and all(valid(x) for _, x in hooks), len(hooks))
    # A second call, answered by 202 (its rule: never): nothing is recorded.
    do(cmd="mode", name="p201", mode="ring")
    do(cmd="mode", name="p202", mode="answer")
    r2 = do(cmd="call", **{"from": "A", "to": "0" + DID[4:], "hold": True})
    time.sleep(2)
    do(cmd="dtmf", dialog=r2.get("dialog"), digits="1")
    time.sleep(4)
    do(cmd="audio", dialog=r2.get("dialog"), seconds=4)
    do(cmd="bye", dialog=r2.get("dialog"))
    cid2 = None
    for _ in range(30):
        st, body = api("GET", "/v1/calls?leg=all&limit=100")
        rows = (body or {}).get("data", [])
        cid2 = next((c["call_uuid"] for c in rows if c.get("leg") == "b" and c.get("destination") == "202"
                     and c.get("disposition") == "answered"), None)
        if cid2:
            break
        time.sleep(1)
    time.sleep(5)
    st, body = api("GET", "/v1/recordings")
    recs2 = [x for x in (body or {}).get("data", []) if x.get("call_id") == cid2]
    check("a second call answered by 202 (its rule: never) is not recorded", cid2 and recs2 == [], f"call {cid2}, {len(recs2)} recordings")
    print(f"\nThe call took {took:.0f} s end to end; call {cid}")
finally:
    ua.terminate()
    rx.terminate()
    subprocess.run(SSH + [f"debian@{RX}", "pkill -f qpbx-receiver.py; rm -f /tmp/qpbx-receiver.*"], capture_output=True)
    if not os.environ.get("KEEP"):  # KEEP=1 leaves the tenant for a look
        app(CLEANUP + '\nIO.puts("JSON{}")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

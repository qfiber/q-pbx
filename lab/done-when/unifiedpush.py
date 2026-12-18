#!/usr/bin/env python3
"""#28 lab check: UnifiedPush wake-ups from the server, with the HTTPS receiver on the backup VM
standing in for the phone's push server (ntfy). A throwaway tenant: 101 a softphone, 102 a
mobile app whose push address (a key pair made here) is set through the API.

1. 101 calls 102 while 102 is not registered: the receiver gets the call push, which decrypts
   with the phone's keys and names 102's login and the tenant's domain. The "phone" then
   registers, and the call rings it with X-Meow-Push carrying the push's call token.
2. Again with the phone gone for good: the call push, then a cancel (timeout).

usage: unifiedpush.py <vm-ip> <backup-vm-ip>
"""
import base64
import json
import os
import sys
import threading
import time
import urllib.error
import urllib.request

from cryptography.hazmat.primitives import hashes, hmac
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM, RX = sys.argv[1], sys.argv[2]
PORT = 18444
SLUG = f"up-{RUN}"
BASE = "https://portal.pbx.lab.test"
lab.point_lab_names_at(VM)
CTX = lab.insecure_tls()
CLEANUP = 'for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "up-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})'


def app(code):
    return lab.app(lab.ssh_to(VM), code)


def api(method, path, key, body=None):
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(BASE + path, data=data, method=method,
                               headers={"authorization": "Bearer " + key, "content-type": "application/json"})
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=10) as res:
            return res.status, json.loads(res.read() or b"null")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"null")


def b64u(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def _hmac(key, data):
    h = hmac.HMAC(key, hashes.SHA256())
    h.update(data)
    return h.finalize()


# The phone's side: its key pair and auth secret, and RFC 8291 decryption.
PHONE_KEY = ec.generate_private_key(ec.SECP256R1())
PHONE_PUB = PHONE_KEY.public_key().public_bytes(Encoding.X962, PublicFormat.UncompressedPoint)
AUTH = os.urandom(16)


def decrypt(body):
    salt, as_len = body[:16], body[20]
    as_pub, sealed = body[21:21 + as_len], body[21 + as_len:]
    sender = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), as_pub)
    ecdh = PHONE_KEY.exchange(ec.ECDH(), sender)
    ikm = _hmac(_hmac(AUTH, ecdh), b"WebPush: info\x00" + PHONE_PUB + as_pub + b"\x01")
    prk = _hmac(salt, ikm)
    cek = _hmac(prk, b"Content-Encoding: aes128gcm\x00\x01")[:16]
    nonce = _hmac(prk, b"Content-Encoding: nonce\x00\x01")[:12]
    return json.loads(AESGCM(cek).decrypt(nonce, sealed, None).rstrip(b"\x02"))


def pushes(seen, want, wait=15):
    """The messages posted to /up/102 until `want` of them came (decrypted), at most `wait` s."""
    got = []
    end = time.time() + wait
    while len(got) < want and time.time() < end:
        got += [decrypt(base64.b64decode(x["body_b64"])) for x in seen() if x["path"] == "/up/102"]
        time.sleep(0.5)
    return got


S = app(CLEANUP + f'''
alias QPBX.Core
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e1}} = Core.create_extension(s, %{{number: "101", name: "Desk"}}, a)
{{:ok, _, p1}} = Core.add_device(s, e1, %{{label: "", kind: "softphone"}}, a)
{{:ok, e2}} = Core.create_extension(s, %{{number: "102", name: "Mobile"}}, a)
{{:ok, d2, p2}} = Core.add_device(s, e2, %{{label: "mobile", kind: "mobile"}}, a)
{{:ok, _, key}} = Core.create_api_key(s, %{{name: "up", scopes: ["read", "write"]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, p1: p1, p2: p2, device: d2.id, key: key}}))
''')
seen, stop_receiver = lab.https_receiver(RX, PORT)
caller, caller_ua = lab.sipua(lab.ssh_to(VM))
phone, phone_ua = lab.sipua(lab.ssh_to(VM))

try:
    address = {"endpoint": f"https://{RX}:{PORT}/up/102", "keys": {"p256dh": b64u(PHONE_PUB), "auth": b64u(AUTH)}}
    status, body = api("PUT", f"/v1/devices/{S['device']}/push", S["key"], {"address": json.dumps(address)})
    check("the phone's push address is set through the API (not shown back)",
          status == 200 and body["data"]["push_platform"] == "unifiedpush" and b64u(AUTH) not in json.dumps(body), status)
    time.sleep(3)  # call control's cache takes the extension's wake-up
    seen()
    check("101 registers", caller(cmd="phone", name="p101", ip="127.0.0.60", user="101", domain=S["domain"], password=S["p1"])["status"] == "200")

    # 1. Woken, registers, rings.
    result = {}
    t = threading.Thread(target=lambda: result.update(caller(cmd="call", **{"from": "p101"}, to="102", wait=30)))
    t.start()
    got = pushes(seen, 1)
    m = got[0] if got else {}
    check("the call push reaches the phone's push server and decrypts with its keys",
          m.get("type") == "call" and m.get("v") == "1" and m.get("callToken", "").startswith("qpbx-"), m)
    check("…naming 102's own login, the tenant's domain and the caller",
          m.get("extension") == "102-mobile" and m.get("sipDomain") == S["domain"] and m.get("callerNumber") == "101", m)
    reg = phone(cmd="phone", name="p102", ip="127.0.0.61", user="102-mobile", domain=S["domain"], password=S["p2"])
    t.join()
    headers = [h for i in phone(cmd="seen", name="p102")["seen"] for h in i["headers"]]
    check("the woken phone registers and the call rings it, answered", reg["status"] == "200" and result.get("status") == "200",
          f"register {reg['status']}, call {result.get('status')}")
    check("…its INVITE carries the push's call token", f"X-Meow-Push: {m.get('callToken')}" in headers, headers)

    # 2. The phone is gone: the push, then a cancel when the wait runs out.
    phone(cmd="unregister", name="p102")
    phone(cmd="mode", name="p102", mode="silent")
    seen()
    r = caller(cmd="call", **{"from": "p101"}, to="102", wait=45)
    got = pushes(seen, 2, wait=5)
    kinds = [(x.get("type"), x.get("reason")) for x in got]
    check("a phone that never registers: the call push, then a cancel (timeout)",
          kinds == [("call", None), ("cancel", "timeout")] and got[0]["callToken"] == got[1]["callToken"], f"{kinds}, call {r.get('status')}")
finally:
    for ua in (caller_ua, phone_ua):
        ua.stdin.close()
        ua.terminate()
    stop_receiver()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

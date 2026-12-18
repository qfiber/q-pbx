#!/usr/bin/env python3
"""#63 lab check: emergency calls end to end (E-1 to E-6), with real calls.

Two throwaway companies in two countries: "IL" (+972: extensions 101, 102, 103; a number that
rings 102; locations HQ, the default, with the number to call back and office network
127.0.0.20, and Branch on 127.0.0.22; 102 rings on emergency calls; an event webhook for
`call.emergency` to the HTTPS receiver on the backup VM) and "US" (+1: extension 201, its number,
a default location). Carrier A takes Israel's 100 and sends the location with the call; carrier
B takes the US's 911 and keeps addresses by number.

- Two countries: 101 calling 100 reaches A, 201 calling 911 reaches B; 101 calling 911 and 201
  calling 100 are not emergency calls.
- The caller ID: each shows its company's number.
- Locations by network and the PIDF-LO: 101 (on HQ's network) sends HQ's address, method
  Wiremap, the call-back number as the caller; 103 (on Branch's) sends Branch's. B gets no
  location; the API gives the US number its address.
- The notification: 102 rings showing "Emergency 101 HQ"; `call.emergency` reaches the webhook
  with the location; the company has its critical alert.
- The call-back: carrier A calling the company's number right after rings 101, not 102.
- The app stopped: 101's emergency call still goes out through A with the company's number.
- The warnings: none for these routes; B switched off, warned; back on, gone.

usage: emergency.py <vm-ip> <backup-ip>
"""
import json
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM, RX = sys.argv[1], sys.argv[2]
SSH = lab.ssh_to(VM)
PORT = 18445
IL, US = f"ei-{RUN}", f"eu-{RUN}"
DID_IL, DID_US = "+97248009081", "+12025550123"


def app(code):
    return lab.app(SSH, code)


def ssh(cmd, timeout=None):
    return subprocess.run(SSH + [cmd], capture_output=True, text=True, timeout=timeout).stdout


CLEANUP = '''
alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "ei-") or String.starts_with?(t.slug, "eu-"),
  do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "em7-") do
  for e <- Core.list_emergency_routes(), e.trunk_id == old.id, do: Core.delete_emergency_route(p, e.id, a)
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
'''


def company(slug, exts):
    return f'''
{{:ok, t}} = Core.create_tenant(%{{name: "{slug}", slug: "{slug}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{slug}@acme.test", name: "Admin"}}, "tenant_admin", a)
s = Core.scope_for(u)
pw = for n <- ~w({exts}), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _d, pw}} = Core.add_device(s, e, %{{label: "desk", kind: "desk_phone"}}, a)
  {{n, %{{pw: pw, id: e.id}}}}
end
'''


S = app(CLEANUP + f'''
{{:ok, ta}} = Core.create_trunk(p, %{{name: "em7-A-{RUN}", auth_mode: "ip", emergency_location: "with_call", addresses: [%{{host: "127.0.0.30", port: 5090}}]}}, a)
{{:ok, tb}} = Core.create_trunk(p, %{{name: "em7-B-{RUN}", auth_mode: "ip", emergency_location: "by_number", addresses: [%{{host: "127.0.0.31", port: 5091}}]}}, a)
for r <- Core.list_emergency_routes(), {{r.country_code, r.number}} in [{{"972", "100"}}, {{"1", "911"}}], do: Core.delete_emergency_route(p, r.id, a)
{{:ok, _}} = Core.create_emergency_route(p, %{{number: "100", country_code: "972", trunk_id: ta.id}}, a)
{{:ok, _}} = Core.create_emergency_route(p, %{{number: "911", country_code: "1", trunk_id: tb.id}}, a)
''' + company(IL, "101 102 103") + f'''
{{:ok, did}} = Core.create_did(p, %{{number: "{DID_IL}", trunk_id: ta.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "extension", destination_id: pw["102"].id}}, a)
{{:ok, _}} = Core.create_location(s, %{{name: "HQ", country: "IL", city: "Haifa", street: "Herzl", house_number: "10", is_default: true, callback_number: "{DID_IL}", networks: ["127.0.0.20/32"]}}, a)
{{:ok, _}} = Core.create_location(s, %{{name: "Branch", country: "IL", city: "Eilat", street: "Hatmarim", networks: ["127.0.0.22/32"]}}, a)
{{:ok, _}} = Core.set_emergency_notify(s, %{{emergency_notify_type: "extension", emergency_notify_id: pw["102"].id}}, a)
{{:ok, _, _}} = QPBX.Integrations.create_webhook(s, %{{url: "https://{RX}:{PORT}/event", event_types: ["call.emergency"]}}, a)
il = %{{domain: t.sip_domain, tenant: t.id, pw: Map.new(pw, fn {{n, v}} -> {{n, v.pw}} end)}}
''' + company(US, "201") + f'''
{{:ok, _}} = Core.put_tenant_number_rule(p, t.id, %{{country_code: "1"}}, a)
{{:ok, _}} = Core.create_did(p, %{{number: "{DID_US}", trunk_id: tb.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.create_location(s, %{{name: "Office", country: "US", city: "Washington", is_default: true}}, a)
IO.puts("JSON" <> Jason.encode!(%{{il: il, us: %{{domain: t.sip_domain, tenant: t.id, pw: pw["201"].pw}}, a: ta.id, b: tb.id}}))
''')


def pidf(inv):
    """The PIDF-LO an INVITE carries, by its Geolocation header's Content-ID ('' for none)."""
    m = re.match(r"<cid:([^>]+)>", inv.get("geolocation") or "")
    if not m:
        return ""
    for part in re.split(r"\r?\n--[^\r\n]+", "\r\n" + inv.get("body", "")):
        head, _, content = part.strip("\r\n").partition("\r\n\r\n")
        if re.search(rf"^Content-ID:\s*<{re.escape(m[1])}>", head, re.M | re.I):
            return content
    return ""


def warnings():
    return app(f'''
ours = ["{S["a"]}", "{S["b"]}"]
w = for x <- QPBX.Web.EmergencyWarnings.list(), r = elem(x, 1), is_map(r) and r.trunk_id in ours, do: elem(x, 0)
IO.puts("JSON" <> Jason.encode!(w))''')


seen_hooks, stop_receiver = lab.https_receiver(RX, PORT)
time.sleep(8)  # Kamailio takes the new domains, logins and trunks (one reload per 5 s at most)
do, ua = lab.sipua(SSH)
try:
    for i, (n, co) in enumerate([("101", "il"), ("102", "il"), ("103", "il"), ("201", "us")]):
        pw = S[co]["pw"][n] if co == "il" else S[co]["pw"]
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{20 + i}", user=f"{n}-desk", domain=S[co]["domain"], password=pw)
        check(f"phone {n} ({co.upper()}) registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="A", ip="127.0.0.30", port=5090, mode="answer")
    do(cmd="carrier", name="B", ip="127.0.0.31", port=5091, mode="answer")
    do(cmd="mode", name="p102", mode="ring")
    time.sleep(2)  # the registrations' office networks reach the app
    seen_hooks()

    # Two countries, the caller ID, the location by network.
    r = do(cmd="call", **{"from": "p101", "to": "100", "wait": 10})
    a = (do(cmd="seen", name="A")["seen"] or [{}])[-1]
    check("IL: 101 calls 100, carrier A answers", r["status"] == "200" and a.get("ruri", "").startswith("sip:100@"), [r["status"], a.get("ruri")])
    check("…showing the company's number", f"<sip:{DID_IL}@" in (a.get("from") or ""), a.get("from"))
    doc = pidf(a)
    check("…with HQ's address as a PIDF-LO: found by the office network (Wiremap), the call-back number as the caller",
          "<ca:A3>Haifa</ca:A3><ca:RD>Herzl</ca:RD>" in doc and "<gp:method>Wiremap</gp:method>" in doc and f'entity="tel:{DID_IL}"' in doc, doc[:400] or a.get("geolocation"))
    rung = do(cmd="seen", name="p102")["seen"]
    check("…102 rings, showing who calls and from where", rung and '"Emergency 101 HQ"' in rung[0]["from"], rung[0]["from"] if rung else "not rung")
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])

    hooks = []
    end = time.time() + 30
    while time.time() < end and not any(h["path"] == "/event" for h in hooks):
        hooks += seen_hooks()
        time.sleep(1)
    ev = [json.loads(h["body"]) for h in hooks if h["path"] == "/event"]
    loc = ev[0]["data"]["location"] if ev else {}
    check("call.emergency reaches the company's webhook: HQ, by network, the call-back number",
          ev and loc.get("name") == "HQ" and loc.get("source") == "network" and ev[0]["data"]["callback_number"] == DID_IL, ev or "none")
    al = app(f'''
s = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["il"]["tenant"]}"}}
IO.puts("JSON" <> Jason.encode!(for x <- QPBX.Notify.list_alerts(s, %{{}}, 20), x.kind == "emergency_call", do: x.severity))''')
    # A notice (something that happened), so recorded resolved: it is in the list, not open.
    check("the company's emergency alert, critical", al == ["critical"], al)

    # The call-back: right after, the emergency service calling the company's number gets 101.
    do(cmd="seen", name="p101")
    r = do(cmd="call", **{"from": "A", "to": "0" + DID_IL[4:], "wait": 10})
    back = do(cmd="seen", name="p101")["seen"]
    check("a call back to the company's number rings 101, which called", r["status"] == "200" and len(back) == 1, [r["status"], len(back)])
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])

    r = do(cmd="call", **{"from": "p103", "to": "100", "wait": 10})
    doc = pidf((do(cmd="seen", name="A")["seen"] or [{}])[-1])
    check("IL: 103, on Branch's network, sends Branch's address", r["status"] == "200" and "<ca:A3>Eilat</ca:A3>" in doc and "<ca:NAM>Branch</ca:NAM>" in doc, doc[:300] or r["status"])
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])

    r = do(cmd="call", **{"from": "p201", "to": "911", "wait": 10})
    b = (do(cmd="seen", name="B")["seen"] or [{}])[-1]
    check("US: 201 calls 911, carrier B answers, showing the company's number",
          r["status"] == "200" and b.get("ruri", "").startswith("sip:911@") and f"<sip:{DID_US}@" in (b.get("from") or ""), [r["status"], b.get("ruri"), b.get("from")])
    check("…no location in the call (B keeps addresses by number)", not b.get("geolocation") and b.get("content_type") == "application/sdp", [b.get("geolocation"), b.get("content_type")])
    nl = app(f'''
s = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["us"]["tenant"]}"}}
IO.puts("JSON" <> Jason.encode!(for r <- QPBX.Core.number_locations(s), do: [r.number, r.source, r.location && r.location.city]))''')
    check("…and the US number's address is there for the carrier", nl == [[DID_US, "default", "Washington"]], nl)

    r1 = do(cmd="call", **{"from": "p101", "to": "911", "wait": 8})
    r2 = do(cmd="call", **{"from": "p201", "to": "100", "wait": 8})
    stray = do(cmd="seen", name="A")["seen"] + do(cmd="seen", name="B")["seen"]
    check("another country's emergency number is not one (101 to 911, 201 to 100): no carrier rung",
          stray == [] and r1["status"] != "200" and r2["status"] != "200", [r1["status"], r2["status"], len(stray)])

    # The app stopped.
    ssh("sudo systemctl stop qpbx")
    r = do(cmd="call", **{"from": "p101", "to": "100", "wait": 15})
    a = (do(cmd="seen", name="A")["seen"] or [{}])[-1]
    check("with the app stopped, 101's emergency call still goes out through A with the company's number",
          r["status"] == "200" and a.get("ruri", "").startswith("sip:100@") and f"<sip:{DID_IL}@" in (a.get("from") or ""), [r["status"], a.get("from")])
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])
    ssh("sudo systemctl start qpbx; timeout 120 sh -c 'until curl -fs http://127.0.0.1:4000/health >/dev/null; do sleep 2; done'", timeout=150)

    # The warnings.
    w0 = warnings()
    app(f'''
alias QPBX.Core
p = %Core.Scope{{kind: :platform}}
{{:ok, _}} = Core.update_trunk(p, Core.get_trunk!(p, "{S["b"]}"), %{{enabled: false}}, {{:system, "lab"}})
IO.puts("JSON{{}}")''')
    w1 = warnings()
    app(f'''
alias QPBX.Core
p = %Core.Scope{{kind: :platform}}
{{:ok, _}} = Core.update_trunk(p, Core.get_trunk!(p, "{S["b"]}"), %{{enabled: true}}, {{:system, "lab"}})
IO.puts("JSON{{}}")''')
    w2 = warnings()
    check("warnings: none for these routes; B switched off warned; back on, gone", w0 == [] and w1 == ["trunk_off"] and w2 == [], [w0, w1, w2])
finally:
    ua.stdin.close()
    stop_receiver()
    app(CLEANUP + '\nIO.puts("JSON{}")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if passed == len(results) else 1)

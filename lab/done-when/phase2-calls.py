#!/usr/bin/env python3
"""Phase 2 (2-5) checks: real calls through Kamailio, FreeSWITCH and Elixir call control.

Phones (101, 102, 103 on 127.0.0.20-22) and two carriers (A on 127.0.0.30:5090, B on
127.0.0.31:5091) run on the lab server (lab/tools/sipua_daemon.py, driven over ssh); this
script sets up a tenant through the app, changes extension features between calls, and checks
what every endpoint received.

usage: phase2-calls.py <vm-ip>
"""
import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
DID = "+9722" + str(int(time.time()))[-7:]


def ssh(cmd, stdin=None):
    return lab.run(SSH, cmd, stdin).stdout


def app(code):
    return lab.app(SSH, code)


do, ua = lab.sipua(SSH)


def seen(name):
    return do(cmd="seen", name=name)["seen"]


def ext(number, **changes):
    """Changes extension features through the app (Core), as the portal would."""
    attrs = ", ".join(f"{k}: {'nil' if v is None else json.dumps(v)}" for k, v in changes.items())
    app(f'''
alias QPBX.Core
t = Enum.find(Core.list_tenants(), &(&1.slug == "calls-{RUN}"))
u = hd(Core.list_users(%Core.Scope{{kind: :platform}}, t))
s = Core.scope_for(u)
e = Enum.find(Core.list_extensions(s), &(&1.number == "{number}"))
{{:ok, _}} = Core.update_extension(s, e, %{{{attrs}}}, {{:system, "lab"}})
IO.puts("JSON{{}}")
''')
    time.sleep(0.5)


# Setup: tenant, extensions 101-103 with a desk phone each, carriers A and B (IP trunks on
# the platform), a route for +972 through A then B, a number to 102, emergency 100 through A.
setup = app(f'''
alias QPBX.Core
a = {{:system, "lab"}}
p = %Core.Scope{{kind: :platform}}
{{:ok, plan}} = Core.create_plan(%{{name: "calls-{RUN}", max_extensions: 10}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "Calls {RUN}", slug: "calls-{RUN}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "calls-{RUN}@x.test", name: "C"}}, "tenant_admin", a)
s = Core.scope_for(u)
pw = for n <- ~w(101 102 103), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n, no_answer_seconds: 5}}, a)
  {{:ok, _d, pw}} = Core.add_device(s, e, %{{label: "desk", kind: "desk_phone"}}, a)
  {{n, pw}}
end
for old <- Core.list_trunks(p), String.starts_with?(old.name, "calls-") do
  for e <- Core.list_emergency_routes(), e.trunk_id == old.id, do: Core.delete_emergency_route(p, e.id, a)
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  for ten <- Core.list_tenants(), us <- Core.list_users(p, ten), QPBX.Core.User.role(us) == "tenant_admin", sc = Core.scope_for(us), r <- Core.list_routes(sc), old.id in r.trunk_ids, do: Core.delete_route(sc, r, a)
  Core.delete_trunk(p, old, a)
end
{{:ok, ta}} = Core.create_trunk(p, %{{name: "calls-A-{RUN}", auth_mode: "ip", addresses: [%{{host: "127.0.0.30", port: 5090}}]}}, a)
{{:ok, tb}} = Core.create_trunk(p, %{{name: "calls-B-{RUN}", auth_mode: "ip", addresses: [%{{host: "127.0.0.31", port: 5091}}]}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "IL", prefixes: ["+972"], destination_class: "local", trunk_ids: [ta.id, tb.id]}}, a)
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: ta.id, tenant_id: t.id}}, a)
e102 = Enum.find(Core.list_extensions(s), &(&1.number == "102"))
{{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "extension", destination_id: e102.id}}, a)
for e <- Core.list_emergency_routes(), e.number == "100", do: Core.delete_emergency_route(p, e.id, a)
{{:ok, _}} = Core.create_emergency_route(p, %{{number: "100", trunk_id: ta.id}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw}}))
''')
DOMAIN = setup["domain"]
time.sleep(8)  # Kamailio reloads credentials, domains and trunks (at most one reload per 5 s)

try:
    for i, n in enumerate(["101", "102", "103"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{20 + i}", user=f"{n}-desk", domain=DOMAIN, password=setup["pw"][n])
        check(f"phone {n} registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="A", ip="127.0.0.30", port=5090, mode="busy")
    do(cmd="carrier", name="B", ip="127.0.0.31", port=5091, mode="busy")

    # Extension to extension.
    r = do(cmd="call", **{"from": "p101", "to": "102"})
    got = seen("p102")
    check("101 calls 102: answered", r["status"] == "200", r["status"])
    check("…102 sees the caller as extension 101", got and "<sip:101@" in got[0]["from"], got[0]["from"] if got else "nothing")

    # A caller with Opus only, a phone without it (#113).
    do(cmd="mode", name="p102", mode="g711")
    r = do(cmd="call", **{"from": "p101", "to": "102"}, codecs=["opus"], hold=True)
    offer = (seen("p102") or [{"body": ""}])[-1]["body"]
    codecs = app(f'''
{{:ok, text}} = QPBX.Telephony.ESL.Connection.api("127.0.0.1", "show channels")
IO.puts("JSON" <> Jason.encode!(for l <- String.split(text, "\\n"), l =~ "{DOMAIN}", c <- ~w(opus PCMU PCMA G722), l =~ "," <> c <> ",", uniq: true, do: c))
''') if r["status"] == "200" else []
    do(cmd="bye", dialog=r.get("dialog"))
    check("an app with Opus only calls a phone without it: answered", r["status"] == "200", r["status"])
    check("…it is offered Opus first, then the others", re.search(r"^m=audio \d+ \S+ (\d+) .*\b[08]\b", offer, re.M) and "opus" in offer.split("a=rtpmap:")[1],
          " | ".join(ln for ln in offer.splitlines() if ln.startswith("m=")))
    check("…and the audio is converted between the two", "opus" in codecs and len(codecs) == 2, str(codecs))
    r = do(cmd="call", **{"from": "p101", "to": "102"}, codecs=["pcma"], hold=True)
    offer = (seen("p102") or [{"body": ""}])[-1]["body"]
    do(cmd="bye", dialog=r.get("dialog"))
    check("a caller with PCMA: the phone is offered that first", r["status"] == "200" and re.search(r"^m=audio \d+ \S+ 8 ", offer, re.M),
          " | ".join(ln for ln in offer.splitlines() if ln.startswith("m=")))
    do(cmd="mode", name="p102", mode="answer")

    # Registrations survive a Kamailio restart (kamailio.location): 102 is reached without
    # registering again.
    ssh("sudo systemctl restart kamailio")
    time.sleep(8)
    r = do(cmd="call", **{"from": "p101", "to": "102"})
    seen("p102")
    check("after a Kamailio restart 102 is still reached without registering again", r["status"] == "200", r["status"])

    do(cmd="mode", name="p102", mode="busy")
    r = do(cmd="call", **{"from": "p101", "to": "102"})
    check("102 busy: the caller hears busy (486)", r["status"] == "486", r["status"])

    # Do not disturb.
    do(cmd="mode", name="p102", mode="answer")
    seen("p102")
    ext("102", dnd=True)
    r = do(cmd="call", **{"from": "p101", "to": "102"})
    check("do not disturb: busy, and 102's phone does not ring", r["status"] == "486" and seen("p102") == [], r["status"])
    ext("102", dnd=False)

    # Forward always.
    ext("102", forward_always="103")
    seen("p103")
    r = do(cmd="call", **{"from": "p101", "to": "102"})
    check("forward always 102 -> 103: answered by 103", r["status"] == "200" and len(seen("p103")) == 1, r["status"])
    ext("102", forward_always=None)

    # No answer -> forward on no answer.
    do(cmd="mode", name="p102", mode="ring")
    ext("102", forward_no_answer="103")
    seen("p103")
    started = time.time()
    r = do(cmd="call", **{"from": "p101", "to": "102", "wait": 30})
    took = time.time() - started
    check("102 does not answer for 5 s: forwarded to 103, answered", r["status"] == "200" and len(seen("p103")) == 1 and took >= 4.5, f"{r['status']} after {took:.1f}s")
    ext("102", forward_no_answer=None)

    # Follow-me.
    ext("102", follow_me_enabled=True, follow_me_numbers=["103"])
    seen("p103")
    r = do(cmd="call", **{"from": "p101", "to": "102", "wait": 30})
    check("follow-me: after 102's devices, 103 rings and answers", r["status"] == "200" and len(seen("p103")) == 1, r["status"])
    ext("102", follow_me_enabled=False, follow_me_numbers=[])
    do(cmd="mode", name="p102", mode="answer")

    # Call waiting off: 102 on a call is busy.
    ext("102", call_waiting=False)
    held = do(cmd="call", **{"from": "p103", "to": "102", "hold": True})
    time.sleep(1)
    r = do(cmd="call", **{"from": "p101", "to": "102"})
    check("call waiting off: 102 already on a call is busy", held["status"] == "200" and r["status"] == "486", f"{held['status']} / {r['status']}")
    if held.get("dialog"):
        do(cmd="bye", dialog=held["dialog"])
    ext("102", call_waiting=True)

    # Busy lamps, presence and the voicemail light (Kamailio's presence server, fed by the app).
    r1 = do(cmd="subscribe", **{"from": "p103", "target": "102", "event": "dialog"})
    r2 = do(cmd="subscribe", **{"from": "p103", "target": "102", "event": "presence"})
    r3 = do(cmd="subscribe", **{"from": "p103", "target": "103", "event": "message-summary"})
    check("103 subscribes to 102's lamp, 102's presence and its own voicemail light", [r1["status"], r2["status"], r3["status"]] == ["202"] * 3 or all(x["status"].startswith("2") for x in (r1, r2, r3)), f"{r1['status']} {r2['status']} {r3['status']}")
    time.sleep(1.5)
    first = do(cmd="notifies", name="p103")["notifies"]
    def ev(lst, e):
        return [n for n in lst if n["event"] == e]
    check("…102's lamp starts idle", any(n["state"] in ("idle", "terminated") for n in ev(first, "dialog")), str(ev(first, "dialog")))
    check("…presence is served", len(ev(first, "presence")) >= 1, str(ev(first, "presence")))
    check("…the voicemail light says no messages", any(n["state"] == "no" for n in ev(first, "message-summary")), str(ev(first, "message-summary")))
    held = do(cmd="call", **{"from": "p101", "to": "102", "hold": True})
    time.sleep(1.5)
    during = ev(do(cmd="notifies", name="p103")["notifies"], "dialog")
    if held.get("dialog"):
        do(cmd="bye", dialog=held["dialog"])
    time.sleep(1.5)
    after = ev(do(cmd="notifies", name="p103")["notifies"], "dialog")
    states = [n["state"] for n in during]
    check("BLF: 102 shows ringing while called, as the one being called, naming 101",
          any(n["state"] == "early" and n["direction"] == "recipient" and "101" in (n["peer"] or "") for n in during), str(during))
    check("BLF: 102 shows on a call after the answer", "confirmed" in states, str(states))
    check("BLF: 102 is idle again after the hangup", after and after[-1]["state"] in ("terminated", "idle"), str(after))

    # Echo test and SRTP: *43 answers; a phone offering SRTP (a=crypto on RTP/AVP, as Meow and
    # many phones do) gets audio with SRTP back, not a refused stream (m=audio 0).
    r = do(cmd="call", **{"from": "p101", "to": "*43", "codecs": ["opus", "pcmu"], "crypto": False})
    check("*43 echo answers, Opus negotiated", r["status"] == "200" and "opus" in (r.get("answer") or ""), (r.get("answer") or r["status"]).replace("\r\n", " ; "))
    r = do(cmd="call", **{"from": "p101", "to": "*43", "codecs": ["pcmu"], "crypto": True})
    ans = r.get("answer") or ""
    check("an SRTP offer gets audio with SRTP back", r["status"] == "200" and "a=crypto" in ans and "m=audio 0 " not in ans, ans.replace("\r\n", " ; "))

    # Outbound: the national number reaches carrier A in E.164, with the tenant's number.
    seen("A"), seen("B")
    r = do(cmd="call", **{"from": "p101", "to": "02-765-4321"})
    a = seen("A")
    check("outbound: carrier A gets +97227654321", a and "+97227654321@" in a[0]["ruri"], a[0]["ruri"] if a else "nothing")
    check("…with the tenant's number as caller ID and name, and no Q-PBX headers",
          a and f'"{DID}" <sip:{DID}@' in a[0]["from"] and not any(h.startswith("X-QPBX") for h in a[0]["headers"]), a[0]["from"] if a else "")
    check("…busy at the carrier is final: no failover to B, caller hears busy", r["status"] == "486" and seen("B") == [], r["status"])

    # Carrier failover: A out of service -> B.
    do(cmd="mode", name="A", mode="503")
    do(cmd="mode", name="B", mode="answer")
    r = do(cmd="call", **{"from": "p101", "to": "0501234567"})
    b = seen("B")
    check("carrier A fails (503): the call goes out through B and is answered", r["status"] == "200" and b and "+972501234567@" in b[0]["ruri"], r["status"])

    # Emergency.
    do(cmd="mode", name="A", mode="answer")
    seen("A")
    r = do(cmd="call", **{"from": "p101", "to": "100"})
    a = seen("A")
    check("emergency 100 goes out through its trunk", r["status"] == "200" and a and "100@" in a[0]["ruri"], a[0]["ruri"] if a else r["status"])
    check("…showing the company's number (#57)", a and f"<sip:{DID}@" in a[0]["from"], a[0]["from"] if a else "")

    # Inbound from a carrier, number in national form. Right after the emergency call it is the
    # emergency service calling back: 101, which made it, rings first (#57); once that is over,
    # the number's own destination, 102.
    seen("p101"), seen("p102")
    national = "0" + DID[4:]
    r = do(cmd="call", **{"from": "A", "to": national})
    check("a call back after the emergency call rings 101, the extension that made it (#57)",
          r["status"] == "200" and len(seen("p101")) == 1 and seen("p102") == [], r["status"])
    app('''
QPBX.Repo.delete_all(QPBX.Telephony.EmergencyCallbacks)
IO.puts("JSON{}")
''')
    r = do(cmd="call", **{"from": "A", "to": national})
    got = seen("p102")
    check("inbound: carrier A calls the number (national form): 102 answers", r["status"] == "200" and len(got) == 1, r["status"])
    r = do(cmd="call", **{"from": "A", "to": "+97299999999"})
    check("inbound to an unknown number: refused (404)", r["status"] == "404", r["status"])

    # Elixir down: the static fallback answers 503 so a carrier fails over to its backup.
    ssh("sudo systemctl stop qpbx")
    r = do(cmd="call", **{"from": "A", "to": national, "wait": 15})
    # FreeSWITCH answers 503; Kamailio, as a proxy, passes it on as 500 (RFC 3261 16.7).
    check("with the app stopped, a carrier call gets a 5xx (static fallback: the carrier fails over)", r["status"].startswith("5"), r["status"])
    seen("A")
    r = do(cmd="call", **{"from": "p101", "to": "100", "wait": 15})
    a = seen("A")
    check("with the app stopped, emergency 100 still goes out through its trunk, with the company's number (#57)",
          r["status"] == "200" and a and "100@" in a[0]["ruri"] and f"<sip:{DID}@" in a[0]["from"],
          f"{r['status']} {a[0]['ruri'] + ' ' + a[0]['from'] if a else 'nothing at A'}")
    ssh("sudo systemctl start qpbx")
    ok = False
    for _ in range(40):
        time.sleep(2)
        if ssh("sudo curl -s http://127.0.0.1:4000/health").startswith('{"status"'):
            r = do(cmd="call", **{"from": "A", "to": national})
            if r["status"] == "200":
                ok = True
                break
    check("…and calls work again once it is back", ok)
finally:
    ua.stdin.close()
    ua.terminate()
    app('''
alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for old <- Core.list_trunks(p), String.starts_with?(old.name, "calls-") do
  for e <- Core.list_emergency_routes(), e.trunk_id == old.id, do: Core.delete_emergency_route(p, e.id, a)
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  for ten <- Core.list_tenants(), us <- Core.list_users(p, ten), QPBX.Core.User.role(us) == "tenant_admin", sc = Core.scope_for(us), r <- Core.list_routes(sc), old.id in r.trunk_ids, do: Core.delete_route(sc, r, a)
  Core.delete_trunk(p, old, a)
end
IO.puts("JSON{}")
''')

failed = results.count(False)
print(f"\n{len(results) - failed} passed, {failed} failed.")
sys.exit(1 if failed else 0)

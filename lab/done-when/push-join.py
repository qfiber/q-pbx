#!/usr/bin/env python3
"""#124 lab check: a mobile app woken while the desk phone of the same extension already rings, with
real calls. A throwaway tenant, every call recorded: 101 calls 102, a desk phone and an app whose
push address is the HTTPS receiver on the backup VM. The app is "closed" (not registered) before
each call and registers once its push arrives.

The app rings too and answers (audio both ways, the record, the recording, either side hanging up);
the desk phone answers; nobody does; the app is open and renews while it rings; both answer at the
same moment (5 times); the app's call is transferred; an app whose old connection is dead; the desk phone declining; a
transfer while both ring. No channel is left at the end.
About a minute and a half.

usage: push-join.py <vm-ip> <backup-vm-ip>
"""
import base64
import json
import os
import sys
import threading
import time

from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM, RX = sys.argv[1], sys.argv[2]
PORT = 18445
SLUG = f"pj-{RUN}"
CLEANUP = 'for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "pj-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})'


def app(code):
    return lab.app(lab.ssh_to(VM), code)


def b64u(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


KEY = b64u(ec.generate_private_key(ec.SECP256R1()).public_key().public_bytes(Encoding.X962, PublicFormat.UncompressedPoint))
ADDRESS = json.dumps({"endpoint": f"https://{RX}:{PORT}/up/102", "keys": {"p256dh": KEY, "auth": b64u(os.urandom(16))}})

S = app(CLEANUP + f'''
alias QPBX.Core
a = {{:system, "lab"}}
plan = Enum.find(Core.list_plans(), &(&1.features["recording"])) || hd(Core.list_plans())
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e1}} = Core.create_extension(s, %{{number: "101", name: "Front Desk"}}, a)
{{:ok, _, p1}} = Core.add_device(s, e1, %{{label: "", kind: "softphone"}}, a)
{{:ok, e2}} = Core.create_extension(s, %{{number: "102", name: "Both", no_answer_seconds: 10}}, a)
{{:ok, _, desk}} = Core.add_device(s, e2, %{{label: "desk", kind: "desk_phone", model: "T46U", mac: "001565{RUN[-6:]}"}}, a)
{{:ok, d, mob}} = Core.add_device(s, e2, %{{label: "app", kind: "mobile"}}, a)
{{:ok, e3}} = Core.create_extension(s, %{{number: "103", name: "Other"}}, a)
{{:ok, _, p3}} = Core.add_device(s, e3, %{{label: "", kind: "softphone"}}, a)
{{:ok, _}} = Core.put_device_push(s, d.id, {json.dumps(ADDRESS)}, a)
rec = Core.set_recording_policy(s, "tenant", nil, "always", a)
IO.puts("JSON" <> Jason.encode!(%{{id: t.id, domain: t.sip_domain, p1: p1, desk: desk, app: mob, p3: p3, rec: inspect(rec) |> String.slice(0, 60)}}))
''')
SCOPE = f'%QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["id"]}"}}'
seen, stop_receiver = lab.https_receiver(RX, PORT)
uas = [lab.sipua(lab.ssh_to(VM)) for _ in range(3)]
(caller, _), (desk, _), (phone, _) = uas


def pushes():
    return sum(x["path"] == "/up/102" for x in seen())


class Call:
    """101 calls 102, both its phones ringing; the app registers once woken (unless `open_`)."""

    def __init__(self, app_mode, desk_mode="ring", open_=False):
        phone(cmd="mode", name="app", mode=app_mode)
        phone(cmd="register" if open_ else "unregister", name="app")
        desk(cmd="mode", name="desk", mode=desk_mode)
        phone(cmd="seen", name="app"), desk(cmd="seen", name="desk"), seen()
        self.result = {}
        self.thread = threading.Thread(target=lambda: self.result.update(caller(cmd="call", **{"from": "p101"}, to="102", hold=True, wait=40)))
        self.thread.start()
        end = time.time() + 8
        while not pushes() and time.time() < end:
            time.sleep(0.1)

    def done(self):
        self.thread.join()
        return self.result


def live():
    """The company's calls in progress, and FreeSWITCH's channels."""
    return app(f'''
n = length(QPBX.Telephony.list_live_calls({SCOPE}))
{{:ok, c}} = QPBX.Telephony.ESL.Connection.api(hd(QPBX.Telephony.Media.hosts()), "show channels as json")
IO.puts("JSON" <> Jason.encode!([n, length(Jason.decode!(c)["rows"] || [])]))''')


def quiet():
    end = time.time() + 8
    while (now := live()) != [0, 0] and time.time() < end:
        time.sleep(0.5)
    return now


def records():
    """The newest call: its path's ring steps, its legs, and its recordings."""
    return app(f'''
import Ecto.Query
tid = "{S['id']}"
a = QPBX.Repo.one(from c in QPBX.Telephony.Cdr, where: c.tenant_id == ^tid and c.leg == "a", order_by: [desc: c.started_at], limit: 1)
legs = a && QPBX.Repo.all(from c in QPBX.Telephony.Cdr, where: c.call_uuid == ^a.call_uuid, select: {{c.leg, c.destination, c.disposition, c.hangup_cause, c.tenant_id}})
path = a && QPBX.Repo.one(from p in QPBX.Telephony.CallPath, where: p.call_uuid == ^a.call_uuid)
recs = a && QPBX.Repo.aggregate(from(r in QPBX.Telephony.Recording, where: r.call_id == ^a.call_uuid), :count)
IO.puts("JSON" <> Jason.encode!(%{{to: a && a.disposition, sec: a && a.billsec, recs: recs, ours: legs && Enum.all?(legs, &(elem(&1, 4) == tid)),
  legs: legs && Enum.map(legs, &(Tuple.to_list(&1) |> Enum.take(4))), path: path && path.steps}}))''')


def audio(answerer, ua):
    """A tone each way between the caller and whoever answered."""
    for who, name in ((caller, "p101"), (ua, answerer)):
        who(cmd="heard", name=name)
    caller(cmd="audio", dialog=call.result["dialog"], seconds=1)
    ua(cmd="audio", dialog=answerer, seconds=1)
    time.sleep(0.3)
    return ua(cmd="heard", name=answerer)["heard"], caller(cmd="heard", name="p101")["heard"]


try:
    time.sleep(3)  # call control's cache takes the extension
    print("recording:", S["rec"])
    regs = [caller(cmd="phone", name="p101", ip="127.0.0.60", user="101", domain=S["domain"], password=S["p1"]),
            caller(cmd="phone", name="p103", ip="127.0.0.63", user="103", domain=S["domain"], password=S["p3"]),
            desk(cmd="phone", name="desk", ip="127.0.0.61", user="102-desk", domain=S["domain"], password=S["desk"], mode="ring"),
            phone(cmd="phone", name="app", ip="127.0.0.62", user="102-app", domain=S["domain"], password=S["app"])]
    check("the phones register", all(r["status"] == "200" for r in regs), regs)

    call = Call("ring")
    time.sleep(1)
    before = phone(cmd="ringing", name="app")["ringing"], desk(cmd="ringing", name="desk")["ringing"]
    phone(cmd="register", name="app")
    time.sleep(1)
    both = phone(cmd="ringing", name="app")["ringing"], desk(cmd="ringing", name="desk")["ringing"]
    invite = (phone(cmd="seen", name="app")["seen"] or [{}])[0]
    check("the desk phone rings at once, the app too once it has registered", before == (0, 1) and both == (1, 1), f"{before}, then {both}")
    check("…with the push's call token and the caller's name", any(h.startswith("X-Meow-Push: qpbx-") for h in invite.get("headers", []))
          and "Front Desk" in invite.get("from", ""), invite.get("from"))
    phone(cmd="answer", name="app")
    r = call.done()
    time.sleep(0.5)
    check("the app answers: the caller is connected, the desk phone stops", r.get("status") == "200" and desk(cmd="ringing", name="desk")["ringing"] == 0, r.get("status"))
    heard = audio("app", phone)
    check("…and both hear each other", min(heard) > 30, heard)
    phone(cmd="bye", dialog="app")
    check("…the app hangs up: the call is over", quiet() == [0, 0])
    time.sleep(6)  # the record's import
    rec = records()
    rings = [x for x in rec["path"] or [] if x["type"] == "ring"]
    # The app's first leg found it closed.
    legs = sorted(f"{leg} {to} {how}" for leg, to, how, _ in rec["legs"] or [])
    check("…its record: one call, answered by 102, both phones' legs in it, recorded",
          rec["to"] == "answered" and rec["ours"] and legs == ["a 102 answered", "b 102 answered", "b 102 no_answer", "b 102 no_answer"] and len(rings) == 1 and rings[0]["result"] == "answered"
          and rings[0]["by"] == "102" and rec["recs"] == 1, rec)

    call = Call("ring")
    phone(cmd="register", name="app")
    time.sleep(1)
    both = phone(cmd="ringing", name="app")["ringing"], desk(cmd="ringing", name="desk")["ringing"]
    desk(cmd="answer", name="desk")
    r = call.done()
    time.sleep(0.7)
    heard = audio("desk", desk)
    check("the desk phone answers: the app stops ringing, the two talk", both == (1, 1) and r.get("status") == "200"
          and phone(cmd="ringing", name="app")["ringing"] == 0 and min(heard) > 30, f"{both} {r.get('status')} {heard}")
    caller(cmd="bye", dialog=r["dialog"])
    check("…the caller hangs up: nothing is left", quiet() == [0, 0])

    call = Call("ring")
    desk(cmd="answer", name="desk")
    call.done()
    time.sleep(1.5)
    n = pushes()
    check("the desk phone answers before the app came: the app is told (a cancel)", n == 1, n)
    caller(cmd="bye", dialog=call.result["dialog"])

    call = Call("ring")
    phone(cmd="register", name="app")
    r = call.done()
    time.sleep(0.7)
    left = phone(cmd="ringing", name="app")["ringing"], desk(cmd="ringing", name="desk")["ringing"]
    check("nobody answers: both stop ringing when the time is up", left == (0, 0), f"{left}, caller {r.get('status')}")
    if r.get("dialog"):
        caller(cmd="bye", dialog=r["dialog"])
    quiet()

    call = Call("ring", open_=True)
    time.sleep(0.5)
    phone(cmd="register", name="app")
    time.sleep(1)
    n = len(phone(cmd="seen", name="app")["seen"])
    check("an open app that renews while it rings is not rung twice", n == 1, n)
    phone(cmd="answer", name="app")
    r = call.done()
    phone(cmd="bye", dialog="app")
    check("…and answers as before", r.get("status") == "200" and quiet() == [0, 0], r.get("status"))

    # The app lost its network without a word: still registered, its old connection dead.
    phone(cmd="register", name="app")
    phone(cmd="mode", name="app", mode="silent")
    desk(cmd="mode", name="desk", mode="ring"), seen()
    call = Call.__new__(Call)
    call.result = {}
    call.thread = threading.Thread(target=lambda: call.result.update(caller(cmd="call", **{"from": "p101"}, to="102", hold=True, wait=40)))
    call.thread.start()
    time.sleep(2)
    r2 = phone(cmd="phone", name="app2", ip="127.0.0.64", user="102-app", domain=S["domain"], password=S["app"], mode="ring")
    time.sleep(1)
    both = phone(cmd="ringing", name="app2")["ringing"], desk(cmd="ringing", name="desk")["ringing"]
    check("an app whose old connection is dead rings on its new one, the desk phone rings on", both == (1, 1), f"{r2} {both}")
    desk(cmd="decline", name="desk")
    time.sleep(1)
    on = phone(cmd="ringing", name="app2")["ringing"]
    phone(cmd="answer", name="app2")
    r = call.done()
    time.sleep(0.5)
    heard = audio("app2", phone)
    check("the desk phone declines: the app rings on and answers", on == 1 and r.get("status") == "200" and min(heard) > 30, f"{on} {r.get('status')} {heard}")
    caller(cmd="bye", dialog=r["dialog"])
    quiet()
    phone(cmd="mode", name="app2", mode="silent")
    phone(cmd="mode", name="app", mode="ring")

    ok = []
    for _ in range(5):
        call = Call("ring")
        phone(cmd="register", name="app")
        time.sleep(0.8)
        t = [threading.Thread(target=lambda u=u, n=n: u(cmd="answer", name=n)) for u, n in ((phone, "app"), (desk, "desk"))]
        [x.start() for x in t], [x.join() for x in t]
        r = call.done()
        time.sleep(1)
        now = live()
        for who, name in ((caller, "p101"), (phone, "app"), (desk, "desk")):
            who(cmd="heard", name=name)
        caller(cmd="audio", dialog=r["dialog"], seconds=0.6)
        time.sleep(0.2)
        got = [phone(cmd="heard", name="app")["heard"] > 15, desk(cmd="heard", name="desk")["heard"] > 15]
        caller(cmd="bye", dialog=r["dialog"])
        ok.append((now, got, quiet()))
    check("both answer at the same moment, 5 times: one talks to the caller, the other is hung up",
          all(n == [1, 2] and sorted(g) == [False, True] and q == [0, 0] for n, g, q in ok), ok)

    call = Call("ring")
    phone(cmd="register", name="app")
    time.sleep(0.8)
    phone(cmd="answer", name="app")
    call.done()
    time.sleep(0.5)
    caller(cmd="mode", name="p103", mode="answer")
    moved = app(f'''
[c] = QPBX.Telephony.list_live_calls({SCOPE})
IO.puts("JSON" <> Jason.encode!(inspect(QPBX.Telephony.transfer_call({SCOPE}, c.call_id, "103", {{:system, "lab"}}))))''')
    time.sleep(1.5)
    now = live()
    check("the app's call is transferred to 103, which answers", len(caller(cmd="seen", name="p103")["seen"]) == 1 and now == [1, 2], f"{moved} {now}")
    caller(cmd="bye", dialog=call.result["dialog"])
    quiet()

    caller(cmd="mode", name="p103", mode="ring"), caller(cmd="seen", name="p103")
    call = Call("ring")
    phone(cmd="register", name="app")
    time.sleep(0.8)
    app(f'''
[c] = QPBX.Telephony.list_live_calls({SCOPE})
QPBX.Telephony.transfer_call({SCOPE}, c.call_id, "103", {{:system, "lab"}})
IO.puts("JSON1")''')
    time.sleep(1)
    left = phone(cmd="ringing", name="app")["ringing"], desk(cmd="ringing", name="desk")["ringing"]
    check("transferred while both ring: both stop", left == (0, 0), left)
    app(f'''
for c <- QPBX.Telephony.list_live_calls({SCOPE}), do: QPBX.Telephony.hangup_call({SCOPE}, c.call_id, {{:system, "lab"}})
IO.puts("JSON1")''')
    call.done()
    check("no call and no channel is left", (q := quiet()) == [0, 0], q)
finally:
    for _, ua in uas:
        ua.stdin.close()
        ua.terminate()
    stop_receiver()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

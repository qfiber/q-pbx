#!/usr/bin/env python3
"""#44 lab check: the rules a company's Reach calls obey, with real calls.

A throwaway company whose test carrier plays the people called. Checked: a call asked for outside
the calling hours waits, through a restart of the app, and goes when they open; one for hours too
far ahead is refused; a burst goes at the pace set; one over the number's limit is refused; busy is
tried again; a menu key takes the person called off for good, and a caller who presses it in the
same menu.

usage: reach-rules.py <vm-ip>   (about 5 minutes; restarts the app)
"""
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"rcr-{RUN}"
DID = "+9723996" + f"{int(time.time()) % 10000:04d}"
CALLER = "+972529990001"
BASE = "https://portal.pbx.lab.test"
lab.point_lab_names_at(VM)
CTX = lab.insecure_tls()


def app(code):
    return lab.app(SSH, 'alias QPBX.Core\na = {:system, "lab"}\np = %Core.Scope{kind: :platform}\n' + code)


def api(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(BASE + path, data=data, method=method, headers={
        "authorization": "Bearer " + S["key"], "content-type": "application/json", "accept": "application/json"})
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=10) as res:
            return res.status, json.loads(res.read() or b"null")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"null")


CLEANUP = '''
import Ecto.Query
for t <- Core.list_tenants(), String.starts_with?(t.slug, "rcr-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "rcr-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
QPBX.Repo.delete_all(from x in "plans", where: like(x.name, "rcr-%"))
'''

S = app(CLEANUP + f'''
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}", features: %{{"reach" => true}}}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Tokyo", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, ivr}} = Core.create_ivr(s, %{{name: "Menu", system_prompt: "ivr/ivr-thank_you.wav", timeout_seconds: 8, options: [
  %{{key: "9", type: "hangup", opt_out: true}}]}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "127.0.0.35", port: 5095}}]}}, a)
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "ivr", destination_id: ivr.id}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "out", prefixes: [], destination_class: "local", trunk_ids: [trunk.id]}}, a)
{{:ok, _, key}} = Core.create_api_key(s, %{{name: "reach", scopes: ["read", "write", "calls"]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{key: key, tenant: t.id, ivr: ivr.id}}))
''')


def settings(**change):
    st, body = api("PATCH", "/v1/reach/settings", change)
    if st != 200:
        sys.exit(f"settings refused: {body}")


def reach(number, **more):
    return api("POST", "/v1/reach/calls", {"number": number, "ivr_id": S["ivr"], **more})[1]["data"]


def calls(*ids):
    rows = app(f'''import Ecto.Query
rows = QPBX.Repo.all(from c in QPBX.Reach.Call, where: c.tenant_id == ^"{S['tenant']}")
IO.puts("JSON" <> Jason.encode!(Map.new(rows, &{{&1.id, Map.take(&1, ~w(status outcome reason due_at tried_at placed_at answered_at ended_at)a)}})))''')
    return [rows[i] for i in ids]


def until(cond, ids, wait):
    end = time.time() + wait
    while True:
        rows = calls(*ids)
        if all(cond(r) for r in rows) or time.time() > end:
            return rows
        time.sleep(1)


def at(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def over(row):
    return row["status"] == "done"


do, ua = lab.sipua(SSH)
try:
    time.sleep(1)
    # Busy ends a call at once; the modes below change it.
    do(cmd="carrier", name=CALLER, ip="127.0.0.35", port=5095, mode="busy")

    # 1. Calling hours on the clock of the person called, which is not the company's.
    opens = datetime.now(timezone.utc).replace(second=0, microsecond=0) + timedelta(minutes=2)
    if opens - datetime.now(timezone.utc) < timedelta(seconds=90):
        opens += timedelta(minutes=1)
    there = opens + timedelta(hours=1)
    hours = {"days": [1, 2, 3, 4, 5, 6, 7], "from": f"{there:%H:%M}", "to": f"{there + timedelta(minutes=30):%H:%M}"}
    settings(rules=[hours])
    call = reach("+972521110001", time_zone="Africa/Lagos")
    check("outside the hours: it waits until they open there", call["status"] == "waiting" and at(call["due_at"]) == opens,
          f"due {call['due_at']}")
    far = reach("+972521110002")
    check("the same hours on the company's own clock are another time", at(far["due_at"]) != opens, far["due_at"])
    settings(outside_hours="refuse")
    no = reach("+972521110003")
    check("or it is refused, when the company says so", (no["status"], no["outcome"], no["reason"]) == ("done", "refused", "outside_hours"), no)
    settings(outside_hours="wait")
    subprocess.run(SSH + ["sudo systemctl restart qpbx; for i in $(seq 60); do "
                          "sudo curl -fs http://127.0.0.1:4000/health >/dev/null && break; sleep 1; done"], check=True)
    early = do(cmd="seen", name=CALLER)["seen"]
    [row] = until(over, [call["id"]], 200)
    late = (at(row["placed_at"]) - opens).total_seconds() if row["placed_at"] else None
    check("the app restarted meanwhile: the call still goes when they open", early == [] and late is not None and 0 <= late <= 5
          and row["outcome"] == "busy", f"{late} s after, {row['outcome']}")

    # 2. Pace: 3 at once, 4 a minute; each rings 10 seconds.
    settings(rules=[], at_once=3, per_minute=4, ring_seconds=10)
    do(cmd="mode", name=CALLER, mode="ring")
    time.sleep(61)
    ids = [reach(f"+97252222000{i}")["id"] for i in range(6)]
    rows = until(over, ids, 110)
    started = sorted(at(r["tried_at"][0]) for r in rows if r["tried_at"])
    spans = [(at(r["tried_at"][0]), at(r["ended_at"])) for r in rows]
    most = max(sum(s <= t < e for s, e in spans) for t in started)
    minute = max(sum(t <= x < t + timedelta(seconds=60) for x in started) for t in started)
    check("a burst of six: never more than three at once", len(started) == 6 and most == 3, f"{most} at once")
    check("and never more than four in a minute", minute == 4, f"{minute}, over {(started[-1] - started[0]).total_seconds():.0f} s")

    # 3. The number's limit, and tries after busy.
    settings(at_once=5, per_minute=60, calls_per_number=2, retries=1, retry_minutes=1, retry_outcomes=["busy"])
    do(cmd="mode", name=CALLER, mode="busy")
    first = reach("+972523330001")["id"]
    [row] = until(lambda r: r["outcome"] == "busy", [first], 20)
    check("busy: it waits for its next try", row["status"] == "waiting" and len(row["tried_at"]) == 1, row["status"])
    [row] = until(over, [first], 90)
    gap = (at(row["tried_at"][-1]) - at(row["tried_at"][0])).total_seconds()
    check("tried again a minute later, then over", len(row["tried_at"]) == 2 and row["outcome"] == "busy" and 59 <= gap <= 66, f"{gap:.0f} s apart")
    third = reach("+972523330001")
    check("the third call to that number: refused", (third["outcome"], third["reason"]) == ("refused", "number_limit"), third["reason"])

    # 4. Do not call again, pressed by the person called, then by a caller.
    do(cmd="mode", name=CALLER, mode="answer")
    person = reach("+972524440001")["id"]
    until(lambda r: r["status"] == "answered", [person], 20)
    time.sleep(3)
    do(cmd="dtmf", dialog=CALLER, digits="9")
    until(over, [person], 20)
    again = reach("+972524440001")
    check("a key says do not call again: the next call is refused with its own result", again["outcome"] == "opted_out", again["outcome"])
    r = do(cmd="call", **{"from": CALLER}, to=DID, wait=15, hold=True)
    time.sleep(3)
    do(cmd="dtmf", dialog=r.get("dialog"), digits="9")
    time.sleep(2)
    st, body = api("GET", "/v1/reach/opt-outs")
    off = {o["number"]: o["source"] for o in body["data"]}
    check("a caller who presses it in the same menu is off too", off == {"+972524440001": "menu", CALLER: "menu"}, f"{r['status']}, {off}")
    check("and is not called", reach(CALLER)["outcome"] == "opted_out")
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

#!/usr/bin/env python3
"""#43 lab check: Reach, calls a company's own software asks for, with real calls.

A throwaway company with Reach in its plan asks through the API (HTTPS through nginx). The
person called is a test carrier. Checked: the menu's uploaded recording is heard, key 1 rings the
ring group showing the person called; another call hears the recording given for that call and
its key 2 ends it; one never answers, one is busy; the plan's minutes end a call; what is
refused. Every step arrives as a webhook at the HTTPS receiver on the backup VM, and the call
record shows the company's number calling out.

usage: reach.py <vm-ip> <backup-ip>
"""
import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM, RX = sys.argv[1], sys.argv[2]
SSH = lab.ssh_to(VM)
SLUG = f"rch-{RUN}"
DID = "+9723997" + f"{int(time.time()) % 10000:04d}"
MOBILE, SHOWN = "+972521234567", "0521234567"
TMP = "/run/qpbx-media"
PORT = 18444
BASE = "https://portal.pbx.lab.test"
lab.point_lab_names_at(VM)
CTX = lab.insecure_tls()
SOUNDS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../packaging/sounds/files/en/us/callie")


def sound(path):
    with open(os.path.join(SOUNDS, path), "rb") as f:
        return f.read()


MENU, OWN = sound("ivr/8000/ivr-not_have_permission.wav"), sound("ivr/8000/ivr-thank_you_for_calling.wav")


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


CLEANUP = f'''
import Ecto.Query
for t <- Core.list_tenants(), String.starts_with?(t.slug, "rch-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "rch-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
QPBX.Repo.delete_all(from x in "plans", where: like(x.name, "rch-%"))
for f <- Path.wildcard("{TMP}/rch-*.wav"), do: File.rm(f)
'''

S = app(CLEANUP + f'''
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}"}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Etc/UTC", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ~w(101 102), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, group}} = Core.create_ring_group(s, %{{name: "Desk", number: "600", strategy: "all", members: Enum.map(exts, fn {{_, e}} -> %{{type: "extension", extension_id: e.id}} end)}}, a)
{{:ok, menu}} = QPBX.Telephony.upload_prompt(s, "Menu", Base.decode64!("{base64.b64encode(MENU).decode()}"), a)
{{:ok, own}} = QPBX.Telephony.upload_prompt(s, "Own", Base.decode64!("{base64.b64encode(OWN).decode()}"), a)
{{:ok, ivr}} = Core.create_ivr(s, %{{name: "Order", prompt_id: menu.id, timeout_seconds: 5, options: [
  %{{key: "1", type: "ring_group", id: group.id}}, %{{key: "2", type: "hangup"}}]}}, a)
# Any hour, any number of times: the rules are reach-rules.py's.
{{:ok, _}} = Core.update_plan(plan, %{{features: %{{"reach" => true}}}}, a)
{{:ok, _}} = QPBX.Reach.put_settings(s, %{{rules: [], calls_per_number: nil}}, a)
{{:ok, _}} = Core.update_plan(Core.get_plan!(plan.id), %{{features: %{{}}}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "127.0.0.37", port: 5097}}]}}, a)
{{:ok, _}} = Core.create_did(p, %{{number: "{DID}", trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "out", prefixes: [], destination_class: "local", trunk_ids: [trunk.id]}}, a)
{{:ok, _, key}} = Core.create_api_key(s, %{{name: "reach", scopes: ["read", "write", "calls", "admin"]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, key: key, tenant: t.id, plan: plan.id, ivr: ivr.id, own: own.id}}))
''')


def plan(attrs):
    app(f'{{:ok, _}} = Core.update_plan(Core.get_plan!("{S["plan"]}"), {attrs}, a)\nIO.puts("JSON1")')
    time.sleep(1)


HOOKS = []


def steps(ref, until=None, wait=20):
    """The webhooks of the call with external_id `ref`, in order; waits for one of type `until`."""
    for _ in range(wait * 2):
        HOOKS.extend(json.loads(r["body"]) for r in seen())
        got = sorted((h for h in HOOKS if h["data"].get("external_id") == ref), key=lambda h: h["created_at"])
        if until is None or any(h["type"] == until for h in got):
            break
        time.sleep(0.5)
    return [(h["type"], h["data"]) for h in got]


def reach(ref, **more):
    return api("POST", "/v1/reach/calls", {"number": SHOWN, "ivr_id": S["ivr"], "external_id": ref, **more})


def record(ref, name):
    """Records what the person called hears, from the answer on."""
    call_id = dict(steps(ref, "reach.answered")).get("reach.answered", {}).get("call_id")
    path = f"{TMP}/rch-{name}.wav"
    app(f'QPBX.Telephony.ESL.Connection.api("{call_id}", "uuid_record {call_id} start {path}")\nIO.puts("JSON1")')
    return path


def heard(path, clip):
    audio = subprocess.run(SSH + [f"sudo cat {path}"], capture_output=True, check=True).stdout
    return lab.find_clip(lab.audio_samples(audio), lab.audio_samples(clip)[:-800])[1]


do, ua = lab.sipua(SSH)
seen, stop_receiver = lab.https_receiver(RX, PORT)
try:
    time.sleep(1)
    for i, n in enumerate(["101", "102"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"],
               password=S["exts"][n]["pw"], mode="answer" if n == "101" else "ring")
        check(f"{n} registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="c", ip="127.0.0.37", port=5097, mode="answer")
    types = [f"reach.{t}" for t in ("placed", "answered", "key", "connected", "ended")]
    st, body = api("POST", "/v1/webhooks", {"url": f"https://{RX}:{PORT}/hook", "event_types": types})
    check("a webhook for every step is added", st == 201, body if st != 201 else st)

    st, body = reach("no-plan")
    check("a plan without Reach: refused", st == 422 and body["error"]["code"] == "no_reach", body)
    plan('%{features: %{"reach" => true}}')

    # 1. The menu's own recording (heard twice: no key the first time), then key 1.
    st, body = reach("order-1")
    check("asked for: accepted at once", st == 202 and body["data"]["number"] == MOBILE, body)
    st, body = reach("order-1")
    check("the same reference again while it is not done: refused", st == 422, st)
    path = record("order-1", "menu")
    invite = do(cmd="seen", name="c")["seen"]
    time.sleep(2 * len(lab.audio_samples(MENU)) / 8000 + 8)
    do(cmd="dtmf", dialog="c", digits="1")
    got = steps("order-1", "reach.connected")
    time.sleep(2)
    rang = [[x["from"] for x in do(cmd="seen", name=n)["seen"]] for n in ("p101", "p102")]
    back = [x["ruri"] for x in do(cmd="seen", name="c")["seen"]]
    do(cmd="bye", dialog="c")
    got = steps("order-1", "reach.ended")
    check("the person hears the menu's uploaded recording", heard(path, MENU) >= 0.7, f"{heard(path, MENU):.2f}")
    check("key 1 rings the group, showing the person called", all(SHOWN in "".join(r) for r in rang), rang)
    check("nothing of it goes back to the carrier", back == [], back)
    check("told step by step", [t for t, _ in got] == types, [t for t, _ in got])
    end = got[-1][1]
    check("the result: answered, with the key", end["outcome"] == "answered" and [k["key"] for k in end["keys"]] == ["1"], end)
    check("the company's number was shown", DID in json.dumps(invite) and end["from_number"] == DID, end["from_number"])

    # 2. A recording for this call only; key 2 ends it.
    st, _ = reach("order-2", prompt_id=S["own"])
    path = record("order-2", "own")
    time.sleep(2 * len(lab.audio_samples(OWN)) / 8000 + 8)
    do(cmd="dtmf", dialog="c", digits="2")
    got = steps("order-2", "reach.ended")
    own, menu = heard(path, OWN), heard(path, MENU)
    check("this call's own recording is heard instead", own >= 0.7 > menu, f"{own:.2f}, the menu's {menu:.2f}")
    check("key 2 ends it, and the result has it", [k["key"] for k in got[-1][1]["keys"]] == ["2"] and
          "reach.connected" not in dict(got), got[-1])

    # 3. Nobody answers; then busy.
    do(cmd="mode", name="c", mode="ring")
    t = time.time()
    reach("order-3", ring_seconds=10)
    end = dict(steps("order-3", "reach.ended", 30)).get("reach.ended", {})
    check("never answered: no_answer after its ring time", end.get("outcome") == "no_answer" and 9 < time.time() - t < 20,
          f"{end.get('outcome')} after {time.time() - t:.0f} s")
    do(cmd="mode", name="c", mode="busy")
    reach("order-4")
    end = dict(steps("order-4", "reach.ended")).get("reach.ended", {})
    check("busy is told as busy", end.get("outcome") == "busy", end)

    # 4. The plan's minutes end a call.
    do(cmd="mode", name="c", mode="answer")
    used = app(f'QPBX.Telephony.Usage.add("{S["tenant"]}", "local", 600, DateTime.utc_now())\n'
               f'n = QPBX.Repo.query!("select sum(seconds)::int from call_usage where tenant_id = $1", [Ecto.UUID.dump!("{S["tenant"]}")]).rows |> hd() |> hd()\n'
               'IO.puts("JSON" <> Jason.encode!(n))')
    check("the answered calls' minutes are counted", used > 620, used)
    plan(f'%{{outbound_minutes_per_month: {used // 60 + 1}}}')
    left = (used // 60 + 1) * 60 - used
    reach("order-5")
    steps("order-5", "reach.answered")
    t = time.time()
    do(cmd="dtmf", dialog="c", digits="1")
    end = dict(steps("order-5", "reach.ended", left + 15)).get("reach.ended", {})
    check(f"the plan's last {left} s used up: the call is ended", end.get("outcome") == "answered" and abs(time.time() - t - left) < 8,
          f"{end.get('reason')} after {time.time() - t:.0f} s")
    reach("order-6")
    end = dict(steps("order-6", "reach.ended")).get("reach.ended", {})
    check("no minutes left: refused, nothing rings", end.get("outcome") == "refused", end)

    # 5. The call records.
    time.sleep(3)
    st, body = api("GET", "/v1/calls?limit=50")
    rows = [(r["direction"], r["caller_number"], r["destination"], r["disposition"]) for r in body["data"]]
    check("the call records: out, from the company's number to the person",
          ("outbound", DID, MOBILE, "answered") in rows, rows)
finally:
    ua.stdin.close()
    ua.terminate()
    stop_receiver()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

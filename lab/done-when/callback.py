#!/usr/bin/env python3
"""#53 lab check: queue callback, with real calls.

A throwaway company whose number leads to queue "Support" with one agent, 102, logged out. A caller
from outside (a test carrier) waits, hears how to be called back, presses the key, hears their
number, confirms it and hears goodbye; the app is restarted; another caller joins and waits. The
agent logs in: the first caller is called back before the second is served, from the number they had
called, hears why, and talks to the agent; then the second one. A third asks for another number than
their own (one the company may not call is refused first) and never answers: tried again after the
gap, then given up. Each step is in the live page's data, the events' row and the report.

What the caller hears is recorded on the server and compared with the prompts. Needs `qpbx-sounds`
with the callback prompts on the server, and `sox` and numpy here.

usage: callback.py <vm-ip>
"""
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"cb-{RUN}"
DID, DID_B = (f"+972399{d}{int(time.time()) % 10000:04d}" for d in "78")
A, B, OTHER = "0521234567", "0541112233", "0539998877"
TMP = "/run/qpbx-media"
SOUNDS = "/usr/share/qpbx/sounds/en/us/callie"


def app(code):
    return lab.app(SSH, 'alias QPBX.Core\na = {:system, "lab"}\np = %Core.Scope{kind: :platform}\n' + code)


CLEANUP = f'''
import Ecto.Query
for t <- Core.list_tenants(), String.starts_with?(t.slug, "cb-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "cb-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
QPBX.Repo.delete_all(from x in "plans", where: like(x.name, "cb-%"))
for f <- Path.wildcard("{TMP}/cb-*.wav"), do: File.rm(f)
'''

S = app(CLEANUP + f'''
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}", allowed_destination_classes: ["local", "mobile"]}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Etc/UTC", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e}} = Core.create_extension(s, %{{number: "102", name: "Agent"}}, a)
{{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
{{:ok, q}} = Core.create_queue(s, %{{name: "Support", number: "600", wrapup_seconds: 0, members: [%{{extension_id: e.id}}],
  callback_enabled: true, callback_after_seconds: 5, callback_key: "5", callback_other_number: true, callback_tries: 2,
  callback_retry_minutes: 1, callback_ring_seconds: 10}}, a)
{{:ok, _}} = Core.set_agent_status(s, e.id, %{{status: "logged_out"}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "127.0.0.37", port: 5097}}]}}, a)
# The second caller's carrier: calls only come in through it.
{{:ok, trunk_b}} = Core.create_trunk(p, %{{name: "{SLUG}-b", auth_mode: "ip", addresses: [%{{host: "127.0.0.38", port: 5097}}]}}, a)
for {{number, via}} <- [{{"{DID}", trunk}}, {{"{DID_B}", trunk_b}}] do
  {{:ok, did}} = Core.create_did(p, %{{number: number, trunk_id: via.id, tenant_id: t.id}}, a)
  {{:ok, _}} = Core.set_did_destination(s, did, %{{destination_type: "queue", destination_id: q.id}}, a)
end
{{:ok, _}} = Core.create_route(s, %{{name: "out", prefixes: ["+972"], destination_class: "local", trunk_ids: [trunk.id]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, ext: e.id, pw: pw, queue: q.id, admin: u.id}}))
''')


def scoped(code):
    return app(f's = Core.scope_for(Core.get_user("{S["admin"]}"))\n' + code)


def agent(status):
    scoped(f'{{:ok, _}} = Core.set_agent_status(s, "{S["ext"]}", %{{status: "{status}"}}, a)\nIO.puts("JSON1")')


def live():
    return scoped(f'''l = QPBX.Telephony.queue_live(s, "{S["queue"]}")
IO.puts("JSON" <> Jason.encode!(%{{waiting: l.waiting, callbacks: l.callbacks}}))''')


def rows():
    return app(f'''import Ecto.Query
rows = QPBX.Repo.all(from c in QPBX.Telephony.QueueCall, where: c.queue_id == ^"{S["queue"]}", order_by: c.joined_at,
  select: map(c, [:outcome, :callback_status, :callback_number, :callback_tried, :callback_reason, :agent_extension_id]))
IO.puts("JSON" <> Jason.encode!(rows))''')


def until(fun, wait=20):
    """The first true value of `fun()` within `wait` seconds (or its last)."""
    end = time.time() + wait
    while not (got := fun()) and time.time() < end:
        time.sleep(0.3)
    return got


def seen(name):
    return do(cmd="seen", name=name)["seen"]


def samples(path):
    return lab.audio_samples(subprocess.run(SSH + [f"sudo cat {path}"], capture_output=True, check=True).stdout)


def heard(path, *clips):
    """Each clip's likeness (0 to 1), one after the other in what was heard."""
    audio, at, like = samples(path), 0, []
    for clip in clips:
        at, score = lab.find_clip(audio, samples(f"{SOUNDS}/{clip}")[:-800], at)
        like.append(round(float(score), 2))
    return like


def heard_all(name, path, *clips):
    like = heard(path, *clips)
    check(name, min(like) > 0.7, dict(zip(clips, like)))


def ivr(name):
    return f"ivr/8000/ivr-callback_{name}.wav"


def digit(d):
    return f"digits/8000/{d}.wav"


do, ua = lab.sipua(SSH)
calls = []
try:
    r = do(cmd="phone", name="p102", ip="127.0.0.96", user="102", domain=S["domain"], password=S["pw"], mode="ring")
    check("102 registers", r["status"] == "200", r["status"])
    # The callers; the first is also who answers the company's calls out.
    do(cmd="carrier", name=A, ip="127.0.0.37", port=5097, mode="ring")
    do(cmd="carrier", name=B, ip="127.0.0.38", port=5097, mode="ring")

    path = f"{TMP}/cb-ask.wav"
    r = lab.recorded_call(SSH, do, A, DID, path)
    calls.append(r.get("dialog"))
    check("a caller from outside waits in the queue", r["status"] == "200", r)
    time.sleep(6 + 8)  # the first offer after 5 s, and its length
    do(cmd="dtmf", dialog=r["dialog"], digits="5")
    time.sleep(16)
    do(cmd="dtmf", dialog=r["dialog"], digits="1")
    got = until(lambda: live()["callbacks"], 10)
    check("they press the key and confirm: waiting to be called back on their number",
          len(got) == 1 and got[0]["number"] == "+972521234567", got)
    time.sleep(9)
    check("…and the call has ended: nobody waits on the line", live()["waiting"] == 0)
    heard_all("they heard the offer and its key, their number, how to confirm it, and goodbye", path,
              ivr("offer"), digit(5), ivr("number"), digit(0), digit(5), digit(2), ivr("confirm"), ivr("other"), ivr("done"))

    subprocess.run(SSH + ["sudo systemctl restart qpbx; for i in $(seq 60); do "
                          "sudo curl -fs http://127.0.0.1:4000/health >/dev/null && break; sleep 1; done"],
                   check=True)
    time.sleep(5)
    check("after a restart of the app it still waits", len(live()["callbacks"]) == 1)

    r = do(cmd="call", **{"from": B}, to=DID_B, wait=15, hold=True)
    calls.append(r.get("dialog"))
    time.sleep(2)
    now = live()
    check("another caller waits behind", r["status"] == "200" and now["waiting"] == 1 and len(now["callbacks"]) == 1, now)
    seen(A), seen("p102")
    agent("available")
    rang = until(lambda: seen(A))
    check("the agent logs in: the first caller is called back", len(rang) == 1, rang)
    invite = str(rang)
    check("…from the number they had called", DID.lstrip("+") in invite, invite[:300])
    now = live()
    check("…shown as being called, the second caller still waiting, the agent not rung yet",
          now["callbacks"] and now["callbacks"][0]["calling"] and now["waiting"] == 1 and not seen("p102"), now)
    do(cmd="answer", name=A)
    rang = until(lambda: seen("p102"), 25)
    check("answered: the agent kept for them rings, showing their number", A in str(rang), str(rang)[:300])
    do(cmd="answer", name="p102")
    time.sleep(2)
    got = rows()
    check("connected: recorded as a callback answered by the agent",
          got[0]["callback_status"] == "answered" and got[0]["agent_extension_id"] == S["ext"], got)
    do(cmd="audio", dialog=A, seconds=2)
    loud = do(cmd="heard", name="p102")
    check("…and the agent hears them", (loud.get("heard") or 0) > 50, loud)
    do(cmd="bye", dialog=A)
    rang = until(lambda: seen("p102"))
    check("their call over, the second caller rings the agent", B in str(rang), str(rang)[:300])
    do(cmd="bye", dialog=calls[1])
    time.sleep(1)

    agent("logged_out")
    path = f"{TMP}/cb-other.wav"
    r = lab.recorded_call(SSH, do, B, DID_B, path)
    calls.append(r.get("dialog"))
    time.sleep(6 + 8)
    do(cmd="dtmf", dialog=r["dialog"], digits="5")
    time.sleep(20)
    do(cmd="dtmf", dialog=r["dialog"], digits="2")
    time.sleep(8)
    do(cmd="dtmf", dialog=r["dialog"], digits="0015551234567#")
    time.sleep(13)
    do(cmd="dtmf", dialog=r["dialog"], digits=OTHER + "#")
    time.sleep(16)
    do(cmd="dtmf", dialog=r["dialog"], digits="1")
    got = until(lambda: live()["callbacks"], 10)
    check("another caller asks for another number than their own", got and got[0]["number"] == "+972539998877", got)
    time.sleep(9)
    heard_all("…after one the company may not call was refused", path, ivr("refused"), ivr("enter"), ivr("number"),
              digit(0), digit(5), digit(3), ivr("done"))

    seen(A)
    agent("available")
    rang = until(lambda: seen(A))
    check("it is called", "972539998877" in str(rang), str(rang)[:300])
    waiting = until(lambda: [c for c in live()["callbacks"] if c["tried"] == 1 and not c["calling"]], 25)
    check("not answered after 10 seconds: it waits for its next try", len(waiting) == 1, waiting)
    again = until(lambda: seen(A), 75)
    check("…called again after the minute", "972539998877" in str(again), str(again)[:300])
    last = until(lambda: (lambda x: x if x["callback_status"] == "failed" else None)(rows()[-1]), 25)
    check("…and given up after its two tries",
          last and last["callback_tried"] == 2 and last["callback_reason"] == "no_answer", last)
    total = scoped('''{:ok, r} = QPBX.Telephony.queue_report(s, %{})
IO.puts("JSON" <> Jason.encode!(r.total))''')
    check("the report counts them", (total["callback_requested"], total["callback_answered"], total["callback_failed"]) == (2, 1, 1), total)
finally:
    for d in calls:
        try:
            do(cmd="bye", dialog=d)
        except Exception:  # noqa: BLE001 - a call the server already ended
            pass
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

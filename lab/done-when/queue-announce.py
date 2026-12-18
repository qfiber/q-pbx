#!/usr/bin/env python3
"""#38 lab check: what waiting callers hear, with real calls.

A throwaway tenant with one agent (102), the callers 101, 103 and 104, and queue 600, announcing
every 20 seconds, a rest of 30 seconds after a call. 103 talks to 102 for a few seconds (the
queue's average call) and then again, so 101 and 104 wait, first and second in line. Their calls
are recorded as they hear them and transcribed on this machine (`pipx install whisper-ctranslate2`):
each hears its own position and estimated wait, again after 20 seconds. An offer that comes in the
middle of a sentence rings the agent after its end, and the caller is connected.

usage: queue-announce.py <vm-ip>
"""
import os
import re
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"qn-{RUN}"
TMP = "/run/qpbx-media"


def app(code):
    return lab.app(SSH, code)


CLEANUP = f'''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "qn-"), do: QPBX.Telephony.delete_tenant(t, {{:system, "lab"}})
for f <- Path.wildcard("{TMP}/qn-*.wav"), do: File.rm(f)
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ~w(101 102 103 104), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, q}} = Core.create_queue(s, %{{name: "Support", number: "600", ring_seconds: 20, max_wait_seconds: nil, wrapup_seconds: 0,
  announce_seconds: 20, members: [%{{extension_id: exts["102"].id}}]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, queue: q.id, admin: u.id}}))
''')


def record_waiting(n):
    """Records the next `n` callers to wait in the queue from the moment they do; their call ids."""
    return app(f'''
q = QPBX.Core.get_queue!(QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}")), "{S["queue"]}")
ids = Enum.reduce_while(1..600, [], fn _, ids ->
  {{callers, _, _}} = QPBX.Telephony.Queues.live(q, q.tenant_id)
  new = for(c <- callers, do: c.call_id) -- ids
  for id <- new, do: QPBX.Telephony.ESL.Connection.api(id, "uuid_record #{{id}} start {TMP}/qn-#{{id}}.wav")
  ids = ids ++ new
  if length(ids) >= {n}, do: {{:halt, ids}}, else: (Process.sleep(50); {{:cont, ids}})
end)
IO.puts("JSON" <> Jason.encode!(ids))
''')


def offer_mid_sentence(call_id):
    """Offers 102 to the caller while its position is being said; is the offer held until the end?"""
    return app(f'''
[{{pid, _}}] = Registry.lookup(QPBX.Telephony.Registry, "{call_id}")
said = Enum.find(1..600, fn _ -> :sys.get_state(pid).queue.saying || (Process.sleep(50) && false) end)
send(pid, {{:queue_offer, ["{S["exts"]["102"]["id"]}"]}})
q = :sys.get_state(pid).queue
IO.puts("JSON" <> Jason.encode!(%{{saying: said != nil, held: q.held != nil, offer: q.offer}}))
''')


def heard(call_id, folder):
    """The call's recording (what the caller heard) as text."""
    path = os.path.join(folder, f"{call_id}.wav")
    with open(path, "wb") as f:
        subprocess.run(SSH + [f"sudo cat {TMP}/qn-{call_id}.wav"], stdout=f, check=True)
    subprocess.run(["whisper-ctranslate2", "--device", "cpu", "--compute_type", "int8", "--model", "base.en", "--language", "en",
                    "--vad_filter", "True", "--output_format", "txt", "--output_dir", folder, path], capture_output=True, check=True)
    with open(path.replace(".wav", ".txt")) as f:
        return re.sub(r"\s+", " ", f.read().lower())


def said(text, position, wait):
    """How often the sentence with this position and wait (digits or words) is in the text; the
    transcriber writes "whole" for "hold" at times."""
    return len(re.findall(rf"number,? {position},? in line\W+your estimated (hold|whole) time is:? {wait}", text))


def rings(phone, seconds):
    start = time.time()
    while time.time() - start < seconds:
        if do(cmd="seen", name=phone)["seen"]:
            return round(time.time() - start, 1)
        time.sleep(0.2)
    return None


do, ua = lab.sipua(SSH)
calls = []


def call(who):
    r = do(cmd="call", **{"from": who}, to="600", wait=10, hold=True)
    calls.append(r.get("dialog"))
    return r


try:
    for i, n in enumerate(["101", "102", "103", "104"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"],
               password=S["exts"][n]["pw"], mode="ring")
        check(f"{n} registers", r["status"] == "200", r["status"])

    # A first call, for the queue's average; then 102 busy with a second one.
    for seconds in (4, 0):
        call("p103")
        check("102 rings for 103", rings("p102", 8) is not None)
        do(cmd="answer", name="p102")
        time.sleep(seconds)
        if seconds:
            do(cmd="bye", dialog=calls[-1])
            time.sleep(1)
    app(f'''
s = QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}"))
{{:ok, _}} = QPBX.Core.update_queue(s, QPBX.Core.get_queue!(s, "{S["queue"]}"), %{{wrapup_seconds: 30}}, {{:system, "lab"}})
IO.puts("JSON1")
''')

    ids = []
    recorder = threading.Thread(target=lambda: ids.extend(record_waiting(2)))
    recorder.start()
    time.sleep(2)
    check("101 waits", call("p101")["status"] == "200")
    time.sleep(1)
    check("104 waits behind it", call("p104")["status"] == "200")
    recorder.join()
    time.sleep(32)

    got = offer_mid_sentence(ids[0])
    check("an offer in the middle of 101's sentence waits for its end", got["saying"] and got["held"], got)
    check("…then 102 rings", rings("p102", 12) is not None)
    do(cmd="answer", name="p102")
    time.sleep(2)
    row = app(f'''
import Ecto.Query
IO.puts("JSON" <> Jason.encode!(QPBX.Repo.all(from c in QPBX.Telephony.QueueCall, where: c.call_uuid == ^"{ids[0]}", select: c.outcome)))
''')
    check("…and 101 is connected", row == ["answered"], row)
    do(cmd="bye", dialog=calls[-1])
    do(cmd="bye", dialog=calls[-2])
    time.sleep(1)

    with tempfile.TemporaryDirectory() as folder:
        first, second = (heard(i, folder) for i in ids)
    check("101 heard twice or more: number 1 in line, less than one minute",
          said(first, "(1|one)", "less than (1|one) minute") >= 2, first)
    check("104 heard twice or more: number 2 in line, 2 minutes",
          said(second, "(2|two)", "(2|two) minutes") >= 2, second)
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

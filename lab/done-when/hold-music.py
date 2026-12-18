#!/usr/bin/env python3
"""#49 lab check: hold music per queue and per number, with real calls.

A throwaway tenant with three recordings: the company's hold music, a number's own, a queue's
own. Three numbers lead to queues with no agent, so the caller waits hearing the music: number A
(no music of its own) to queue 1 (none either) gives the company's; number B (its own) to queue
1 gives the number's; number B to queue 2 (its own) gives the queue's. Each recording is looked
for in what the caller hears, and the others are not there.

usage: hold-music.py <vm-ip>
"""
import base64
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"moh-{RUN}"
BASE = "+9723997" + f"{int(time.time()) % 1000:03d}"
TMP = "/run/qpbx-media"
FOLDER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../packaging/sounds/files/en/us/callie/ivr/8000")
MUSIC = {"company": "ivr-for_other_options", "number": "ivr-to_return_to_previous_menu", "queue": "ivr-call_being_transferred"}
AUDIO = {k: open(os.path.join(FOLDER, f"{v}.wav"), "rb").read() for k, v in MUSIC.items()}
CLIPS = {k: lab.audio_samples(v)[:-800] for k, v in AUDIO.items()}


def app(code):
    return lab.app(SSH, code)


CLEANUP = f'''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "moh-"), do: QPBX.Telephony.delete_tenant(t, {{:system, "lab"}})
p = %Core.Scope{{kind: :platform}}
for old <- Core.list_trunks(p), String.starts_with?(old.name, "moh-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, {{:system, "lab"}})
  Core.delete_trunk(p, old, {{:system, "lab"}})
end
for f <- Path.wildcard("{TMP}/moh-*.wav"), do: File.rm(f)
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e}} = Core.create_extension(s, %{{number: "101", name: "Caller"}}, a)
{{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw, admin: u.id, tenant: t.id}}))
''')

SCOPE = f'''
alias QPBX.Core
a = {{:system, "lab"}}
p = %Core.Scope{{kind: :platform}}
s = Core.scope_for(Core.get_user("{S["admin"]}"))
t = Core.get_tenant("{S["tenant"]}")
'''
IDS = {k: app(SCOPE + f'''{{:ok, pr}} = QPBX.Telephony.upload_prompt(s, "{k}", Base.decode64!("{base64.b64encode(v).decode()}"), a)
IO.puts("JSON" <> Jason.encode!(pr.id))''') for k, v in AUDIO.items()}

app(SCOPE + f'''
:ok = QPBX.Telephony.set_hold_music(s, "{IDS["company"]}", a)
{{:ok, q1}} = Core.create_queue(s, %{{name: "Plain", number: "601", max_wait_seconds: 60}}, a)
{{:ok, q2}} = Core.create_queue(s, %{{name: "Own", number: "602", max_wait_seconds: 60, hold_prompt_id: "{IDS["queue"]}"}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "192.0.2.97"}}]}}, a)
for {{n, q, music}} <- [{{"1", q1, nil}}, {{"2", q1, "{IDS["number"]}"}}, {{"3", q2, "{IDS["number"]}"}}] do
  {{:ok, did}} = Core.create_did(p, %{{number: "{BASE}" <> n, trunk_id: trunk.id, tenant_id: t.id}}, a)
  {{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "queue", destination_id: q.id, hold_prompt_id: music}}, a)
end
IO.puts("JSON1")
''')

do, ua = lab.sipua(SSH)
try:
    r = do(cmd="phone", name="p101", ip="127.0.0.97", user="101", domain=S["domain"], password=S["pw"], mode="answer")
    check("101 registers", r["status"] == "200", r["status"])
    longest = max(len(c) for c in CLIPS.values()) / 8000

    for n, want, title in [("1", "company", "a number and a queue without their own: the company's music"),
                           ("2", "number", "a number with its own, its queue without: the number's music"),
                           ("3", "queue", "a queue with its own: the queue's music, over the number's")]:
        r = lab.recorded_call(SSH, do, "p101", BASE + n, f"{TMP}/moh-{n}.wav")
        time.sleep(longest * 2 + 3)
        if r.get("dialog"):
            do(cmd="bye", dialog=r["dialog"])
        time.sleep(1)
        audio = lab.audio_samples(subprocess.run(SSH + [f"sudo cat {TMP}/moh-{n}.wav"], capture_output=True, check=True).stdout)
        likes = {k: lab.find_clip(audio, c)[1] for k, c in CLIPS.items()}
        others = [v for k, v in likes.items() if k != want]
        check(title, likes[want] >= 0.7 and max(others) < 0.5,
              ", ".join(f"{k} {v:.2f}" for k, v in likes.items()))
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

#!/usr/bin/env python3
"""#99 lab check: the recording notice is part of the recording, with real calls.

A throwaway tenant that records every call; its notice is a spoken recording. A carrier's call to
its number, which plays the notice and rings 101; 101 calling out, with the notice as its message;
a carrier's call to 102, which forwards it outside, and to 103, whose follow-me rings 101
and an outside number, and a recorded call transferred outside: each stored recording holds the notice, then the call's own audio (a tone the caller
sends), and lasts as long as it says. The called party hanging up during the notice, a caller
hanging up during it, and a forwarded call that is not recorded (no notice, connected at once)
leave no recording; nothing stays in the media folder. A late answer still hears all of it.

usage: recording-notice.py <vm-ip>   (ffmpeg, sox and numpy here)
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
SLUG = f"rn-{RUN}"
N = int(time.time()) % 10000
MAIN, FWD, FOLLOW = (f"+972399{i}{N:04d}" for i in (6, 7, 8))
MEDIA = "/run/qpbx-media"
WAV = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                   "../../packaging/sounds/files/en/us/callie/ivr/8000/ivr-not_have_permission.wav")
with open(WAV, "rb") as f:
    AUDIO = f.read()
CLIP = lab.audio_samples(AUDIO)
SECONDS = len(CLIP) / 8000


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "rn-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
p = %Core.Scope{kind: :platform}
for old <- Core.list_trunks(p), String.starts_with?(old.name, "rn-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, {:system, "lab"})
  Core.delete_trunk(p, old, {:system, "lab"})
end
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
plan = Enum.find(Core.list_plans(), &(&1.features["recording"])) || raise "no plan with recording"
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, _}} = Core.create_dial_rule(s, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All"}}, a)
{{:ok, _}} = Core.set_recording_policy(s, "tenant", nil, "always", a)
{{:ok, prompt}} = QPBX.Telephony.upload_prompt(s, "Notice", Base.decode64!("{base64.b64encode(AUDIO).decode()}"), a)
exts = for {{n, more}} <- [{{"101", %{{}}}}, {{"102", %{{forward_always: "+972521234567"}}}}, {{"103", %{{follow_me_enabled: true, follow_me_numbers: ["101", "+972521234567"]}}}}], into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, Map.merge(%{{number: n, name: "Ext " <> n}}, more), a)
  {{:ok, e}} = Core.update_extension(s, e, %{{announce_prompt_id: prompt.id}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, ann}} = Core.create_announcement(s, %{{name: "Notice", prompt_id: prompt.id, next_type: "extension", next_id: exts["101"].id}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "127.0.0.36", port: 5096}}]}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "all", prefixes: [], destination_class: "local", trunk_ids: [trunk.id]}}, a)
for {{number, type, id}} <- [{{"{MAIN}", "announcement", ann.id}}, {{"{FWD}", "extension", exts["102"].id}}, {{"{FOLLOW}", "extension", exts["103"].id}}] do
  {{:ok, did}} = Core.create_did(p, %{{number: number, trunk_id: trunk.id, tenant_id: t.id}}, a)
  {{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: type, destination_id: id}}, a)
end
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, tenant: t.id, admin: u.id}}))
''')


def recordings():
    """The tenant's recordings, newest first: [{id, duration}]."""
    return app(f'''
s = QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}"))
IO.puts("JSON" <> Jason.encode!(for r <- QPBX.Telephony.list_recordings(s), do: Map.take(r, [:id, :duration])))
''')


def newest(count):
    """The newest recording once there are `count` (None: there are not): (its audio, its duration)."""
    for _ in range(20):
        rows = recordings()
        if len(rows) >= count:
            break
        time.sleep(1)
    if len(rows) != count:
        return None
    path = f"/tmp/rn-{RUN}.mp3"
    app(f'''
s = QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}"))
{{:ok, audio, "mp3"}} = QPBX.Telephony.recording_audio(s, "{rows[0]["id"]}")
File.write!("{MEDIA}/{SLUG}.mp3", audio)
IO.puts("JSON1")
''')
    mp3 = subprocess.run(SSH + [f"sudo cat {MEDIA}/{SLUG}.mp3; sudo rm {MEDIA}/{SLUG}.mp3"], capture_output=True, check=True).stdout
    with open(path, "wb") as f:
        f.write(mp3)
    p = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-f", "wav", "-ar", "8000", "-ac", "1", "-"], capture_output=True)
    os.remove(path)
    check("…it decodes without an error", p.returncode == 0 and not p.stderr, p.stderr.decode()[:200])
    return lab.audio_samples(p.stdout), rows[0]["duration"]


def tone_after(audio, start):
    """Whether the 400 Hz tone is in the audio after sample `start`."""
    import numpy as np

    rest = audio[start:]
    share = 0
    for i in range(0, len(rest) - 4000, 2000):
        power = np.abs(np.fft.rfft(rest[i:i + 4000])) ** 2
        if power.sum() > 1e9:
            share = max(share, power[190:211].sum() / power.sum())
    return share > 0.5


def holds_notice(name, count):
    got = newest(count)
    if not got:
        check(f"{name}: recorded", False, f"{len(recordings())} recordings, not {count}")
        return
    audio, duration = got
    end, like = lab.find_clip(audio, CLIP[:-800])
    check(f"{name}: the recording holds the notice", like >= 0.7, f"likeness {like:.2f}, ends at {end / 8000:.1f} s of {len(audio) / 8000:.1f}")
    check("…then the call", tone_after(audio, end))
    check("…and lasts as long as it says", abs(len(audio) / 8000 - duration) <= 1.5, f"{duration} s")


def talk(dialog, seconds=4):
    do(cmd="audio", dialog=dialog, seconds=seconds)
    time.sleep(seconds + 1)
    do(cmd="bye", dialog=dialog)


do, ua = lab.sipua(SSH)
try:
    time.sleep(8)  # the new trunk reaches Kamailio's dispatcher
    r = do(cmd="phone", name="p101", ip="127.0.0.97", user="101", domain=S["domain"], password=S["exts"]["101"]["pw"], mode="answer")
    check("101 registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="carrier", ip="127.0.0.36", port=5096, mode="answer")

    r = do(cmd="call", **{"from": "carrier"}, to=MAIN, wait=10, hold=True)
    check("a call in is answered by the notice", r["status"] == "200", r["status"])
    time.sleep(SECONDS + 3)
    talk(r.get("dialog"))
    holds_notice("a call in", 1)

    r = do(cmd="call", **{"from": "p101"}, to="0521234567", wait=25, hold=True)
    check("a call out connects after the notice", r["status"] == "200", r["status"])
    talk(r.get("dialog"))
    holds_notice("a call out", 2)

    r = do(cmd="call", **{"from": "carrier"}, to=FWD, wait=25, hold=True)
    check("a forwarded call connects", r["status"] == "200", r["status"])
    talk(r.get("dialog"))
    holds_notice("a forwarded call", 3)

    do(cmd="mode", name="p101", mode="ring")
    r = do(cmd="call", **{"from": "carrier"}, to=FOLLOW, wait=40, hold=True)
    check("a follow-me call connects", r["status"] == "200", r["status"])
    talk(r.get("dialog"))
    holds_notice("a follow-me call", 4)
    do(cmd="mode", name="p101", mode="answer")

    # Answered 2 s before its ring time ends, which the notice then passes.
    app(f'''
s = QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}"))
{{:ok, _}} = QPBX.Core.save_call_settings(s, %{{outside_ring_seconds: 10}}, {{:system, "lab"}})
IO.puts("JSON1")
''')
    time.sleep(2)
    do(cmd="mode", name="carrier", mode="answer_late")
    r = do(cmd="call", **{"from": "p101"}, to="0521234567", wait=30, hold=True)
    check("a call out answered late connects after the notice", r["status"] == "200", r["status"])
    talk(r.get("dialog"))
    holds_notice("a call out answered late", 5)
    do(cmd="mode", name="carrier", mode="ring")
    start = time.time()
    r = do(cmd="call", **{"from": "p101"}, to="0521234567", wait=30)
    took = time.time() - start
    check("…and one nobody answers still ends after its ring time", r["status"] in ("480", "408", "486") and 9 <= took < 13, f"{r['status']} after {took:.1f} s")

    before = len(recordings())
    do(cmd="mode", name="carrier", mode="answer_bye")
    r = do(cmd="call", **{"from": "p101"}, to="0521234567", wait=25, hold=True)
    check("the called party hangs up during the notice: busy", r["status"] == "486", r["status"])
    do(cmd="mode", name="carrier", mode="answer")
    r = do(cmd="call", **{"from": "carrier"}, to=MAIN, wait=10, hold=True)
    time.sleep(1.5)
    do(cmd="bye", dialog=r.get("dialog"))

    # Only 101 is recorded: its call transferred to 102 goes outside, still recorded.
    app(f'''
s = QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}"))
{{:ok, _}} = QPBX.Core.set_recording_policy(s, "tenant", nil, "never", {{:system, "lab"}})
{{:ok, _}} = QPBX.Core.set_recording_policy(s, "extension", "{S["exts"]["101"]["id"]}", "always", {{:system, "lab"}})
IO.puts("JSON1")
''')
    time.sleep(6)
    r = do(cmd="call", **{"from": "carrier"}, to=MAIN, wait=10, hold=True)
    time.sleep(SECONDS + 5)
    sent = app(f'''
s = QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}"))
[c | _] = QPBX.Telephony.list_live_calls(s)
IO.puts("JSON" <> Jason.encode!(inspect(QPBX.Telephony.transfer_call(s, c.call_id, "102", {{:system, "lab"}}))))
''')
    time.sleep(SECONDS + 4)
    talk(r.get("dialog"))
    holds_notice(f"a recorded call transferred outside ({sent}), its second recording", before + 2)
    before = len(recordings())
    time.sleep(2)
    start = time.time()
    r = do(cmd="call", **{"from": "carrier"}, to=FWD, wait=25, hold=True)
    took = time.time() - start
    check("a forwarded call that is not recorded: no notice, connected at once", r["status"] == "200" and took < 2, f"{r['status']} after {took:.1f} s")
    time.sleep(2)
    do(cmd="bye", dialog=r.get("dialog"))
    time.sleep(6)
    check("none of the unrecorded ones left a recording", len(recordings()) == before, f"{len(recordings())}, {before} before")
    left = lab.run(SSH, f"sudo sh -c 'ls {MEDIA}/call-*.mp3 2>/dev/null | wc -l'").stdout.strip()
    check("nothing stays in the media folder", left == "0", left)
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

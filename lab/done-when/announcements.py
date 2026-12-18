#!/usr/bin/env python3
"""#48 lab check: announcements with real calls.

A throwaway tenant whose number goes to an announcement (a recording uploaded as one of its
prompts), then to extension 102. 101 calls the number: it hears the recording (found in what it
hears), a key pressed does not cut it short, then 102 rings and answers. Made skippable with
hang up after it: a key ends it at once and the call ends. Its recording removed: the call goes
straight on to 102.

usage: announcements.py <vm-ip>
"""
import base64
import os
import subprocess
import sys
import time
from datetime import datetime

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"ann-{RUN}"
DID = "+9723998" + f"{int(time.time()) % 10000:04d}"
TMP = "/run/qpbx-media"
WAV = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                   "../../packaging/sounds/files/en/us/callie/ivr/8000/ivr-not_have_permission.wav")
with open(WAV, "rb") as f:
    AUDIO = f.read()
CLIP = lab.audio_samples(AUDIO)
SECONDS = len(CLIP) / 8000


def app(code):
    return lab.app(SSH, code)


CLEANUP = f'''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "ann-"), do: QPBX.Telephony.delete_tenant(t, {{:system, "lab"}})
p = %Core.Scope{{kind: :platform}}
for old <- Core.list_trunks(p), String.starts_with?(old.name, "ann-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, {{:system, "lab"}})
  Core.delete_trunk(p, old, {{:system, "lab"}})
end
for f <- Path.wildcard("{TMP}/ann-*.wav"), do: File.rm(f)
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ~w(101 102), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, prompt}} = QPBX.Telephony.upload_prompt(s, "We moved", Base.decode64!("{base64.b64encode(AUDIO).decode()}"), a)
{{:ok, ann}} = Core.create_announcement(s, %{{name: "Moved", prompt_id: prompt.id, next_type: "extension", next_id: exts["102"].id}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "192.0.2.98"}}]}}, a)
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "announcement", destination_id: ann.id}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, tenant: t.id, admin: u.id, ann: ann.id, prompt: prompt.id}}))
''')


def change(code):
    """Changes the announcement (`a` bound to it, `s` the scope)."""
    return app(f'''
alias QPBX.Core
s = Core.scope_for(Core.get_user("{S["admin"]}"))
a = Core.get_announcement!(s, "{S["ann"]}")
{code}
IO.puts("JSON1")
''')


def paths():
    """Every stored path of the tenant, oldest first: [(text, time)]."""
    rows = app(f'''
import Ecto.Query
rows = QPBX.Repo.all(from p in QPBX.Telephony.CallPath, where: p.tenant_id == ^"{S["tenant"]}", select: p.steps)
rows = rows |> Enum.sort_by(&hd(&1)["at"]) |> Enum.map(fn steps -> for st <- steps, do:
  [st |> QPBX.Web.CallPathParts.text() |> String.replace(~r/[\\x{{2066}}-\\x{{2069}}]/u, ""), st["at"]] end)
IO.puts("JSON" <> Jason.encode!(rows))
''')
    return [[(text, datetime.fromisoformat(at)) for text, at in r] for r in rows]


def wait_paths(n):
    for _ in range(20):
        got = paths()
        if len(got) >= n:
            return got
        time.sleep(1)
    return paths()


def gap(path):
    """Seconds from the announcement's step to the next one, and that one's text."""
    i = next(i for i, (text, _) in enumerate(path) if text.startswith("Heard the announcement"))
    return (path[i + 1][1] - path[i][1]).total_seconds(), path[i + 1][0]


do, ua = lab.sipua(SSH)
try:
    for i, n in enumerate(["101", "102"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"],
               password=S["exts"][n]["pw"], mode="answer")
        check(f"{n} registers", r["status"] == "200", r["status"])

    # 1. Not skippable: a key changes nothing; 102 after the whole recording.
    r = lab.recorded_call(SSH, do, "p101", DID, f"{TMP}/ann-1.wav")
    check("101 calls the number: answered by the announcement", r["status"] == "200", r["status"])
    time.sleep(1)
    do(cmd="dtmf", dialog=r["dialog"], digits="5")
    time.sleep(SECONDS + 4)
    do(cmd="bye", dialog=r["dialog"])
    audio = lab.audio_samples(subprocess.run(SSH + [f"sudo cat {TMP}/ann-1.wav"], capture_output=True, check=True).stdout)
    _, like = lab.find_clip(audio, CLIP[:-800])
    check("the caller hears the recording", like >= 0.7, f"likeness {like:.2f}")
    got = wait_paths(1)
    texts = [t for t, _ in got[0]] if got else []
    check("the path: the number, the announcement, then 102 answering",
          texts[:3] == [f"Came in on {DID}", "Heard the announcement Moved", "Rang 102: answered"], texts)
    seconds, _ = gap(got[0]) if got else (0, "")
    check(f"a key did not cut it short (102 rang after {seconds:.1f} s of a {SECONDS:.1f} s recording)",
          seconds >= SECONDS, seconds)

    # 2. Skippable, hang up after it: a key ends it at once and the call ends.
    change('{:ok, _} = Core.update_announcement(s, a, %{skippable: true, next_type: "hangup"}, {:system, "lab"})')
    r = do(cmd="call", **{"from": "p101"}, to=DID, wait=10, hold=True)
    time.sleep(1)
    do(cmd="dtmf", dialog=r["dialog"], digits="5")
    time.sleep(SECONDS + 3)
    got = wait_paths(2)
    seconds, then = gap(got[1]) if len(got) > 1 else (99, "")
    check(f"skippable: a key ended it after {seconds:.1f} s, then the call ended ({then})",
          seconds < SECONDS and len(got[1]) == 3, [t for t, _ in got[1]] if len(got) > 1 else got)

    # 3. Its recording removed: straight on to 102.
    change(f'''{{:ok, _}} = Core.update_announcement(s, a, %{{next_type: "extension", next_id: "{S["exts"]["102"]["id"]}"}}, {{:system, "lab"}})
{{:ok, _}} = QPBX.Telephony.delete_prompt(s, "{S["prompt"]}", {{:system, "lab"}})''')
    r = do(cmd="call", **{"from": "p101"}, to=DID, wait=10, hold=True)
    time.sleep(2)
    do(cmd="bye", dialog=r.get("dialog"))
    got = wait_paths(3)
    seconds, then = gap(got[2]) if len(got) > 2 else (99, "")
    check(f"its recording removed: straight on to 102 ({then} after {seconds:.1f} s)",
          then == "Rang 102: answered" and seconds < 1, seconds)
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

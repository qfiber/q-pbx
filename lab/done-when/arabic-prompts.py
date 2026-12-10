#!/usr/bin/env python3
"""#12 lab check: what an Arabic company's callers hear, with real calls.

<folder> holds the Arabic recordings (8 kHz WAV, the names QPBX.Telephony.Voice plays). They are
put on the server and Arabic switched on for the run, unless the package has them already. A
throwaway tenant then makes real calls; each is recorded as the caller hears it and the expected
recordings are looked for in it, in order (by correlation, so any voice will do): the echo test, a
mailbox's greeting, the mailbox menu (the counts, a message's number, date and caller), a blocked
number, a place in a queue and a conference room that waits for its moderator.

usage: arabic-prompts.py <vm-ip> <folder>
"""
import io
import os
import subprocess
import sys
import time
from datetime import datetime
from zoneinfo import ZoneInfo

import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM, FOLDER = sys.argv[1], sys.argv[2]
SSH = lab.ssh_to(VM)
SLUG = f"arp-{RUN}"
TMP = "/run/qpbx-media"
SOUNDS = "/usr/share/qpbx/sounds/ar"


def app(code):
    return lab.app(SSH, code)


CLEANUP = f'''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "arp-"), do: QPBX.Telephony.delete_tenant(t, {{:system, "lab"}})
for f <- Path.wildcard("{TMP}/arp-*.wav"), do: File.rm(f)
'''


def samples(data):
    """A WAV's audio as 8 kHz mono floats."""
    raw = subprocess.run(["sox", "-t", "wav", "-", "-t", "raw", "-e", "signed", "-b", "16", "-r", "8000", "-c", "1", "-"],
                         input=data, capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype="<i2").astype(float)


def find(audio, name, start):
    """Where recording `name` is in the audio from sample `start` on: (its end, likeness 0 to 1).
    `~name`, the first one after a key press: its last third only, since FreeSWITCH's recording
    (not the caller's audio) misses what is said while the phone still sends the key."""
    with open(os.path.join(FOLDER, f"{name.lstrip('~')}.wav"), "rb") as f:
        clip = samples(f.read())
    if name.startswith("~"):
        clip = clip[len(clip) * 2 // 3:]
    rest = audio[start:]
    if len(rest) < len(clip):
        return start, 0
    n = len(rest) + len(clip)
    hits = np.fft.irfft(np.fft.rfft(rest, n) * np.conj(np.fft.rfft(clip, n)), n)[: len(rest) - len(clip) + 1]
    power = np.cumsum(np.concatenate([[0], rest**2]))
    energy = np.sqrt((power[len(clip):] - power[:-len(clip)]).clip(1)) * np.sqrt((clip**2).sum())
    like = hits / np.maximum(energy, np.sqrt((clip**2).sum()) * 100)
    # The first place almost as good as the best: the same word may come again later.
    at = int(np.argmax(like >= max(0.7, like.max() - 0.05)))
    return start + at + int(len(clip) * 0.9), float(like[at])


def heard(call, names, title):
    audio = samples(subprocess.run(SSH + [f"sudo cat {TMP}/arp-{call}.wav"], capture_output=True, check=True).stdout)
    at, marks = 0, []
    for name in names:
        at, like = find(audio, name, at)
        marks.append(f"{name} {like:.2f}")
        if like < 0.7:
            break
    check(title, len(marks) == len(names) and like >= 0.7, ", ".join(marks))


do, ua = lab.sipua(SSH)
calls = []


def call(phone, to, name):
    """Calls and records what `phone` hears from its first moment, into arp-<name>.wav."""
    rec = subprocess.Popen(SSH + ["sudo /usr/local/sbin/qpbx rpc " + lab.shlex.quote(f'''
alias QPBX.Telephony.ESL.Connection
Enum.find(1..300, fn _ ->
  {{:ok, l}} = Connection.api("127.0.0.1", "show channels as json")
  row = Enum.find(Jason.decode!(l)["rows"] || [], &(&1["cid_num"] =~ "{phone[1:]}" and &1["direction"] == "inbound"))
  if row, do: Connection.api("127.0.0.1", "uuid_record #{{row["uuid"]}} start {TMP}/arp-{name}.wav"), else: (Process.sleep(30); false)
end)''')], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(3)  # the rpc client's own start
    r = do(cmd="call", **{"from": phone}, to=to, wait=15, hold=True)
    rec.wait()
    if r.get("dialog"):
        calls.append(r["dialog"])
    return r


def end(r):
    do(cmd="bye", dialog=r["dialog"])
    time.sleep(1)


before = app('IO.puts("JSON" <> Jason.encode!(Application.get_env(:qpbx, :voice_languages)))')
put = "ar" not in before
if put:
    tar = io.BytesIO(subprocess.run(["tar", "-C", FOLDER, "-cf", "-", "."], capture_output=True, check=True).stdout)
    subprocess.run(SSH + [f"sudo install -d {SOUNDS}/8000 && sudo tar -C {SOUNDS}/8000 --no-same-owner -xf - && sudo chmod -R a+rX {SOUNDS}"],
                   input=tar.getvalue(), check=True)
    app('Application.put_env(:qpbx, :voice_languages, ["en", "ar"])\nIO.puts("JSON1")')

try:
    S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "ar", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ~w(101 102), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n, no_answer_seconds: 5}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, _}} = QPBX.Telephony.save_mailbox(s, exts["102"].id, %{{pin: "4831"}}, u)
{{:ok, _}} = Core.create_dial_rule(s, %{{target_type: "tenant", action: "block", pattern: "00."}}, a)
{{:ok, _}} = Core.create_queue(s, %{{name: "Support", number: "600", ring_seconds: 20, announce_seconds: 20, members: [%{{extension_id: exts["102"].id}}]}}, a)
{{:ok, _}} = Core.set_agent_status(s, exts["102"].id, %{{status: "paused", reason: "lunch"}}, a)
{{:ok, _}} = Core.create_conference(s, %{{name: "Board", number: "700", pin: "4826", moderator_pin: "9371", wait_for_moderator: true}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts}}))
''')
    time.sleep(8)  # Kamailio reloads domains and credentials
    for i, n in enumerate(["101", "102"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"], password=S["exts"][n]["pw"], mode="ring")
        check(f"{n} registers", r["status"] == "200", r["status"])

    r = call("p101", "*43", "echo")
    time.sleep(9)
    end(r)
    heard("echo", ["echo_test"], "*43: the echo test's explanation")

    r = call("p101", "102", "leave")
    time.sleep(22)
    now = datetime.now(ZoneInfo("Asia/Jerusalem"))
    do(cmd="audio", dialog=r["dialog"], seconds=4)
    end(r)
    heard("leave", ["vm_person", "n-1", "n-0", "n-2", "vm_not_available", "vm_record_message"],
          "an unanswered call: extension 1 0 2 is not available, record a message")

    r = call("p102", "*97", "menu")
    time.sleep(7)
    do(cmd="dtmf", dialog=r["dialog"], digits="4831#")
    time.sleep(9)
    do(cmd="dtmf", dialog=r["dialog"], digits="1")
    time.sleep(35)
    end(r)
    heard("menu", ["vm_enter_pin", "~vm_count_new", "n-1", "vm_listen_new", "vm_press", "n-1"],
          "*97: the PIN, one new message, the main menu")
    heard("menu", ["~vm_message_number", "n-1", "vm_received", "today", f"hour-{(now.hour - 1) % 12 + 1}",
                   "am" if now.hour < 12 else "pm", "vm_from", "n-1", "n-0", "n-1", "vm_delete", "vm_press", "n-7"],
          "…the message's number, date and caller, then its keys")

    call("p101", "0012125550100", "blocked")
    time.sleep(3)
    heard("blocked", ["not_have_permission"], "a blocked number: no permission")

    r = call("p101", "600", "queue")
    time.sleep(10)
    end(r)
    heard("queue", ["queue_position", "n-1"], "a queue: first in line")

    r = call("p101", "700", "room")
    time.sleep(7)
    do(cmd="dtmf", dialog=r["dialog"], digits="4826#")
    time.sleep(9)
    end(r)
    heard("room", ["conf_enter_pin", "conf_starts_shortly"], "a conference room: the PIN, then the wait for the moderator")
finally:
    for d in calls:
        try:
            do(cmd="bye", dialog=d)
        except Exception:  # noqa: BLE001 - a call the server already ended
            pass
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')
    if put:
        app('Application.put_env(:qpbx, :voice_languages, ["en"])\nIO.puts("JSON1")')
        lab.run(SSH, f"sudo rm -rf {SOUNDS}")

print(f"\n{sum(results)} passed, {len(results) - sum(results)} failed")
sys.exit(0 if all(results) else 1)

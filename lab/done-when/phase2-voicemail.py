#!/usr/bin/env python3
"""Phase 2 (2-7) checks: voicemail with real calls.

Extension 101 calls 102, which rings and is not answered: 102's mailbox answers, the caller
talks (a tone) and hangs up. Then the message is checked (encrypted on disk, nothing left in
tmpfs, the email built with the audio, 102's voicemail light on), 102 dials *97 (wrong PIN
three times: hung up, message kept; then the right PIN: hears it and deletes it with 7, light
off), and a custom greeting is played from a decrypted temporary copy that is removed again.

usage: phase2-voicemail.py <vm-ip>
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


def ssh(cmd):
    return lab.run(SSH, cmd).stdout


def app(code):
    return lab.app(SSH, code)


do, ua = lab.sipua(SSH)


def call(frm, to, **kw):
    return do(cmd="call", **{"from": frm, "to": to}, **kw)


def mwi_states(name="p102"):
    return [n["state"] for n in do(cmd="notifies", name=name)["notifies"] if n["event"] == "message-summary"]


SLUG = f"vm-{RUN}"
CLEANUP = '''
alias QPBX.Core
a = {:system, "lab"}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "vm-"), do: QPBX.Repo.delete!(t)
for p <- Core.list_plans(), String.starts_with?(p.name, "vm-"), do: QPBX.Repo.delete!(p)
'''
COUNT = f'''
t = Enum.find(QPBX.Core.list_tenants(), &(&1.slug == "{SLUG}"))
IO.puts("JSON" <> Jason.encode!(Map.values(QPBX.Telephony.voicemail_counts(t.id)) |> Enum.map(&Tuple.to_list/1)))
'''

setup = app(CLEANUP + f'''
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}"}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
pw = for n <- ~w(101 102), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n, no_answer_seconds: 5}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, pw}}
end
e102 = Enum.find(Core.list_extensions(s), &(&1.number == "102"))
{{:ok, _}} = QPBX.Telephony.save_mailbox(s, e102.id, %{{pin: "4831", email: "vm@x.test"}}, u)
# A second device of 102 with a label: it logs in as 102-desk and watches its own login.
{{:ok, _, desk_pw}} = QPBX.Core.add_device(s, e102, %{{label: "desk", kind: "desk_phone"}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: Map.put(pw, "102-desk", desk_pw), tid: t.id, ext: e102.id}}))
''')
time.sleep(8)  # Kamailio reloads domains and credentials

try:
    for name, ip, user in [("p101", "127.0.0.50", "101"), ("p102", "127.0.0.51", "102")]:
        r = do(cmd="phone", name=name, ip=ip, user=user, domain=setup["domain"], password=setup["pw"][user], mode="ring")
        check(f"phone {user} registers", r["status"] == "200", r["status"])
    check("102 subscribes to its voicemail light", do(cmd="subscribe", **{"from": "p102"}, target="102", event="message-summary")["status"] in ("200", "202"))
    r = do(cmd="phone", name="p102desk", ip="127.0.0.52", user="102-desk", domain=setup["domain"], password=setup["pw"]["102-desk"], mode="ring")
    check("…and so does 102-desk, a labelled device, watching its own login",
          r["status"] == "200" and do(cmd="subscribe", **{"from": "p102desk"}, target="102-desk", event="message-summary")["status"] in ("200", "202"))
    time.sleep(1)
    mwi_states()

    # Leave a message: 102 rings 5 s, then voicemail answers; 5 s of talking after its tone.
    started = time.time()
    r = call("p101", "102", hold=True, wait=20)
    check("an unanswered call is answered by 102's mailbox", r["status"] == "200", f"{r['status']} after {time.time() - started:.0f}s")
    if r.get("dialog"):
        time.sleep(12.5)  # the 1 s pause, "The person at extension 1 0 2 is not available..." (10.2 s) and the tone
        do(cmd="audio", dialog=r["dialog"], seconds=5)
        do(cmd="bye", dialog=r["dialog"])
    time.sleep(3)
    counts = app(COUNT)
    check("the message is stored (1 new)", counts == [[1, 0]], str(counts))
    # A company's hold music stays decrypted there on purpose (one copy for every call).
    left = [f for f in ssh("sudo ls -A /run/qpbx-media").split() if not f.startswith("hold-")]
    check("no plain audio left in tmpfs (besides the hold music copy)", left == [], " ".join(left))
    msg = app(f'''
t = Enum.find(QPBX.Core.list_tenants(), &(&1.slug == "{SLUG}"))
[{{v, _}}] = QPBX.Telephony.list_voicemails(QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t))))
import Ecto.Query
job = QPBX.Repo.one!(from(j in Oban.Job, where: j.worker == "QPBX.Notify.VoicemailEmail" and fragment("?->>'email' = 'vm@x.test'", j.args), order_by: [desc: j.id], limit: 1))
{{:ok, email}} = QPBX.Notify.VoicemailEmail.build(job.args)
att = Enum.find(email.attachments, &(&1.filename == "voicemail.mp3"))
IO.puts("JSON" <> Jason.encode!(%{{file: v.file_key, duration: v.duration, caller: v.caller_number, subject: email.subject, size: byte_size(att.data), mp3: binary_part(att.data, 0, 3) == "ID3" or :binary.first(att.data) == 0xFF}}))
''')
    head = ssh(f"sudo head -c 4 /var/lib/qpbx/{msg['file']}")
    check("on disk it is encrypted (no MP3 header)", head == "QPS1", f"header {head!r}")
    check("the message is about 5 seconds long, from 101", 4 <= msg["duration"] <= 6 and msg["caller"] == "101", str(msg))
    check("the email is built with the MP3 attached", msg["mp3"] and msg["size"] > 1000 and "101" in msg["subject"], f"{msg['subject']}, {msg['size']} bytes")
    states = mwi_states()
    check("102's voicemail light goes on", "yes" in states, str(states))
    desk = mwi_states("p102desk")
    check("…on 102-desk too (the extension's mailbox)", "yes" in desk, str(desk))

    # *97 with a wrong PIN three times: hung up, the message stays.
    r = call("p102", "*97", hold=True)
    if r.get("dialog"):
        for _ in range(3):
            time.sleep(3)
            do(cmd="dtmf", dialog=r["dialog"], digits="1111#")
        time.sleep(4)
        bye = do(cmd="bye", dialog=r["dialog"])["status"]
        check("*97: three wrong PINs and the system hangs up (our BYE finds no call)", bye != "200", bye)
    check("…and the message is still there", app(COUNT) == [[1, 0]])

    # *97 with the right PIN: hears the message and deletes it with 7.
    r = call("p102", "*97", hold=True)
    check("*97 answers", r["status"] == "200", r["status"])
    if r.get("dialog"):
        time.sleep(3)
        do(cmd="dtmf", dialog=r["dialog"], digits="4831#")
        # "You have 1 new message", the main menu: 1 for new messages.
        time.sleep(4)
        do(cmd="dtmf", dialog=r["dialog"], digits="1")
        # "Message 1, received today at ..., from 1 0 1", the message (~5 s), the options; 5 repeats
        # it (the session passes 30 s, where FreeSWITCH's park timer once hung up), 7 deletes.
        time.sleep(20)
        do(cmd="dtmf", dialog=r["dialog"], digits="5")
        time.sleep(20)
        do(cmd="dtmf", dialog=r["dialog"], digits="7")
        time.sleep(5)
        bye = do(cmd="bye", dialog=r["dialog"])["status"]
        check("*97: still connected after 50 s (\"no more messages\", the main menu)", bye == "200", bye)
    time.sleep(2)
    check("*97 with the right PIN: the message is deleted with 7", app(COUNT) in ([], [[0, 0]]), str(app(COUNT)))
    states = mwi_states()
    check("102's voicemail light goes off", states[-1:] == ["no"], str(states))
    gone = ssh(f"sudo test -e /var/lib/qpbx/{msg['file']} && echo yes || echo no").strip()
    check("the deleted message's file is gone", gone == "no", msg["file"])

    # 101 has no mailbox: *97 answers and says "this feature is not available" (it was refused
    # as an unknown number, which phones showed as 404).
    r = call("p101", "*97", hold=True)
    check("*97 without a mailbox is answered (a message, not 404)", r["status"] == "200", r["status"])
    if r.get("dialog"):
        time.sleep(4)
        do(cmd="bye", dialog=r["dialog"])
    played = ssh("sudo grep -c 'playback(file_string://ivr/ivr-this_feature.wav!voicemail/vm-not_available.wav)' /var/log/freeswitch/freeswitch.log").strip()
    check("…and plays \"this feature is not available\"", played not in ("", "0"), played)

    # 101 has no mailbox: *97 answers and says "this feature is not available" (it was refused
    # as an unknown number, which phones showed as 404).
    r = call("p101", "*97", hold=True)
    check("*97 without a mailbox is answered (a message, not 404)", r["status"] == "200", r["status"])
    if r.get("dialog"):
        time.sleep(4)
        do(cmd="bye", dialog=r["dialog"])
    played = ssh("sudo grep -c 'playback(file_string://ivr/ivr-this_feature.wav!voicemail/vm-not_available.wav)' /var/log/freeswitch/freeswitch.log").strip()
    check("…and plays \"this feature is not available\"", played not in ("", "0"), played)

    # A custom greeting (a WAV) is played from a temporary decrypted copy, removed afterwards.
    app(f'''
t = Enum.find(QPBX.Core.list_tenants(), &(&1.slug == "{SLUG}"))
u = hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t))
:ok = QPBX.Telephony.put_greeting(QPBX.Core.scope_for(u), "{setup['ext']}", "unavailable", File.read!("/usr/share/qpbx/sounds/en/us/callie/voicemail/8000/vm-goodbye.wav"), u)
IO.puts("JSON{{}}")
''')
    r = call("p101", "102", hold=True, wait=20)
    time.sleep(2)
    during = ssh("sudo ls -A /run/qpbx-media").split()
    if r.get("dialog"):
        time.sleep(3)
        do(cmd="bye", dialog=r["dialog"])
    time.sleep(2)
    after = [f for f in ssh("sudo ls -A /run/qpbx-media").split() if not f.startswith("hold-")]
    check("a custom greeting plays from a decrypted temporary copy", any(f.endswith(".wav") for f in during), " ".join(during))
    check("…removed when the call ends", after == [], " ".join(after))
    check("a hang-up during the greeting leaves no message", app(COUNT) in ([], [[0, 0]]), str(app(COUNT)))
    # A phone over TLS with sips: URIs (Grandstream): its ACK reaches FreeSWITCH (once lost: the
    # call dropped at 32 s), and its hang-up is answered.
    tool = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools", "sips_call.py")
    out = subprocess.run([sys.executable, tool, VM, "102-desk", setup["domain"], setup["pw"]["102-desk"]],
                         capture_output=True, text=True, timeout=60).stdout
    check("a sips: phone over TLS: the 200 OK comes once (the ACK reached FreeSWITCH), the BYE is answered",
          "REGISTER 200" in out and "received 1 time(s)" in out and "BYE -> SIP/2.0 200" in out, out.replace("\n", " | "))
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON{}")')

failed = results.count(False)
print(f"\n{len(results) - failed} passed, {failed} failed.")
sys.exit(1 if failed else 0)

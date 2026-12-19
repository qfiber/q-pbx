#!/usr/bin/env python3
"""#59 lab check: the company told of an emergency call.

A throwaway tenant with extensions 101 (its user is the company's admin), 102 and 103
(which may listen), a phone each,
a location "HQ" (the default, with the company's number to call back), carrier A as a test
carrier answering emergency 100. The company's alert webhook (category Emergency calls) and the
push gateway are the HTTPS receiver on the backup VM; email goes to the lab's mail catcher there.
103 listens to 101's call with 102; 101 calls 100: the carrier answers and 103 is cut off. Nobody can
listen to it: not 103 with the feature code, nor the portal. With the emergency call up 101 calls
102 (what its phone's conference button joins), and 103 cannot listen to 102 either. The admin gets the alert by email (critical, the location
and the call-back number), as a push through the gateway, in the portal, and the alert webhook;
`call.emergency` reaches an event webhook. The portal can neither hang up nor transfer those calls, and
with the company recording every call they are not recorded, until the platform turns that on.

usage: emergency-notice.py <vm-ip> <backup-ip>
"""
import email
import json
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM, RX = sys.argv[1], sys.argv[2]
HERE = os.path.dirname(os.path.abspath(__file__))
SSH = lab.ssh_to(VM)
RX_SSH = lab.ssh_to(RX)
PORT, SMTP, MAILDIR = 18443, 2525, "/tmp/qpbx-mail"
SLUG = f"em-{RUN}"
DID = "+97248009059"


def app(code):
    return lab.app(SSH, code)


def rx(cmd):
    return subprocess.run(RX_SSH + [cmd], capture_output=True, text=True).stdout


def mails():
    out = []
    for n in rx(f"ls {MAILDIR} 2>/dev/null").split():
        rcpt, _, rest = rx(f"cat {MAILDIR}/{n}").partition("\n")
        msg = email.message_from_string(rest)
        part = next((p for p in msg.walk() if p.get_content_type() == "text/plain"), msg)
        subject = str(email.header.make_header(email.header.decode_header(msg["Subject"])))
        out.append({"to": rcpt.split(": ", 1)[1], "subject": subject, "body": (part.get_payload(decode=True) or b"").decode(errors="replace")})
    return out


def wait(fun, secs=30):
    end = time.time() + secs
    while time.time() < end:
        v = fun()
        if v:
            return v
        time.sleep(1)
    return fun()


CLEANUP = '''
alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "em-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "em-") do
  for e <- Core.list_emergency_routes(), e.trunk_id == old.id, do: Core.delete_emergency_route(p, e.id, a)
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
'''

seen_hooks, stop_receiver = lab.https_receiver(RX, PORT)
with open(os.path.join(HERE, "..", "tools", "smtp_sink.py")) as f:
    subprocess.run(RX_SSH + ["cat > /tmp/qpbx-smtp-sink.py"], input=f.read(), text=True, check=True)
rx("pkill -f qpbx-smtp-sink.py")
smtp = subprocess.Popen(RX_SSH + [f"rm -rf {MAILDIR}; exec python3 -u /tmp/qpbx-smtp-sink.py {SMTP} {MAILDIR}"])

BEFORE = app('IO.puts("JSON" <> Jason.encode!(Map.take(QPBX.Core.platform_settings(), [:push_provider, :push_url, :push_notifications, :record_emergency_calls])))')


def restore():
    app(CLEANUP + f'''
{{:ok, _}} = Core.update_platform_settings(%{{push_provider: {json.dumps(BEFORE["push_provider"])}, push_url: {json.dumps(BEFORE["push_url"])}, push_notifications: {str(BEFORE["push_notifications"]).lower()}, record_emergency_calls: {str(BEFORE["record_emergency_calls"]).lower()}}}, a)
IO.puts("JSON{{}}")
'''.replace("null", "nil"))


def stop_helpers():
    stop_receiver()
    smtp.terminate()
    rx(f"pkill -f qpbx-smtp-sink.py; rm -rf /tmp/qpbx-smtp-sink.py {MAILDIR}")


try:
    S = app(CLEANUP + f'''
{{:ok, _}} = Core.update_platform_settings(%{{push_provider: "gateway", push_url: "https://{RX}:{PORT}/push", push_notifications: true}}, a)
base = hd(Core.list_plans())
plan = Enum.find(Core.list_plans(), &(&1.name == "em-lab")) || elem(Core.create_plan(%{{name: "em-lab", max_extensions: 10, features: Map.put(base.features || %{{}}, "recording", true)}}, a), 1)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "admin-{RUN}@acme.test", name: "Admin"}}, "tenant_admin", a)
s = Core.scope_for(u)
pw = for n <- ~w(101 102 103), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _d, pw}} = Core.add_device(s, e, %{{label: "desk", kind: "desk_phone"}}, a)
  {{n, %{{pw: pw, id: e.id}}}}
end
{{:ok, _}} = Core.set_user_extension(s, u.id, pw["101"].id, a)
{{:ok, _}} = Core.put_push_settings(s, %{{push_token: "meow_pbx_lab"}}, a)
{{:ok, ta}} = Core.create_trunk(p, %{{name: "em-A-{RUN}", auth_mode: "ip", addresses: [%{{host: "127.0.0.30", port: 5090}}]}}, a)
{{:ok, _}} = Core.create_did(p, %{{number: "{DID}", trunk_id: ta.id, tenant_id: t.id}}, a)
for e <- Core.list_emergency_routes(), e.number == "100", do: Core.delete_emergency_route(p, e.id, a)
{{:ok, _}} = Core.create_emergency_route(p, %{{number: "100", trunk_id: ta.id}}, a)
{{:ok, _}} = Core.set_recording_policy(s, "tenant", nil, "always", a)
{{:ok, _}} = Core.create_location(s, %{{name: "HQ", country: "IL", city: "Haifa", street: "Herzl", house_number: "10", is_default: true, callback_number: "{DID}"}}, a)
{{:ok, _}} = Core.update_extension(s, Core.get_extension!(s, pw["103"].id), %{{may_listen: true}}, a)
{{:ok, _, _}} = QPBX.Notify.create_alert_channel(s, %{{kind: "webhook", address: "https://{RX}:{PORT}/alert", categories: ["emergency"], min_severity: "info"}}, a)
{{:ok, _, _}} = QPBX.Integrations.create_webhook(s, %{{url: "https://{RX}:{PORT}/event", event_types: ["call.emergency"]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, tenant: t.id, user: u.id, e103: pw["103"].id, email: u.email, pw: Map.new(pw, fn {{n, v}} -> {{n, v.pw}} end)}}))
''')
except BaseException:
    stop_helpers()
    restore()
    raise
time.sleep(8)  # Kamailio takes the new domain, logins and trunk (one reload per 5 s at most)

do, ua = lab.sipua(SSH)


def hears(dialog, name):
    """Loud packets `name` hears while `dialog` speaks for 2 seconds (about 100 if it all arrives)."""
    do(cmd="heard", name=name)
    do(cmd="audio", dialog=dialog, seconds=2)
    time.sleep(0.3)
    return do(cmd="heard", name=name)["heard"]


def portal(code):
    app(f's = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}\n{code}\nIO.puts("JSON{{}}")')


def audited(action):
    return app(f'IO.puts("JSON" <> Jason.encode!(Enum.count(QPBX.Core.list_audit_logs(tenant_id: "{S["tenant"]}"), &(&1.action == "{action}"))))')


def calls():
    """101's live calls (not the listener's)."""
    return app(f'''
s = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}
l = for c <- QPBX.Telephony.list_live_calls(s), c.from == "101", do: Map.take(c, [:call_id, :to, :recording])
IO.puts("JSON" <> Jason.encode!(l))''')


def control():
    """What the portal's hang up and transfer answer for each of them."""
    return app(f'''
s = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}
a = {{:system, "lab"}}
said = fn {{:error, e}} -> inspect(e) |> String.trim_leading(":"); ok -> inspect(ok) end
l = for c <- QPBX.Telephony.list_live_calls(s), c.from == "101" do
  %{{to: c.to, recording: c.recording, hangup: said.(QPBX.Telephony.hangup_call(s, c.call_id, a)), transfer: said.(QPBX.Telephony.transfer_call(s, c.call_id, "103", a))}}
end
IO.puts("JSON" <> Jason.encode!(l))''')


def recorded(to):
    return app(f'''
s = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}
IO.puts("JSON" <> Jason.encode!(Enum.count(QPBX.Telephony.list_recordings(s, %{{}}), &(&1.to == "{to}"))))''')


def listened():
    return audited("call.listen")


def ended():
    return audited("call.listen_ended")


try:
    for i, n in enumerate(["101", "102", "103"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{20 + i}", user=f"{n}-desk", domain=S["domain"], password=S["pw"][n])
        check(f"phone {n} registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="A", ip="127.0.0.30", port=5090, mode="answer")
    for n in ("102", "103"):
        do(cmd="mode", name=f"p{n}", mode="answer")
    first = do(cmd="call", **{"from": "p101", "to": "102"}, hold=True)
    sup = do(cmd="call", **{"from": "p103", "to": "*30101"}, hold=True)
    time.sleep(1)
    check("before: 101's call is recorded", any(c["recording"] for c in calls()), calls())
    check("before: 103 listens to 101's call with 102", first["status"] == "200" and hears(first["dialog"], "p103") > 30, [first["status"], sup["status"]])
    seen_hooks()
    rx(f"rm -f {MAILDIR}/*")

    r = do(cmd="call", **{"from": "p101", "to": "100", "hold": True})
    a = do(cmd="seen", name="A")["seen"]
    check("101 calls emergency 100: the carrier answers", r["status"] == "200" and a, r["status"])
    check("the listener is cut off", wait(lambda: ended() == 1, 5), ended())
    check("…and hears 101's other call no more", hears(first["dialog"], "p103") < 5)
    check("the emergency call's audio reaches no listener", hears(r["dialog"], "p103") < 5)

    no = do(cmd="call", **{"from": "p103", "to": "*30101", "wait": 8})
    check("103 cannot listen to it (*30101)", no["status"] != "200", no["status"])
    portal(f'QPBX.Telephony.listen(s, "{S["e103"]}", "101", "listen", {{:system, "lab"}})')
    time.sleep(3)
    check("nor can the portal", hears(r["dialog"], "p103") < 5 and listened() == 1, listened())

    live = control()
    check("nor hang up or transfer either of 101's calls", len(live) == 2 and all(c["hangup"] == c["transfer"] == "emergency_call" for c in live), live)
    check("neither is being recorded", live and not any(c["recording"] for c in live), live)

    do(cmd="bye", dialog=first["dialog"])
    time.sleep(1)
    added = do(cmd="call", **{"from": "p101", "to": "102"}, hold=True)
    check("with it up, 101 calls 102 to add them", added["status"] == "200", added["status"])
    no = do(cmd="call", **{"from": "p103", "to": "*30102", "wait": 8})
    check("103 cannot listen to 102 either", no["status"] != "200", no["status"])
    do(cmd="bye", dialog=added["dialog"])
    do(cmd="bye", dialog=r["dialog"])

    hooks = []

    def all_three():
        hooks.extend(seen_hooks())
        return {"/push", "/alert", "/event"} <= {x["path"] for x in hooks}

    wait(all_three, 30)
    paths = [x["path"] for x in hooks]
    event = [json.loads(x["body"]) for x in hooks if x["path"] == "/event"]
    alert = [json.loads(x["body"]) for x in hooks if x["path"] == "/alert"]
    push = [json.loads(x["body"]) for x in hooks if x["path"] == "/push"]
    check("the event webhook gets call.emergency with the location and call-back number",
          event and event[0]["type"] == "call.emergency" and event[0]["data"]["location"]["name"] == "HQ" and event[0]["data"]["callback_number"] == DID, event or paths)
    check("the alert webhook gets the emergency alert, critical",
          alert and alert[0]["alert"]["kind"] == "emergency_call" and alert[0]["alert"]["severity"] == "critical", alert or paths)
    check("a push to the admin's extension through the gateway",
          push and push[0].get("extension") == "101" and "Emergency call" in push[0]["notification"]["title"], push or paths)

    inbox = wait(lambda: [m for m in mails() if m["to"] == S["email"]], 30)
    # Values are isolated for right-to-left text (U+2068, U+2069).
    plain = str.maketrans("", "", "\u2068\u2069")
    body = inbox[0]["body"].translate(plain) if inbox else ""
    check("the admin's email: the caller, the location, the call-back number",
          inbox and inbox[0]["subject"].translate(plain).startswith("[Critical] Emergency call from 101") and "Herzl 10" in body and DID in body,
          [m["subject"] for m in inbox] if inbox else "no email")
    unread = app(f'IO.puts("JSON" <> Jason.encode!(QPBX.Notify.unread_count(QPBX.Core.get_user("{S["user"]}"))))')
    check("and in the portal (the bell)", unread >= 1, unread)
    check("nobody listened after it started", listened() == 1, listened())

    time.sleep(5)
    check("no recording of it is kept", recorded("100") == 0, recorded("100"))
    check("only the part of the first call before it", recorded("102") == 1, recorded("102"))
    app('{:ok, _} = QPBX.Core.update_platform_settings(%{record_emergency_calls: true}, {:system, "lab"})\nIO.puts("JSON{}")')
    r = do(cmd="call", **{"from": "p101", "to": "100", "hold": True})
    hears(r["dialog"], "p103")
    live = control()
    check("turned on: recorded, still not to be hung up", live and live[0]["recording"] and live[0]["hangup"] == "emergency_call", live)
    do(cmd="bye", dialog=r["dialog"])
    check("…and kept", wait(lambda: recorded("100") == 1, 20), recorded("100"))
finally:
    ua.stdin.close()
    stop_helpers()
    restore()

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if passed == len(results) else 1)

#!/usr/bin/env python3
"""#71 lab check: a company's call settings on real calls, each change used by the next call.

A throwaway tenant: 101's recording before an outside call cut at 10 seconds, then at 60 (a
34-second one heard whole); a message to 102's mailbox ended by its longest length, then by a
silence of 2 seconds; a key in a menu taken after 1 second, then after 7; *97 hanging up after one
wrong PIN.

usage: call-settings.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"cs-{RUN}"
DID = f"+97237{int(time.time()) % 1000000:06d}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "cs-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
for old <- Core.list_trunks(p), String.starts_with?(old.name, "cs-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, {:system, "lab"})
  Core.delete_trunk(p, old, {:system, "lab"})
end
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ~w(101 102 103), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
for n <- ~w(101 102), do: {{:ok, _}} = QPBX.Telephony.save_mailbox(s, exts[n].id, %{{pin: "4831"}}, u)
n = 8000 * 34 * 2
wav = <<"RIFF", (36 + n)::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16, 1::little-16,
  8000::little-32, 16000::little-32, 2::little-16, 16::little-16, "data", n::little-32>> <> :binary.copy(<<0, 0>>, div(n, 2))
{{:ok, long}} = QPBX.Telephony.upload_prompt(s, "Long", wav, a)
{{:ok, _}} = Core.update_extension(s, Core.get_extension!(s, exts["101"].id), %{{announce_prompt_id: long.id}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "127.0.0.36", port: 5096}}]}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "all", prefixes: [], destination_class: "local", trunk_ids: [trunk.id]}}, a)
{{:ok, m}} = Core.create_ivr(s, %{{name: "Main", timeout_seconds: 10, attempts: 1, direct_dial: true, options: [%{{key: "1", type: "extension", id: exts["103"].id}}]}}, a)
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "ivr", destination_id: m.id}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, tenant: t.id}}))
''')
SCOPE = f'%QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}'

do, ua = lab.sipua(SSH)


def settings(**values):
    pairs = ", ".join(f"{k}: {v}" for k, v in values.items())
    app(f'{{:ok, _}} = QPBX.Core.save_call_settings({SCOPE}, %{{{pairs}}}, {{:system, "lab"}})\nIO.puts("JSON1")')


def call(to, wait=20):
    start = time.time()
    r = do(cmd="call", **{"from": "p101"}, to=to, wait=wait, hold=True)
    return r, time.time() - start


def hang_up(r):
    return do(cmd="bye", dialog=r["dialog"]).get("status") if r.get("dialog") else None


def message(seconds):
    """A message of a `seconds` long tone to 102's mailbox, left alone after it: its length."""
    r, _ = call("102")
    time.sleep(9)  # the greeting and the tone
    do(cmd="audio", dialog=r["dialog"], seconds=seconds)
    time.sleep(14)
    hang_up(r)
    return app(f'''
import Ecto.Query
IO.puts("JSON" <> Jason.encode!(QPBX.Repo.one(from m in QPBX.Telephony.Voicemail.Message, where: m.tenant_id == ^"{S["tenant"]}", order_by: [desc: m.inserted_at], limit: 1, select: [m.id, m.duration])))''')


def key_taken(after):
    """Seconds from the key 1 pressed in the menu until 103's phone rings."""
    r, _ = call(DID)
    time.sleep(2)
    do(cmd="seen", name="p103")
    do(cmd="dtmf", dialog=r["dialog"], digits="1")
    start, took = time.time(), None
    while time.time() - start < after + 6 and took is None:
        if do(cmd="seen", name="p103")["seen"]:
            took = time.time() - start
        time.sleep(0.2)
    hang_up(r)
    return took


try:
    time.sleep(8)  # the new trunk reaches Kamailio's dispatcher
    for i, n in enumerate(["101", "103"]):  # 102 has no phone: its mailbox answers
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"], password=S["exts"][n]["pw"])
        check(f"{n} registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="carrier", ip="127.0.0.36", port=5096, mode="answer")

    settings(announce_max_seconds=10)
    r, took = call("0521234567")
    hang_up(r)
    check("a 34-second recording before connecting, at most 10 seconds", r["status"] == "200" and 10 <= took < 13, f"{r['status']} after {took:.1f} s")
    settings(announce_max_seconds=60)
    r, took = call("0521234567", wait=70)
    hang_up(r)
    check("…at most 60: heard whole, then connected", r["status"] == "200" and 35 <= took < 38, f"{r['status']} after {took:.1f} s")

    # The carrier rings and never answers: how long the caller waits before the call gives up.
    do(cmd="mode", name="carrier", mode="ring")
    for ring in (10, 25):
        settings(outside_ring_seconds=ring)
        r, took = call("0521234567", wait=ring + 15)
        hang_up(r)
        check(f"an outside number not answering gives up after {ring} seconds",
              r["status"] != "200" and ring - 1 <= took < ring + 4, f"{r['status']} after {took:.1f} s")
    do(cmd="mode", name="carrier", mode="answer")

    settings(voicemail_max_seconds=10, voicemail_silence_seconds=30)
    first = message(16)
    check("a message is cut at the longest one, 10 seconds", first and 9 <= first[1] <= 11, first)
    settings(voicemail_max_seconds=180, voicemail_silence_seconds=2)
    second = message(6)
    check("…of 3 minutes: ended by 2 seconds of silence after it", second and second[0] != first[0] and second[1] < 14, second)

    settings(ivr_digit_seconds=1)
    quick = key_taken(1)
    settings(ivr_digit_seconds=7)
    slow = key_taken(7)
    check("a key in a menu is taken after 1 second, then after 7", quick and slow and quick < 3 and 6.5 <= slow < 10, (quick, slow))

    settings(voicemail_pin_tries=1)
    r, _ = call("*97")
    time.sleep(3)
    do(cmd="dtmf", dialog=r["dialog"], digits="1111#")
    time.sleep(8)
    live = app(f'IO.puts("JSON" <> Jason.encode!(length(QPBX.Telephony.list_live_calls({SCOPE}))))')
    check("*97: one wrong PIN ends the call", r["status"] == "200" and live == 0, (r["status"], live))
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

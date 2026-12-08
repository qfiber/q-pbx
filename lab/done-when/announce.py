#!/usr/bin/env python3
"""#29 lab check: a recording played to the called party before connecting, with real calls.

A throwaway tenant: 101 calls an outside number through a test carrier on the server that
answers at once. Without a recording, 101 is connected at once. With 101's recording set (a
4-second prompt), the carrier's leg is answered at once, it hears the prompt, and only then is
101 connected (the caller rang meanwhile); FreeSWITCH played the prompt's file. The call
records keep the carrier's answer time; the caller's leg is answered after the recording.

usage: announce.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"an-{RUN}"
SECONDS = 4


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "an-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
for tr <- Core.list_trunks(p), String.starts_with?(tr.name, "an-"), do: Core.delete_trunk(p, tr, {:system, "lab"})
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e}} = Core.create_extension(s, %{{number: "101", name: "Sales"}}, a)
{{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
n = 8000 * {SECONDS} * 2
wav = <<"RIFF", (36 + n)::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16, 1::little-16,
        8000::little-32, 16000::little-32, 2::little-16, 16::little-16, "data", n::little-32>> <>
      :binary.copy(<<0, 0>>, div(n, 2))
{{:ok, prompt}} = QPBX.Telephony.upload_prompt(s, "Recorded call", wav, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "an-{RUN}", auth_mode: "ip", addresses: [%{{host: "127.0.0.36", port: 5096}}]}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "all", prefixes: [], destination_class: "local", trunk_ids: [trunk.id]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, tenant: t.id, ext: e.id, pw: pw, prompt: prompt.id}}))
''')

do, ua = lab.sipua(SSH)


def call_out():
    """101 calls out; seconds until it is connected, and the dialog (hung up after)."""
    start = time.time()
    r = do(cmd="call", **{"from": "p101"}, to="0521234567", wait=20)
    took = time.time() - start
    if r.get("dialog"):
        time.sleep(1)
        do(cmd="bye", dialog=r["dialog"])
    return r["status"], took


def last_legs():
    """The newest call's legs in the call records: {leg: seconds from the a-leg's start to answer}."""
    return app(f'''
import Ecto.Query
cdrs = QPBX.Repo.all(from c in QPBX.Telephony.Cdr, where: c.tenant_id == ^"{S['tenant']}", order_by: [desc: c.started_at], limit: 2)
IO.puts("JSON" <> Jason.encode!(for c <- cdrs, into: %{{}}, do: {{c.leg, c.answered_at && DateTime.to_unix(c.answered_at, :millisecond)}}))
''')


try:
    time.sleep(8)  # the new trunk reaches Kamailio's dispatcher
    r = do(cmd="phone", name="p101", ip="127.0.0.98", user="101", domain=S["domain"], password=S["pw"])
    check("101 registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="carrier", ip="127.0.0.36", port=5096, mode="answer")

    status, plain = call_out()
    check("without a recording, 101 is connected at once", status == "200" and plain < 2, f"{status} after {plain:.1f} s")

    app(f'''
s = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S['tenant']}"}}
e = QPBX.Core.get_extension!(s, "{S['ext']}")
{{:ok, _}} = QPBX.Core.update_extension(s, e, %{{announce_prompt_id: "{S['prompt']}"}}, {{:system, "lab"}})
IO.puts("JSON1")
''')
    time.sleep(2)  # call control's cache takes the change
    do(cmd="seen", name="carrier")
    status, took = call_out()
    check(f"with its recording, 101 is connected after the {SECONDS}-second recording, not before",
          status == "200" and SECONDS <= took < SECONDS + 3, f"{status} after {took:.1f} s")
    check("the carrier got one INVITE (no retry through the recording)", len(do(cmd="seen", name="carrier")["seen"]) == 1)
    played = lab.run(SSH, f"sudo grep -c 'prompt-{S['prompt']}' /var/log/freeswitch/freeswitch.log").stdout.strip()
    check("FreeSWITCH played the prompt's file", played not in ("", "0"), played)

    time.sleep(3)  # the call records are imported
    legs = last_legs()
    gap = (legs.get("a") or 0) - (legs.get("b") or 0)
    check("the call records: the carrier's leg answered first, the caller's after the recording",
          legs.get("a") and legs.get("b") and SECONDS * 1000 - 500 <= gap < (SECONDS + 3) * 1000, f"{legs}, gap {gap} ms")

    app(f'''
s = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S['tenant']}"}}
{{:ok, _}} = QPBX.Telephony.delete_prompt(s, "{S['prompt']}", {{:system, "lab"}})
IO.puts("JSON1")
''')
    status, took = call_out()
    check("its recording deleted: connected at once again", status == "200" and took < 2, f"{status} after {took:.1f} s")
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

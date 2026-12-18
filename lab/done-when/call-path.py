#!/usr/bin/env python3
"""#21 lab check: the path a call took, from real calls.

A throwaway tenant whose number goes through a time condition (open) to a menu, whose key 1 is a
ring group: 102 (busy), then 103. 101 dials the number, presses a wrong key, then 1; 103 answers
(the call is recorded) and the call is transferred to 102, which does not answer: its voicemail.
The path on the call's record lists all of it in order. A second caller presses nothing at all.

usage: call-path.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"path-{RUN}"
DID = "+9723999" + f"{int(time.time()) % 10000:04d}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "path-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
p = %Core.Scope{kind: :platform}
for old <- Core.list_trunks(p), String.starts_with?(old.name, "path-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, {:system, "lab"})
  Core.delete_trunk(p, old, {:system, "lab"})
end
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
plan = Enum.find(Core.list_plans(), &(&1.name == "path-lab")) || elem(Core.create_plan(%{{name: "path-lab", max_extensions: 10, features: %{{"recording" => true}}}}, a), 1)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ~w(101 102 103), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, _}} = QPBX.Telephony.save_mailbox(s, exts["102"].id, %{{pin: "4831"}}, u)
{{:ok, _}} = Core.set_recording_policy(s, "tenant", nil, "always", a)
{{:ok, g}} = Core.create_ring_group(s, %{{name: "Sales", number: "600", strategy: "sequential", ring_seconds: 10,
  members: [%{{type: "extension", extension_id: exts["102"].id}}, %{{type: "extension", extension_id: exts["103"].id}}]}}, a)
{{:ok, m}} = Core.create_ivr(s, %{{name: "Main", timeout_seconds: 5, attempts: 2, options: [%{{key: "1", type: "ring_group", id: g.id}}]}}, a)
{{:ok, tc}} = Core.create_time_condition(s, %{{name: "Office", override: "open", open_type: "ivr", open_id: m.id}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "192.0.2.99"}}]}}, a)
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "time_condition", destination_id: tc.id}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, tenant: t.id, admin: u.id}}))
''')


def paths():
    """Every stored path of the tenant, oldest first, as the page words it."""
    return app(f'''
import Ecto.Query
rows = QPBX.Repo.all(from p in QPBX.Telephony.CallPath, where: p.tenant_id == ^"{S["tenant"]}", select: p.steps)
rows = rows |> Enum.sort_by(&hd(&1)["at"]) |> Enum.map(fn steps -> for st <- steps, do:
  st |> QPBX.Web.CallPathParts.text() |> String.replace(~r/[\\x{{2066}}\\x{{2069}}]/u, "") end)
IO.puts("JSON" <> Jason.encode!(rows))
''')


def wait_paths(n):
    for _ in range(20):
        got = paths()
        if len(got) >= n:
            return got
        time.sleep(1)
    return paths()


def transfer(to):
    return app(f'''
s = QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}"))
[c | _] = QPBX.Telephony.list_live_calls(s)
IO.puts("JSON" <> inspect(inspect(QPBX.Telephony.transfer_call(s, c.call_id, "{to}", {{:system, "lab"}}))))
''')


do, ua = lab.sipua(SSH)
try:
    for i, n in enumerate(["101", "102", "103"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"],
               password=S["exts"][n]["pw"], mode="busy" if n == "102" else "answer")
        check(f"{n} registers", r["status"] == "200", r["status"])

    r = do(cmd="call", **{"from": "p101"}, to=DID, wait=10, hold=True)
    call = r.get("dialog")
    check("101 dials the company's number: the menu answers", r["status"] == "200", r["status"])
    time.sleep(1)
    do(cmd="dtmf", dialog=call, digits="9")
    time.sleep(5)
    do(cmd="dtmf", dialog=call, digits="1")
    time.sleep(5)
    do(cmd="mode", name="p102", mode="ring")
    done = transfer("102")
    check("103 answered; the call is transferred to 102", done == ":ok", done)
    time.sleep(26)
    do(cmd="bye", dialog=call)

    got = wait_paths(1)
    want = [
        f"Came in on {DID}", "Time condition Office: open", "Menu Main",
        "Pressed 9, which the menu does not have", "Pressed 1", "Ring group Sales",
        "Rang 102: busy", "Rang 103: answered", "Recording started",
    ]
    check("the path, from the number to who answered", got and got[0][:len(want)] == want, got and got[0])
    rest = got[0][len(want):] if got else []
    check("…then the transfer, 102 not answering and its voicemail",
          [x for x in rest if not x.startswith("Recording")]
          == ["Transferred to 102", "Rang 102: no answer", "Voicemail of 102"], rest)

    r = do(cmd="call", **{"from": "p101"}, to=DID, wait=10, hold=True)
    time.sleep(16)
    got = wait_paths(2)
    check("nothing pressed: each try, then hung up", len(got) == 2 and got[1][2:] ==
          ["Menu Main", "Pressed nothing", "Pressed nothing"], got[1:])
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

#!/usr/bin/env python3
"""#51 lab check: listen, whisper and barge-in with real calls and their audio.

A throwaway tenant: 102 calls 101 and they talk; 103 may listen, 104 may not. 103 dials *30101:
it hears each side's tone and neither hears its own; key 2 (whisper): 101 hears it, 102 does
not; key 3 (join): both hear it. 103 dials *31101: whispering from the start; *31102: the one who called hears it.
The portal rings 104 to join. 104 dials *30101: refused. The audit log has each listen and the refusal; 101's call path says it was listened to.

usage: listen.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"lis-{RUN}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "lis-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
'''

S = app(CLEANUP + f'''
alias QPBX.Core
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
pws = for {{n, may}} <- [{{"101", false}}, {{"102", false}}, {{"103", true}}, {{"104", false}}], into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n, may_listen: may}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, pw}}
end
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pws: pws, tenant: t.id}}))
''')

do, ua = lab.sipua(SSH)


def heard(*phones):
    return {p: do(cmd="heard", name=p)["heard"] for p in phones}


def speaks(who, phones):
    """`who` (a dialog, or a phone that answered) sends 2 s of tone: loud packets each phone got."""
    heard(*phones)
    do(cmd="audio", dialog=who, seconds=2)
    time.sleep(0.3)
    return heard(*phones)


def key(dialog, digit):
    do(cmd="dtmf", dialog=dialog, digits=digit)
    time.sleep(0.5)


def audit(action):
    return app(f'''
n = Enum.count(QPBX.Core.list_audit_logs(tenant_id: "{S["tenant"]}"), &(&1.action == "{action}"))
IO.puts("JSON#{{n}}")''')


try:
    for i, n in enumerate(["101", "102", "103", "104"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{90 + i}", user=n, domain=S["domain"], password=S["pws"][n], mode="answer")
        check(f"{n} registers", r["status"] == "200", r["status"])

    talk = do(cmd="call", **{"from": "p102", "to": "101"}, hold=True)
    check("102 calls 101, answered", talk["status"] == "200", talk["status"])
    d102 = talk.get("dialog")

    sup = do(cmd="call", **{"from": "p103", "to": "*30101"}, hold=True)
    check("103 dials *30101 (listen)", sup["status"] == "200", sup["status"])
    d103 = sup.get("dialog")
    time.sleep(2)
    a = speaks(d102, ["p103"])
    b = speaks("p101", ["p103"])
    check("listening: 103 hears 102 and 101", a["p103"] > 30 and b["p103"] > 30, (a, b))
    got = speaks(d103, ["p101", "p102"])
    check("…and neither hears 103", got["p101"] < 5 and got["p102"] < 5, got)

    key(d103, "2")
    got = speaks(d103, ["p101", "p102"])
    check("key 2 (whisper): 101 hears 103, 102 does not", got["p101"] > 30 and got["p102"] < 5, got)
    key(d103, "3")
    got = speaks(d103, ["p101", "p102"])
    check("key 3 (join): both hear 103", got["p101"] > 30 and got["p102"] > 30, got)
    do(cmd="bye", dialog=d103)
    time.sleep(1)

    sup = do(cmd="call", **{"from": "p103", "to": "*31101"}, hold=True)
    time.sleep(2)
    got = speaks(sup.get("dialog"), ["p101", "p102"])
    check("*31101 (whisper from the start): 101 hears 103, 102 does not", sup["status"] == "200" and got["p101"] > 30 and got["p102"] < 5, (sup["status"], got))
    do(cmd="bye", dialog=sup.get("dialog"))
    time.sleep(1)

    sup = do(cmd="call", **{"from": "p103", "to": "*31102"}, hold=True)
    time.sleep(2)
    got = speaks(sup.get("dialog"), ["p101", "p102"])
    check("*31102 (whisper to the one who called): 102 hears 103, 101 does not", got["p102"] > 30 and got["p101"] < 5, got)
    do(cmd="bye", dialog=sup.get("dialog"))
    time.sleep(1)

    # The portal or API for an admin: 104 (not allowed itself) rings, answers and listens.
    r = app(f'''
scope = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}
e = Enum.find(QPBX.Core.list_extensions(scope), &(&1.number == "104"))
{{:ok, id}} = QPBX.Telephony.listen(scope, e.id, "101", "barge", {{:system, "lab"}})
IO.puts("JSON" <> Jason.encode!(id))''')
    time.sleep(4)
    got = speaks("p104", ["p101", "p102"])
    check("from the portal: 104's phone rings and joins, both hear it", got["p101"] > 30 and got["p102"] > 30, (r, got))
    app(f'''QPBX.Telephony.hangup_call(%QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}, "{r}", {{:system, "lab"}})
IO.puts("JSON1")''')
    time.sleep(1)

    r = do(cmd="call", **{"from": "p104", "to": "*30101"}, hold=True)
    time.sleep(3)
    check("104 (not allowed) is refused, and audited", r["status"] == "403" and audit("call.listen_refused") == 1, r["status"])
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])
    check("the audit log has every listen", audit("call.listen") == 4)

    do(cmd="bye", dialog=d102)
    time.sleep(2)
    steps = app(f'''
import Ecto.Query
scope = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}
rows = QPBX.Core.Scope.run(scope, fn -> QPBX.Repo.all(from p in QPBX.Telephony.CallPath, where: p.tenant_id == ^"{S["tenant"]}", select: p.steps) end)
IO.puts("JSON" <> Jason.encode!(rows |> List.flatten() |> Enum.map(& &1["type"] || &1[:type])))''')
    check("the call listened to says so on its path, and the supervisor's on its own", "listened" in steps and "listen" in steps, steps)
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

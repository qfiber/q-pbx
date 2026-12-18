#!/usr/bin/env python3
"""#39 lab check: paging and intercom with real phones and audio.

A throwaway tenant with desk phones 101 to 104 (104 on do not disturb), a softphone 105 and
paging group 700 with all of them. 101 dials 700: the phones of 102 and 103 answer by themselves
(the Call-Info header), hear 101 speak, and 101 hears nothing of them; 104 and 105 are not
called. A phone that does not answer by itself stops ringing after 10 seconds. *48102 speaks to
one phone, one way; *47102 both ways. Hanging up ends it for everyone, and the page is one call
in the call records.

usage: paging.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"pg-{RUN}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "pg-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ~w(101 102 103 104 105), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n, dnd: n == "104"}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: if(n == "105", do: "softphone", else: "desk_phone")}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, _}} = Core.create_paging_group(s, %{{name: "Everyone", number: "700", extension_ids: for({{_, e}} <- exts, do: e.id)}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, tenant: t.id}}))
''')


def legs():
    return app(f'''
import Ecto.Query
IO.puts("JSON" <> Jason.encode!(QPBX.Repo.all(from c in QPBX.Telephony.Cdr, where: c.tenant_id == ^"{S["tenant"]}", order_by: c.started_at,
  select: map(c, [:call_uuid, :leg, :caller_number, :destination, :disposition, :billsec]))))
''')


def channels():
    """The tenant's domain in FreeSWITCH's channel list: how many are up."""
    return app(f'''
{{:ok, out}} = QPBX.Telephony.ESL.Connection.api("127.0.0.1", "show channels")
IO.puts("JSON#{{length(String.split(out, "{S["domain"]}")) - 1}}")
''')


do, ua = lab.sipua(SSH)
calls = []


def dial(to):
    r = do(cmd="call", **{"from": "p101"}, to=to, wait=10, hold=True)
    calls.append(r.get("dialog"))
    return r


def speaks(who, listeners):
    """`who` (a dialog or a phone that answered) sends 2 s of tone; loud packets each phone got."""
    for p in listeners:
        do(cmd="heard", name=p)
    do(cmd="audio", dialog=who, seconds=2)
    time.sleep(0.3)
    return {p: do(cmd="heard", name=p)["heard"] for p in listeners}


def rang(*names):
    return [n for n in names if do(cmd="seen", name=n)["seen"]]


try:
    for i, n in enumerate(sorted(S["exts"])):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"],
               password=S["exts"][n]["pw"], mode="auto")
        check(f"{n} registers", r["status"] == "200", r["status"])

    r = dial("700")
    check("101 pages the group", r["status"] == "200", r["status"])
    time.sleep(4)
    check("102 and 103 are called; 104 (do not disturb) and the softphone 105 are not",
          rang("p102", "p103", "p104", "p105") == ["p102", "p103"])
    got = speaks(calls[-1], ["p102", "p103"])
    check("both answered by themselves and hear 101", min(got.values()) > 80, got)
    got = speaks("p102", ["p101", "p103"])
    check("nobody hears them: one way", max(got.values()) == 0, got)
    do(cmd="bye", dialog=calls.pop())
    time.sleep(1)
    check("101 hangs up: the page is over for every phone", channels() == 0)

    do(cmd="mode", name="p103", mode="ring")
    dial("700")
    time.sleep(4)
    got = speaks(calls[-1], ["p102"])
    check("a phone that only rings does not hold up the page", got["p102"] > 80, got)
    time.sleep(8)
    do(cmd="answer", name="p103")
    time.sleep(1)
    check("…and stopped ringing after 10 s", channels() == 2, channels())
    do(cmd="bye", dialog=calls.pop())
    do(cmd="mode", name="p103", mode="auto")
    rang("p102", "p103")

    dial("*48102")
    time.sleep(3)
    check("*48102 calls 102 only", rang("p102", "p103") == ["p102"])
    check("…one way", speaks(calls[-1], ["p102"])["p102"] > 80 and speaks("p102", ["p101"])["p101"] == 0)
    do(cmd="bye", dialog=calls.pop())
    time.sleep(1)

    r = dial("*47102")
    check("*47102 is answered by 102's phone by itself", r["status"] == "200", r["status"])
    time.sleep(1)
    there, back = speaks(calls[-1], ["p102"]), speaks("p102", ["p101"])
    check("…both ways", there["p102"] > 80 and back["p101"] > 80, (there, back))
    do(cmd="bye", dialog=calls.pop())
    r = do(cmd="call", **{"from": "p101"}, to="*47104", wait=10)
    check("*47104 (do not disturb): busy", r["status"] == "486", r["status"])

    rows = []
    for _ in range(30):
        rows = legs()
        if [x for x in rows if x["destination"] == "*47104"]:
            break
        time.sleep(1)
    first = [x for x in rows if x["call_uuid"] == next(y["call_uuid"] for y in rows if y["destination"] == "700")]
    check("the page is one call in the records: 101's leg and one for each phone",
          sorted((x["leg"], x["caller_number"], x["destination"], x["disposition"]) for x in first)
          == [("a", "101", "700", "answered"), ("b", "101", "102", "answered"), ("b", "101", "103", "answered")], first)
finally:
    for d in calls:
        try:
            do(cmd="bye", dialog=d)
        except Exception:  # noqa: BLE001 - a call the server already ended
            pass
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

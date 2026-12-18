#!/usr/bin/env python3
"""#32 lab check: conference rooms with real phones.

A throwaway tenant with phones 101, 102 and 103 and two rooms: 700 with a participants' PIN, a
moderator PIN and waiting for the moderator; 701 without PINs. 101 types the participants' PIN
and waits (hearing the notice); 102 types the moderator PIN and joins as moderator; audio from
101 reaches the room; 103 types a wrong PIN three times and is sent away; 103 then dials 701 and
is in at once. What is in each room is read from FreeSWITCH (`conference <name> list`).

usage: conference.py <vm-ip>
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"cf-{RUN}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "cf-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
pws = for n <- ~w(101 102 103), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, pw}}
end
{{:ok, board}} = Core.create_conference(s, %{{name: "Board", number: "700", pin: "4826", moderator_pin: "9371", wait_for_moderator: true}}, a)
{{:ok, open}} = Core.create_conference(s, %{{name: "Open", number: "701"}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pws: pws, board: board.id, open: open.id}}))
''')


def members(room):
    """The room's member lines from every media server (empty: no such conference)."""
    return app(f'''
alias QPBX.Telephony.ESL.Connection
lines = for %{{host: h}} <- QPBX.Telephony.media_servers(), {{:ok, out}} <- [Connection.api(h, "conference qpbx-{room} list")],
  line <- String.split(out, "\\n", trim: true), not String.starts_with?(line, "-ERR"), not String.starts_with?(line, "+OK"), do: line
IO.puts("JSON" <> Jason.encode!(lines))
''')


def waiting(room):
    """Whether FreeSWITCH holds the room for its moderator (`wait_mod`), or None without it."""
    return app(f'''
alias QPBX.Telephony.ESL.Connection
rooms = for %{{host: h}} <- QPBX.Telephony.media_servers(), {{:ok, "[" <> _ = out}} <- [Connection.api(h, "conference qpbx-{room} json_list")], c <- Jason.decode!(out), do: c["wait_mod"]
IO.puts("JSON" <> Jason.encode!(List.first(rooms)))
''')


def wait_for(pred, seconds=8):
    end = time.time() + seconds
    while True:
        value = pred()
        if value or time.time() > end:
            return value
        time.sleep(0.5)


do, ua = lab.sipua(SSH)
calls = []
try:
    for i, n in enumerate(["101", "102", "103"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"], password=S["pws"][n])
        check(f"{n} registers", r["status"] == "200", r["status"])

    def join(phone, number, digits):
        r = do(cmd="call", **{"from": phone}, to=number, wait=10, hold=True)
        if r.get("dialog"):
            calls.append(r["dialog"])
            if digits:
                time.sleep(3.5)  # the answer, a second, then the PIN prompt
                do(cmd="dtmf", dialog=r["dialog"], digits=digits)
        return r

    r101 = join("p101", "700", "4826#")
    m = wait_for(lambda: members(S["board"]))
    check("101 types the participants' PIN and is in room 700", r101["status"] == "200" and len(m) == 1, m)
    check("…the room waits for its moderator (the notice plays meanwhile)", waiting(S["board"]) is True)

    join("p102", "700", "9371#")
    m = wait_for(lambda: len(members(S["board"])) == 2 and members(S["board"]))
    check("102 types the moderator PIN and joins as moderator", m and sum("moderator" in x for x in m) == 1, m)
    check("…and the room no longer waits", waiting(S["board"]) is False)

    do(cmd="audio", dialog=r101["dialog"], seconds=3)
    check("101's audio reaches the room (FreeSWITCH marks it talking)",
          wait_for(lambda: any("talking" in x for x in members(S["board"])), 4), members(S["board"]))

    r103 = join("p103", "700", None)
    for pin in ["1111#", "2222#", "3333#"]:
        time.sleep(3.5)
        do(cmd="dtmf", dialog=r103["dialog"], digits=pin)
    time.sleep(6)
    check("103 with three wrong PINs is not let in (room 700 still has 2)", len(members(S["board"])) == 2, members(S["board"]))
    gone = app('''
alias QPBX.Telephony.ESL.Connection
rows = for %{host: h} <- QPBX.Telephony.media_servers(), {:ok, l} <- [Connection.api(h, "show channels as json")], row <- Jason.decode!(l)["rows"] || [], do: row
IO.puts("JSON" <> Jason.encode!(Enum.any?(rows, &(&1["cid_num"] == "103"))))
''')
    check("…and its call was ended", gone is False, gone)

    join("p103", "701", None)
    m = wait_for(lambda: members(S["open"]))
    check("103 dials room 701 (no PINs) and is in at once", len(m) == 1, m)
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

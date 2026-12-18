"""Two media servers in the cell (cells step 5): dispatch by load, drain, files over SFTP, one
killed."""

import os
import shlex
import subprocess
import time

import qpbx_lab as lab
from cell import APP, DOM, PHONES, SIPP, check, echo_call, ended, ip_of, on, sh, sipp, wait

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def loads():
    """Echo test calls on each media server, as the app tracks their channels (three each: the
    phone's and the loopback's two)."""
    n = lab.app(APP, 'IO.puts("JSON" <> Jason.encode!(QPBX.Core.Leader.run(QPBX.Telephony.ESL.Connection, :loads, [])))')
    return {h: c // 3 for h, c in n.items()}


def drain(host, on_):
    lab.app(APP, f'QPBX.Telephony.drain_media("{ip_of(host)}", {"true" if on_ else "false"}, {{:system, "cell test"}}); IO.puts("JSON1")')
    time.sleep(3)  # the edges reload the dispatcher


def run(dom, pw):
    """Two media servers, the app server's and site B's: calls from an edge go to the one with
    fewer calls, a drained one finishes its calls and takes no new ones, a voicemail on site B's
    (its greeting copied there and the message brought back over SFTP), site B's call records,
    and one killed: only its calls drop, new calls go to the other at once."""
    a, b = ip_of("cell-app"), ip_of("cell-data-b")
    DOM[0] = dom
    sh(["podman", "cp", os.path.join(ROOT, "ci/calls/scenarios/call_phone_audio.xml"), f"{PHONES}:{SIPP}/"])
    def up():
        m = lab.app(APP, 'IO.puts("JSON" <> Jason.encode!(QPBX.Telephony.media_servers()))')
        return m if len(m) == 2 and all(x["connected"] for x in m) else None
    check("the app drives both media servers", wait(up, 60) is not None, up())
    rpc = "curl -s -m 5 -d '{\"jsonrpc\":\"2.0\",\"method\":\"dispatcher.list\",\"id\":1}' http://%s:5071/RPC"
    sets = [on("cell-app", rpc % ip_of(e)).stdout for e in ("cell-app", "cell-data-b")]
    check("both edges hold both media servers (dispatcher set 0)",
          all(f"sip:{a}:5080" in x and f"sip:{b}:5080" in x for x in sets), " | ".join(x[:200] for x in sets))

    first, second = echo_call(5070, pw["101"], 30000), None
    time.sleep(4)
    second = echo_call(5071, pw["101"], 8000)
    time.sleep(4)
    spread = loads()
    check("two calls from one edge go to the two media servers", spread == {a: 1, b: 1}, spread)
    ended(second)

    # The one the first call is on is drained: that call goes on, the next two go to the other.
    on_a = loads().get(a) == 1  # the first call's server (the second has ended)
    busy, other = ("cell-app", b) if on_a else ("cell-data-b", a)
    drain(busy, True)
    more = [echo_call(port, pw["101"], 6000) for port in (5072, 5073)]
    time.sleep(4)
    now = loads()
    check("a drained media server takes no new calls", now.get(other) == 2 and now.get(ip_of(busy)) == 1, now)
    check("its call goes on to the end", ended(first) and all(ended(p) for p in more))
    drain(busy, False)

    # A conference room (#33): two callers landing on the two media servers meet in one room,
    # on the first one's server; the second's call is bridged there.
    room = lab.app(APP, '''
alias QPBX.Core
s = Core.scope_for(hd(Core.list_users(%Core.Scope{kind: :platform}, Enum.find(Core.list_tenants(), &(&1.slug == "cell")))))
{:ok, r} = Core.create_conference(s, %{name: "Cell room", number: "790"}, {:system, "ci"})
IO.puts("JSON" <> Jason.encode!(r.id))
''')
    def conf_call(port, ms):
        return subprocess.Popen(["podman", "exec", PHONES, "bash", "-c",
                                 sipp("cell-app", "call_phone", port, "101", {"to": "790", "domain": dom},
                                      f"-au 101 -ap {shlex.quote(pw['101'])} -d {ms}", ms // 1000 + 20)],
                                stdout=subprocess.PIPE, text=True)
    joined = [conf_call(5080, 16000)]
    time.sleep(4)
    joined.append(conf_call(5081, 12000))
    time.sleep(5)
    where = lab.app(APP, f'''
alias QPBX.Telephony.ESL.Connection
out = for %{{host: h}} <- QPBX.Telephony.media_servers(), into: %{{}} do
  {{:ok, n}} = Connection.api(h, "show channels count")
  room = match?({{:ok, "+OK" <> _}}, Connection.api(h, "conference qpbx-{room} list count")) or
    match?({{:ok, "[" <> _}}, Connection.api(h, "conference qpbx-{room} json_list"))
  {{h, %{{channels: n |> String.trim() |> String.split(" ") |> hd() |> String.to_integer(), room: room}}}}
end
live = QPBX.Core.Leader.run(QPBX.Telephony.Rooms, :live, ["{room}"])
IO.puts("JSON" <> Jason.encode!(%{{servers: out, members: length(live.members)}}))
''')
    hosts = where["servers"]
    check("a room's two callers on the two media servers meet in one room, on one server",
          where["members"] == 2 and sum(v["room"] for v in hosts.values()) == 1
          and all(v["channels"] > 0 for v in hosts.values()), where)
    check("…both calls end normally", all(ended(p) for p in joined))

    # A voicemail on site B's: the greeting goes there, the message comes back.
    drain("cell-app", True)
    before = int(on("cell-data-b", "ls /var/lib/qpbx/cdr-spool | wc -l").stdout or 0)
    lab.app(APP, '''
alias QPBX.Core
s = Core.scope_for(hd(Core.list_users(%Core.Scope{kind: :platform}, Enum.find(Core.list_tenants(), &(&1.slug == "cell")))))
{:ok, e} = Core.create_extension(s, %{number: "103", name: "Away"}, {:system, "ci"})
{:ok, _} = QPBX.Telephony.save_mailbox(s, e.id, %{pin: "4831"}, {:system, "ci"})
data = :binary.copy(<<0>>, 16_000)
wav = <<"RIFF", 36 + byte_size(data)::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16, 1::little-16,
        8000::little-32, 16_000::little-32, 2::little-16, 16::little-16, "data", byte_size(data)::little-32>> <> data
:ok = QPBX.Telephony.put_greeting(s, e.id, "unavailable", wav, {:system, "ci"})
IO.puts("JSON1")
''')
    vm = on(PHONES, sipp("cell-app", "call_phone_audio", 5074, "101", {"to": "103", "domain": dom},
                         f"-au 101 -ap {shlex.quote(pw['101'])} -d 8000", 40), timeout=70)
    drain("cell-app", False)
    def count():
        return lab.app(APP, '''
s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{kind: :platform}, Enum.find(QPBX.Core.list_tenants(), &(&1.slug == "cell")))))
IO.puts("JSON" <> Jason.encode!(length(QPBX.Telephony.list_voicemails(s))))
''')
    check("a voicemail on site B's media server is kept (greeting there, message back over SFTP)",
          "EXIT 0" in vm.stdout and wait(lambda: count() == 1, 20) is not None, vm.stdout.strip())
    log = on("cell-data-b", "grep -ci 'qpbx-media.*\\(fail\\|error\\|cannot\\|can.t\\)' /var/log/freeswitch/freeswitch.log").stdout.strip()
    check("site B's FreeSWITCH found every file the app sent", log in ("", "0"), log)
    gone = wait(lambda: on("cell-data-b", "ls /var/lib/qpbx/cdr-spool/*.json 2>/dev/null | wc -l").stdout.strip() == "0", 30)
    check("site B's call records are imported", gone is not None, f"{before} in the spool before")

    # Site B's FreeSWITCH killed with a call on each: only its call drops, a new call goes through.
    calls = [echo_call(5075, pw["101"], 20000)]
    time.sleep(3)
    calls.append(echo_call(5076, pw["101"], 15000))
    time.sleep(4)
    on("cell-data-b", "systemctl kill -s KILL freeswitch")
    t0 = time.monotonic()
    new = on(PHONES, sipp("cell-app", "call_phone", 5077, "101", {"to": "*43", "domain": dom},
                          f"-au 101 -ap {shlex.quote(pw['101'])} -d 1000", 20), timeout=50)
    took = time.monotonic() - t0
    check("site B's media server killed: a new call goes through at once",
          "EXIT 0" in new.stdout, f"{took:.1f} s for a 1 s call")
    check("the call on the app server's media server goes on", sum(ended(p) for p in calls) == 1)
    on("cell-data-b", "systemctl start freeswitch")
    check("site B's media server back: the app reconnects", wait(up, 60) is not None)

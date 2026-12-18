#!/usr/bin/env python3
"""#56 lab check: a phone on TLS is registered only while its connection is there.

Phones over TLS from this machine, none sending keep-alives, and one on UDP on the server:
201 closes its connection: offline within seconds, reported to the app, and a call to it takes
its no-answer steps at once. 203 stays quiet: Kamailio keeps its connection for an hour (not its
10 minutes for idle TLS ones), and a call reaches it. 204's network is cut without a word:
offline about 120 s after it was last heard, not sooner (a lost packet or two is no reason).
205's is cut the same way with a call on its way to it: offline in about the same time. Then
201 comes back and Kamailio restarts: 202 (UDP) stays registered, 201 (its connection gone)
does not.

usage: lost-connection.py <vm-ip>   (about five minutes; restarts Kamailio)
"""
import json
import os
import re
import shlex
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"lost-{RUN}"
TLS_PHONE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools", "sip_tls_phone.py")
CLEANUP = '''
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "lost-"), do: QPBX.Repo.delete!(t)
for p <- QPBX.Core.list_plans(), String.starts_with?(p.name, "lost-"), do: QPBX.Repo.delete!(p)
'''
CUT = "qpbx_lost_check"  # an nftables table of this check's own


def app(code):
    return lab.app(SSH, code)


do, ua = lab.sipua(SSH)
S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, plan}} = QPBX.Core.create_plan(%{{name: "{SLUG}"}}, a)
{{:ok, t}} = QPBX.Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "UTC", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = QPBX.Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = QPBX.Core.scope_for(u)
pw = for n <- ~w(201 202 203 204 205), into: %{{}} do
  {{:ok, e}} = QPBX.Core.create_extension(s, %{{number: n, name: "Ext " <> n, no_answer_seconds: 20}}, a)
  {{:ok, _, pw}} = QPBX.Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, pw}}
end
IO.puts("JSON" <> Jason.encode!(%{{tid: t.id, domain: t.sip_domain, pw: pw}}))
''')
DOMAIN = S["domain"]


def online():
    """The company's phones the portal shows online."""
    return app(f'IO.puts("JSON" <> Jason.encode!(for {{u, "{DOMAIN}"}} <- QPBX.Edge.registered_devices(), do: u))')


def gone_after(user, since, limit):
    """Seconds from `since` until `user` is offline, or None past `limit`."""
    while time.time() - since < limit:
        if user not in online():
            return time.time() - since
        time.sleep(2)
    return None


def unregistered_events(seconds):
    """Starts a subscriber in the app; the returned function gives the devices reported gone."""
    code = f'''
tid = "{S["tid"]}"
QPBX.Events.subscribe(QPBX.Events.ExtensionRegistration)
deadline = System.monotonic_time(:millisecond) + {seconds * 1000}
loop = fn loop, acc ->
  receive do
    {{:event, %{{tenant_id: ^tid, type: "unregistered"}} = e}} -> loop.(loop, [[e.device, e.reason, DateTime.to_unix(e.at)] | acc])
  after max(deadline - System.monotonic_time(:millisecond), 0) -> acc
  end
end
IO.puts("JSON" <> Jason.encode!(loop.(loop, [])))
'''
    p = subprocess.Popen(SSH + ["sudo /usr/local/sbin/qpbx rpc " + shlex.quote(code)], stdout=subprocess.PIPE, text=True)
    time.sleep(4)  # subscribed before anything happens
    return lambda: json.loads(re.search(r"JSON(.*)$", p.communicate(timeout=seconds + 60)[0], re.M).group(1))


phones = {}


def tls_phone(user):
    p = subprocess.Popen([sys.executable, "-u", TLS_PHONE, VM, user, DOMAIN, S["pw"][user], "600"], stdout=subprocess.PIPE, text=True)
    phones[user] = p
    return (p.stdout.readline() or "").startswith("REGISTERED 200")


def cut(user):
    """Drops all that comes from the phone: the server hears nothing more, not even a close.
    (Dropping what the server sends as well would fail its sends at once, which no real cut does.)"""
    ports = subprocess.run(["ss", "-Htnp", "dst", f"{VM}:5061"], capture_output=True, text=True).stdout
    port = re.search(rf":(\d+)\s+\S+:5061\s+.*pid={phones[user].pid},", ports).group(1)
    r = lab.run(SSH, f"sudo nft 'add table inet {CUT}; add chain inet {CUT} i {{ type filter hook input priority -300; }}; "
                     f"add rule inet {CUT} i tcp sport {port} tcp dport 5061 drop'")
    if r.returncode:
        raise SystemExit("cut failed: " + r.stderr)


try:
    time.sleep(8)  # Kamailio reloads domains and credentials
    check("202 registers over UDP", do(cmd="phone", name="p202", ip="127.0.0.71", user="202", domain=DOMAIN,
                                       password=S["pw"]["202"], mode="answer")["status"] == "200")
    check("201, 203, 204 and 205 register over TLS", all([tls_phone(u) for u in ("201", "203", "204", "205")]))
    quiet = time.time()
    check("all five online", sorted(online()) == ["201", "202", "203", "204", "205"])
    gone_events = unregistered_events(180)

    phones["201"].kill()
    took = gone_after("201", time.time(), 30)
    check("201 closes its connection: offline within seconds", took is not None, f"{took and round(took)} s")
    started = time.time()
    r = do(cmd="call", **{"from": "p202", "to": "201"}, wait=30)
    check("a call to 201 takes its no-answer steps at once", r["status"] != "200" and time.time() - started < 8,
          f"{r['status']} after {time.time() - started:.1f} s")

    cut("204")
    cut("205")
    silent = time.time()
    do(cmd="call", **{"from": "p202", "to": "205"}, wait=5)  # the INVITE is on its way to a dead phone
    took = gone_after("204", silent, 170)
    heard = time.time() - quiet
    check("204's network is cut: offline about 120 s after it was last heard, not sooner",
          took is not None and heard > 110, f"{round(heard)} s, {took and round(took)} s after the cut")
    took = gone_after("205", silent, 190)
    check("205 is cut with a call on its way: offline too", took is not None, f"{took and round(took)} s")

    reported = gone_events()
    check("201, 204 and 205 were reported to the app as expired, 202 and 203 not",
          sorted(e[:2] for e in reported) == [[u, "expired"] for u in ("201", "204", "205")], str(reported))

    time.sleep(max(0, 190 - (time.time() - quiet)))
    check("203, silent for over three minutes, and 202 are still online", sorted(online()) == ["202", "203"], str(online()))
    check("203's connection is still open", phones["203"].poll() is None and
          f"pid={phones['203'].pid}," in subprocess.run(["ss", "-Htnp", "dst", f"{VM}:5061"], capture_output=True, text=True).stdout)
    port = int(re.search(rf":(\d+)\s+\S+:5061\s+.*pid={phones['203'].pid},", subprocess.run(
        ["ss", "-Htnp", "dst", f"{VM}:5061"], capture_output=True, text=True).stdout).group(1))
    left = app(f'''
{{:ok, conns}} = QPBX.Edge.rpc("core.tcp_list", [])
IO.puts("JSON" <> Jason.encode!(Enum.find(List.wrap(conns), &(&1["src_port"] == {port}))))
''')
    check("…and Kamailio keeps it for an hour, idle", left and left["lifetime"] == 3660 and left["timeout"] > 3000, str(left))
    r = do(cmd="call", **{"from": "p202", "to": "203"}, wait=15)
    check("a call to 203 reaches it", r["status"] == "200", r["status"])

    # 203's phone ends after its one call; 201 comes back for the restart.
    check("201 registers again", tls_phone("201") and "201" in online())
    lab.run(SSH, "sudo systemctl restart kamailio")
    restarted = time.time()
    took = gone_after("201", restarted, 40)
    time.sleep(max(0, 15 - (time.time() - restarted)))
    left = online()
    check("Kamailio restarted: 202 (UDP) is still registered, 201 (its connection gone) is not", left == ["202"], f"{left}, {took and round(took)} s")
finally:
    for p in phones.values():
        p.kill()
    lab.run(SSH, f"sudo nft delete table inet {CUT}")
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON{}")')

failed = results.count(False)
print(f"\n{len(results) - failed} passed, {failed} failed.")
sys.exit(1 if failed else 0)

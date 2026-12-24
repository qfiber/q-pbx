#!/usr/bin/env python3
"""Lab check: the audit log and the server's own logs on an outside log server over TLS.

The log server (lab/tools/syslog_sink.py, the lab CA's certificate) runs on the backup VM. Lines
arrive, wait while it is away and arrive then, also through an app restart; turning the export off
is itself the last line sent.

usage: log-export.py <vm-ip> <backup-vm-ip>
"""
import json
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM, RX = sys.argv[1], sys.argv[2]
SSH, RX_SSH = lab.ssh_to(VM), lab.ssh_to(RX)
PORT, DIR = 6515, "/tmp/qpbx-syslog"
HERE = os.path.dirname(os.path.abspath(__file__))
KEYS = "syslog_audit syslog_server_logs syslog_host syslog_port syslog_transport syslog_ca_pem"


def app(code):
    return lab.app(SSH, code)


def rx(cmd, stdin=None):
    return subprocess.run([*RX_SSH, cmd], input=stdin, capture_output=True, text=True)


def sink(up):
    rx(f"sudo pkill -f '[s]yslog_sink.py {PORT}'")
    if up:
        rx(f"cd {DIR}; setsid python3 syslog_sink.py {PORT} cert.pem key.pem lines >log 2>&1 </dev/null & sleep 1")


def arrived(text, wait=25):
    """The first line with `text` (its place, the line), or (None, '')."""
    end = time.time() + wait
    while True:
        out = rx(f"grep -n -m1 -F -- '{text}' {DIR}/lines").stdout
        if out or time.time() > end:
            n, _, line = out.partition(":")
            return (int(n), line.strip()) if out else (None, "")
        time.sleep(1)


def audit(action):
    app(f'{{:ok, _}} = QPBX.Core.audit({{:system, "lab"}}, "{action}", nil, %{{run: "{RUN}"}}); IO.puts("JSON1")')


def settings(changes):
    app(f'''{{:ok, _}} = QPBX.Core.update_platform_settings(Jason.decode!(~S|{json.dumps(changes)}|), {{:system, "lab"}})
IO.puts("JSON1")''')


before = app(f'IO.puts("JSON" <> Jason.encode!(Map.take(QPBX.Core.platform_settings(), ~w({KEYS})a)))')
rx(f"rm -rf {DIR}; install -d -m 700 {DIR}")
for name, path in (("cert.pem", f"{lab.LAB}/lab-ca/receiver.pem"), ("key.pem", f"{lab.LAB}/lab-ca/receiver.key"),
                   ("syslog_sink.py", os.path.join(HERE, "..", "tools", "syslog_sink.py"))):
    with open(path) as f:
        rx(f"umask 077; cat > {DIR}/{name}", f.read())
with open(f"{lab.LAB}/lab-ca/ca.pem") as f:
    CA = f.read()

try:
    sink(True)
    on = {"syslog_audit": True, "syslog_server_logs": True, "syslog_host": RX, "syslog_port": PORT,
          "syslog_transport": "tls"}
    settings({**on, "syslog_ca_pem": None})
    audit(f"lab.refused-{RUN}")
    check("a certificate from an unknown authority gets nothing", arrived(f"lab.refused-{RUN}", 12)[0] is None)
    settings({"syslog_ca_pem": CA})
    n, line = arrived(f"lab.refused-{RUN}")
    check("with its authority set, the audit log arrives over TLS", bool(n) and " qpbx - audit - {" in line, line[:120])

    subprocess.run([*SSH, "for i in $(seq 40); do systemctl is-active -q qpbx-log-export && break; sleep 1; done"])
    time.sleep(3)
    subprocess.run([*SSH, f"logger -t labcheck server-line-{RUN}; sudo true"])
    n, line = arrived(f"server-line-{RUN}")
    check("the server's own logs arrive", bool(n), line[:120])
    check("…who used sudo among them", arrived("COMMAND=/usr/bin/true")[0] is not None)
    state = app('IO.puts("JSON" <> Jason.encode!(QPBX.Core.log_export_state()))')
    check("the settings page is told so", state["server"] == {**state["server"], "on": True, "error": None}, str(state))
    who = subprocess.run([*SSH, "ps -o user= -p $(systemctl show -p MainPID --value qpbx-log-export)"],
                         capture_output=True, text=True).stdout.strip()
    check("the forwarder does not run as root", who not in ("", "root"), who)

    sink(False)
    audit(f"lab.away-1-{RUN}")
    subprocess.run([*SSH, f"logger -t labcheck away-line-{RUN}; sudo systemctl restart qpbx"])
    time.sleep(20)
    audit(f"lab.away-2-{RUN}")
    waiting = app('IO.puts("JSON" <> Jason.encode!(QPBX.Core.log_export_state()))')["waiting"]
    check("the log server away: entries wait", waiting >= 2, str(waiting))
    sink(True)
    one, two = arrived(f"lab.away-1-{RUN}", 40)[0], arrived(f"lab.away-2-{RUN}")[0]
    check("…and arrive in order once it is back, through an app restart", bool(one and two and one < two), f"{one}, {two}")
    check("…the server's logs too", arrived(f"away-line-{RUN}", 60)[0] is not None)

    settings({"syslog_audit": False, "syslog_server_logs": False})
    check("turning it off is itself sent", arrived('"syslog_audit":false')[0] is not None)
    time.sleep(10)
    off = subprocess.run([*SSH, "systemctl is-active qpbx-log-export"], capture_output=True, text=True).stdout.strip()
    check("…and the forwarder stops", off == "inactive", off)
finally:
    settings(before)
    sink(False)
    rx(f"rm -rf {DIR}")

print(f"\n{sum(results)} passed, {len(results) - sum(results)} failed.")
sys.exit(0 if all(results) else 1)

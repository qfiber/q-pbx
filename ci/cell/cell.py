"""What the cell test's sections share: the containers, commands in them, results."""

import shlex
import subprocess
import time

# SSH port and a fixed address (a restarted container keeps it, as a server would).
HOSTS = {"cell-app": (2241, "10.89.77.11"), "cell-data-a": (2242, "10.89.77.12"),
         "cell-data-b": (2243, "10.89.77.13"), "cell-witness": (2244, "10.89.77.14"),
         "cell-backup": (2245, "10.89.77.15")}
results = []
DOM = [None]


def sh(cmd, check=True, **kw):
    return subprocess.run(cmd, shell=isinstance(cmd, str), check=check, text=True,
                          capture_output=True, **kw)


def on(host, cmd, check=False, timeout=60):
    """A command as root in a container."""
    return sh(["podman", "exec", host, "bash", "-c", cmd], check=check, timeout=timeout)


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS  " if ok else "FAIL  ") + name + (f"  ({detail})" if detail else ""), flush=True)
    return ok


def ip_of(host):
    return HOSTS[host][1]


def wait(fn, limit):
    start = time.monotonic()
    while time.monotonic() - start < limit:
        if fn():
            return time.monotonic() - start
        time.sleep(1)
    return None


APP = ["podman", "exec", "cell-app", "bash", "-c"]
PHONES = "cell-witness"
SIPP = "/var/tmp/sipp"


def sipp(edge, scenario, port, user, sets=None, extra="", timeout=15):
    """SIPp on the witness (the phones' host) against an edge's service address; `background`
    with a Popen to wait on."""
    s = " ".join(f"-set {k} {shlex.quote(str(v))}" for k, v in (sets or {}).items())
    return (f"cd {SIPP} && timeout {timeout + 10} sipp {ip_of(edge)}:5060 -aa -sf {scenario}.xml -i {ip_of(PHONES)} -p {port} "
            f"-mi {ip_of(PHONES)} -s {user} {s} -m 1 -timeout {timeout}s -timeout_error -nostdin "
            f"-trace_logs -log_file {SIPP}/{user}-{port}.log {extra} >/dev/null 2>&1; echo EXIT $?")


def echo_call(port, pw, ms, edge="cell-app"):
    """101 calls the echo test (*43) for `ms` through `edge`, in the background."""
    return subprocess.Popen(["podman", "exec", PHONES, "bash", "-c",
                             sipp(edge, "call_phone", port, "101", {"to": "*43", "domain": DOM[0]},
                                  f"-au 101 -ap {shlex.quote(pw)} -d {ms}", ms // 1000 + 20)],
                            stdout=subprocess.PIPE, text=True)


def ended(p):
    return "EXIT 0" in p.communicate()[0]

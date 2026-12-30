"""What the cell test's sections share: the containers, commands in them, results."""

import os
import shlex
import subprocess
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
NET = "qpbx-cell"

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


def containers(work, *flags):
    """A fresh container for each of HOSTS, answering over SSH with work/key; `flags` go to podman run."""
    sh(["podman", "build", "-q", "-t", "qpbx-ci-server", os.path.join(ROOT, "ci/calls")])
    remove()
    sh(["podman", "network", "create", "--subnet", "10.89.77.0/24", NET])
    for host in HOSTS:
        start(host, *flags)
    for host in HOSTS:
        let_in(work, host)


def start(host, *flags):
    port, ip = HOSTS[host]
    sh(["podman", "run", "-d", "--name", host, "--hostname", host, "--network", NET, "--ip", ip, "--privileged",
        "--systemd=always", "-p", f"127.0.0.1:{port}:22", *flags, "qpbx-ci-server"])


def let_in(work, host):
    wait(lambda: on(host, "systemctl is-system-running").stdout.strip() in ("running", "degraded"), 60)
    sh(["podman", "cp", f"{work}/key.pub", f"{host}:/home/debian/.ssh/authorized_keys"])
    on(host, "chown debian: /home/debian/.ssh/authorized_keys && chmod 600 /home/debian/.ssh/authorized_keys", check=True)


def fresh(work, host, *flags):
    """A new machine in the place of one that is gone, at its address."""
    sh(["podman", "rm", "-f", host], check=False)
    start(host, *flags)
    let_in(work, host)


def remove():
    sh(["podman", "rm", "-f", *HOSTS], check=False)
    sh(["podman", "network", "rm", NET], check=False)


def play(work, name, *args):
    """The playbook with ansible-playbook's `args`: whether it went through, and its output, also in work/<name>.log."""
    env = dict(os.environ, QPBX_CI_KEY=f"{work}/key", ANSIBLE_DEPRECATION_WARNINGS="False")
    ran = subprocess.run(["ansible-playbook", *args, "site.yml"], cwd=os.path.join(ROOT, "ansible"),
                         env=env, text=True, capture_output=True)
    with open(f"{work}/{name}.log", "w") as f:
        f.write(ran.stdout + ran.stderr)
    return ran.returncode == 0, ran.stdout


def playbook(work, name, *args):
    ok, _ = play(work, name, *args)
    return check(f"the playbook: {name}", ok, "" if ok else f"see {work}/{name}.log")


def pg_primary(host):
    """True when PostgreSQL on host takes writes, False when a replica, None when unreachable."""
    r = on(host, "runuser -u postgres -- psql -qAtc 'select pg_is_in_recovery()'", timeout=10)
    return {"f": True, "t": False}.get(r.stdout.strip())


def sql(host, query):
    return on(host, f"runuser -u postgres -- psql -d qpbx -qAtc {shlex.quote(query)}", timeout=30)


def cut(host, others):
    """Drops every packet between host and others (both ways), as a broken link would."""
    ips = ", ".join(ip_of(o) for o in others)
    on(host, "nft add table inet cut && nft 'add chain inet cut in { type filter hook input priority -10; }' "
       "&& nft 'add chain inet cut out { type filter hook output priority -10; }' "
       f"&& nft add rule inet cut in ip saddr '{{ {ips} }}' drop && nft add rule inet cut out ip daddr '{{ {ips} }}' drop",
       check=True)


def mend(host):
    on(host, "nft delete table inet cut")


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

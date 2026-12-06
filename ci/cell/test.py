#!/usr/bin/env python3
"""A cell's data layer (cells step 3) in containers on this machine.

Four Debian 13 systemd containers (ci/calls/Containerfile): an edge, media and app server, a
data server in "site A", one in "site B" and a witness (inventory ansible/inventories/cell).
The real playbook installs them; then:

1. PostgreSQL: one primary under Patroni, the other server a streaming replica; the app and
   Kamailio write through the primary. Valkey: a primary, a replica, three Sentinels.
2. Site A's data server stopped hard: site B promotes within about 30 s (PostgreSQL and
   Valkey); the app and Kamailio reach the new primary on their own.
3. Site A's data server back: it rejoins as a replica of both.
4. The primary cut off from the other data server and the witness: it steps down, the other
   side promotes, and at no moment do both take writes.
5. Backups (to an SFTP target, the fifth container): one before and one after the failover, run
   by the app server into one repository; a restore from it holds what was written on both sides.

Needs podman, ansible-core with the collections, and the packages in out/. The playbook's output
and the SSH key go to ci/cell/work/. KEEP=1 leaves the containers running.
"""

import json
import os
import shlex
import subprocess
import sys
import shutil
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
NET = "qpbx-cell"
# SSH port and a fixed address (a restarted container keeps it, as a server would).
HOSTS = {"cell-app": (2241, "10.89.77.11"), "cell-data-a": (2242, "10.89.77.12"),
         "cell-data-b": (2243, "10.89.77.13"), "cell-witness": (2244, "10.89.77.14"),
         "cell-backup": (2245, "10.89.77.15")}
DATA = ["cell-data-a", "cell-data-b"]
results = []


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


def pg_primary(host):
    """True when PostgreSQL on host takes writes, False when a replica, None when unreachable."""
    r = on(host, "runuser -u postgres -- psql -qAtc 'select pg_is_in_recovery()'", timeout=10)
    return {"f": True, "t": False}.get(r.stdout.strip())


def app_write():
    """The app takes a transaction id: only the primary can give one."""
    r = on("cell-app", "/usr/local/sbin/qpbx rpc 'IO.puts(elem(QPBX.Repo.query(\"select txid_current()\"), 0))'",
           timeout=20)
    return r.stdout.strip().endswith("ok")


def kamailio_reads():
    """Kamailio reloads its office addresses from the database (a fresh query)."""
    r = on("cell-app", "curl -s -d '{\"jsonrpc\":\"2.0\",\"method\":\"permissions.addressReload\",\"id\":1}' "
           "http://127.0.0.1:5071/RPC", timeout=20)
    return '"result"' in r.stdout


def valkey_master(secret):
    r = on("cell-witness", "valkey-cli -p 26379 sentinel get-master-addr-by-name qpbx", timeout=10)
    return r.stdout.split()[0] if r.stdout.split() else None


def valkey_role(host, secret):
    r = on(host, f"REDISCLI_AUTH={shlex.quote(secret)} valkey-cli info replication | grep ^role:", timeout=10)
    return r.stdout.strip().removeprefix("role:")


def wait(fn, limit):
    start = time.monotonic()
    while time.monotonic() - start < limit:
        if fn():
            return time.monotonic() - start
        time.sleep(1)
    return None


def sql(host, query):
    return on(host, f"runuser -u postgres -- psql -d qpbx -qAtc {shlex.quote(query)}", timeout=30)


def backup_now():
    """The app server's nightly database backup, now; True when it reports success."""
    r = on("cell-app", "/usr/local/sbin/qpbx-backup db >/dev/null 2>&1; cat /var/lib/qpbx/backup-status/db.json",
           timeout=600)
    return '"ok": true' in r.stdout, r.stdout.strip()


def restored_markers(host):
    """Restores the latest backup and its WAL into a scratch folder on host, starts it alone on
    a socket, and returns the markers it holds."""
    script = """set -e
d=/var/tmp/qpbx-restore; rm -rf $d; install -d -o postgres -m 0700 $d
runuser -u postgres -- pgbackrest --stanza=qpbx --pg1-path=$d restore >/dev/null
printf '' > $d/postgresql.conf; echo 'local all all trust' > $d/pg_hba.conf; chown postgres: $d/*.conf
runuser -u postgres -- /usr/lib/postgresql/17/bin/pg_ctl -D $d -w -t 120 -l $d/log \
  -o "-p 5499 -k /var/tmp -c listen_addresses= -c archive_mode=off -c hba_file=$d/pg_hba.conf" start >/dev/null
for _ in $(seq 60); do
  runuser -u postgres -- psql -h /var/tmp -p 5499 -d qpbx -qAtc 'select pg_is_in_recovery()' | grep -q f && break; sleep 1
done
runuser -u postgres -- psql -h /var/tmp -p 5499 -d qpbx -qAtc "select string_agg(t, ',' order by t) from cell_marker"
runuser -u postgres -- /usr/lib/postgresql/17/bin/pg_ctl -D $d -m fast stop >/dev/null; rm -rf $d"""
    r = on(host, script, timeout=600)
    return r.stdout.strip().splitlines()[-1] if r.stdout.strip() else r.stderr.strip()[-300:]


def cut(host, others):
    """Drops every packet between host and others (both ways), as a broken link would."""
    ips = ", ".join(ip_of(o) for o in others)
    on(host, "nft add table inet cut && nft 'add chain inet cut in { type filter hook input priority -10; }' "
       "&& nft 'add chain inet cut out { type filter hook output priority -10; }' "
       f"&& nft add rule inet cut in ip saddr '{{ {ips} }}' drop && nft add rule inet cut out ip daddr '{{ {ips} }}' drop",
       check=True)


def mend(host):
    on(host, "nft delete table inet cut")


def start(work):
    sh(["podman", "build", "-q", "-t", "qpbx-ci-server", os.path.join(ROOT, "ci/calls")])
    sh(["podman", "rm", "-f", *HOSTS], check=False)
    sh(["podman", "network", "rm", NET], check=False)
    sh(["podman", "network", "create", "--subnet", "10.89.77.0/24", NET])
    for host, (port, ip) in HOSTS.items():
        sh(["podman", "run", "-d", "--name", host, "--hostname", host, "--network", NET, "--ip", ip, "--privileged",
            "--systemd=always", "-p", f"127.0.0.1:{port}:22", "qpbx-ci-server"])
    for host in HOSTS:
        wait(lambda h=host: "running" in on(h, "systemctl is-system-running").stdout
             or "degraded" in on(h, "systemctl is-system-running").stdout, 60)
        sh(["podman", "cp", f"{work}/key.pub", f"{host}:/home/debian/.ssh/authorized_keys"])
        on(host, "chown debian: /home/debian/.ssh/authorized_keys && chmod 600 /home/debian/.ssh/authorized_keys",
           check=True)
    env = dict(os.environ, QPBX_CI_KEY=f"{work}/key", ANSIBLE_DEPRECATION_WARNINGS="False")
    play = subprocess.run(["ansible-playbook", "-i", "inventories/cell", "site.yml"], cwd=os.path.join(ROOT, "ansible"),
                          env=env, text=True, capture_output=True)
    open(f"{work}/playbook.log", "w").write(play.stdout + play.stderr)
    return check("the playbook installs the cell", play.returncode == 0,
                 "" if play.returncode == 0 else f"see {work}/playbook.log")


def main():
    work = os.path.join(HERE, "work")
    shutil.rmtree(work, ignore_errors=True)
    os.mkdir(work)
    sh(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", f"{work}/key"])
    try:
        if not start(work):
            return 1
        run(json.loads(on("cell-app", "cat /etc/qpbx/secrets.json", check=True).stdout)["valkey_password"])
    finally:
        if os.environ.get("KEEP") != "1":
            sh(["podman", "rm", "-f", *HOSTS], check=False)
            sh(["podman", "network", "rm", NET], check=False)
    print(f"{sum(results)}/{len(results)} passed")
    return 0 if all(results) else 1


def run(secret):
    a, b = DATA
    # 1. The cell as installed.
    roles = {h: pg_primary(h) for h in DATA}
    check("PostgreSQL: site A primary, site B a replica", roles == {a: True, b: False}, roles)
    lag = on(a, "runuser -u postgres -- psql -qAtc \"select state from pg_stat_replication\"").stdout.strip()
    check("PostgreSQL: site B streams from site A", lag == "streaming", lag)
    check("the app writes through the primary", app_write())
    check("Kamailio reads from the database", kamailio_reads())
    ok, status = backup_now()
    check("backup: the app server backs up site A (the primary)", ok, status)
    sql(a, "create table cell_marker (t text); insert into cell_marker values ('before failover')")
    check("Valkey: site A primary, site B its replica, Sentinel agrees",
          valkey_role(a, secret) == "master" and valkey_role(b, secret) == "slave" and valkey_master(secret) == ip_of(a),
          f"{valkey_role(a, secret)}, {valkey_role(b, secret)}, sentinel {valkey_master(secret)}")

    # 2. Site A's data server stops hard.
    sh(["podman", "kill", a])
    t = wait(lambda: pg_primary(b) is True, 90)
    check("PostgreSQL: site B promoted after site A stopped", t is not None and t <= 45, f"{t:.0f} s" if t else "not in 90 s")
    t = wait(app_write, 60)
    check("the app writes again (to site B)", t is not None, f"{t:.0f} s after the promotion" if t is not None else "")
    check("Kamailio reads from site B", wait(kamailio_reads, 30) is not None)
    t = wait(lambda: valkey_master(secret) == ip_of(b), 60)
    check("Valkey: Sentinel promotes site B", t is not None, f"{t:.0f} s" if t is not None else "")

    sql(b, "insert into cell_marker values ('after failover'); select pg_switch_wal()")
    ok, status = backup_now()
    check("backup: the app server backs up site B (the new primary)", ok, status)

    # 3. Site A comes back as a replica.
    sh(["podman", "start", a])
    t = wait(lambda: pg_primary(a) is False and
             on(b, "runuser -u postgres -- psql -qAtc \"select state from pg_stat_replication\"").stdout.strip() == "streaming",
             180)
    check("PostgreSQL: site A rejoins as a replica of site B", t is not None, f"{t:.0f} s" if t is not None else "")
    t = wait(lambda: valkey_role(a, secret) == "slave", 60)
    check("Valkey: site A rejoins as a replica", t is not None)
    held = on("cell-app", "runuser -u postgres -- pgbackrest --stanza=qpbx info --output=json").stdout
    count = len(json.loads(held)[0]["backup"]) if held.strip().startswith("[") else 0
    check("backup: both backups in one repository", count >= 3, f"{count} backups (the first at install)")
    markers = restored_markers(a)
    check("restore: the backups bring back what both sides wrote", markers == "after failover,before failover", markers)

    # 4. The primary (site B) loses its links to site A and the witness, while the app reaches both.
    cut(b, [a, "cell-witness"])
    cut(a, [b])
    on("cell-witness", f"nft add table inet cut && nft 'add chain inet cut in {{ type filter hook input priority -10; }}' "
       f"&& nft add rule inet cut in ip saddr {ip_of(b)} drop")
    both, demoted, promoted = 0, None, None
    t0 = time.monotonic()
    while time.monotonic() - t0 < 90 and not (demoted and promoted):
        pa, pb = pg_primary(a), pg_primary(b)
        both += pa is True and pb is True
        if pb is not True and demoted is None:
            demoted = time.monotonic() - t0
        if pa is True and promoted is None:
            promoted = time.monotonic() - t0
        time.sleep(1)
    check("cut off from the votes, site B steps down", demoted is not None, f"{demoted:.0f} s" if demoted else "")
    check("site A, with the witness, promotes", promoted is not None, f"{promoted:.0f} s" if promoted else "")
    check("never two primaries", both == 0, f"{both} seconds with two")
    check("the app writes to site A", wait(app_write, 60) is not None)
    for h in (a, b, "cell-witness"):
        mend(h)
    t = wait(lambda: pg_primary(b) is False, 180)
    check("link back: site B rejoins as a replica", t is not None, f"{t:.0f} s" if t is not None else "")


if __name__ == "__main__":
    sys.exit(main())

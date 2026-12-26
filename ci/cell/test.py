#!/usr/bin/env python3
"""A cell (cells steps 3 to 6) in containers on this machine.

Four Debian 13 systemd containers (ci/calls/Containerfile): an edge, media and app server, a
data server in "site A", one in "site B" that is also an edge, a media and an app server, and a witness (inventory
ansible/inventories/cell). The real playbook installs them; then:

0. Edges: the app drives both (JSON-RPC from the app server only); a phone registered on each
   edge (SIPp on the witness), a call from one to the other through FreeSWITCH, which sends it to
   the edge that holds the phone; failed logins split across the edges ban on both (DMQ); a
   firewall block and the operating system updates reach and come from the servers without the app
   (over SSH); a provisioned
   phone gets both edges; the health page names the cell's missing SRV records.
   Media: the app drives both media servers; calls from an edge go to the one with fewer calls;
   a drained one finishes its calls and takes no new ones; a voicemail on site B's (greeting
   sent, message brought back over SFTP) and its call records imported; site B's FreeSWITCH
   killed: only its call drops and new calls go through at once.
   Apps (apps.py): site B's server is a second app server; the two are one cluster with one
   leader, share their files in S3 (Garage on the backup container), and when the leader stops
   the other takes over: calls, registration reports, live views and jobs go on.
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
import re
import shlex
import subprocess
import sys
import shutil
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "lab", "lib"))
import qpbx_lab as lab  # noqa: E402

import apps  # noqa: E402
import media  # noqa: E402
from cell import APP, HOSTS, PHONES, SIPP, check, ip_of, on, results, sh, sipp, wait  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
NET = "qpbx-cell"
DATA = ["cell-data-a", "cell-data-b"]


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
    r = on("cell-app", "curl -s -m 10 -d '{\"jsonrpc\":\"2.0\",\"method\":\"permissions.addressReload\",\"id\":1}' "
           f"http://{ip_of('cell-app')}:5071/RPC", timeout=20)
    return '"result"' in r.stdout


def crashes():
    """The edges' Kamailio processes that died by a signal, since they were installed."""
    return {h: int(on(h, "journalctl -u kamailio --no-pager | grep -c 'exited by a signal'").stdout) for h in ("cell-app", "cell-data-b")}


def valkey_master(secret):
    r = on("cell-witness", "valkey-cli -p 26379 sentinel get-master-addr-by-name qpbx", timeout=10)
    return r.stdout.split()[0] if r.stdout.split() else None


def valkey_role(host, secret):
    r = on(host, f"REDISCLI_AUTH={shlex.quote(secret)} valkey-cli info replication | grep ^role:", timeout=10)
    return r.stdout.strip().removeprefix("role:")


def edges():
    """Two edges, one app: a phone on each, a call between them, JSON-RPC from the app only."""
    on(PHONES, f"mkdir -p {SIPP}", check=True)
    for f in ("register.xml", "answer.xml", "call_phone.xml"):
        sh(["podman", "cp", os.path.join(ROOT, "ci/calls/scenarios", f), f"{PHONES}:{SIPP}/{f}"])
    rpc = "curl -s -m 5 -d '{\"jsonrpc\":\"2.0\",\"method\":\"core.version\",\"id\":1}' http://%s:5071/RPC"
    check("the app reaches the second edge's JSON-RPC", '"result"' in on("cell-app", rpc % ip_of("cell-data-b")).stdout)
    check("another cell server is refused there", '"result"' not in on("cell-data-a", rpc % ip_of("cell-data-b")).stdout)
    s = lab.app(APP, '''
alias QPBX.Core
a = {:system, "ci"}
{:ok, plan} = Core.create_plan(%{name: "cell", outbound_minutes_per_month: 10}, a)
{:ok, t} = Core.create_tenant(%{name: "cell", slug: "cell", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}, a)
{:ok, _} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}, {:system, "lab"})
{:ok, u} = Core.create_user(t, %{email: "cell@x.test", name: "A"}, "tenant_admin", a)
s = Core.scope_for(u)
pw = for n <- ~w(101 102), into: %{} do
  {:ok, e} = Core.create_extension(s, %{number: n, name: "Ext " <> n}, a)
  {:ok, _, pw} = Core.add_device(s, e, %{label: "", kind: "softphone"}, a)
  {n, pw}
end
IO.puts("JSON" <> Jason.encode!(%{domain: t.sip_domain, pw: pw, reload: QPBX.Edge.reload("domains")}))
''')
    check("a reload reaches both edges", s["reload"] == "ok", s["reload"])
    dom, pw = s["domain"], s["pw"]
    time.sleep(3)
    reg = on(PHONES, sipp("cell-data-b", "register", 5061, "102", {"domain": dom}, f"-au 102 -ap {shlex.quote(pw['102'])}"), timeout=40)
    check("a phone registers on the second edge", "EXIT 0" in reg.stdout, reg.stdout.strip())
    reg = on(PHONES, sipp("cell-app", "register", 5062, "101", {"domain": dom}, f"-au 101 -ap {shlex.quote(pw['101'])}"), timeout=40)
    check("a phone registers on the first edge", "EXIT 0" in reg.stdout, reg.stdout.strip())
    held = lab.app(APP, f'IO.puts("JSON" <> Jason.encode!(QPBX.Core.Leader.run(QPBX.Telephony.DeviceFamilies, :edge, ["102", "{dom}"])))')
    check("the app knows the edge that holds each phone", held == ip_of("cell-data-b"), held)
    # Two exchanges: a keep-alive ping (OPTIONS, every 30 s) arriving before the call takes one.
    answer = subprocess.Popen(["podman", "exec", PHONES, "bash", "-c",
                               sipp("cell-data-b", "answer", 5061, "102", extra="-m 2", timeout=20)],
                              stdout=subprocess.PIPE, text=True)
    time.sleep(3)  # podman exec takes a moment before SIPp listens
    call = on(PHONES, sipp("cell-app", "call_phone", 5063, "101", {"to": "102", "domain": dom},
                           f"-au 101 -ap {shlex.quote(pw['101'])} -d 1000", 30), timeout=60)
    answer.communicate()
    log = on(PHONES, f"cat {SIPP}/102-5061.log {SIPP}/101-5063.log").stdout
    check("a call from the first edge's phone reaches the phone on the second edge", "ANSWERED" in log
          and "RESULT 200" in log, call.stdout.strip() + " " + " ".join(re.findall(r"RESULT \d+|ANSWERED", log)))

    # Wrong passwords from one address and port, seven to each edge: only shared counts reach the
    # ban at ten (a few more than ten: DMQ sends a count as its new value, so two edges counting at
    # once can lose one), and the ban then holds on both.
    for edge in ["cell-app", "cell-data-b"] * 7:
        on(PHONES, sipp(edge, "register", 5090, "101", {"domain": dom}, "-au 101 -ap wrong-password", 5), timeout=30)
    key = f"{ip_of(PHONES)}|5090"
    dump = "curl -s -m 5 -d '{\"jsonrpc\":\"2.0\",\"method\":\"htable.get\",\"params\":[\"ipban\",\"%s\"],\"id\":1}' http://%s:5071/RPC"
    held = [on("cell-app", dump % (key, ip_of(e))).stdout for e in ("cell-app", "cell-data-b")]
    check("failed logins split across the edges add up to one ban, held on both",
          all("auth failures" in h for h in held), " | ".join(h.strip()[:120] for h in held))
    return dom, pw


def provisioning():
    """A provisioned phone gets both edges: site A's as its outbound proxy, site B's as the backup."""
    xml = lab.app(APP, '''
alias QPBX.Core
t = Enum.find(Core.list_tenants(), &(&1.slug == "cell"))
s = Core.scope_for(hd(Core.list_users(%Core.Scope{kind: :platform}, t)))
e = Enum.find(Core.list_extensions(s), &(&1.number == "101"))
{:ok, _, _} = Core.add_device(s, e, %{label: "desk", kind: "desk_phone", mac: "00:0B:82:CE:11:01"}, {:system, "ci"})
{:ok, xml} = QPBX.Provisioning.fetch(%{mac: "000b82ce1101", password: nil, ip: "192.0.2.1", user_agent: "Grandstream GRP2612G", base_url: "https://portal.test"})
IO.puts("JSON" <> Jason.encode!(xml))
''')
    want = [f"<P48>{ip_of('cell-app')}:5061</P48>", f"<P20047>{ip_of('cell-data-b')}:5061</P20047>"]
    check("a provisioned phone gets both edges (outbound proxy and backup)", all(w in xml for w in want),
          " ".join(re.findall(r"<P(?:47|48|20047)>[^<]*</P\d+>", xml)))
    # No DNS here for the cell's SIP name: the health page says which SRV records are missing.
    dns = lab.app(APP, 'IO.puts("JSON" <> Jason.encode!(QPBX.Web.Health.run()[:components][:sip_dns]))')
    check("the health page names the cell's missing SRV records", dns.get("status") == "warning"
          and f"_sips._tcp.sip.pbx.ci.test: no {ip_of('cell-app')}:5061" in dns.get("detail", ""), str(dns)[:200])


def os_updates():
    """Every server's check for operating system updates reaches the app: its own, the other app server's, and over SSH."""
    rows = {}

    def all_read():
        nonlocal rows
        rows = lab.app(APP, '''
QPBX.Core.ServerUpdates.sweep()
IO.puts("JSON" <> Jason.encode!(for s <- QPBX.Core.list_server_updates(), into: %{}, do: {s.name, s.error}))
''')
        return len(rows) == 4

    t = wait(all_read, 180)
    check("the operating system updates of all four servers are read", t is not None, rows)
    key = "runuser -u qpbx -- ssh -i /etc/qpbx/fwd-ssh/id_ed25519 -o UserKnownHostsFile=/etc/qpbx/fwd-ssh/known_hosts " \
          f"-o BatchMode=yes qpbx-updates@{ip_of('cell-data-a')} id"
    r = on("cell-app", "echo id | " + key, timeout=20)
    check("the app's key runs only that command there", "uid=" not in r.stdout, (r.stdout + r.stderr).strip()[-120:])


def firewalls():
    """The app keeps the firewall sets of the servers without it, over SSH, through their helper."""
    lab.app(APP, '''
{:ok, _} = QPBX.Firewall.create_entry(%{level: "platform", kind: "block", scope: "sip", cidr: "203.0.113.99", reason: "cell"}, {:system, "ci"})
IO.puts("JSON true")
''')
    hosts = ["cell-data-a", "cell-data-b", "cell-witness"]
    t = wait(lambda: all("203.0.113.99" in on(h, "nft list set inet qpbx block_sip_v4").stdout for h in hosts), 30)
    check("a block reaches the data, edge and witness servers' firewalls", t is not None, f"{t:.0f} s" if t is not None else
          on("cell-app", "journalctl -u qpbx --no-pager | grep -i firewall | tail -3").stdout)
    key = "runuser -u qpbx -- ssh -i /etc/qpbx/fwd-ssh/id_ed25519 -o UserKnownHostsFile=/etc/qpbx/fwd-ssh/known_hosts " \
          f"-o BatchMode=yes qpbx-relay@{ip_of('cell-data-a')} id"
    r = on("cell-app", key + " </dev/null", timeout=20)
    check("the app's key runs only the relay there", "uid=" not in r.stdout, (r.stdout + r.stderr).strip()[-120:])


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
  -o "-p 5499 -k /var/tmp -c listen_addresses= -c max_connections=300 -c archive_mode=off -c hba_file=$d/pg_hba.conf" start >/dev/null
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
    apps.s3_store(work)
    env = dict(os.environ, QPBX_CI_KEY=f"{work}/key", ANSIBLE_DEPRECATION_WARNINGS="False")
    play = subprocess.run(["ansible-playbook", "-i", "inventories/cell", "-e", f"@{work}/s3.json", "site.yml"],
                          cwd=os.path.join(ROOT, "ansible"),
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
        died = crashes()
        check("Kamailio never crashed", not any(died.values()), died)
    finally:
        if os.environ.get("KEEP") != "1":
            sh(["podman", "rm", "-f", *HOSTS], check=False)
            sh(["podman", "network", "rm", NET], check=False)
    print(f"{sum(results)}/{len(results)} passed")
    return 0 if all(results) else 1


def run(secret):
    a, b = DATA
    dom, pw = edges()
    media.run(dom, pw)
    provisioning()
    firewalls()
    os_updates()
    apps.run(dom, pw)
    # 1. The cell as installed.
    roles = {h: pg_primary(h) for h in DATA}
    check("PostgreSQL: site A primary, site B a replica", roles == {a: True, b: False}, roles)
    lag = on(a, "runuser -u postgres -- psql -qAtc \"select state from pg_stat_replication\"").stdout.strip()
    check("PostgreSQL: site B streams from site A", lag == "streaming", lag)
    check("the app writes through the primary", app_write())
    # A reload within 5 s of the app's own is refused.
    check("Kamailio reads from the database", wait(kamailio_reads, 15) is not None)
    ok, status = backup_now()
    check("backup: the app server backs up site A (the primary)", ok, status)
    sql(a, "create table cell_marker (t text); insert into cell_marker values ('before failover')")
    check("Valkey: site A primary, site B its replica, Sentinel agrees",
          valkey_role(a, secret) == "master" and valkey_role(b, secret) == "slave" and valkey_master(secret) == ip_of(a),
          f"{valkey_role(a, secret)}, {valkey_role(b, secret)}, sentinel {valkey_master(secret)}")

    # 2. Site A's data server stops hard, with writes site B never got.
    on(b, "pkill -STOP -f '[w]alreceiver'")
    sql(a, "create table never_sent (t text); insert into never_sent select repeat('x', 100) from generate_series(1, 500)")
    sh(["podman", "kill", a])
    on(b, "pkill -CONT -f '[w]alreceiver'")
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
    left = on(a, "runuser -u postgres -- psql -d qpbx -qAtc \"select to_regclass('never_sent') is null\"").stdout.strip()
    check("PostgreSQL: its writes site B never got are gone (copied again)", left == "t", left)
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

#!/usr/bin/env python3
"""A directory with a standby (docs/DIRECTORY.md) in containers on this machine, and one cell.

The real playbook installs the directory on one server and the cell on another (app and data, no
telephony); the cell joins. Then, without the cell joining again:

1. What the playbook refuses before it writes anything on any server: a fresh server listed before the running
   directory, a server with companies among fresh ones, servers without a private network between them.
2. The directory grows into two servers and a witness, over WireGuard (its files move to S3, Garage on the
   backup container), the playbook stopped halfway and run again: the same authority, secrets and data on
   both, no Valkey, a certificate challenge of one answered by the other, a sign-in begun on one going on on the
   other, a backup.
3. The standby stopped hard and back: how long changes wait.
4. The primary stopped hard: no change it answered is missing at the other; the cell compares its names by itself.
   It comes back as a replica.
5. The primary cut off from the other server and the witness, but not from the cell: the same, and it refuses its
   visitors until the link is back; then one app server leads.
6. The app stopped on the leader: refused there too, also after a restart of the server.
7. The witness, the standby and the first server each lost and a fresh one in its place, with what the playbook
   refuses on the way.

In 3 to 6 the sign-in page, a request with an API key, the cell's heartbeat, a new name and a call share
are asked for all the time, by the directory's one name with its two addresses (in 5 and 6 the failed one's first):
how long until each lasts.

Needs what ci/cell/test.py needs, except FreeSWITCH's package; output in ci/cell/work/. KEEP=1 leaves the
containers running; MEMORY (1g) is the most each may use.
"""

import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "lab", "lib"))
import qpbx_lab as lab  # noqa: E402

import apps  # noqa: E402
import cell  # noqa: E402
from cell import (check, containers, cut, fresh, ip_of, mend, on, pg_primary, play, playbook, remove, results,  # noqa: E402
                  sh, sql, wait)

HERE = os.path.dirname(os.path.abspath(__file__))
A, B, WITNESS = "dir-a", "dir-b", "dir-witness"
# By its own name in the network's DNS, where the directory finds it.
CELL = "portal.cell.ci.test"
NAME = "portal.dir.ci.test"
cell.HOSTS.clear()
# The first server's is the one the cell's curl tries first (RFC 6724: the longest prefix in common).
cell.HOSTS.update({A: (2241, "10.89.77.12"), B: (2242, "10.89.77.11"), WITNESS: (2243, "10.89.77.13"),
                   CELL: (2244, "10.89.77.14"), apps.STORE: (2245, "10.89.77.15")})

# In the network between the directory's servers; their WireGuard keys once they have one.
INSIDE = {A: "10.214.0.1", B: "10.214.0.2", WITNESS: "10.214.0.3", CELL: "10.214.0.4"}
KEYS = {}
MEMORY = ("--memory", os.environ.get("MEMORY", "1g"))

# With an email's proof of work, as the page's script does it.
SIGN_IN = r"""
import base64, hashlib, html, json, re, subprocess, sys, urllib.parse
name, a, b = sys.argv[1:]
def curl(ip, *args):
    return subprocess.run(["curl", "-s", "-m", "10", "--cacert", "/etc/qpbx/outbound-ca.pem", "--resolve",
                           f"{name}:443:{ip}", f"https://{name}/login", *args], capture_output=True, text=True).stdout
page = html.unescape(curl(a, "-c", "/tmp/jar"))
c = json.loads(re.search(r'data-pow-challenge="(\{.*?\})"', page)[1])
c["number"] = next(n for n in range(c.pop("maxnumber") + 1)
                   if hashlib.sha256(f"{c['salt']}{n}".encode()).hexdigest() == c["challenge"])
form = urllib.parse.urlencode({"_csrf_token": re.search(r'name="_csrf_token"[^>]*value="([^"]+)"', page)[1],
                               "pow": base64.b64encode(json.dumps(c).encode()).decode(), "login[email]": "nobody@ci.test"})
print(len(re.findall(r'href="https://[^"]*/login#email=nobody', curl(b, "-b", "/tmp/jar", "-d", form))))
"""


def rpc(host, code):
    return lab.app(["podman", "exec", host, "bash", "-c"], code)


def value(host, expression):
    return rpc(host, f'IO.puts("JSON" <> Jason.encode!({expression}))')


def inventory(work, name, hosts, **settings):
    """An inventory of these servers, by the settings CI's cell has: its file."""
    def host(h):
        return {"ansible_host": "127.0.0.1", "ansible_port": cell.HOSTS[h][0], "ansible_user": "debian",
                "ansible_ssh_private_key_file": f"{work}/key",
                "ansible_ssh_common_args": "-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o IdentitiesOnly=yes"}
    # On each host: the playbook's own defaults come before a group's in this file.
    settings = {"qpbx_management_ips": ["0.0.0.0/0"], "qpbx_cert_mode": "selfsigned", "qpbx_in_container": True,
                "qpbx_mail_from": "noreply@ci.test", "qpbx_smtp_host": "localhost", "qpbx_country": "IL",
                "qpbx_timezone": "Asia/Jerusalem", "qpbx_fax_mail": False,
                "qpbx_outbound_ca_pem": open(f"{work}/ca.pem").read()} | settings
    def inside(h):
        if len(hosts) == 1 or settings.get("qpbx_cell_ip") == "":
            return {}
        return {"qpbx_cell_ip": INSIDE[h]} | ({"qpbx_wg_key": KEYS[h], "qpbx_wg_address": ip_of(h)} if h in KEYS else {})
    groups = {"qpbx": {"hosts": {h: host(h) | settings | inside(h) | {"qpbx_roles": roles} for h, roles in hosts.items()}}}
    if settings.get("qpbx_backup_enabled"):
        groups["qpbx_backup"] = {"hosts": {apps.STORE: host(apps.STORE)}}
    with open(f"{work}/{name}.json", "w") as f:
        json.dump({"all": {"children": groups}}, f)
    return f"{work}/{name}.json"


def install(work, name, hosts, **settings):
    return playbook(work, name, "-i", inventory(work, name, hosts, **settings))


def network(host):
    """The server's own key for the network between them, as docs/DIRECTORY.md says."""
    KEYS[host] = on(host, "apt-get -qq update && apt-get -qq install -y wireguard-tools >/dev/null && umask 077 && "
                    "wg genkey > /etc/wireguard/qpbx0.key && wg pubkey < /etc/wireguard/qpbx0.key", check=True, timeout=300).stdout.strip()


def refuses(work, name, text, hosts, **settings):
    """The playbook stops with `text` and has changed nothing on any of these servers."""
    ok, out = play(work, name, "-i", inventory(work, name, hosts, **settings))
    # The same text, as ansible folds it.
    said = text in " ".join(out.split())
    return check(f"refused: {name}", not ok and said and not re.search(r"changed=[1-9]", out),
                 "" if said else f"see {work}/{name}.log")


def halfway(work, name, until):
    """The playbook of an inventory made before, killed when it comes to a task."""
    env = dict(os.environ, ANSIBLE_DEPRECATION_WARNINGS="False")
    ran = subprocess.Popen(["ansible-playbook", "-i", f"{work}/{name}.json", "site.yml"], cwd=os.path.join(cell.ROOT, "ansible"),
                           env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    reached = False
    with open(f"{work}/{name}-halfway.log", "w") as log:
        for line in ran.stdout:
            log.write(line)
            if until in line:
                reached = True
                break
    ran.kill()
    ran.wait()
    return check(f"the playbook killed at: {until}", reached)


def sign(work, host, name):
    """A certificate the others trust in place of the self-signed one."""
    csr = on(host, f"openssl req -new -key /etc/qpbx/tls/privkey.pem -subj /CN={name}", check=True).stdout
    with open(f"{work}/web.csr", "w") as f:
        f.write(csr)
    sh(f"cd {work} && openssl x509 -req -in web.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 90 "
       f"-extfile <(printf 'subjectAltName=DNS:{name}') -out web.pem 2>/dev/null", executable="/bin/bash")
    sh(["podman", "cp", f"{work}/web.pem", f"{host}:/tmp/web.pem"])
    on(host, "cat /tmp/web.pem | runuser -u qpbx-acme -- tee /etc/qpbx/tls/fullchain.pem >/dev/null; "
       "/usr/local/sbin/qpbx-tls-reload", check=True)


def curl(path, *args, at=None):
    """From the cell, by the directory's name; `at` one address of it instead of both. The status."""
    pin = f"--resolve {NAME}:443:{at}" if at else ""
    return on(CELL, f"curl -s -m 10 --connect-timeout 6 -o /dev/null -w '%{{http_code}}' --cacert /etc/qpbx/outbound-ca.pem {pin} "
              f"https://{NAME}{path} {' '.join(shlex.quote(a) for a in args)}", timeout=20).stdout


NEW = [0]


def new_company():
    """A company made in the cell, its names reserved on the directory: its slug, or None."""
    NEW[0] += 1
    slug = f"c{NEW[0]}"
    made = value(CELL, f'''elem(QPBX.Core.create_tenant(%{{name: "{slug}", slug: "{slug}", timezone: "UTC", locale: "en",
        plan_id: hd(QPBX.Core.list_plans()).id}}, {{:system, "ci"}}), 0)''')
    return slug if made == "ok" else None


def heartbeat():
    return value(CELL, "(QPBX.Directory.Membership.beat(); m = QPBX.Directory.membership(); "
                 "m.last_error == nil or DateTime.compare(m.last_success_at, m.last_error_at) == :gt)")


def share():
    """The directory answers a report of the reseller's calls with a share, by the proof of the last one."""
    return value(CELL, '''(case QPBX.Directory.Membership.ask("/directory/shares", %{shares: for(r <- QPBX.Directory.CallShares.held(),
        do: %{id: r.id, calls: r.calls, share: r.share || 0, grant: r.grant, asking: false, proof: r.proof})}) do
        {:ok, %{"shares" => [%{"share" => n}]}} -> n > 0
        _ -> false
      end)''')


def during(what, event, done, key, at=None, goal="the other server takes over"):
    """Runs `event` while everything is asked for, until 20 seconds after `done` and all of it works, a
    minute more at most: when each works for good.
    `at`: the addresses as visitors have them, instead of the DNS's order."""
    probes = {"the sign-in page": lambda: curl("/login", at=at) == "200",
              "a request with a key": lambda: curl("/v1/me", "-H", f"Authorization: Bearer {key}", at=at) == "200",
              "the cell's heartbeat": heartbeat, "a new name": lambda: new_company() is not None, "a call share": share}
    tries, over = {n: [] for n in probes}, threading.Event()

    def ask(name, probe):
        while not over.is_set():
            start = time.monotonic()
            try:
                ok = bool(probe())
            except (SystemExit, subprocess.TimeoutExpired):
                ok = False
            tries[name].append((start, time.monotonic(), ok))
            over.wait(1)

    threads = [threading.Thread(target=ask, args=p) for p in probes.items()]
    for t in threads:
        t.start()
    time.sleep(8)
    event()
    t0 = time.monotonic()
    took = wait(done, 120)
    check(f"{what}: {goal}", took is not None, f"{took:.0f} s" if took is not None else "not in 120 s")
    time.sleep(20)
    wait(lambda: all(ok for log in tries.values() for _, _, ok in log[-3:]), 60)
    over.set()
    for t in threads:
        t.join()
    for name, log in tries.items():
        after = [(end - t0, ok) for _, end, ok in log if end > t0]
        failed = [end for end, ok in after if not ok]
        back = next((end for end, ok in after if ok and end > max(failed, default=0)), None)
        slowest = max(end - start for start, end, _ in log)
        check(f"{what}: {name} goes on", back is not None and back <= 90,
              ("never failed" if not failed else f"failed {len(failed)} times, for good again after {back:.0f} s" if back else "still failing")
              + f", the slowest answer took {slowest:.1f} s")


def refused(host):
    """Port 443 refuses, so that a browser goes to the other address; port 80 still answers."""
    plain = on(CELL, f"curl -s -m 10 -o /dev/null -w '%{{http_code}}' http://{ip_of(host)}/").stdout
    return curl("/login", at=ip_of(host)) == "000" and plain == "301"


def lets_go(what, host):
    took = wait(lambda: refused(host), 60)
    said = on(host, "journalctl -u qpbx-directory-door -o short-iso --no-pager | grep refused | tail -1").stdout.strip()
    check(f"{what}: it refuses its visitors, who go to the other", took is not None and "Visitors are refused since" in said
          and "refused" in on(host, "systemctl show -P StatusText qpbx-directory-door").stdout, said)


def let_in_again(what, host):
    took = wait(lambda: curl("/login", at=ip_of(host)) == "200", 180)
    check(f"{what}: its visitors are let in again", took is not None, f"{took:.0f} s" if took is not None else "")


class Marks:
    """Rows written on the primary one after the other: those it answered are on the server that takes over."""

    def __init__(self, work, host):
        sql(host, "create table if not exists ci_marks (n bigint primary key)")
        self.path = f"{work}/marks-{host}-{time.time():.0f}"
        with open(self.path, "w") as f:
            self.ran = subprocess.Popen(["podman", "exec", host, "timeout", "180", "bash", "-c",
                "n=$(date +%s)000000; while true; do n=$((n + 1)); runuser -u postgres -- psql -d qpbx -qAtXc "
                "\"insert into ci_marks values ($n) returning n, extract(epoch from clock_timestamp())\"; sleep 0.05; done"],
                stdout=f, stderr=subprocess.DEVNULL)
        # Enough of them before anything fails, also on a busy machine.
        wait(lambda: open(self.path).read().count("|") > 50, 60)

    def check(self, what, host):
        self.ran.wait()
        rows = [line.split("|") for line in open(self.path).read().splitlines() if line.count("|") == 1]
        n = [int(r[0]) for r in rows]
        at = [float(r[1]) for r in rows]
        there = sql(host, f"select count(*) from ci_marks where n = any('{{{','.join(map(str, n))}}}')").stdout.strip()
        # A row's time is when it was asked for.
        longest = max((b - a for a, b in zip(at, at[1:], strict=False)), default=0)
        check(f"{what}: every change it answered is there", len(n) > 50 and there == str(len(n)), f"{there} of {len(n)}")
        print(f"note  {what}: the longest a change waited: {longest:.1f} s", flush=True)


def writes(host):
    return on(host, "timeout 2 runuser -u postgres -- psql -d qpbx -qAtXc 'insert into ci_marks values (-1) on conflict (n) do update set n = -1'"
              ).returncode == 0


def together(primary):
    """The other server has every change before it is answered."""
    return sql(primary, "select sync_state from pg_stat_replication").stdout.strip() in ("sync", "quorum")


def one_leads(what):
    def runs(host):
        try:
            return value(host, "is_pid(Process.whereis(QPBX.Edge.Presence)) and QPBX.Core.Leader.leader?()")
        except SystemExit:
            return None

    def idle(host):
        return value(host, "Process.whereis(QPBX.Edge.Presence) == nil and not QPBX.Core.Leader.leader?()")
    ok = wait(lambda: sorted([runs(A) is True, runs(B) is True]) == [False, True] and idle(B if runs(A) else A), 60)
    check(f"{what}: one app server runs what runs once, the other none of it", ok is not None)


def replaced(work, name, lost, first, hosts):
    """A fresh server in the place of a lost one, as docs/DIRECTORY.md says; `first` is one that is left."""
    names, rows = facts(first), sql(first, "select count(*) from ci_marks").stdout
    out = on(first, "apt-get -qq install -y etcd-client >/dev/null; "
             f"etcdctl member remove $(etcdctl member list | awk -F', ' '$3 == \"{lost}\" {{print $1}}')", timeout=300)
    check(f"{name}: its vote is taken out", "removed" in out.stdout, (out.stdout + out.stderr)[-200:])
    network(lost)
    if not install(work, name, hosts, qpbx_domain="dir.ci.test", **SETTINGS):
        return False
    votes = on(first, "etcdctl endpoint health --cluster 2>&1").stdout.count("is healthy")
    check(f"{name}: three votes", votes == 3, votes)
    if lost != WITNESS:
        sign(work, lost, NAME)
        check(f"{name}: a replica, with every change", wait(lambda: pg_primary(lost) is False and together(first), 120) is not None
              and sql(lost, "select count(*) from ci_marks").stdout == rows)
        check(f"{name}: the same authority and secrets", facts(lost) == names)
        let_in_again(name, lost)
        one_leads(name)
    check(f"{name}: the cell's heartbeat", wait(heartbeat, 60) is not None)
    return True


SETTINGS = {}


def facts(host):
    return on(host, "openssl x509 -noout -fingerprint -sha256 -in /etc/nginx/qpbx-directory-ca.pem; "
              "python3 -c 'import json; d = json.load(open(\"/etc/qpbx/secrets.json\")); "
              "print([d[k] for k in (\"secret_key_base\", \"cloak_key\")])' | sha256sum").stdout


def streaming(primary):
    return sql(primary, "select state from pg_stat_replication").stdout.strip() == "streaming"


def backup(host):
    r = on(host, "/usr/local/sbin/qpbx-backup db >/dev/null 2>&1; cat /var/lib/qpbx/backup-status/db.json", timeout=600)
    return '"ok": true' in r.stdout


def healthy(host):
    """What is wrong by the health page, but for the disk (this machine's)."""
    out = on(host, "curl -s -H \"Authorization: Bearer $(sed -n 's/^QPBX_HEALTH_TOKEN=//p' /etc/qpbx/qpbx.env)\" "
             "http://127.0.0.1:4000/health/details").stdout
    return {n: c for n, c in json.loads(out)["components"].items() if c["status"] in ("warning", "error") and n != "disk"}


def turned(work):
    """The playbook makes no directory of a server with companies, and goes on for one that is a directory."""
    def rules():
        return on(CELL, "nft list ruleset | grep -v counter; sha256sum /etc/qpbx/qpbx.env /etc/nftables.conf").stdout
    before, wrong = rules(), inventory(work, "turned", {CELL: ["directory"]}, qpbx_domain="cell.ci.test")
    ok, out = play(work, "turned", "-i", wrong)
    check("a server with companies does not become a directory", not ok and "This server has companies" in out and "changed=0" in out)
    on(CELL, "systemctl stop postgresql", timeout=60)
    ok, out = play(work, "turned-unread", "-i", wrong)
    check("nor one whose database cannot be read", not ok and "database that cannot be read" in out and "changed=0" in out)
    on(CELL, "systemctl start postgresql", timeout=60)
    check("nothing changed there", rules() == before)
    # Only the checks (their tag); the standby's database is a replica.
    checks = ["-i", f"{work}/standby.json", "--tags", "always"]
    ok, out = play(work, "again", *checks)
    check("a directory and its standby again", ok and out.count("No companies here") == 2)
    on(B, "systemctl stop patroni@17-main", timeout=60)
    check("its database stopped", pg_primary(B) is None)
    ok, out = play(work, "again-unread", *checks, "-l", B)
    check("and with its database down", ok and "was not checked" in out)
    on(B, "systemctl start patroni@17-main", timeout=60)
    check("which comes back", wait(lambda: pg_primary(B) is False and streaming(A), 60) is not None)
    wait(heartbeat, 60)


def main():
    work = os.path.join(HERE, "work")
    shutil.rmtree(work, ignore_errors=True)
    os.mkdir(work)
    sh(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", f"{work}/key"])
    try:
        containers(work, *MEMORY)
        apps.s3_store(work)
        if install(work, "alone", {A: ["directory"]}, qpbx_domain="dir.ci.test") and \
           install(work, "cell", {CELL: ["app", "data"]}, qpbx_domain="cell.ci.test"):
            run(work)
    finally:
        if os.environ.get("KEEP") != "1":
            remove()
    print(f"{sum(results)}/{len(results)} passed")
    return 0 if all(results) else 1


def run(work):
    sign(work, A, NAME)
    sign(work, CELL, CELL)
    # Its two addresses, the standby's before there is one.
    on(CELL, f"printf '%s {NAME}\\n' {ip_of(A)} {ip_of(B)} >> /etc/hosts", check=True)
    both = value(CELL, f'(for {{:ok, ips}} <- [:inet.getaddrs(~c"{NAME}", :inet)], ip <- ips, do: to_string(:inet.ntoa(ip)))')
    check("the directory's name has two addresses", sorted(both) == sorted([ip_of(A), ip_of(B)]), both)
    token = on(A, f"qpbx rpc 'QPBX.Release.directory_invite(\"cell\", \"https://{CELL}\")'").stdout.strip().splitlines()[-1]
    out = on(CELL, f"qpbx rpc 'QPBX.Release.directory_join(\"https://{NAME}\")' <<< {shlex.quote(token)}")
    if not check("the cell joins, the standby's address silent", "joined" in out.stdout, out.stdout.strip()[-200:]):
        return
    kept = rpc(A, '''
a = {:system, "ci"}
{:ok, plan} = QPBX.Core.create_plan(%{name: "ci", max_extensions: 10}, a)
{:ok, r} = QPBX.Core.create_reseller(%{name: "R", slug: "r", plan_ids: [plan.id], max_concurrent_calls: 10}, a)
:ok = QPBX.Directory.put_reseller_cells(r, ["cell"], a)
{:ok, file} = QPBX.Storage.put("prompts", "from before")
IO.puts("JSON" <> Jason.encode!(file))''')
    wait(lambda: value(CELL, "(QPBX.Directory.Membership.beat(); length(QPBX.Core.list_resellers()))") > 0, 60)
    key = rpc(CELL, '''
a = {:system, "ci"}
[{r, _}] = QPBX.Core.list_resellers()
{:ok, t} = QPBX.Core.create_tenant(%{name: "CI", slug: "ci", timezone: "UTC", locale: "en", plan_id: hd(QPBX.Core.list_plans()).id, reseller_id: r.id}, a)
{:ok, _, token} = QPBX.Core.create_api_key(%QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}, %{name: "ci", scopes: ["read"]}, a)
IO.puts("JSON" <> Jason.encode!(token))''')
    check("a request with a key reaches the cell", curl("/v1/me", "-H", f"Authorization: Bearer {key}", at=ip_of(A)) == "200")
    check("the cell has a share of the reseller's calls", wait(share, 30) is not None)

    before = facts(A), sql(A, "select joined_at from directory_cells").stdout

    # 1. Refused, with nothing written.
    s3 = json.load(open(f"{work}/s3.json"))
    SETTINGS.update({"qpbx_backup_enabled": True, "qpbx_backup_type": "sftp", "qpbx_backup_host": ip_of(apps.STORE),
                     "qpbx_backup_password": "directory-test-only-backup-password"} | s3)
    two, one, vote = ["directory"], ["directory"], ["witness"]
    refuses(work, "the fresh server first", f"{A} belongs to an installation and {B}, the first server of the inventory, does not",
            {B: one, A: two, WITNESS: vote}, qpbx_domain="dir.ci.test", **SETTINGS)
    refuses(work, "a server with companies and fresh ones", "This server has companies", {CELL: one, B: two, WITNESS: vote},
            qpbx_domain="cell.ci.test", **SETTINGS)
    refuses(work, "no private network", "Set qpbx_cell_ip of all three servers", {A: one, B: two, WITNESS: vote},
            qpbx_domain="dir.ci.test", qpbx_cell_ip="", **SETTINGS)
    check("nothing on the fresh servers", not any(on(h, "ls -d /etc/qpbx /var/lib/postgresql").stdout for h in (B, WITNESS)))

    # 2. The standby.
    for h in (A, B, WITNESS):
        network(h)
    pair = {A: one, B: two, WITNESS: vote}
    inventory(work, "standby", pair, qpbx_domain="dir.ci.test", **SETTINGS)
    halfway(work, "standby", "Patroni on the first data server")
    if not install(work, "standby", pair, qpbx_domain="dir.ci.test", **SETTINGS):
        return
    sign(work, B, NAME)
    moved = on(A, "qpbx rpc 'QPBX.Release.files_to_s3()'").stdout.strip()
    check("its files move to S3", "failed: 0" in moved, moved)
    check("where the standby reads them", value(B, f'elem(QPBX.Storage.get("{kept}"), 1)') == "from before")
    check("the same authority and secrets as before, on both", facts(A) == facts(B) == before[0])
    check("the cell did not join again", heartbeat() and sql(B, "select joined_at from directory_cells").stdout == before[1])
    check("one primary, streaming to the other", pg_primary(A) is True and pg_primary(B) is False and streaming(A))
    check("one cluster, one leader", wait(lambda: apps.leads(A) != apps.leads(B) and len((apps.state(A) or {}).get("nodes", [])) == 1, 60)
          is not None, f"{apps.state(A)} {apps.state(B)}")
    ran = {h: on(h, "systemctl is-active valkey-server valkey-sentinel kamailio freeswitch postfix").stdout.split().count("active")
           for h in (A, B, WITNESS)}
    check("no Valkey and no telephony", not any(ran.values()), ran)
    check("healthy, both", wait(lambda: healthy(A) == healthy(B) == {}, 60) is not None, f"{healthy(A)} {healthy(B)}")
    for one, other in ((A, B), (B, A)):
        path = "/.well-known/acme-challenge/ci"
        on(one, f"install -D -m 644 <(echo proof-{one}) /var/lib/qpbx-acme-webroot{path}", check=True)
        got = on(CELL, f"curl -s -m 10 -H 'Host: {NAME}' http://{ip_of(other)}{path}; "
                 f"curl -s -m 10 -o /dev/null -w ' %{{http_code}}' -H 'Host: {NAME}' http://{ip_of(other)}{path}-none").stdout
        on(one, f"rm /var/lib/qpbx-acme-webroot{path}")
        check(f"a certificate challenge of {one} through {other}", got.split() == [f"proof-{one}", "404"], got)

    def asked():
        return sum(int(on(h, "grep -c well-known /var/log/nginx/access.log").stdout or 0) for h in (A, B))
    count = asked()
    odd = "/.well-known/acme-challenge/"
    got = [on(CELL, f"curl -s -m 10 --path-as-is -o /dev/null -w '%{{http_code}}' 'http://{ip_of(A)}{odd}{name}'").stdout
           for name in ("x%0ay", "x%0a", "%2e%2e/acme-challenge/x", "a/b", "x%2520", "")]
    time.sleep(2)
    check("no question goes round between the two", all(g in ("403", "404") for g in got) and asked() - count <= 2 * len(got),
          f"{got}, {asked() - count} requests")
    for one, other in ((A, B), (B, A)):
        got = on(CELL, f"python3 -c {shlex.quote(SIGN_IN)} {NAME} {ip_of(one)} {ip_of(other)}")
        check(f"a sign-in begun on {one} goes on on {other}", got.stdout.strip() == "1", (got.stdout + got.stderr)[-200:])
    check("a backup", backup(A))

    turned(work)
    faults(work, key)
    lost_for_good(work, pair, before)


def faults(work, key):
    # 3. The standby gone for a while.
    check("the two have the same before a change is answered", wait(lambda: together(A), 60) is not None)
    marks = Marks(work, A)

    def silent():
        # As without power: nothing says goodbye.
        cut(B, [A, WITNESS])
        sh(["podman", "kill", B])
    during("the standby stopped", silent, lambda: writes(A), key, goal="changes go on")
    marks.check("the standby stopped", A)
    sh(["podman", "start", B])
    check("back, it has every change first again", wait(lambda: together(A), 180) is not None)
    let_in_again("back", B)
    one_leads("back")

    # 4. The primary stopped hard.
    heard = "select database, coalesce(extract(epoch from reconciled_at), 0) from directory_membership"
    before_it = sql(CELL, heard).stdout.strip().split("|")
    marks = Marks(work, A)
    during("the primary stopped", lambda: sh(["podman", "kill", A]), lambda: pg_primary(B) is True, key)
    marks.check("the primary stopped", B)

    def compared(since):
        now = sql(CELL, heard).stdout.strip().split("|")
        return now[0] != since[0] and float(now[1]) > float(since[1])
    took = wait(lambda: compared(before_it), 90)
    check("the cell compared its names by itself", took is not None, f"{took:.0f} s more" if took is not None else sql(CELL, heard).stdout)
    # As after a restore: a name is gone and the database another one.
    gone = new_company()
    sql(B, f"delete from directory_entries where value = '{gone}'")
    sql(CELL, "update directory_membership set database = 'another'")
    took = wait(lambda: value(B, f'QPBX.Directory.lookup("slug", "{gone}") != nil'), 90)
    check("a name that is gone comes back", took is not None, f"{took:.0f} s" if took is not None else "")
    sh(["podman", "start", A])
    took = wait(lambda: pg_primary(A) is False and together(B), 180)
    check("back, it is a replica", took is not None, f"{took:.0f} s" if took is not None else "")
    let_in_again("back", A)
    check("a backup of the new primary", backup(A))

    # 5. Cut off from the votes, not from the cell.
    twice = []

    def split():
        cut(B, [A, WITNESS])

    def promoted():
        a, b = pg_primary(A), pg_primary(B)
        if a and b:
            twice.append(time.monotonic())
        return a is True
    marks = Marks(work, B)
    during("the primary cut off", split, promoted, key, at=f"{ip_of(B)},{ip_of(A)}")
    marks.check("the primary cut off", A)
    # Until its votes run out it still says so, and answers no change.
    print(f"note  the primary cut off: both said primary {len(twice)} times", flush=True)
    lets_go("the primary cut off", B)
    mend(B)
    took = wait(lambda: pg_primary(B) is False and together(A), 180)
    check("the link back, it is a replica", took is not None, f"{took:.0f} s" if took is not None else "")
    let_in_again("the link back", B)
    wait(lambda: len((apps.state(A) or {}).get("nodes", [])) == 1, 120)
    one_leads("the link back")

    # 6. The app gone, nginx there.
    leader = A if apps.leads(A) else B
    other = B if leader == A else A
    during("the leader's app stopped", lambda: on(leader, "systemctl disable --now qpbx", timeout=90), lambda: apps.leads(other), key,
           at=f"{ip_of(leader)},{ip_of(other)}")
    lets_go("the leader's app stopped", leader)
    on(leader, "systemctl restart nftables nginx")
    time.sleep(8)
    check("also after the firewall and nginx start anew", refused(leader))
    sh(["podman", "restart", "-t", "20", leader])
    wait(lambda: on(leader, "systemctl is-active nginx").stdout.strip() == "active", 60)
    lets_go("and after a start of the server", leader)
    on(leader, "systemctl enable --now qpbx", timeout=90)
    let_in_again("the app back", leader)
    one_leads("the app back")


def lost_for_good(work, pair, before):
    # 7.
    wait(lambda: together(A) or together(B), 180)
    fresh(work, WITNESS, *MEMORY)
    if not replaced(work, "another witness", WITNESS, A, pair):
        return
    sh(["podman", "rm", "-f", B])
    wait(lambda: pg_primary(A) is True and writes(A), 120)
    fresh(work, B, *MEMORY)
    if not replaced(work, "another standby", B, A, pair):
        return
    sh(["podman", "rm", "-f", A])
    check("the first server lost", wait(lambda: pg_primary(B) is True and writes(B), 120) is not None)
    fresh(work, A, *MEMORY)
    kept_there, turned_round = (facts(B), sql(B, "select count(*) from ci_marks").stdout), {h: pair[h] for h in (B, A, WITNESS)}
    network(A)
    refuses(work, "a fresh server in the place of the first", f"{A}, the first server of the inventory, does not", pair,
            qpbx_domain="dir.ci.test", **SETTINGS)
    on(A, "mkdir /etc/qpbx && echo '{\"cloak_key\": \"other\", \"db_password\": \"other\"}' > /etc/qpbx/secrets.json", check=True)
    refuses(work, "a server of another installation", "belong to different installations", turned_round, qpbx_domain="dir.ci.test", **SETTINGS)
    on(A, "rm -r /etc/qpbx && apt-get -qq install -y postgresql-17 >/dev/null && systemctl start postgresql@17-main && "
       "runuser -u postgres -- createdb mine", check=True, timeout=300)
    refuses(work, "a server with a database of its own", f"{A} has a database", turned_round, qpbx_domain="dir.ci.test", **SETTINGS)
    on(A, "runuser -u postgres -- dropdb mine", check=True)
    check("the server that is left is as before", (facts(B), sql(B, "select count(*) from ci_marks").stdout) == kept_there and writes(B))
    if replaced(work, "the first server lost, the other one first", A, B, turned_round):
        check("a backup from the first one now", backup(B))
        check("the cell never joined again", sql(B, "select joined_at from directory_cells").stdout == before[1])


if __name__ == "__main__":
    sys.exit(main())

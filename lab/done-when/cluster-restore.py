#!/usr/bin/env python3
"""#8 lab check: a whole cell lost and built again from its backups.

Needs the cell lab/done-when/cluster.py leaves (three libvirt VMs, with their company "cell") with
backups to S3 in its answers, a fourth, fresh machine (snapshot `fresh`, 2 CPUs and 2 GB) and the
release in /tmp there (install.sh, qpbx-bundle.tar.gz and .sig, public.asc), the backup answers of
before the cell in /tmp/old.env (no S3 file store in them) and /tmp/s3-ca.pem; snapshots `fresh` of
the second and the witness.

1. With the database on the second server: a backup works, and its health is known on both.
2. A file and an extension in the backups, one more extension only in the archived WAL; then all
   three machines are switched off for good.
3. install.sh --restore on the fourth: a single server with everything, the files read from S3.
4. A second server and a witness invited: a healthy cell again, phones and backups working.

usage: cluster-restore.py <first-ip> <second-ip> <witness-ip> <spare-ip> <first-vm> <second-vm> <witness-vm>
"""
import json
import os
import re
import socket
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import check, results, run  # noqa: E402

A, B, W, C, VM_A, VM_B, VM_W = sys.argv[1:]
SSH = {ip: lab.ssh_to(ip) for ip in (A, B, W, C)}
INSTALL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../packaging/release/install.sh")
LABEL = "b" + lab.RUN[-5:]
SCOPE = '''
alias QPBX.Core
t = Enum.find(Core.list_tenants(), &(&1.slug == "cell"))
s = %Core.Scope{kind: :tenant, tenant_id: t.id}
a = {:system, "lab"}
'''
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
    probe.connect((C, 5060))
    HERE = probe.getsockname()[0]


def virsh(*args):
    subprocess.run(["virsh", "-c", "qemu:///system", *args], check=True, capture_output=True)


def healthy(first, servers, tries=30):
    for _ in range(tries):
        p = run(SSH[first], "sudo /usr/local/sbin/qpbx cluster status")
        if p.returncode == 0 and len(re.findall(r" ok(,|$)", p.stdout, re.M)) == servers:
            return True
        time.sleep(10)
    print(p.stdout + p.stderr, flush=True)
    return False


def primary_on(first, vm):
    """The database's primary moved to `vm` when it is not there."""
    for _ in range(12):
        if re.search(rf"^{vm} .*database primary", run(SSH[first], "sudo /usr/local/sbin/qpbx cluster status").stdout, re.M):
            return True
        run(SSH[first], f"sudo runuser -u postgres -- patronictl -c /etc/patroni/17-main.yml switchover qpbx --candidate {vm} --force")
        time.sleep(10)
    return False


def backup(first, kind):
    p = run(SSH[first], f"sudo /usr/local/sbin/qpbx-backup {kind}")
    if p.returncode:
        print(p.stdout[-1500:], flush=True)
    return p.returncode == 0


def backups_health(ip):
    return lab.app(SSH[ip], 'c = QPBX.Web.Health.run().components.backups; IO.puts("JSON" <> Jason.encode!([c.status, c.detail]))')


def extension(ip, number):
    lab.app(SSH[ip], SCOPE + f'{{:ok, _}} = Core.create_extension(s, %{{number: "{number}", name: "R {number}"}}, a); IO.puts("JSON1")')


def join(first, vm, ip, roles):
    virsh("snapshot-revert", vm, "fresh", "--running", "--force")
    time.sleep(8)
    with open(INSTALL) as f:
        run(SSH[ip], "cat > /tmp/install.sh; sudo systemctl restart systemd-timesyncd; sleep 4", stdin=f.read())
    out = run(SSH[first], f"sudo /usr/local/sbin/qpbx cluster invite {ip} --roles {roles}")
    token = re.search(r"--join (\S+)", out.stdout)
    if not token:
        raise SystemExit("no invitation:\n" + out.stdout + out.stderr)
    p = run(SSH[ip], f"sudo bash /tmp/install.sh --join {token[1]} 2>&1")
    print(p.stdout[-300:], flush=True)
    return p.returncode == 0


# 1. The backups of a cell whose database is not on the server that runs them.
check("the database is on the second server", primary_on(A, VM_B))
check("the first server backs it up", backup(A, "db"))
state = {ip: backups_health(ip) for ip in (A, B)}
check("both servers know the backups' state", all("db: 0 h ago" in s[1] for s in state.values()), state)

# 2. What must come back.
kept = lab.app(SSH[A], SCOPE + f'''
{{:ok, key}} = QPBX.Storage.put("voicemail", "from the lost cell {LABEL}")
pw = for n <- ["301", "302"], into: %{{}} do
  {{:ok, _, pw}} = Core.add_device(s, Enum.find(Core.list_extensions(s), &(&1.number == n)), %{{label: "{LABEL}", kind: "desk_phone"}}, a)
  {{n, pw}}
end
IO.puts("JSON" <> Jason.encode!(%{{key: key, pw: pw, domain: t.sip_domain}}))''')
first, last = "4" + LABEL[-2:].translate(str.maketrans("abcdef", "012345")), "5" + LABEL[-2:].translate(str.maketrans("abcdef", "012345"))
extension(A, first)
check("files and database backed up", backup(A, "files") and backup(A, "db"))
extension(B, last)
run(SSH[B], "cd /; sudo -u postgres psql -Atc 'select pg_switch_wal()'")
time.sleep(15)
for vm in (VM_A, VM_B, VM_W):
    virsh("destroy", vm)
print("       the whole cell is gone", flush=True)

# 3. The fourth machine.
t0 = time.time()
p = run(SSH[C], "cd /tmp && sudo bash install.sh --restore --answers old.env --yes --bundle /tmp/qpbx-bundle.tar.gz --key /tmp/public.asc 2>&1")
if p.returncode:
    print(p.stdout[-3000:], flush=True)
check("a fresh machine restores the cell's backups", p.returncode == 0 and "is restored" in p.stdout, f"{(time.time() - t0) / 60:.1f} min")
got = lab.app(SSH[C], SCOPE + f'''
file = case QPBX.Storage.get("{kept['key']}") do {{:ok, x}} -> x; e -> inspect(e) end
IO.puts("JSON" <> Jason.encode!(%{{file: file, numbers: Enum.map(Core.list_extensions(s), & &1.number), health: QPBX.Web.Health.run().components}}))''')
check("the last change before the loss is there too", {first, last} <= set(got["numbers"]), got["numbers"])
check("its files are read from the S3 store, which its answers did not name", got["file"] == f"from the lost cell {LABEL}", got["file"])
check("the store is in the installer's answers now", run(SSH[C], "sudo grep -c QPBX_STORAGE_S3_ENDPOINT /etc/qpbx-install/answers.env").stdout.strip() == "1")
bad = {k: v for k, v in got["health"].items() if v["status"] == "error" and k != "emergency"}
check("the server is healthy", not bad, bad)

# 4. A cell again.
check("a second server is invited and waits", join(C, VM_B, B, "full"))
check("a witness joins, and both are installed", join(C, VM_W, W, "witness") and healthy(C, 3))
do, ua = lab.sipua(["bash", "-c"], C)
do2, ua2 = lab.sipua(["bash", "-c"], B)
try:
    time.sleep(5)
    reg = [d(cmd="phone", name=n, ip=HERE, user=f"{e}-{LABEL}", domain=kept["domain"], password=kept["pw"][e], mode="answer")["status"]
           for d, n, e in ((do, "one", "301"), (do2, "two", "302"))]
    check("the phones register with their old passwords, one on each server", reg == ["200", "200"], reg)
    time.sleep(2)
    call = do(**{"cmd": "call", "from": "one", "to": "302", "hold": False, "wait": 20})
    check("one calls the other", call.get("status") == "200", call.get("status"))
finally:
    for u in (ua, ua2):
        u.stdin.close()
        u.terminate()
spare = run(SSH[C], "hostname -s").stdout.strip()
check("the database moves to the second server, and is backed up there", primary_on(C, VM_B) and backup(C, "db"))
check("the file is read there as well",
      lab.app(SSH[B], f'{{:ok, x}} = QPBX.Storage.get("{kept["key"]}"); IO.puts("JSON" <> Jason.encode!(x))') == f"from the lost cell {LABEL}")
check("every server is healthy", primary_on(C, spare) and healthy(C, 3), json.dumps(backups_health(B)))
print(f"{sum(results)}/{len(results)} checks passed")
sys.exit(0 if all(results) else 1)

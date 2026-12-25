#!/usr/bin/env python3
"""#8 lab check: a single server grows into a cell with the installer alone.

Needs three Debian 13 servers with SSH for the lab user: the first set up by the installer (an
empty single server, with a country in its answers), the others fresh with the same release's install.sh in /tmp; and on the
first /tmp/s3.env, the QPBX_STORAGE_S3_* answers for a store (lab/tools/s3-store.sh).

1. The first gets a company with two phones and a stored file. It invites the second server
   (full) and the witness; both join with the printed command, the second waiting for the witness.
2. Every server is healthy; company, phone passwords and file are there; the file is in S3.
3. A phone on each server, a call between them with audio both ways.
4. Nothing between the servers is open or in the clear on the network; an invitation works once.
5. The second server restarted comes back; the database moves when the primary's stops.

usage: cluster.py <first-ip> <second-ip> <witness-ip>
"""
import os
import re
import socket
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import check, results, run  # noqa: E402

A, B, W = sys.argv[1:4]
SSH = {ip: lab.ssh_to(ip, accept_new=True) for ip in (A, B, W)}
CLUSTER = "sudo /usr/local/sbin/qpbx cluster "


def invite(ip, roles):
    p = run(SSH[A], CLUSTER + f"invite {ip} --roles {roles} --answers /tmp/s3.env")
    m = re.search(r"--join (\S+)", p.stdout)
    if not m:
        raise SystemExit("no invitation:\n" + p.stdout + p.stderr)
    return m[1]


def join(ip, token):
    p = run(SSH[ip], f"sudo bash /tmp/install.sh --join {token} 2>&1")
    print(p.stdout[-1500:], flush=True)
    return p


def status():
    return run(SSH[A], CLUSTER + "status")


def healthy(tries=30):
    for _ in range(tries):
        p = status()
        if p.returncode == 0 and p.stdout.count(" ok") == 3:
            return True
        time.sleep(10)
    print(p.stdout + p.stderr, flush=True)
    return False


def reads(ip, key):
    return lab.app(SSH[ip], f'IO.puts("JSON" <> Jason.encode!(case QPBX.Storage.get("{key}") do {{:ok, x}} -> x; e -> inspect(e) end))')


s = lab.app(SSH[A], '''
alias QPBX.Core
a = {:system, "lab"}
{:ok, plan} = Core.create_plan(%{name: "cell"}, a)
{:ok, t} = Core.create_tenant(%{name: "Cell", slug: "cell", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}, a)
s = %Core.Scope{kind: :tenant, tenant_id: t.id}
pw = for n <- ~w(301 302), into: %{} do
  {:ok, e} = Core.create_extension(s, %{number: n, name: "D" <> n}, a)
  {:ok, _, pw} = Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, a)
  {n, pw}
end
{:ok, key} = QPBX.Storage.put("voicemail", "from before the cell")
IO.puts("JSON" <> Jason.encode!(%{domain: t.sip_domain, pw: pw, key: key}))
''')

second = invite(B, "full")
p = join(B, second)
check("the second server joins and waits for the witness", p.returncode == 0 and "need a witness" in p.stdout)
p = join(W, invite(W, "witness"))
check("the witness joins and the first server installs both", p.returncode == 0 and "The cell is installed" in p.stdout)
if not all(results):
    sys.exit(1)
check("every server is healthy", healthy())
check("the file from before is read on both servers", all(reads(ip, s["key"]) == "from before the cell" for ip in (A, B)))
check("it is no longer on the first server's disk", run(SSH[A], f"sudo test -e /var/lib/qpbx/{s['key']}").returncode == 1)
sums = [run(SSH[ip], "sudo sha256sum /etc/qpbx/tls/fullchain.pem").stdout for ip in (A, B)]
check("both serve the same certificate", sums[0] and sums[0] == sums[1])

# The phones run here, each against its own server.
(do_a, ua_a), (do_b, ua_b) = (lab.sipua(["bash", "-c"], edge) for edge in (A, B))
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
    probe.connect((A, 5060))
    here = probe.getsockname()[0]
try:
    one = do_a(cmd="phone", name="one", ip=here, user="301-desk", domain=s["domain"], password=s["pw"]["301"])
    two = do_b(cmd="phone", name="two", ip=here, user="302-desk", domain=s["domain"], password=s["pw"]["302"], mode="answer")
    check("the phones register with their passwords, one on each server", (one["status"], two["status"]) == ("200", "200"), f"{one} {two}")
    time.sleep(2)
    call = do_a(**{"cmd": "call", "from": "one", "to": "302", "hold": True, "wait": 20})
    check("one calls the other", call.get("status") == "200", call)
    if call.get("status") == "200":
        do_a(cmd="audio", dialog=call["dialog"], seconds=3)
        do_b(cmd="audio", dialog="two", seconds=3)
        time.sleep(4)
        heard = do_a(cmd="heard", name="one"), do_b(cmd="heard", name="two")
        check("they hear each other", all(h.get("heard", 0) > 50 for h in heard), heard)
        do_a(cmd="bye", dialog=call["dialog"])
finally:
    for ua in (ua_a, ua_b):
        ua.stdin.close()
        ua.terminate()

opened = []
for ip in (A, B, W):
    for port in (2379, 2380, 4000, 5071, 5432, 6379, 8008, 8021, 26379):
        try:
            socket.create_connection((ip, port), timeout=1).close()
            opened.append(f"{ip}:{port}")
        except OSError:
            pass
check("the inside ports are closed on the network", not opened, opened)
nic = run(SSH[A], "ip -o route get " + B).stdout.split(" dev ")[1].split()[0]
seen = run(SSH[A], f"sudo apt-get -qq install -y tcpdump >/dev/null 2>&1; sudo timeout 15 tcpdump -nli {nic} -c 2000 'host {B} or host {W}' 2>/dev/null").stdout.splitlines()
wire = [x for x in seen if ".51820 > " in x]
other = [x for x in seen if x not in wire and " ARP" not in x and "ICMP" not in x]
check("between the servers only WireGuard is on the wire", wire and not other, f"{len(wire)} packets; {other[:3]}")
check("an invitation works once", run(SSH[B], f"sudo bash /tmp/install.sh --join {second} 2>&1").returncode != 0)
keys = run(SSH[A], "sudo grep -c qpbx-invite- /root/.ssh/authorized_keys").stdout.strip()
check("no invitation's key is left on the first server", keys == "0", keys)

run(SSH[B], "sudo systemctl reboot")
time.sleep(40)
check("the second server comes back after a restart", healthy())

primary = re.search(r"^(\S+) .*database primary", status().stdout, re.M)[1]
on = {run(SSH[ip], "hostname -s").stdout.strip(): ip for ip in (A, B)}
run(SSH[on[primary]], "sudo systemctl stop patroni@17-main")
moved = False
for _ in range(20):
    time.sleep(5)
    m = re.search(r"^(\S+) .*database primary", status().stdout, re.M)
    if m and m[1] != primary:
        moved = True
        break
check("the database moves to the other server", moved)
check("the company is still there", lab.app(SSH[B], 'IO.puts("JSON" <> Jason.encode!(Enum.any?(QPBX.Core.list_tenants(), & &1.slug == "cell")))'))
run(SSH[on[primary]], "sudo systemctl start patroni@17-main")
check("every server is healthy again", healthy())
for ip in (A, B):
    denied = run(SSH[ip], "sudo journalctl -k --no-pager | grep 'apparmor=\"DENIED\"' | tail -3").stdout.strip()
    check(f"AppArmor refused nothing on {ip}", not denied, denied[:300])

print(f"{sum(results)}/{len(results)} checks passed")
sys.exit(0 if all(results) else 1)

#!/usr/bin/env python3
"""#8 lab check: servers leave a cell and new ones take their place (`qpbx cluster remove`).

Needs the cell lab/done-when/cluster.py leaves (its three libvirt VMs, with their company "cell"),
and a snapshot `fresh` of the second and the witness from before they joined.

1. What cannot leave is refused: the first server, one that does not answer without --lost.
2. The second server, holding the database's primary and two calls, leaves: it waits for them (one
   ends, the other is cut after the minute), the database moves, its services stop, the rest works on.
3. A fresh machine joins for phones only and leaves; then as the second server, of the same name; the
   database fails over to it.
4. The witness is gone for good (powered off): removed with --lost, a fresh one takes its place.

usage: cluster-remove.py <first-ip> <second-ip> <witness-ip> <second-vm> <witness-vm>
"""
import os
import re
import socket
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import check, results, run  # noqa: E402

A, B, W, VM_B, VM_W = sys.argv[1:]
SSH = {ip: lab.ssh_to(ip) for ip in (A, B, W)}
INSTALL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../packaging/release/install.sh")
LABEL = "r" + lab.RUN[-5:]
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
    probe.connect((A, 5060))
    HERE = probe.getsockname()[0]


def virsh(*args):
    subprocess.run(["virsh", "-c", "qemu:///system", *args], check=True, capture_output=True)


def cluster(args):
    p = run(SSH[A], "sudo /usr/local/sbin/qpbx cluster " + args)
    return p.returncode, p.stdout + p.stderr


def healthy(servers, tries=30):
    for _ in range(tries):
        rc, out = cluster("status")
        if rc == 0 and len(re.findall(r" ok(,|$)", out, re.M)) == servers:
            return True
        time.sleep(10)
    print(out, flush=True)
    return False


def primary():
    m = re.search(r"^(\S+) .*database primary", cluster("status")[1], re.M)
    return m and m[1]


def fresh(vm, ip, roles):
    """The VM as it was before it joined anything, invited and joined."""
    virsh("snapshot-revert", vm, "fresh", "--running", "--force")
    time.sleep(8)
    with open(INSTALL) as f:
        run(SSH[ip], "cat > /tmp/install.sh; sudo systemctl restart systemd-timesyncd; sleep 4", stdin=f.read())
    out = cluster(f"invite {ip} --roles {roles} --answers /tmp/s3.env")[1]
    token = re.search(r"--join (\S+)", out)
    if not token:
        raise SystemExit("no invitation:\n" + out)
    p = run(SSH[ip], f"sudo bash /tmp/install.sh --join {token[1]} 2>&1")
    if "The cell is installed" not in p.stdout:
        print(p.stdout[-2500:], flush=True)
    return p.returncode == 0 and "The cell is installed" in p.stdout


def phone(do, name, number, password, domain, **kw):
    return do(cmd="phone", name=name, ip=HERE, user=f"{number}-{LABEL}", domain=domain, password=password, **kw)["status"]


def passwords():
    """A new phone on each of the company's extensions: its password."""
    return lab.app(SSH[A], '''
alias QPBX.Core
t = Enum.find(Core.list_tenants(), &(&1.slug == "cell"))
s = %Core.Scope{kind: :tenant, tenant_id: t.id}
a = {:system, "lab"}
pw = for e <- Core.list_extensions(s), into: %{} do
  {:ok, _, pw} = Core.add_device(s, e, %{label: "LABEL", kind: "desk_phone"}, a)
  {e.number, pw}
end
IO.puts("JSON" <> Jason.encode!(%{domain: t.sip_domain, pw: pw}))
'''.replace("LABEL", LABEL))


def whole():
    s = passwords()
    time.sleep(8)
    rc, out = cluster(f"remove {A} --yes")
    check("the first server cannot leave", rc and "first server" in out, out)
    if primary() != VM_B:
        run(SSH[A], f"sudo runuser -u postgres -- patronictl -c /etc/patroni/17-main.yml switchover qpbx --candidate {VM_B} --force")
        time.sleep(15)
    check("the second server holds the database's primary", primary() == VM_B)
    ips = dict(re.findall(r"^(\S+) +\S+ +(10\.\S+)", cluster("status")[1], re.M))
    # The call on the second server's FreeSWITCH: the first takes none while it is set up.
    lab.app(SSH[A], f'QPBX.Release.media_drain("{ips[os.environ.get("FIRST_VM", "qpbx-cell-a")]}", true); IO.puts("JSON1")')
    do, ua = lab.sipua(["bash", "-c"], A)
    try:
        ok = phone(do, "one", "301", s["pw"]["301"], s["domain"]), phone(do, "two", "302", s["pw"]["302"], s["domain"], mode="answer")
        check("two phones register on the first server", ok == ("200", "200"), ok)
        time.sleep(2)
        call = do(**{"cmd": "call", "from": "one", "to": "302", "hold": True, "wait": 20})
        long = do(**{"cmd": "call", "from": "one", "to": "302", "hold": True, "wait": 20})
        there = lab.app(SSH[A], f'IO.puts("JSON" <> Jason.encode!(Enum.find(QPBX.Telephony.media_servers(), &(&1.host == "{ips[VM_B]}")).channels))')
        check("two calls go on on the second server", call.get("status") == long.get("status") == "200" and there, there)
        lab.app(SSH[A], f'QPBX.Release.media_drain("{ips[os.environ.get("FIRST_VM", "qpbx-cell-a")]}", false); IO.puts("JSON1")')
        ended = []
        threading.Timer(40, lambda: ended.append((time.time(), do(cmd="bye", dialog=call["dialog"])))).start()
        t = time.time()
        began = run(SSH[A], "date -u -d '-30 seconds' +%FT%T").stdout.strip()
        p = subprocess.Popen(SSH[A] + [f"sudo /usr/local/sbin/qpbx cluster remove {VM_B} --drain 1 --yes"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        moved = None
        for line in p.stdout:
            print(line, end="", flush=True)
            if "Moving the database" in line or "Stopping its services" in line:
                moved = moved or time.time()
        check("the second server leaves", p.wait() == 0)
        check("it waited a minute for its calls: one ended by itself", ended and ended[0][1]["status"] == "200" and moved - t > 60, (moved - t, ended))
        kept = run(SSH[A], "cd /; sudo -u postgres psql -d qpbx -Atc \"select count(*) from cdrs where leg = 'a' and duration > 30 and started_at > '" + began + "'\"").stdout
        check("both calls are in the call records, the one cut off too", kept.strip() == "2", kept)
        check("the two left are healthy, and the status says what is missing",
              healthy(2) and "invite a new second server" in cluster("status")[1])
        still = run(SSH[B], "systemctl is-active qpbx kamailio freeswitch nginx patroni@17-main etcd valkey-server valkey-sentinel wg-quick@qpbx0; "
                            "sudo grep -c ' qpbx-cluster$' /root/.ssh/authorized_keys").stdout.split()
        check("nothing runs on it any more, and the first server's key is gone", "active" not in still and still[-1] == "0", still)
        again = do(cmd="register", name="one"), do(cmd="register", name="two")
        call = do(**{"cmd": "call", "from": "one", "to": "302", "hold": False, "wait": 20})
        check("the phones register and call each other", call.get("status") == "200", (again, call))
        rc, out = cluster(f"remove {VM_W} --yes")
        check("the witness cannot leave too", rc and "invite a new one first" in out, out)
    finally:
        ua.stdin.close()
        ua.terminate()

    check("a server for phones only joins", fresh(VM_B, B, "edge") and healthy(3))
    rc, out = cluster(f"remove {VM_B} --yes")
    check("and leaves", rc == 0 and healthy(2), out[-300:])
    check("a fresh machine of the same name takes its place", fresh(VM_B, B, "full") and healthy(3))
    before = primary()
    run(SSH[A], "sudo systemctl stop patroni@17-main")
    moved = any(time.sleep(5) or primary() == VM_B for _ in range(20))
    check("the database fails over to it", before != VM_B and moved, f"{before}, then {primary()}")
    check("with the company in it", lab.app(SSH[B], 'IO.puts("JSON" <> Jason.encode!(Enum.any?(QPBX.Core.list_tenants(), & &1.slug == "cell")))'))
    run(SSH[A], "sudo systemctl start patroni@17-main")
    check("every server is healthy", healthy(3))

    virsh("destroy", VM_W)
    time.sleep(10)
    rc, out = cluster(f"remove {VM_W} --yes")
    check("a server that does not answer stays without --lost", rc and "--lost" in out, out)
    rc, out = cluster(f"remove {VM_W} --lost --yes")
    print(out, flush=True)
    check("the lost witness is removed", rc == 0 and healthy(2))
    check("a fresh one takes its place", fresh(VM_W, W, "witness") and healthy(3))
    votes = run(SSH[W], "sudo curl -s -d '{}' http://127.0.0.1:2379/v3/cluster/member/list; sudo valkey-cli -p 26379 sentinel master qpbx").stdout
    fields = votes.split("\n")
    count = {k: fields[fields.index(k) + 1] for k in ("num-slaves", "num-other-sentinels") if k in fields}
    check("three votes in etcd and in Sentinel, none left over",
          votes.count('"peerURLs"') == 3 and count == {"num-slaves": "1", "num-other-sentinels": "2"}, f"{votes.count('peerURLs')} {count}")


whole()
print(f"{sum(results)}/{len(results)} checks passed")
sys.exit(0 if all(results) else 1)

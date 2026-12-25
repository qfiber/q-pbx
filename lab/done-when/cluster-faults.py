#!/usr/bin/env python3
"""#8 lab check: a cell when things go wrong.

Needs three machines as lab/done-when/cluster.py does (a single server set up by the installer, two
fresh ones with the release's install.sh in /tmp) and on the first /tmp/s3.env (the S3 store).

- S3 keys that do not work, and a withdrawn invitation, leave nothing behind.
- The first installation stops on both new servers before their first service: no upgrade then, and
  running it again finishes it.
- A link the certificates' account leaves in its folder reaches no root file on the others; a
  certificate changed while a server was off arrives with the daily check.
- Only their own accounts reach etcd, Patroni and Sentinel; the witness holds one password.
- A removal stopped halfway goes on when it is run again.

usage: cluster-faults.py <first-ip> <second-ip> <witness-ip>
"""
import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import check, results, run  # noqa: E402

A, B, W = sys.argv[1:]
SSH = {ip: lab.ssh_to(ip) for ip in (A, B, W)}
QPBX = "sudo /usr/local/sbin/qpbx "
SETS = "sudo nft list set inet qpbx cell_join_v4; sudo nft list set inet qpbx cell_peers_v4"


def sh(ip, command, **kw):
    return run(SSH[ip], command, **kw)


def invite(ip, roles, env="/tmp/s3.env"):
    return sh(A, f"{QPBX}cluster invite {ip} --roles {roles} --answers {env}")


def join(ip, roles):
    token = re.search(r"--join (\S+)", invite(ip, roles).stdout)[1]
    return sh(ip, f"sudo bash /tmp/install.sh --join {token} 2>&1")


def healthy(servers, tries=30):
    for _ in range(tries):
        p = sh(A, QPBX + "cluster status")
        if p.returncode == 0 and len(re.findall(r" ok(,|$)", p.stdout, re.M)) == servers:
            return True
        time.sleep(10)
    print(p.stdout + p.stderr, flush=True)
    return False


# Before anything joins.
sh(A, r"sudo sed 's/^QPBX_STORAGE_S3_SECRET_KEY=.*/QPBX_STORAGE_S3_SECRET_KEY=\"wrong\"/' /tmp/s3.env | sudo tee /tmp/wrong.env >/dev/null")
p = invite(B, "full", "/tmp/wrong.env")
kept = sh(A, "sudo grep -c STORAGE_S3 /etc/qpbx-install/answers.env").stdout.strip()
check("S3 keys that do not work are refused and not kept", p.returncode != 0 and "could not be written" in p.stderr and kept == "0", p.stderr.strip()[-160:])
p = invite(W, "witness")
open_ = sh(A, SETS).stdout.count(W)
sh(A, f"{QPBX}cluster remove {W}")
check("a withdrawn invitation closes the firewall again", open_ == 2 and W not in sh(A, SETS).stdout, p.stderr.strip()[-200:])

# The first installation stops on both new servers: their package system is busy.
# (Joining installs WireGuard: held only from then on.)
HOLD = ("sudo systemd-run -q --unit=hold python3 -c \"import fcntl,os,time\nwhile not os.path.exists('/etc/wireguard/qpbx0.conf'): time.sleep(0.1)\nf=open('/var/lib/dpkg/lock-frontend','w'); "
        "fcntl.lockf(f, fcntl.LOCK_EX); time.sleep(3000)\"")
print(join(B, "full").stdout[-200:], flush=True)
for ip in (B, W):
    sh(ip, HOLD)
p = join(W, "witness")
failed = sh(A, "test -e /etc/patroni/17-main.yml; echo $?; sudo grep -c '^fatal' /var/log/qpbx-cluster.log; stat -c %a /var/log/qpbx-cluster.log").stdout.split()
check("the first installation fails on both new servers", p.returncode != 0 and failed[1] != "0", failed)
check("its log is root's only", failed[2] == "600", failed[2])
p = sh(A, QPBX + "rollback --yes")  # as an upgrade is, but with no newer release here to try it with
check("a cell installed halfway counts as one", p.returncode != 0 and "a cell cannot" in p.stdout + p.stderr, (p.stdout + p.stderr).strip()[-160:])
check("its local ports stay closed to other accounts", "5071" in sh(A, "sudo nft list chain inet qpbx output").stdout)
for ip in (B, W):
    sh(ip, "sudo systemctl stop hold")
sh(A, "sudo runuser -u qpbx-acme -- ln -s /usr/local/sbin /etc/qpbx/tls/y")
p = sh(A, QPBX + "cluster apply 2>&1")
check("run again, it finishes", p.returncode == 0 and healthy(3), p.stdout.strip()[-300:])
owner = sh(A, "stat -c %U /usr/local/sbin /usr/local/sbin/qpbx-tls-reload").stdout.split()
check("and a link in the certificates' folder gives that account nothing", owner == ["root", "root"], owner)
sh(A, "sudo rm /etc/qpbx/tls/y")

# Certificates.
root_file = "/usr/local/sbin/qpbx-tls-reload"
before = sh(B, f"sudo sha256sum {root_file}").stdout
AS = "sudo runuser -u qpbx-acme -- sh -c "
sh(A, f"{AS}'mkdir -p /etc/qpbx/tls/tenants/x; ln -sfn {root_file} /etc/qpbx/tls/tenants/x/evil'")
one = sh(A, QPBX + "cluster certs")
sh(A, AS + "'rm /etc/qpbx/tls/tenants/x/evil; echo \"touch /tmp/owned\" > /etc/qpbx/tls/tenants/x/evil'")
two = sh(A, QPBX + "cluster certs")
check("a link in the certificates' folder reaches no root file", before and sh(B, f"sudo sha256sum {root_file}").stdout == before
      and one.returncode == two.returncode == 0, (one.stderr + two.stderr)[-200:])
sh(A, AS + "'rm -r /etc/qpbx/tls/tenants/x'")
inside = next(s["cell_ip"] for s in json.loads(sh(A, "sudo cat /etc/qpbx-install/cluster.json").stdout)["servers"] if s["address"] == B)
sh(A, f"sudo ip route add blackhole {inside}/32")
sh(A, AS + "'cd /etc/qpbx/tls; openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 9 -subj /CN=new.lab.test "
       "-keyout privkey.pem -out fullchain.pem 2>/dev/null'")
missed = sh(A, QPBX + "cluster certs").returncode
sh(A, f"sudo ip route del blackhole {inside}/32")
timer = sh(A, "systemctl is-active qpbx-cluster-daily.timer").stdout.strip()
sh(A, "sudo systemctl start qpbx-cluster-daily")
served = sh(B, "echo | openssl s_client -connect 127.0.0.1:443 2>/dev/null | openssl x509 -noout -subject; sudo stat -c '%U %G %a' /etc/qpbx/tls/privkey.pem").stdout
check("a certificate missed by a server that was off comes with the daily check", missed == 1 and timer == "active"
      and "new.lab.test" in served and "qpbx-acme qpbx-tls 640" in served, (missed, timer, served))

# Who reaches what.
PORTS = (2379, 8008, 26379)
first, voter = "10.213.77.1", next(s["cell_ip"] for s in json.loads(sh(A, "sudo cat /etc/qpbx-install/cluster.json").stdout)["servers"] if s["address"] == W)


def reaches(ip, user, host, port):
    return sh(ip, f"sudo runuser -u {user} -- timeout 3 bash -c 'exec 3<>/dev/tcp/{host}/{port}' 2>/dev/null").returncode == 0


leaks = [(ip, u, h, x) for ip in (A, B) for u in ("www-data", "qpbx", "kamailio", "freeswitch") for h in ("127.0.0.1", first, voter) for x in PORTS
         if reaches(ip, u, h, x)]
check("the web, app and phone accounts reach no vote", not leaks, leaks)
check("the database's account does", reaches(B, "postgres", voter, 2379) and reaches(B, "postgres", first, 8008))
held = {ip: json.loads(sh(ip, "sudo cat /etc/qpbx/secrets.json").stdout) for ip in (A, W)}
check("the witness holds one password", list(held[W]) == ["valkey_password"] and "cloak_key" in held[A], list(held[W]))
p = sh(W, "python3 -", stdin=f"""import socket, struct
s = socket.create_connection(("{first}", 5432), 5)
m = struct.pack("!i", 196608) + b"user\\0qpbx_owner\\0database\\0qpbx\\0\\0"
s.sendall(struct.pack("!i", len(m) + 4) + m)
print(s.recv(300))""")
check("and is no client of the database", "no pg_hba.conf entry" in p.stdout, p.stdout[-200:])

# A removal that stops halfway.
sh(B, "sudo systemd-run -q --unit=stubborn sh -c 'while :; do systemctl start nginx; sleep 1; done'")
p = sh(A, QPBX + "cluster remove $(sudo python3 -c \"import json;print(next(s['name'] for s in json.load(open('/etc/qpbx-install/cluster.json'))['servers'] "
           f"if s['address']=='{B}'))\") --yes --drain 0 2>&1")
check("a service that does not stop stops the removal", p.returncode != 0 and "run this again" in p.stdout, p.stdout.strip()[-200:])
sh(B, "sudo systemctl stop stubborn")
p = sh(A, f"{QPBX}cluster remove {B} --yes --drain 0 2>&1")
check("which goes on when run again", p.returncode == 0 and "is out of the cell" in p.stdout and "passwords and keys that still work" in p.stdout, p.stdout.strip()[-300:])
time.sleep(5)
check("and leaves the removed server no way in", B not in sh(A, SETS).stdout and "qpbx-cluster" not in sh(B, "sudo cat /root/.ssh/authorized_keys").stdout
      and healthy(2, 6))
# docs/INSTALL.md, "After a server you cannot erase", step 3.
sh(A, "sudo python3 -c 'import json; p = \"/etc/qpbx/secrets.json\"; d = json.load(open(p)); d.pop(\"secret_key_base\"); d.pop(\"health_token\"); "
      "json.dump(d, open(p, \"w\"))'")
p = sh(A, QPBX + "cluster apply")
now = json.loads(sh(A, "sudo cat /etc/qpbx/secrets.json").stdout)
used = sh(A, "sudo grep ^SECRET_KEY_BASE= /etc/qpbx/qpbx.env").stdout.strip().split("=", 1)[-1]
check("the signing key is replaced, the master key kept", p.returncode == 0 and now["cloak_key"] == held[A]["cloak_key"]
      and used == now["secret_key_base"] != held[A]["secret_key_base"] and healthy(2, 6))
print(f"{sum(results)}/{len(results)} checks passed")
sys.exit(0 if all(results) else 1)

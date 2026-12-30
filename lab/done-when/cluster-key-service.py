#!/usr/bin/env python3
"""#8 lab check: a cell whose master key is in a key service (AWS KMS), from its first server to its rebuilding.

Needs three libvirt VMs with a snapshot `fresh` (Debian 13, SSH for the lab user), the S3 store on
the backup VM (lab/tools/s3-store.sh), a release in out/release signed with the lab key, and
~/.local/share/qpbx-lab/aws-kms.env with the installer's answers for the key (QPBX_KEY_STORE=aws, QPBX_KMS_REGION,
QPBX_KMS_KEY_ID, QPBX_AWS_ACCESS_KEY_ID, QPBX_AWS_SECRET_ACCESS_KEY; its user may only encrypt and decrypt).
Another service (Vault, Azure): KEY_ENV=<file there> (lab/tools/openbao.sh makes openbao.env).
SHORT=1: steps 1 and 4 only, with the first server alone (about 10 minutes).

1. A single server installed with its master key in the key service and backups to S3.
2. It grows into a cell: both app servers hold the same wrapped key, none of the three the plain
   one; the second reads what the first encrypted, also after a restart; the witness has neither.
   Refused by the key service, the app stops and says why.
3. The second server is lost and replaced.
4. The whole cell is lost and rebuilt from its backups on a fresh machine, then grown again.

usage: cluster-key-service.py <first-ip> <second-ip> <witness-ip> <first-vm> <second-vm> <witness-vm>
"""
import json
import os
import re
import secrets
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import LAB, RUN, check, results, run  # noqa: E402

A, B, W, VM_A, VM_B, VM_W = sys.argv[1:]
SSH = {ip: lab.ssh_to(ip, accept_new=True) for ip in (A, B, W)}
RELEASE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../out/release")
DOMAIN = f"k{RUN[-6:]}.lab.test"
STORED = f"stored by the first {RUN}"


def env_file(name):
    with open(f"{LAB}/{name}") as f:
        return dict(ln.strip().split("=", 1) for ln in f if "=" in ln)


def virsh(*args):
    subprocess.run(["virsh", "-c", "qemu:///system", *args], check=True, capture_output=True)


def fresh(ip, vm):
    virsh("snapshot-revert", vm, "fresh", "--running", "--force")
    time.sleep(8)
    run(SSH[ip], "sudo systemctl restart systemd-timesyncd; sleep 4")
    with open(f"{RELEASE}/install.sh") as f:
        run(SSH[ip], "cat > /tmp/install.sh", stdin=f.read())


def install(ip, *args):
    """The release and the answers to a fresh machine, then install.sh; whether it worked."""
    files = {"/tmp/qpbx-bundle.tar.gz": f"{RELEASE}/qpbx-bundle.tar.gz", "/tmp/qpbx-bundle.tar.gz.sig": f"{RELEASE}/qpbx-bundle.tar.gz.sig",
             "/tmp/public.asc": f"{LAB}/release-test/public.asc", "/tmp/s3-ca.pem": f"{LAB}/lab-ca/ca.pem"}
    for to, path in files.items():
        with open(path, "rb") as f:
            subprocess.run(SSH[ip] + [f"cat > {to}"], stdin=f, check=True)
    run(SSH[ip], "umask 077; cat > /tmp/answers.env", stdin="".join(f'{k}="{v}"\n' for k, v in ANSWERS.items()))
    p = run(SSH[ip], "sudo bash /tmp/install.sh --answers /tmp/answers.env --yes --bundle /tmp/qpbx-bundle.tar.gz "
                     f"--key /tmp/public.asc {' '.join(args)} 2>&1; rc=$?; rm /tmp/answers.env; exit $rc")
    if p.returncode:
        print(p.stdout[-3000:], flush=True)
    return p.returncode == 0


def cluster(args):
    return run(SSH[A], "sudo /usr/local/sbin/qpbx cluster " + args)


def healthy(servers, tries=30):
    for _ in range(tries):
        p = cluster("status")
        if p.returncode == 0 and len(re.findall(r" ok(,|$)", p.stdout, re.M)) == servers:
            return True
        time.sleep(10)
    print(p.stdout + p.stderr, flush=True)
    return False


def join(ip, vm, roles):
    fresh(ip, vm)
    run(SSH[A], "umask 077; cat > /tmp/s3.env", stdin="".join(f'{k.replace("BACKUP", "STORAGE")}="{v}"\n' for k, v in S3.items()))
    p = cluster(f"invite {ip} --roles {roles} --answers /tmp/s3.env")
    token = re.search(r"--join (\S+)", p.stdout)
    if not token:
        raise SystemExit("no invitation:\n" + p.stdout + p.stderr)
    p = run(SSH[ip], f"sudo bash /tmp/install.sh --join {token[1]} 2>&1")
    if p.returncode:
        print(p.stdout[-3000:], flush=True)
    return p.returncode == 0


def wrapped(ip):
    return run(SSH[ip], "sudo cat /etc/qpbx/master-key.kms 2>/dev/null").stdout.strip()


def plain(ip):
    """Where the server holds the master key itself: files, or its journal."""
    found = run(SSH[ip], "sudo grep -rlFf - /etc /root /var/lib/qpbx /run/qpbx /var/log --exclude-dir=journal 2>/dev/null", stdin=KEY + "\n").stdout.split()
    if run(SSH[ip], "read -r k; sudo journalctl -q -a -o cat --no-pager | grep -qF \"$k\"", stdin=KEY + "\n").returncode == 0:
        found.append("journal")
    named = run(SSH[ip], "sudo sh -c \"grep -l 'cloak_key\\|QPBX_CLOAK_KEY' /etc/qpbx/secrets.json* /etc/qpbx/qpbx.env\" 2>/dev/null").stdout.split()
    return found + named


def opens(ip):
    """What the server reads of a file and a value the first one encrypted."""
    return lab.app(SSH[ip], f'''
file = case QPBX.Storage.get("{kept['file']}") do {{:ok, x}} -> x; e -> inspect(e) end
IO.puts("JSON" <> Jason.encode!([file, QPBX.Core.Vault.decrypt!(Base.decode64!("{kept['value']}"))]))''') == [STORED, STORED]


SHORT = os.environ.get("SHORT") == "1"
KEYS = env_file(os.environ.get("KEY_ENV", "aws-kms.env"))
SECRET = {"aws": "AWS_SECRET_ACCESS_KEY", "vault": "QPBX_VAULT_SECRET_ID", "azure": "QPBX_AZURE_CLIENT_SECRET"}[KEYS["QPBX_KEY_STORE"]]
S3 = {**env_file("s3.env"), "QPBX_BACKUP_S3_CA_FILE": "/tmp/s3-ca.pem"}
ANSWERS = {**S3, **KEYS, "QPBX_DOMAIN": DOMAIN, "QPBX_ADMIN_EMAIL": f"admin@{DOMAIN}", "QPBX_ADMIN_NAME": "Lab",
           "QPBX_MANAGEMENT_IPS": A.rsplit(".", 1)[0] + ".0/24", "QPBX_CERT_MODE": "selfsigned", "QPBX_SMTP_HOST": "127.0.0.1",
           "QPBX_SMTP_PORT": "2526", "QPBX_SMTP_USERNAME": "", "QPBX_MAIL_FROM": f"noreply@{DOMAIN}", "QPBX_BACKUP_TYPE": "s3",
           "QPBX_BACKUP_PASSWORD": secrets.token_hex(16), "QPBX_AUTO_UPDATES": "off", "QPBX_UPDATE_HOUR": "3", "QPBX_COUNTRY": "US"}

# 1. A single server.
fresh(A, VM_A)
check("a server is installed with its master key in the key service", install(A))
if not all(results):
    sys.exit(1)
KEY = run(SSH[A], "sudo cat /root/qpbx-master-key && sudo rm /root/qpbx-master-key").stdout.strip()
check("the key to keep was shown once, the server has only the wrapped one", len(KEY) == 44 and wrapped(A) and not plain(A), plain(A))
kept = lab.app(SSH[A], f'''
{{:ok, file}} = QPBX.Storage.put("voicemail", "{STORED}")
IO.puts("JSON" <> Jason.encode!(%{{file: file, value: Base.encode64(QPBX.Core.Vault.encrypt!("{STORED}"))}}))''')

if not SHORT:
    # 2. A cell.
    check("a second server and a witness join", join(B, VM_B, "full") and join(W, VM_W, "witness") and healthy(3))
    check("both app servers hold the same wrapped key", wrapped(A) and wrapped(A) == wrapped(B))
    check("the witness holds neither it nor the key service's login",
          not wrapped(W) and run(SSH[W], "sudo grep -rlE 'AWS_|QPBX_(KMS|GCP|AZURE|VAULT)' /etc/qpbx").stdout == "")
    check("the plain key is on none of the three", not any(plain(ip) for ip in (A, B, W)), {ip: plain(ip) for ip in (A, B, W)})
    check("the second opens what the first encrypted", opens(B))
    run(SSH[B], "sudo systemctl restart qpbx")
    time.sleep(20)
    check("…also after a restart", opens(B) and healthy(3))
    run(SSH[B], f"sudo cp -p /etc/qpbx/qpbx.env /root/qpbx.env.right; sudo sed -i -E 's/^({SECRET})=.*/\\1=wrong/' /etc/qpbx/qpbx.env; sudo systemctl restart qpbx")
    time.sleep(25)
    said = run(SSH[B], "sudo journalctl -u qpbx --since '-25 s' --no-pager -o cat").stdout
    up = run(SSH[B], "curl -s -m 3 -o /dev/null -w '%{http_code}' http://127.0.0.1:4000/health").stdout
    check("refused by the key service, the app stops and says so", "could not unwrap the master key" in said and up == "000",
          (re.findall(r".*unwrap the master key.*", said) or [said[-300:]])[0][:260])
    run(SSH[B], "sudo mv /root/qpbx.env.right /etc/qpbx/qpbx.env; sudo systemctl reset-failed qpbx; sudo systemctl restart qpbx")
    time.sleep(20)
    check("allowed again, it starts", opens(B) and healthy(3))

    # 3. The second lost and replaced.
    used = "sudo -u postgres psql -Atc \"select count(*) || ' of ' || current_setting('max_connections') from pg_stat_activity\""
    print("database connections:", run(SSH[A], used).stdout.strip(), flush=True)
    name = run(SSH[B], "hostname -s").stdout.strip()
    virsh("destroy", VM_B)
    p = cluster(f"remove {name} --lost --yes")
    check("the lost second server is taken out", p.returncode == 0, (p.stdout + p.stderr)[-300:] if p.returncode else "")
    check("a fresh one takes its place", join(B, VM_B, "full") and healthy(3))
    check("…and opens what the first encrypted, with the same wrapped key", opens(B) and wrapped(A) == wrapped(B) and not plain(B))

# 4. All lost.
p = [run(SSH[A], f"sudo /usr/local/sbin/qpbx-backup {kind}") for kind in ("files", "db")]
check("the cell is backed up", not any(x.returncode for x in p), [x.stdout[-300:] for x in p if x.returncode])
before = wrapped(A)
for vm in (VM_A,) if SHORT else (VM_A, VM_B, VM_W):
    virsh("destroy", vm)
fresh(A, VM_A)
check("a fresh machine restores the backups", install(A, "--restore"))
check("…with the wrapped key and not the plain one", wrapped(A) == before and not plain(A), plain(A))
check("…and opens what was encrypted before", opens(A))
if not SHORT:
    check("it grows into a cell again", join(B, VM_B, "full") and join(W, VM_W, "witness") and healthy(3))
    check("…whose second server opens it too", opens(B) and wrapped(B) == before and not plain(B))
for ip in (A,) if SHORT else (A, B):
    denied = run(SSH[ip], "sudo journalctl -k --no-pager | grep 'apparmor=\"DENIED\"' | tail -3").stdout.strip()
    check(f"AppArmor refused nothing on {ip}", not denied, denied[:300])
print(json.dumps({"domain": DOMAIN}), f"{sum(results)}/{len(results)} checks passed")
sys.exit(0 if all(results) else 1)

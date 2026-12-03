#!/usr/bin/env python3
"""4-28 lab check: backups to an S3-compatible store, a server rebuilt from them on a fresh
machine with the installer, and a point-in-time restore with qpbx restore.

Needs: the S3 store on the backup VM (lab/tools/s3-store.sh, settings in s3.env) and a lab
release bundle (packaging/release/build-bundle.sh <version> <key>, its public key given here).

1. Server A, a fresh Debian 13 VM: install.sh with S3 backups (the answers in a file, as a
   person keeps them off the server); the first backups reach the store.
2. Data on A: a tenant, extension 101 with a phone and a voicemail of known bytes; a files
   backup; then 102 (only the archived WAL has it); the time T; then 103. A is destroyed.
3. Server B, another fresh VM: install.sh --restore with the same answers, timed. On B: health,
   101 to 103, the voicemail byte for byte (master key and file keys back), the phone
   registering with its old password, and real calls (the call suite's basic section).
4. On B: qpbx restore --time T: 102 is there, 103 is not; healthy again.
B is destroyed at the end unless KEEP=1.

usage: phase4-s3-restore.py <backup-vm-ip> <bundle-dir> <release-public-key.asc>
"""
import hashlib, json, os, re, shlex, subprocess, sys, time

BACKUP, BUNDLE, PUBKEY = sys.argv[1:4]
LAB = os.path.expanduser("~/.local/share/qpbx-lab")
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
RUN = format(int(time.time()), "x")
DOMAIN = f"s3{RUN}.lab.test"  # also this run's folder in the bucket
results = []


def check(name, ok, detail=""):
    ok = bool(ok)
    results.append(ok)
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  ({detail})" if detail else ""), flush=True)


def ssh_args(ip):
    return ["ssh", "-o", "IdentitiesOnly=yes", "-i", f"{LAB}/id_ed25519", "-o", f"UserKnownHostsFile={LAB}/known_hosts",
            "-o", "StrictHostKeyChecking=accept-new", f"debian@{ip}"]


def ssh(ip, cmd, timeout=None):
    return subprocess.run(ssh_args(ip) + [cmd], capture_output=True, text=True, timeout=timeout)


def scp(ip, src, dest):
    subprocess.run(["scp", "-q", "-o", "IdentitiesOnly=yes", "-i", f"{LAB}/id_ed25519", "-o", f"UserKnownHostsFile={LAB}/known_hosts",
                    src, f"debian@{ip}:{dest}"], check=True)


def app(ip, code):
    p = ssh(ip, "sudo /usr/local/sbin/qpbx rpc " + shlex.quote(code))
    m = re.search(r"JSON(.*)$", p.stdout, re.M)
    if not m:
        raise SystemExit("app call failed:\n" + p.stdout + p.stderr)
    return json.loads(m.group(1))


def vm(name, action=""):
    env = dict(os.environ, QPBX_LAB_NAME=name, QPBX_LAB_VCPUS="2", QPBX_LAB_MEMORY="2048")
    r = subprocess.run([f"{ROOT}/lab/create-vm.sh"] + ([action] if action else []), env=env, capture_output=True, text=True)
    return (r.stdout.strip().splitlines() or [""])[-1]


def installer(ip, *args):
    """Copies the release and the answers, runs install.sh; returns (exit code, seconds)."""
    for f in ["install.sh", "qpbx-bundle.tar.gz", "qpbx-bundle.tar.gz.sig"]:
        scp(ip, os.path.join(BUNDLE, f), f"/tmp/{f}")
    scp(ip, PUBKEY, "/tmp/release.asc")
    scp(ip, f"{LAB}/lab-ca/ca.pem", "/tmp/s3-ca.pem")
    scp(ip, ANSWERS, "/tmp/answers.env")
    t0 = time.time()
    r = ssh(ip, "sudo bash /tmp/install.sh --answers /tmp/answers.env --yes --bundle /tmp/qpbx-bundle.tar.gz "
                "--key /tmp/release.asc " + " ".join(shlex.quote(a) for a in args) + " > /tmp/install.out 2>&1; echo $?")
    out = ssh(ip, "cat /tmp/install.out").stdout
    open(f"{LAB}/work/s3-install-{ip}.log", "w").write(out)
    return r.stdout.strip(), time.time() - t0, out


# The answers a person keeps off the server.
s3 = dict(l.strip().split("=", 1) for l in open(f"{LAB}/s3.env") if "=" in l)
ANSWERS = f"{LAB}/work/s3-answers-{RUN}.env"
with open(ANSWERS, "w") as f:
    os.chmod(ANSWERS, 0o600)
    for k, v in {**s3, "QPBX_DOMAIN": DOMAIN, "QPBX_ADMIN_EMAIL": f"admin@{DOMAIN}", "QPBX_ADMIN_NAME": "Lab",
                 "QPBX_MANAGEMENT_IPS": "192.168.10.0/24", "QPBX_CERT_MODE": "selfsigned", "QPBX_SMTP_HOST": BACKUP,
                 "QPBX_SMTP_PORT": "2525", "QPBX_SMTP_USERNAME": "", "QPBX_MAIL_FROM": f"noreply@{DOMAIN}",
                 "QPBX_BACKUP_TYPE": "s3", "QPBX_BACKUP_S3_CA_FILE": "/tmp/s3-ca.pem",
                 "QPBX_BACKUP_PASSWORD": hashlib.sha256(os.urandom(16)).hexdigest()[:32],
                 "QPBX_AUTO_UPDATES": "off", "QPBX_UPDATE_HOUR": "3"}.items():
        f.write(f'{k}="{v}"\n')

AUDIO_HEX = hashlib.sha256(RUN.encode()).hexdigest() * 40
b_ip = ""
try:
    # 1. Server A.
    vm("qpbx-s3a", "destroy")
    a_ip = vm("qpbx-s3a")
    check("server A: a fresh Debian 13 VM", re.match(r"^\d+\.\d+\.\d+\.\d+$", a_ip), a_ip)
    rc, secs, out = installer(a_ip)
    check("server A: installed with S3 backups", rc == "0" and "nightly to s3://" in out, f"exit {rc}, {secs / 60:.1f} min")
    st = ssh(a_ip, "sudo cat /var/lib/qpbx/backup-status/db.json /var/lib/qpbx/backup-status/files.json").stdout
    check("server A: the first database and files backups reached the store", st.count('"ok": true') == 2, st.replace("\n", " ")[:200])
    snaps = ssh(a_ip, "sudo bash -c 'set -a; . /etc/qpbx-backup/restic.env; restic snapshots --json'").stdout
    check("server A: restic sees its snapshot in the bucket", snaps.strip().startswith("[") and len(json.loads(snaps)) >= 1, snaps[:120])

    # 2. Data on A.
    src = app(a_ip, f'''
alias QPBX.Core
a = {{:system, "lab"}}
{{:ok, plan}} = Core.create_plan(%{{name: "kept-{RUN}"}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "Kept", slug: "kept-{RUN}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "kept@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e}} = Core.create_extension(s, %{{number: "101", name: "Kept"}}, a)
{{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
{{:ok, _}} = QPBX.Telephony.save_mailbox(s, e.id, %{{pin: "4831"}}, u)
mb = QPBX.Telephony.Voicemail.mailbox_system(t.id, e.id)
{{:ok, v}} = QPBX.Telephony.Voicemail.store_system(mb, "ID3" <> Base.decode16!("{AUDIO_HEX}", case: :lower), %{{duration: 7, format: "mp3"}})
IO.puts("JSON" <> Jason.encode!(%{{tenant: t.id, domain: t.sip_domain, password: pw, voicemail: v.id}}))
''')
    r = ssh(a_ip, "sudo /usr/local/sbin/qpbx-backup files >/dev/null 2>&1; echo $?")
    check("server A: a files backup with the voicemail", r.stdout.strip() == "0")
    ext = lambda n, ip=a_ip: app(ip, f'''
t = QPBX.Core.get_tenant!("{src['tenant']}")
s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t)))
{{:ok, _}} = QPBX.Core.create_extension(s, %{{number: "{n}", name: "Ext {n}"}}, {{:system, "lab"}})
IO.puts("JSON" <> Jason.encode!(DateTime.utc_now()))''')
    ext("102")
    time.sleep(2)
    T = app(a_ip, 'IO.puts("JSON" <> Jason.encode!(DateTime.utc_now() |> DateTime.truncate(:second) |> Calendar.strftime("%Y-%m-%d %H:%M:%S+00")))')
    time.sleep(2)
    ext("103")
    r = ssh(a_ip, "sudo runuser -u postgres -- pgbackrest --stanza=qpbx check >/dev/null 2>&1; echo $?")
    check("server A: the latest changes are archived to the bucket", r.stdout.strip() == "0")
    vm("qpbx-s3a", "destroy")
    print(f"       server A destroyed; T = {T}", flush=True)

    # 3. Server B from the backups.
    vm("qpbx-s3b", "destroy")
    b_ip = vm("qpbx-s3b")
    check("server B: a fresh Debian 13 VM", re.match(r"^\d+\.\d+\.\d+\.\d+$", b_ip), b_ip)
    rc, secs, out = installer(b_ip, "--restore")
    check("server B: install.sh --restore from the bucket", rc == "0" and "is restored" in out, f"exit {rc}, {secs / 60:.1f} min")
    restore_minutes = secs / 60

    def state(ip):
        return app(ip, f'''
t = QPBX.Core.get_tenant!("{src['tenant']}")
s = QPBX.Core.scope_for(hd(QPBX.Core.list_users(%QPBX.Core.Scope{{kind: :platform}}, t)))
{{:ok, audio, _}} = QPBX.Telephony.voicemail_audio(s, "{src['voicemail']}")
IO.puts("JSON" <> Jason.encode!(%{{exts: s |> QPBX.Core.list_extensions() |> Enum.map(& &1.number) |> Enum.sort(), sha: Base.encode16(:crypto.hash(:sha256, audio), case: :lower)}}))''')

    health = ssh(b_ip, "curl -s http://127.0.0.1:4000/health").stdout
    check("server B: healthy", '"ok"' in health, health[:80])
    got = state(b_ip)
    check("server B: the tenant with 101, 102 and 103 (the latest state, WAL replayed)", got["exts"] == ["101", "102", "103"], got["exts"])
    want = hashlib.sha256(b"ID3" + bytes.fromhex(AUDIO_HEX)).hexdigest()
    check("server B: the voicemail decrypts byte for byte", got["sha"] == want)
    time.sleep(3)
    reg = subprocess.run(["python3", f"{ROOT}/lab/tools/sip_register.py", b_ip, "101", src["domain"], src["password"]], capture_output=True, text=True)
    check("server B: the phone registers with its old password", "200" in reg.stdout, reg.stdout.strip())
    ssh(b_ip, "sudo DEBIAN_FRONTEND=noninteractive apt-get -qq install -y sip-tester >/dev/null 2>&1")
    calls = subprocess.run(["python3", f"{ROOT}/ci/calls/run.py", f"debian@{b_ip}", "-i", f"{LAB}/id_ed25519", "--only", "basic"],
                           capture_output=True, text=True, timeout=900)
    tail = [l for l in calls.stdout.splitlines() if " passed," in l]
    check("server B: real calls work (the call suite's basic section)", calls.returncode == 0, tail[-1] if tail else calls.stdout[-300:])

    # 4. Point in time, in place.
    r = ssh(b_ip, f"sudo qpbx restore --time {shlex.quote(T)} --yes > /tmp/restore.out 2>&1; echo $?", timeout=3600)
    out = ssh(b_ip, "cat /tmp/restore.out; sudo tail -5 /var/lib/qpbx-upgrade/upgrade.log").stdout
    open(f"{LAB}/work/s3-qpbx-restore.log", "w").write(out)
    check("server B: qpbx restore --time T", r.stdout.strip() == "0" and "restored and healthy" in out, out.strip().splitlines()[-1:] )
    got = state(b_ip)
    check("server B: back at T: 101 and 102, not 103; the voicemail still plays", got["exts"] == ["101", "102"] and got["sha"] == want, got["exts"])
    print(f"\nRestore onto a fresh machine: {restore_minutes:.1f} minutes (install.sh --restore).")
finally:
    if os.environ.get("KEEP") != "1":
        vm("qpbx-s3a", "destroy")
        vm("qpbx-s3b", "destroy")

failed = results.count(False)
print(f"\n{len(results) - failed} passed, {failed} failed.")
sys.exit(1 if failed else 0)

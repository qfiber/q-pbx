#!/usr/bin/env python3
"""Lab only (#74): rebuilds a migration test server, its sample company and its test fixtures.

  freepbx17  FreePBX 17 on Debian 12, by Sangoma's install script
  freepbx16  FreePBX 16 on Debian 11, by lab/tools/freepbx16-install.sh (about 40 minutes)
  fusionpbx  FusionPBX 5 on Debian 12, by FusionPBX's install script, with two domains

Each: the VM (lab/create-vm.sh; --fresh destroys it first), the PBX (skipped when it is already
installed), the sample company (lab/tools/freepbx_sample.py or fusionpbx_sample.py, which run
again without duplicating), its FreePBX backup or the FusionPBX domains' exports by
priv/migration/fusionpbx-export.sh in ~/.local/share/qpbx-lab/mig/, then the fixtures trimmed
into test/fixtures/migration/ (lab/tools/migration_fixtures.py). Run under systemd-inhibit.

usage: lab/tools/migration_lab.py freepbx17|freepbx16|fusionpbx [--fresh] [--name VM]
"""
import glob
import os
import shlex
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, os.path.join(HERE, "..", "lib"))
import qpbx_lab as lab  # noqa: E402

MIG = f"{lab.LAB}/mig"
FIXTURES = f"{ROOT}/test/fixtures/migration"
SNG = "https://github.com/FreePBX/sng_freepbx_debian_install/raw/master/sng_freepbx_debian_install.sh"
FUSION = "https://raw.githubusercontent.com/fusionpbx/fusionpbx-install.sh/master/debian/pre-install.sh"

SERVERS = {
    "freepbx17": {"vm": "qpbx-freepbx", "debian": "12", "installed": "command -v fwconsole"},
    "freepbx16": {"vm": "qpbx-freepbx16", "debian": "11", "installed": "command -v fwconsole"},
    "fusionpbx": {"vm": "qpbx-fusion", "debian": "12", "installed": "test -d /var/www/fusionpbx"},
}
DOMAINS = {"dental": "dental.lab.test", "law": "law.lab.test"}


def step(text):
    print(f"\n== {text}", flush=True)


def vm(name, debian, fresh):
    env = dict(os.environ, QPBX_LAB_NAME=name, QPBX_LAB_DEBIAN=debian)
    if fresh:
        subprocess.run([f"{ROOT}/lab/create-vm.sh", "destroy"], env=env, check=True)
    out = subprocess.run([f"{ROOT}/lab/create-vm.sh"], env=env, check=True, capture_output=True, text=True)
    return out.stdout.strip().splitlines()[-1]


def root(via, cmd, **kw):
    """`cmd` as root on the VM, its output shown; stops on failure."""
    r = subprocess.run(via + ["sudo bash -c " + shlex.quote(cmd)], text=True, **kw)
    if r.returncode:
        raise SystemExit(f"failed on the server: {cmd}")
    return r


def put(via, src, dst):
    with open(src, "rb") as f:
        subprocess.run(via + [f"cat > {dst}"], stdin=f, check=True)


def install(server, via):
    if server == "freepbx17":
        root(via, f"wget -qO /tmp/sng.sh {SNG} && bash /tmp/sng.sh")
    elif server == "freepbx16":
        put(via, f"{HERE}/freepbx16-install.sh", "/tmp/freepbx16-install.sh")
        root(via, "bash /tmp/freepbx16-install.sh")
    else:
        # The superadmin's password is in the installer's closing notes, which the sample reads.
        r = root(via, f"wget -qO - {FUSION} | sh && cd /usr/src/fusionpbx-install.sh/debian && ./install.sh",
                 stdout=subprocess.PIPE)
        with open(f"{lab.LAB}/fusionpbx-install-notes.txt", "w") as f:
            f.write("\n".join(r.stdout.splitlines()[-40:]) + "\n")


def exports(via):
    """Each FusionPBX domain's export, as a migrating company would make it."""
    put(via, f"{ROOT}/priv/migration/fusionpbx-export.sh", "/tmp/fusionpbx-export.sh")
    for short, domain in DOMAINS.items():
        root(via, f"cd /tmp && bash fusionpbx-export.sh {domain} /tmp/{short}.tar.gz >/dev/null")
        with open(f"{MIG}/fusionpbx-{short}-export.tar.gz", "wb") as f:
            subprocess.run(via + [f"sudo cat /tmp/{short}.tar.gz"], stdout=f, check=True)
        yield f"{MIG}/fusionpbx-{short}-export.tar.gz", f"fusionpbx-{short}"


def newest_backup(major):
    return max(glob.glob(f"{MIG}/freepbx-{major}.*-sample.tar.gz"), key=os.path.getmtime)


def main():
    args = sys.argv[1:]
    if not args or args[0] not in SERVERS:
        sys.exit(__doc__)
    server, s = args[0], SERVERS[args[0]]
    name = args[args.index("--name") + 1] if "--name" in args else s["vm"]
    os.makedirs(MIG, exist_ok=True)

    step(f"VM {name} (Debian {s['debian']})")
    ip = vm(name, s["debian"], "--fresh" in args)
    via = lab.ssh_to(ip, accept_new=True)
    print(ip)

    step("PBX")
    if subprocess.run(via + [f"sudo bash -c '{s['installed']}' >/dev/null"]).returncode == 0:
        print("installed already")
    else:
        install(server, via)

    step("sample company")
    sample = "fusionpbx_sample.py" if server == "fusionpbx" else "freepbx_sample.py"
    subprocess.run([sys.executable, f"{HERE}/{sample}", ip], check=True)

    step("fixtures")
    sources = list(exports(via)) if server == "fusionpbx" else [(newest_backup(server[-2:]), f"freepbx-{server[-2:]}")]
    for src, fixture in sources:
        subprocess.run([sys.executable, f"{HERE}/migration_fixtures.py", src, f"{FIXTURES}/{fixture}.tar.gz"],
                       check=True)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""#72 lab check: operating system updates on a real server.

Two small packages are installed at version 1 while a package source made on the server offers
version 2: one ordinary, one labelled as Debian's security updates. Then a service that still runs
a library replaced under it. The check, the message on the platform's pages, the emails (mail
catcher on the backup VM), notifications off, a company's admin, and all gone once installed.
Everything is put back.

usage: os-updates.py <vm-ip> <backup-ip>
"""
import email
import json
import os
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM, RX = sys.argv[1], sys.argv[2]
SSH, RX_SSH = lab.ssh_to(VM), lab.ssh_to(RX)
MAILDIR, ADMIN = "/tmp/qpbx-mail-os", f"os-{RUN}@pbx.lab.test"
CLEANUP = '''
a = {:system, "lab"}
p = %QPBX.Core.Scope{kind: :platform}
for x <- QPBX.Repo.all(QPBX.Core.PlatformAdmin), String.starts_with?(x.email, "os-"), do: QPBX.Repo.delete!(x)
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "os-"), do: QPBX.Telephony.delete_tenant(t, a)
for k <- QPBX.Core.list_api_keys(p), k.name == "os-updates", do: QPBX.Core.revoke_api_key(p, k.id, a)
'''
MAKE = r'''
set -e
export DEBIAN_FRONTEND=noninteractive
command -v apt-ftparchive >/dev/null || sudo apt-get install -qqy apt-utils >/dev/null
# Not under /tmp: the check's service has its own.
sudo rm -rf /srv/os-lab && sudo install -d -o "$USER" /srv/os-lab && cd /srv/os-lab
for p in plain security; do
  for v in 1 2; do
    mkdir -p b/$p$v/DEBIAN
    printf 'Package: qpbx-lab-%s\nVersion: %s\nArchitecture: all\nMaintainer: Lab <lab@example.com>\nDescription: lab\n' $p $v > b/$p$v/DEBIAN/control
  done
  mkdir $p
  dpkg-deb --build b/${p}1 $p-1.deb >/dev/null
  dpkg-deb --build b/${p}2 $p/qpbx-lab-${p}_2_all.deb >/dev/null
  sudo dpkg -i $p-1.deb >/dev/null
  label=Lab; [ $p = security ] && label=Debian-Security
  (cd $p && apt-ftparchive packages . > Packages && apt-ftparchive -o APT::FTPArchive::Release::Label=$label release . > Release.tmp && mv Release.tmp Release)
done
chmod -R a+rX /srv/os-lab
'''
REMOVE = ("sudo systemctl stop qpbx-lab-old 2>/dev/null; sudo dpkg --purge qpbx-lab-plain qpbx-lab-security >/dev/null 2>&1; "
          "sudo rm -rf /srv/os-lab /usr/lib/qpbx-lab /etc/apt/sources.list.d/os-lab-*.list")


def source(kind):
    lab.run(SSH, f"echo 'deb [trusted=yes] file:/srv/os-lab/{kind} ./' | sudo tee /etc/apt/sources.list.d/os-lab-{kind}.list")


def api(method, path, key, body=None):
    req = urllib.request.Request(f"https://portal.pbx.lab.test{path}", method=method, data=body and json.dumps(body).encode(),
                                 headers={"authorization": f"Bearer {key}", "content-type": "application/json"})
    try:
        with urllib.request.urlopen(req, context=lab.insecure_tls(), timeout=30) as r:
            text = r.read()
            return r.status, json.loads(text) if text else None
    except urllib.error.HTTPError as e:
        return e.code, None


def row():
    rows = api("GET", "/v1/server-updates", S["key"])[1]["data"]
    return rows[0] if rows else None


def checked():
    """Asks for a check, as the page's button does, and waits for its result."""
    asked = int(lab.run(SSH, "date +%s").stdout)
    api("POST", "/v1/server-updates/check", S["key"])
    end = time.time() + 150
    while time.time() < end:
        r = row()
        if r and lab.run(SSH, f"date -d '{r['checked_at']}' +%s").stdout.strip() >= str(asked):
            time.sleep(3)  # its email
            return r
        time.sleep(3)
    return row()


def mails():
    names = sorted(lab.run(RX_SSH, f"ls {MAILDIR} 2>/dev/null").stdout.split())
    got = [email.message_from_string(lab.run(RX_SSH, f"cat {MAILDIR}/{n}").stdout) for n in names]
    return [str(m["Subject"]) for m in got if ADMIN in str(m["To"])]


def mine(r):
    return {p["name"]: p["security"] for p in r["packages"] if p["name"].startswith("qpbx-lab-")}


lab.point_lab_names_at(VM)
lab.run(SSH, REMOVE)
with open(os.path.join(lab.TOOLS, "smtp_sink.py")) as f:
    lab.run(RX_SSH, "cat > /tmp/qpbx-smtp-sink.py", stdin=f.read())
lab.run(RX_SSH, "pkill -f qpbx-smtp-sink.py")
sink = subprocess.Popen(RX_SSH + [f"rm -rf {MAILDIR}; exec python3 -u /tmp/qpbx-smtp-sink.py 2525 {MAILDIR}"])
S = lab.app(SSH, CLEANUP + f'''
{{:ok, _}} = QPBX.Core.create_platform_admin(%{{email: "{ADMIN}", name: "Lab"}}, a)
{{:ok, _, key}} = QPBX.Core.create_api_key(p, %{{name: "os-updates", scopes: ["read", "write", "admin"]}}, a)
{{:ok, t}} = QPBX.Core.create_tenant(%{{name: "os", slug: "os-{RUN}", timezone: "Etc/UTC", locale: "en", plan_id: hd(QPBX.Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, _, tkey}} = QPBX.Core.create_api_key(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{name: "x", scopes: ["read", "admin"]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{key: key, tenant: tkey}}))
''')

try:
    made = lab.run(SSH, MAKE)
    r = checked()
    check("a check asked for through the API runs and its result is read", r["error"] is None and mine(r) == {}, r)
    lab.app(SSH, 'QPBX.Repo.update_all(QPBX.Core.ServerUpdate, set: [weekly_told_at: nil]); IO.puts("JSON1")')
    before = len(mails())

    source("plain")
    r = checked()
    check("an ordinary update shows, not as a security one", mine(r) == {"qpbx-lab-plain": False}, (made.stderr[-300:], r))
    got = mails()[before:]
    check("the weekly notification is emailed", got and "updates are waiting" in got[-1], got)
    before = len(mails())
    checked()
    check("the next check does not repeat it", len(mails()) == before, mails())

    api("PATCH", "/v1/platform-settings", S["key"], {"os_update_alerts": False})
    source("security")
    r = checked()
    check("notifications off: the security update shows and nobody is emailed",
          mine(r) == {"qpbx-lab-plain": False, "qpbx-lab-security": True} and len(mails()) == before, (r, mails()))
    api("PATCH", "/v1/platform-settings", S["key"], {"os_update_alerts": True})
    checked()
    got = mails()[before:]
    check("on again: the security update is emailed at once", len(got) == 1 and "ecurity updates" in got[0], got)
    check("a company's key is refused", api("GET", "/v1/server-updates", S["tenant"])[0] == 403)

    lab.run(SSH, "sudo apt-get install -qqy qpbx-lab-plain qpbx-lab-security >/dev/null 2>&1")
    lab.run(SSH, "sudo mkdir -p /usr/lib/qpbx-lab; L=/usr/lib/qpbx-lab/old.so; sudo cp /usr/lib/x86_64-linux-gnu/libz.so.1 $L; "
                 "sudo systemd-run -q --unit=qpbx-lab-old python3 -c 'import ctypes,time; ctypes.CDLL(\"/usr/lib/qpbx-lab/old.so\"); time.sleep(900)'; "
                 "sleep 1; sudo cp $L $L.new; sudo mv $L.new $L")
    before = len(mails())
    r = checked()
    check("installed: gone; a service on a replaced library needs a restart, emailed at once",
          mine(r) == {} and r["restart"] and "qpbx-lab-old" in r["restart"]["what"] and any("restart" in m for m in mails()[before:]),
          (r, mails()[before:]))
    lab.run(SSH, "sudo systemctl stop qpbx-lab-old")
    r = checked()
    check("restarted: nothing of it left", "qpbx-lab-old" not in json.dumps(r["restart"]), r)
finally:
    lab.run(SSH, REMOVE)
    lab.app(SSH, CLEANUP + '{:ok, _} = QPBX.Core.update_platform_settings(%{os_update_alerts: true}, a)\nIO.puts("JSON1")')
    sink.terminate()
    lab.run(RX_SSH, "pkill -f qpbx-smtp-sink.py")
passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

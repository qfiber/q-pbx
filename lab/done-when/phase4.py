#!/usr/bin/env python3
"""Phase 4 done-when: runs the phase 4 lab checks and the whole call suite against the lab
server, and prints the spec's conditions with the checks behind each.

  1. a full call path (number, time condition, IVR, ring group, recording) works and appears
     correctly in the call records and webhooks
  2. 20 consecutive 5-page faxes each way succeed
  3. a Meow mobile app killed in the background rings within 3 seconds
  4. one real tenant imported from FreePBX has run in production for two weeks without a
     critical alert

3 and 4 are checked at go-live (4-26), with real phones in production; they print as open.

usage: phase4.py <vm-ip> <backup-vm-ip>   (the backup VM is the fax peer and the webhook
       receiver; about 50 minutes)
"""
import os
import re
import shutil
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
from qpbx_lab import LAB  # noqa: E402

VM, BACKUP = sys.argv[1], sys.argv[2]
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))

# The call suite's own HTTPS receiver (127.0.0.90 on the server) needs a certificate from the
# lab CA, which the lab server trusts.
rx = f"{LAB}/work/suite-receiver"
subprocess.run(["sh", f"{ROOT}/lab/tools/lab-ca.sh", "127.0.0.90"], capture_output=True, check=True)
os.makedirs(rx, exist_ok=True)
for f in ("receiver.pem", "receiver.key", "ca.pem"):
    shutil.copy(f"{LAB}/lab-ca/{f}", f"{rx}/{f}")

SUITE_ENV = {**os.environ, "QPBX_CALLS_RECEIVER": rx, "QPBX_CALLS_FAX_PEER": f"debian@{BACKUP}"}
CHECKS = [
    # name, command, done-when conditions it proves, environment
    ("path", ["python3", f"{HERE}/phase4-path.py", VM, BACKUP], [1], None),
    ("fax", ["python3", f"{HERE}/phase4-fax.py", VM, BACKUP], [2], None),
    # The rest of phase 4, run with it so the whole phase is verified at once.
    ("flow", ["node", f"{HERE}/phase4-flow.mjs", VM], [], None),
    ("suite", ["python3", f"{ROOT}/ci/calls/run.py", f"debian@{VM}", "-i", f"{LAB}/id_ed25519",
               "-o", f"UserKnownHostsFile={LAB}/known_hosts"], [], SUITE_ENV),
]

CONDITIONS = {
    1: "A full call path (number, time condition, IVR, ring group, recording) works and appears correctly in the call records and webhooks",
    2: "20 consecutive 5-page faxes each way succeed",
    3: "A Meow mobile app killed in the background rings within 3 seconds (go-live, 4-26)",
    4: "One real tenant imported from FreePBX has run in production for two weeks without a critical alert (go-live, 4-26)",
}

results = {}
for name, cmd, _, env in CHECKS:
    t0 = time.time()
    p = subprocess.run(cmd, capture_output=True, text=True, cwd=ROOT, env=env)
    out = p.stdout + p.stderr
    open(f"{LAB}/work/phase4-{name}.log", "w").write(out)
    m = re.search(r"(\d+) passed, (\d+) failed", out)
    passed, failed = (int(m.group(1)), int(m.group(2))) if m else (0, 1)
    notes = re.findall(r"^(Faxes (?:in|out):.*|The call took.*)$", out, re.M)
    results[name] = {"ok": p.returncode == 0 and failed == 0, "passed": passed, "failed": failed,
                     "secs": time.time() - t0, "notes": notes}
    r = results[name]
    print(f"{'PASS' if r['ok'] else 'FAIL'}  {name}: {passed} passed, {failed} failed ({r['secs'] / 60:.1f} min)", flush=True)

print("\nPhase 4 done-when:")
lab_ok = True
for n, text in CONDITIONS.items():
    names = [c[0] for c in CHECKS if n in c[2]]
    if not names:
        print(f"  OPEN     {n}. {text}")
        continue
    ok = all(results[x]["ok"] for x in names)
    lab_ok = lab_ok and ok
    counts = ", ".join(f"{x} {results[x]['passed']}/{results[x]['passed'] + results[x]['failed']}" for x in names)
    print(f"  {'MET    ' if ok else 'NOT MET'}  {n}. {text}  ({counts})")
    for x in names:
        for note in results[x]["notes"]:
            print(f"           {note}")
others_ok = all(r["ok"] for r in results.values())
print(f"\nEvery check: {'all pass' if others_ok else 'some failed (logs in ~/.local/share/qpbx-lab/work/phase4-*.log)'}")
sys.exit(0 if lab_ok and others_ok else 1)

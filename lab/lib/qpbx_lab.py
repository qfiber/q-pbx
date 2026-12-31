"""Shared helpers for the lab and CI scripts (lab/done-when, lab/tools, lab/load, ci/calls).

A script imports it with:
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
    import qpbx_lab as lab

`via` below is an ssh command prefix that ends with the host (`lab.ssh_to(ip)`, or CI's own).
"""
import hashlib
import json
import os
import re
import shlex
import socket
import ssl
import subprocess
import time

LAB = os.path.expanduser("~/.local/share/qpbx-lab")
SSH_OPTS = ["ssh", "-o", "IdentitiesOnly=yes", "-i", f"{LAB}/id_ed25519", "-o", f"UserKnownHostsFile={LAB}/known_hosts"]
RUN = format(int(time.time()), "x")
TOOLS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools")
results = []


def ssh_to(ip, accept_new=False):
    """The ssh prefix for the lab user on `ip`; `accept_new` for a server just built."""
    extra = ["-o", "StrictHostKeyChecking=accept-new"] if accept_new else []
    return SSH_OPTS + extra + [f"debian@{ip}"]


def check(name, ok, detail=""):
    """One check's result, printed as PASS or FAIL and kept in `results`."""
    ok = bool(ok)
    results.append(ok)
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  ({detail})" if detail else ""), flush=True)


def run(via, cmd, stdin=None, **kw):
    """A shell command on the server: the CompletedProcess (text). `stdin` or `input=` feeds it."""
    kw.setdefault("input", stdin)
    return subprocess.run(via + [cmd], capture_output=True, text=True, **kw)


def app(via, code):
    """Elixir `code` in the running app (`qpbx rpc`); it prints `JSON<value>`, which is returned."""
    p = run(via, "sudo /usr/local/sbin/qpbx rpc " + shlex.quote(code))
    m = re.search(r"JSON(.*)$", p.stdout + "\n" + p.stderr, re.M)
    if not m:
        raise SystemExit("app call failed:\n" + p.stdout + p.stderr)
    return json.loads(m.group(1))


def sipua(via, edge="", inside=""):
    """Starts lab/tools/sipua_daemon.py on the server: `(do, process)`, `do(**cmd)` one command,
    one reply; close the process's stdin and terminate it when done. Against the Kamailio at
    `edge` instead of the server's own; `inside` goes before the command (`sudo ip netns exec ...`)."""
    with open(os.path.join(TOOLS, "sipua_daemon.py")) as f:
        subprocess.run(via + ["cat > /tmp/qpbx-sipua.py"], input=f.read(), text=True)
    ua = subprocess.Popen(via + [f"{inside} python3 -u /tmp/qpbx-sipua.py {edge}"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def do(**cmd):
        ua.stdin.write(json.dumps(cmd) + "\n")
        ua.stdin.flush()
        return json.loads(ua.stdout.readline())

    return do, ua


def https_receiver(rx, port):
    """Starts lab/tools/http_receiver.py on host `rx` (the backup VM) with the lab CA's certificate
    for `rx` (lab/tools/lab-ca.sh): `(seen, stop)`. `seen()` returns and clears the requests it
    got; `stop()` ends it and removes its files."""
    ssh = ssh_to(rx)
    subprocess.run(["sh", os.path.join(TOOLS, "lab-ca.sh"), rx], capture_output=True, check=True)
    for name, src in [("qpbx-receiver.py", os.path.join(TOOLS, "http_receiver.py")),
                      ("qpbx-receiver.pem", f"{LAB}/lab-ca/receiver.pem"), ("qpbx-receiver.key", f"{LAB}/lab-ca/receiver.key")]:
        with open(src) as f:
            subprocess.run(ssh + [f"umask 077; cat > /tmp/{name}"], input=f.read(), text=True, check=True)
    subprocess.run(ssh + ["pkill -f qpbx-receiver.py"], capture_output=True)  # a run cut short
    proc = subprocess.Popen(ssh + [f"exec python3 -u /tmp/qpbx-receiver.py {port} /tmp/qpbx-receiver.pem /tmp/qpbx-receiver.key"])

    def seen():
        out = subprocess.run(ssh + [f"curl -s --cacert /tmp/qpbx-receiver.pem https://{rx}:{port}/_seen"],
                             capture_output=True, text=True).stdout
        return json.loads(out or "[]")

    def stop():
        proc.terminate()
        subprocess.run(ssh + ["pkill -f qpbx-receiver.py; rm -f /tmp/qpbx-receiver.*"], capture_output=True)

    return seen, stop


def insecure_tls():
    """A TLS context that skips verification: the lab's self-signed certificates."""
    ctx = ssl.create_default_context()
    ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
    return ctx


def point_lab_names_at(ip, suffix="pbx.lab.test"):
    """Resolves `*.pbx.lab.test` to `ip` in this process (no hosts file needed; TLS keeps the name)."""
    real = socket.getaddrinfo

    def getaddrinfo(host, *a, **k):
        name = host.decode() if isinstance(host, bytes) else str(host)  # some clients pass bytes
        return real(ip if name.endswith(suffix) else host, *a, **k)

    socket.getaddrinfo = getaddrinfo


def md5(text):
    return hashlib.md5(text.encode()).hexdigest()


def digest(user, realm, password, method, uri, nonce):
    """A SIP digest response (MD5, no qop)."""
    return md5(f"{md5(f'{user}:{realm}:{password}')}:{nonce}:{md5(f'{method}:{uri}')}")


def audio_samples(data):
    """A WAV's audio (bytes) as 8 kHz mono floats (numpy, and sox here)."""
    import numpy as np

    raw = subprocess.run(["sox", "-t", "wav", "-", "-t", "raw", "-e", "signed", "-b", "16", "-r", "8000", "-c", "1", "-"],
                         input=data, capture_output=True, check=True).stdout
    return np.frombuffer(raw, dtype="<i2").astype(float)


def find_clip(audio, clip, start=0):
    """Where `clip` is in `audio` (both `audio_samples`) from sample `start` on, by correlation (any
    voice will do): (the sample at 90% of the clip, likeness 0 to 1). The first place almost as
    good as the best: the same words may come again later."""
    import numpy as np

    rest = audio[start:]
    if len(rest) < len(clip):
        return start, 0
    n = len(rest) + len(clip)
    hits = np.fft.irfft(np.fft.rfft(rest, n) * np.conj(np.fft.rfft(clip, n)), n)[: len(rest) - len(clip) + 1]
    power = np.cumsum(np.concatenate([[0], rest**2]))
    energy = np.sqrt((power[len(clip):] - power[:-len(clip)]).clip(1)) * np.sqrt((clip**2).sum())
    like = hits / np.maximum(energy, np.sqrt((clip**2).sum()) * 100)
    at = int(np.argmax(like >= max(0.7, like.max() - 0.05)))
    return start + at + int(len(clip) * 0.9), float(like[at])


def recorded_call(via, do, phone, to, path, wait=15):
    """`phone` (a `sipua` phone, its name the extension after one letter) calls `to`; what it hears
    from its first moment is recorded on the server into `path` (FreeSWITCH's `uuid_record`).
    Returns the call's reply."""
    rec = subprocess.Popen(via + ["sudo /usr/local/sbin/qpbx rpc " + shlex.quote(f'''
alias QPBX.Telephony.ESL.Connection
Enum.find(1..300, fn _ ->
  {{:ok, l}} = Connection.api("127.0.0.1", "show channels as json")
  row = Enum.find(Jason.decode!(l)["rows"] || [], &(&1["cid_num"] =~ "{phone[1:]}" and &1["direction"] == "inbound"))
  if row, do: Connection.api("127.0.0.1", "uuid_record #{{row["uuid"]}} start {path}"), else: (Process.sleep(30); false)
end)''')], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(3)  # the rpc client's own start
    r = do(cmd="call", **{"from": phone}, to=to, wait=wait, hold=True)
    rec.wait()
    return r

#!/usr/bin/env python3
"""Edge load test: many TLS phones registered on one server's Kamailio (issue #2), or split
between a cell's edges.

usage: edge_load.py <server-ip> <generator-ip> [--phones 20000] [--per-tenant 200] [--rate 200]
                    [--every 120] [--hold 600] [--calls 100] [--edges <ip>,<ip>] [--podman]

--edges: the phones alternate between these edges (each its own tls_phones.py on the generator;
each edge sampled); the server is then the app server. --podman: the hosts are container names
(`ci/cell/test.py` with KEEP=1), reached by podman exec instead of ssh.

Throwaway tenants `edge-load-<n>` of --per-tenant extensions each (numbers from 1000) with one
device each, --phones in all, all from the generator's one address. Phones are spread over
tenants because each tenant's call settings are one snapshot in the app (see #25). The generator
is on the platform allowlist for SIP (an office IP exempts one tenant only). tls_phones.py on the generator starts the
phones at --rate a second, each on its own TLS connection, registering every --every seconds.
Once all have started it holds them --hold seconds; meanwhile --calls calls from the app to
random extensions reach the phones over their connections (each answers 486). The server is
sampled every 10 s: CPU of Kamailio, PostgreSQL and the app, Kamailio's shared memory and TLS
connections, memory used. The tenant is removed after. Raise Kamailio's connection limit first
(`qpbx_kamailio_max_connections`); its shared memory (`qpbx_kamailio_shm_mb`) is measured here.
"""
import json
import os
import random
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
from qpbx_lab import app, run, ssh_to  # noqa: E402

args = sys.argv[1:]


def opt(name, default):
    return args[args.index(name) + 1] if name in args else default


PODMAN = "--podman" in args


def via(host):
    return ["podman", "exec", "-i", host, "bash", "-c"] if PODMAN else ssh_to(host)


def ip_of(host):
    if not PODMAN:
        return host
    return subprocess.run(["podman", "inspect", "-f", "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}", host],
                          capture_output=True, text=True, check=True).stdout.strip()


SERVER, GEN = via(args[0]), via(args[1])
GEN_IP = ip_of(args[1])
EDGES = opt("--edges", args[0]).split(",")
PHONES, RATE, EVERY = int(opt("--phones", 20000)), float(opt("--rate", 200)), int(opt("--every", 120))
HOLD, CALLS, FIRST = int(opt("--hold", 600)), int(opt("--calls", 100)), 1000
PER = int(opt("--per-tenant", 200))

CLEANUP = f'''
for e <- QPBX.Firewall.list_entries(), e.reason == "edge load", do: QPBX.Firewall.delete_entry(e, {{:system, "edge-load"}})
QPBX.Edge.lift_ban("{GEN_IP}", {{:system, "edge-load"}})
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "edge-load"), do: QPBX.Repo.delete!(t)
for pl <- QPBX.Core.list_plans(), pl.name == "edge-load", do: QPBX.Repo.delete!(pl)
IO.puts("JSON{{}}")
'''

PLAN = f'''
{{:ok, _}} = QPBX.Firewall.create_entry(%{{level: "platform", kind: "allow", scope: "sip", cidr: "{GEN_IP}", reason: "edge load"}}, {{:system, "edge-load"}})
{{:ok, plan}} = QPBX.Core.create_plan(%{{name: "edge-load"}}, {{:system, "edge-load"}})
IO.puts("JSON" <> Jason.encode!(plan.id))
'''

SETUP = '''
alias QPBX.Core
a = {:system, "edge-load"}
{:ok, t} = Core.create_tenant(%{name: "Edge load NNN", slug: "edge-load-NNN", timezone: "Asia/Jerusalem", locale: "en", plan_id: "PLAN_ID"}, a)
{:ok, _} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}, {:system, "lab"})
IO.puts("JSON" <> Jason.encode!(%{id: t.id, domain: t.sip_domain}))
'''

MAKE = '''
alias QPBX.Core
a = {:system, "edge-load"}
s = %%Core.Scope{kind: :tenant, tenant_id: "%s"}
pw = for n <- %d..%d do
  {:ok, e} = Core.create_extension(s, %%{number: Integer.to_string(n), name: "L" <> Integer.to_string(n)}, a)
  {:ok, _, pw} = Core.add_device(s, e, %%{label: "", kind: "softphone"}, a)
  pw
end
IO.puts("JSON" <> Jason.encode!(pw))
'''

CALL = '''
alias QPBX.Core
s = %%Core.Scope{kind: :tenant, tenant_id: "%s"}
ids = Map.new(Core.list_extensions(s), &{&1.number, &1.id})
r = for n <- %s, do: QPBX.Telephony.originate(s, ids[n], "*43", {:system, "edge-load"})
IO.puts("JSON" <> Jason.encode!(Enum.count(r, &match?({:ok, _}, &1))))
'''

SAMPLE = r'''
top -b -n 2 -d 4 -w 250 | awk '/^top -/{n++} n==2 && /^%Cpu/{idle=$8} n==2 && $12 ~ /^(kamailio|postgres|beam.smp)$/ {cpu[$12]+=$9} END{printf "%s", idle; for (k in cpu) printf " %s=%s", k, cpu[k]; print ""}'
free -m | awk '/Mem/{print $3}'
'''

RPC = r'''
for m in core.shmmem core.tcp_info; do sudo curl -s -d "{\"jsonrpc\":\"2.0\",\"method\":\"$m\",\"id\":1}" http://EDGE:5071/RPC | tr -d ' \t\n'; echo; done
'''


def sample(stop, rows, edge):
    # A cell's Kamailio answers JSON-RPC on its cell address, to the app server only.
    rpc = RPC.replace("EDGE", ip_of(edge) if PODMAN else "127.0.0.1")
    while not stop.is_set():
        try:
            out = (run(via(edge), SAMPLE, timeout=60).stdout.strip().split("\n")
                   + run(SERVER, rpc, timeout=60).stdout.strip().split("\n"))
        except subprocess.TimeoutExpired:
            print(f"  {edge}: no sample in 60 s", flush=True)
            continue
        if len(out) >= 4:
            first = out[0].split()
            shm, tcp = json.loads(out[2])["result"], json.loads(out[3])["result"]
            rows.append({"t": round(time.time()), "idle": first[0], "cpu": dict(x.split("=") for x in first[1:]),
                         "mem": out[1], "shm_mb": round(shm["real_used"] / 2**20), "tls": tcp["opened_tls_connections"]})
            r = rows[-1]
            print(f"  {edge}: idle {r['idle']}% {r['cpu']} mem {r['mem']} MB, Kamailio shm {r['shm_mb']} MB, "
                  f"TLS {r['tls']}", flush=True)


def main():
    print(f"Edge load: {PHONES} TLS phones at {RATE}/s, registering every {EVERY} s, held {HOLD} s.")
    app(SERVER, CLEANUP)
    plan = app(SERVER, PLAN)
    tenants, phones = [], []
    started = time.time()
    for i in range(-(-PHONES // PER)):
        t = app(SERVER, SETUP.replace("NNN", str(i)).replace("PLAN_ID", plan))
        n = min(PER, PHONES - i * PER)
        pws = app(SERVER, MAKE % (t["id"], FIRST, FIRST + n - 1))
        tenants.append(t)
        phones += [f"{FIRST + j} {t['domain']} {pw}" for j, pw in enumerate(pws)]
    print(f"{len(phones)} extensions and devices in {len(tenants)} tenants made in {time.time() - started:.0f} s", flush=True)
    time.sleep(15)  # Kamailio reads the new logins
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "tls_phones.py")) as f:
        run(GEN, "cat > /tmp/tls_phones.py", stdin=f.read(), check=True)
    stop, rows = threading.Event(), {e: [] for e in EDGES}
    samplers = [threading.Thread(target=sample, args=(stop, rows[e], e)) for e in EDGES]
    for t in samplers:
        t.start()
    ramp = PHONES / RATE
    lines, procs, readers = {e: [] for e in EDGES}, [], []

    def read(proc, edge):
        for line in proc.stdout:
            lines[edge].append(json.loads(line))
            print(f"  phones on {edge}:", line.strip(), flush=True)

    for i, edge in enumerate(EDGES):
        run(GEN, f"cat > /tmp/tls_phones.{i}", stdin="\n".join(phones[i::len(EDGES)]) + "\n", check=True)
        cmd = (f"sudo bash -c 'ulimit -n 200000; sysctl -qw net.ipv4.ip_local_port_range=\"10000 65000\"; "
               f"python3 -u /tmp/tls_phones.py {ip_of(edge)} /tmp/tls_phones.{i} "
               f"--rate {RATE / len(EDGES)} --every {EVERY} --seconds {HOLD}'")
        procs.append(subprocess.Popen(GEN + [cmd], stdout=subprocess.PIPE, text=True))
        readers.append(threading.Thread(target=read, args=(procs[-1], edge)))
        readers[-1].start()

    def invites():
        return {e: (x[-1]["invites"] if x else 0) for e, x in lines.items()}
    time.sleep(ramp + EVERY)  # all started and one round of re-registrations
    before = invites()
    ok = 0
    for _ in range(CALLS):
        t = random.choice(tenants)
        ok += app(SERVER, CALL % (t["id"], json.dumps([str(FIRST + random.randrange(min(PER, PHONES)))])))
    time.sleep(20)
    after = invites()
    print(f"Calls: {ok} of {CALLS} started; INVITEs reaching phones: "
          + ", ".join(f"{e} {after[e] - before[e]}" for e in EDGES))
    for p in procs:
        p.wait()
    for t in readers:
        t.join()
    stop.set()
    for t in samplers:
        t.join()
    for edge in EDGES:
        report(edge, rows[edge], lines[edge], PHONES // len(EDGES))
    app(SERVER, CLEANUP)


def report(edge, rows, lines, phones):
    steady = [r for r in rows if r["tls"] >= 0.95 * phones]
    print(f"\n{edge}:")
    if steady:
        kam = [float(r["cpu"].get("kamailio", 0)) for r in steady]
        pg = [float(r["cpu"].get("postgres", 0)) for r in steady]
        print(f"\nSteady ({len(steady)} samples): CPU idle {min(float(r['idle']) for r in steady):.0f}-"
              f"{max(float(r['idle']) for r in steady):.0f}%; Kamailio {max(kam):.0f}% and PostgreSQL {max(pg):.0f}% "
              f"of one core at most; Kamailio shm {max(r['shm_mb'] for r in steady)} MB; memory {max(int(r['mem']) for r in steady)} MB")
    peak = max((x["registered"] for x in lines), default=0)
    print(f"Phones: {peak} registered at most of {phones}; final {lines[-1] if lines else None}")


main()

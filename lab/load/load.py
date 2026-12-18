#!/usr/bin/env python3
"""Load test: N concurrent bridged calls with two-way G.711 audio through the lab server.

usage: load.py <server-ip> <generator-ip> [--calls 120] [--rate 4] [--seconds 90] [--codec pcma|opus] [--record] [--key KEY]

--codec opus: the calling carrier offers and sends Opus only (as a softphone would; the sample
made by opus_pcap.py), the answering one A-law only, so FreeSWITCH transcodes every call both ways.
--record: the tenant records every call (its plan has recording, its rule is `always`).

The generator (another machine, here the backup VM) runs SIPp as a carrier at both ends: it
calls a number of a throwaway tenant `load` (an IP trunk, the generator's port 5090), and the
number goes straight back out through the same trunk, where the same SIPp answers (its
out-of-call scenario). Every call is two legs through Kamailio and FreeSWITCH, with audio both ways (SIPp
plays a G.711 sample in a loop, which needs root on the generator). The server is sampled every
5 s (calls in progress, CPU of each service, load, memory); at the end the call records give the
audio quality (MOS, loss) FreeSWITCH measured. The tenant, its plan and trunks are removed after.
Installs sip-tester on the generator when it is missing.
"""
import json
import os
import shlex
import subprocess
import sys
import tempfile
import threading
import time

args = sys.argv[1:]
def opt(name, default):
    return (args[args.index(name) + 1] if name in args else default)
SERVER, GEN = args[0], args[1]
CALLS, RATE, SECONDS = int(opt("--calls", 120)), float(opt("--rate", 4)), int(opt("--seconds", 90))
CODEC = opt("--codec", "pcma")
RECORD = "--record" in args
TRUNK_CODECS = '["opus", "PCMA"]' if CODEC == "opus" else '["PCMA", "PCMU"]'
KEY = opt("--key", os.path.expanduser("~/.local/share/qpbx-lab/id_ed25519"))
SSH = ["ssh", "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-i", KEY,
       "-o", f"UserKnownHostsFile={os.path.dirname(KEY)}/known_hosts"]
DID, OUT = "+97239990100", "+97239990101"


def on(host, cmd, timeout=None):
    return subprocess.run(SSH + [f"debian@{host}", cmd], capture_output=True, text=True, timeout=timeout).stdout


def app(code):
    out = on(SERVER, "sudo /usr/local/sbin/qpbx rpc " + shlex.quote(code))
    line = [ln for ln in out.splitlines() if ln.startswith("JSON")]
    return json.loads(line[-1][4:]) if line else out


SETUP = f'''
alias QPBX.Core
a = {{:system, "load"}}
p = %Core.Scope{{kind: :platform}}
for t <- Core.list_tenants(), t.slug == "load", do: QPBX.Telephony.delete_tenant(t, a)
for tr <- Core.list_trunks(p), String.starts_with?(tr.name, "load-"), do: Core.delete_trunk(p, tr, a)
for pl <- Core.list_plans(), pl.name == "load", do: QPBX.Repo.delete!(pl)
{{:ok, plan}} = Core.create_plan(%{{name: "load", allowed_destination_classes: Enum.map(Core.list_destination_classes(), & &1.key), features: %{{"recording" => {"true" if RECORD else "false"}}}}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "Load test", slug: "load", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, tin}} = Core.create_trunk(p, %{{name: "load-carrier", auth_mode: "ip", addresses: [%{{host: "{GEN}", port: 5090}}], codecs: {TRUNK_CODECS}}}, a)
tout = tin
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: tin.id, tenant_id: t.id}}, a)
s = %Core.Scope{{kind: :tenant, tenant_id: t.id}}
{{:ok, _}} = Core.create_route(s, %{{name: "out", prefixes: [], destination_class: "local", trunk_ids: [tout.id]}}, a)
{{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "external", destination_number: "{OUT}"}}, a)
{{:ok, _}} = Core.set_recording_policy(s, "tenant", nil, "{"always" if RECORD else "never"}", a)
IO.puts("JSON" <> Jason.encode!(t.id))
'''

CLEANUP = '''
alias QPBX.Core
a = {:system, "load"}
p = %Core.Scope{kind: :platform}
for d <- Core.list_dids(p), d.number == "DID_NUMBER", do: Core.delete_did(p, d, a)
for t <- Core.list_tenants(), t.slug == "load", do: QPBX.Telephony.delete_tenant(t, a)
for tr <- Core.list_trunks(p), String.starts_with?(tr.name, "load-"), do: Core.delete_trunk(p, tr, a)
for pl <- Core.list_plans(), pl.name == "load", do: QPBX.Repo.delete!(pl)
IO.puts("JSON{}")
'''.replace("DID_NUMBER", DID)

QUALITY = '''
import Ecto.Query
rows = QPBX.Repo.all(from c in QPBX.Telephony.Cdr, where: c.tenant_id == ^"%s", select: {c.disposition, c.facts})
audio = for {_, f} <- rows, f, a = QPBX.Telephony.Traces.audio(%%{facts: f}), a && a.in.mos, do: a.in
IO.puts("JSON" <> Jason.encode!(%%{
  legs: length(rows),
  answered: Enum.count(rows, &(elem(&1, 0) == "answered")),
  measured: length(audio),
  codecs: Enum.frequencies(for {_, f} <- rows, f, do: f["read_codec"]),
  recordings: QPBX.Repo.aggregate(from(r in QPBX.Telephony.Recording, where: r.tenant_id == ^"%s"), :count),
  mos_avg: audio != [] && Float.round(Enum.sum(Enum.map(audio, & &1.mos)) / length(audio), 2),
  mos_min: audio != [] && Enum.min(Enum.map(audio, & &1.mos)),
  loss_max: audio != [] && Enum.max(Enum.map(audio, &(&1.loss_pct || 0)))
}))
'''


def scenario(name, uac):
    """A carrier's call: two-way audio, the sample replayed for the call's length."""
    loops = max(1, SECONDS // 8)
    opus = uac and CODEC == "opus"
    pcap = "/tmp/qpbx-load/opus.pcap" if opus else "/usr/share/sip-tester/g711a.pcap"
    play = "\n".join(f'  <nop><action><exec play_pcap_audio="{pcap}" /></action></nop>\n'
                     '  <pause milliseconds="8000" />' for _ in range(loops))
    media = ("m=audio [media_port] RTP/AVP 96 101\na=rtpmap:96 opus/48000/2\na=fmtp:96 useinbandfec=1\n" if opus else
             "m=audio [media_port] RTP/AVP 8 101\na=rtpmap:8 PCMA/8000\n")
    sdp = """Content-Type: application/sdp
Content-Length: [len]

v=0
o=- 1 1 IN IP[local_ip_type] [local_ip]
s=-
c=IN IP[media_ip_type] [media_ip]
t=0 0
""" + media + """a=rtpmap:101 telephone-event/8000
"""
    if uac:
        body = f"""  <send retrans="500"><![CDATA[
INVITE sip:{DID}@{SERVER}:5060 SIP/2.0
Via: SIP/2.0/[transport] [local_ip]:[local_port];branch=[branch]
From: <sip:+97250[call_number]@[local_ip]>;tag=[pid]load[call_number]
To: <sip:{DID}@{SERVER}>
Call-ID: [call_id]
CSeq: 1 INVITE
Contact: <sip:carrier@[local_ip]:[local_port]>
Max-Forwards: 70
{sdp}]]></send>
  <recv response="100" optional="true" />
  <recv response="180" optional="true" />
  <recv response="183" optional="true" />
  <recv response="200" rrs="true" />
  <send><![CDATA[
ACK [next_url] SIP/2.0
Via: SIP/2.0/[transport] [local_ip]:[local_port];branch=[branch]
From: <sip:+97250[call_number]@[local_ip]>;tag=[pid]load[call_number]
To: <sip:{DID}@{SERVER}>[peer_tag_param]
Call-ID: [call_id]
[routes]
CSeq: 1 ACK
Max-Forwards: 70
Content-Length: 0

]]></send>
{play}
  <send retrans="500"><![CDATA[
BYE [next_url] SIP/2.0
Via: SIP/2.0/[transport] [local_ip]:[local_port];branch=[branch]
From: <sip:+97250[call_number]@[local_ip]>;tag=[pid]load[call_number]
To: <sip:{DID}@{SERVER}>[peer_tag_param]
Call-ID: [call_id]
[routes]
CSeq: 2 BYE
Max-Forwards: 70
Content-Length: 0

]]></send>
  <recv response="200" />"""
    else:
        body = f"""  <recv request="INVITE" />
  <send><![CDATA[
SIP/2.0 200 OK
[last_Via:]
[last_From:]
[last_To:];tag=[pid]uas[call_number]
[last_Call-ID:]
[last_CSeq:]
[last_Record-Route:]
Contact: <sip:answer@[local_ip]:[local_port]>
{sdp}]]></send>
  <recv request="ACK" />
{play}
  <recv request="BYE" timeout="{(SECONDS + 60) * 1000}" />
  <send><![CDATA[
SIP/2.0 200 OK
[last_Via:]
[last_From:]
[last_To:]
[last_Call-ID:]
[last_CSeq:]
Content-Length: 0

]]></send>"""
    return f'<?xml version="1.0" encoding="ISO-8859-1" ?>\n<scenario name="{name}">\n{body}\n</scenario>\n'


def sample(stop, rows):
    """Every few seconds on the server: CPU idle and each service's CPU (% of one core) over 4 s
    from top's second pass, calls in progress (the app's call processes), load, memory used."""
    top = ("top -b -n 2 -d 4 -w 250 | awk '/^top -/{n++} n==2 && /^%Cpu/{idle=$8} "
           "n==2 && $12 ~ /^(freeswitch|kamailio|beam.smp|nginx)$/ {cpu[$12]+=$9} "
           "END{printf \"%s\", idle; for (k in cpu) printf \" %s=%s\", k, cpu[k]; print \"\"}'; "
           "cut -d' ' -f1 /proc/loadavg; free -m | awk '/Mem/{print $3}'; "
           "sudo /usr/local/sbin/qpbx rpc 'IO.puts(Registry.count(QPBX.Telephony.Registry))'")
    while not stop.is_set():
        out = on(SERVER, top, timeout=40).strip().split("\n")
        if len(out) >= 4:
            first = out[0].split()
            rows.append({"idle": first[0] if first else "?",
                         "cpu": dict(x.split("=") for x in first[1:]),
                         "load": out[1], "mem": out[2], "calls": out[3]})


def main():
    print(f"Load test ({CODEC}{', recorded' if RECORD else ''}): {CALLS} concurrent calls, {RATE}/s, {SECONDS} s each, through {SERVER} from {GEN}.")
    tid = app(SETUP)
    if not isinstance(tid, str) or len(tid) != 36:
        sys.exit(f"setup failed: {tid}")
    on(GEN, "command -v sipp >/dev/null || (sudo apt-get -qq update && sudo DEBIAN_FRONTEND=noninteractive apt-get -qq install -y sip-tester)", timeout=600)
    work = "/tmp/qpbx-load"
    on(GEN, f"mkdir -p {work}")
    if CODEC == "opus":
        g711 = subprocess.run(SSH + [f"debian@{GEN}", "cat /usr/share/sip-tester/g711a.pcap"], capture_output=True, check=True).stdout
        with tempfile.TemporaryDirectory() as tmp:
            open(f"{tmp}/g711a.pcap", "wb").write(g711)
            subprocess.run([sys.executable, "-I", os.path.join(os.path.dirname(os.path.abspath(__file__)), "opus_pcap.py"),
                            f"{tmp}/g711a.pcap", f"{tmp}/opus.pcap"], check=True)
            subprocess.run(SSH + [f"debian@{GEN}", f"cat > {work}/opus.pcap"], input=open(f"{tmp}/opus.pcap", "rb").read(), check=True)
    for name, uac in [("uac", True), ("uas", False)]:
        subprocess.run(SSH + [f"debian@{GEN}", f"cat > {work}/{name}.xml"], input=scenario(name, uac), text=True, check=True)
    time.sleep(10)  # Kamailio reloads the trunks
    total = CALLS + int(RATE * 30)
    stop, rows = threading.Event(), []
    sampler = threading.Thread(target=sample, args=(stop, rows))
    sampler.start()
    started = time.time()
    on(GEN, f"cd {work} && sudo timeout {SECONDS * 4 + 240} sipp {SERVER}:5060 -sf uac.xml -i {GEN} -p 5090 -mi {GEN} -mp 20000 "
            f"-oocsf uas.xml -l {CALLS} -r {RATE} -m {total} -aa -nostdin -trace_stat -stf uac.csv -fd 5 "
            f"-trace_err -error_file err.log >/dev/null 2>&1; echo done",
       timeout=SECONDS * 4 + 300)
    elapsed = time.time() - started
    stop.set()
    sampler.join()
    err = on(GEN, f"grep -c . {work}/err.log 2>/dev/null; grep -v '^$' {work}/err.log 2>/dev/null | head -3")
    stat = on(GEN, f"tail -1 {work}/uac.csv; head -1 {work}/uac.csv")
    lines = stat.strip().split("\n")
    if len(lines) == 2:
        values, header = lines[0].split(";"), lines[1].split(";")
        s = dict(zip(header, values))
        print(f"\nCalls: {s.get('SuccessfulCall(C)')} successful, {s.get('FailedCall(C)')} failed of {total} in {elapsed:.0f} s")
    print("SIPp errors (lines, first ones):", err.strip().replace("\n", " | ")[:400])
    cores = on(SERVER, "nproc").strip()
    print(f"\nSamples (CPU idle % of {cores} cores; % of one core: FreeSWITCH, Kamailio, app, nginx; call processes; load; MB used):")
    for r in rows:
        c = r["cpu"]
        print(f"  idle {r['idle']:>5}  fs {c.get('freeswitch', '0'):>6}  kam {c.get('kamailio', '0'):>6}  "
              f"app {c.get('beam.smp', '0'):>6}  nginx {c.get('nginx', '0'):>5}  calls {r['calls']:>4}  load {r['load']:>5}  mem {r['mem']:>5}")
    calls = [int(r["calls"]) for r in rows if r["calls"].isdigit()]
    busy = [r for r in rows if r["calls"].isdigit() and int(r["calls"]) >= 0.9 * max(calls or [0])]
    time.sleep(15)  # call records come in after each call
    q = app(QUALITY % (tid, tid))
    print(f"\nPeak call processes (one per call, the caller's leg): {max(calls or [0])}")
    if busy:
        idle = [float(r["idle"]) for r in busy]
        fs = [float(r["cpu"].get("freeswitch", 0)) for r in busy]
        print(f"At the peak: CPU idle {min(idle):.0f}-{max(idle):.0f}% of {cores} cores; FreeSWITCH {max(fs):.0f}% of one core at most")
    print(f"Call records: {q}")
    app(CLEANUP)
    on(GEN, f"rm -rf {work}")


main()

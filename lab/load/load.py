#!/usr/bin/env python3
"""Load test: N concurrent bridged calls with two-way G.711 audio through the lab server.

usage: load.py <server-ip> <generator-ip> [--calls 120] [--rate 4] [--seconds 90] [--codec pcma|opus] [--record] [--phones [--plain]] [--key KEY]

--codec opus: the calling carrier offers and sends Opus only (as a softphone would; the sample
made by opus_pcap.py), the answering one A-law only, so FreeSWITCH transcodes every call both ways.
--phones: phones instead of a carrier (srtp_phones.py): pairs of extensions, each phone on its own TLS
connection, with encrypted audio (SRTP) on both legs in 20 ms packets; --plain leaves the audio
unencrypted, to compare. SIPp's own sample has 30 ms packets: compare --phones runs with each other.
--record: the tenant records every call (its plan has recording, its rule is `always`).

The generator (another machine, here the backup VM) runs SIPp as a carrier at both ends: it
calls a number of a throwaway tenant `load` (an IP trunk, the generator's port 5090), and the
number goes straight back out through the same trunk, where the same SIPp answers (its
out-of-call scenario). Every call is two legs through Kamailio and FreeSWITCH, with audio both ways (SIPp
plays a G.711 sample in a loop, which needs root on the generator). The server is sampled every
5 s (calls in progress, CPU of each service, load, memory); at the end the call records give the
audio quality (MOS, loss) FreeSWITCH measured on what it received. Halfway through, 20 s of the
generator's RTP headers are captured: packets that came back against packets sent, sequence gaps
and jitter, as the far ends hear it. The tenant, its plan and trunks are removed after.
Installs sip-tester on the generator when it is missing.
"""
import json
import os
import shlex
import struct
import subprocess
import sys
import tempfile
import threading
import time

from opus_pcap import alaw_payloads

args = sys.argv[1:]
def opt(name, default):
    return (args[args.index(name) + 1] if name in args else default)
SERVER, GEN = args[0], args[1]
CALLS, RATE, SECONDS = int(opt("--calls", 120)), float(opt("--rate", 4)), int(opt("--seconds", 90))
CODEC = opt("--codec", "pcma")
RECORD, PHONES, PLAIN = "--record" in args, "--phones" in args, "--plain" in args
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
for e <- QPBX.Firewall.list_entries(), e.reason == "load test", do: QPBX.Firewall.delete_entry(e, a)
for d <- Core.list_dids(p), d.number == "DID_NUMBER", do: Core.delete_did(p, d, a)
for t <- Core.list_tenants(), t.slug == "load", do: QPBX.Telephony.delete_tenant(t, a)
for tr <- Core.list_trunks(p), String.starts_with?(tr.name, "load-"), do: Core.delete_trunk(p, tr, a)
for pl <- Core.list_plans(), pl.name == "load", do: QPBX.Repo.delete!(pl)
IO.puts("JSON{}")
'''.replace("DID_NUMBER", DID)

# Two phones a call; the generator's one address is allowed, as a big office's would be.
PHONES_SETUP = f'''
alias QPBX.Core
a = {{:system, "load"}}
{{:ok, _}} = QPBX.Firewall.create_entry(%{{level: "platform", kind: "allow", scope: "sip", cidr: "{GEN}", reason: "load test"}}, a)
{{:ok, plan}} = Core.create_plan(%{{name: "load", features: %{{"recording" => {"true" if RECORD else "false"}}}}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "Load test", slug: "load", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
s = %Core.Scope{{kind: :tenant, tenant_id: t.id}}
{{:ok, _}} = Core.set_recording_policy(s, "tenant", nil, "{"always" if RECORD else "never"}", a)
phones = for n <- 1000..{999 + 2 * CALLS} do
  {{:ok, e}} = Core.create_extension(s, %{{number: Integer.to_string(n), name: "L#{{n}}"}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  "#{{n}} #{{t.sip_domain}} #{{pw}}"
end
IO.puts("JSON" <> Jason.encode!(%{{id: t.id, phones: phones}}))
'''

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
    from top's second pass, calls in progress (FreeSWITCH's RTP ports, two legs a call), load,
    memory used. Nothing heavier: a command of the app's own would take memory from a small server."""
    top = ("top -b -n 2 -d 4 -w 250 | awk '/^top -/{n++} n==2 && /^%Cpu/{idle=$8} "
           "n==2 && $12 ~ /^(freeswitch|kamailio|beam.smp|nginx)$/ {cpu[$12]+=$9} "
           "END{printf \"%s\", idle; for (k in cpu) printf \" %s=%s\", k, cpu[k]; print \"\"}'; "
           "cut -d' ' -f1 /proc/loadavg; free -m | awk '/Mem/{print $3}'; "
           "ss -Huan | awk '{n=split($4, a, \":\"); p=a[n]; if (p >= 16384 && p <= 32768 && p % 2 == 0) c++} END{print int(c/2)}'")
    while not stop.is_set():
        try:
            out = on(SERVER, top, timeout=40).strip().split("\n")
        except subprocess.TimeoutExpired:
            print("A sample took over 40 s: the server did not answer.")
            continue
        if len(out) >= 4:
            first = out[0].split()
            rows.append({"idle": first[0] if first else "?",
                         "cpu": dict(x.split("=") for x in first[1:]),
                         "load": out[1], "mem": out[2], "calls": out[3]})


def put(path, data):
    subprocess.run(SSH + [f"debian@{GEN}", f"cat > {path}"], input=data, check=True)


def phones(work, calling):
    """Runs srtp_phones.py on the generator; its last line is the phones' own account."""
    flags = f"--rate {RATE} --seconds {SECONDS}" + (" --plain" if PLAIN else "")
    with subprocess.Popen(SSH + [f"debian@{GEN}", f"cd {work} && python3 -u srtp_phones.py {SERVER} phones {flags} 2>err.log"],
                          stdout=subprocess.PIPE, text=True) as p:
        last = ""
        for line in p.stdout:
            last = line.strip() or last
            if last == "calling":
                calling.set()
    calling.set()
    return last + on(GEN, f"tail -5 {work}/err.log")


def received(pcap, gen):
    """The far ends' view of a capture of RTP headers: each stream's sequence gaps and RFC 3550 jitter."""
    sent, streams, at = 0, {}, 24
    while at + 16 <= len(pcap):
        sec, usec, size, _ = struct.unpack_from("<IIII", pcap, at)
        ip, at = pcap[at + 30:at + 16 + size], at + 16 + size  # past Ethernet's 14 bytes
        rtp = ip[(ip[0] & 15) * 4 + 8:] if len(ip) > 20 else b""
        if len(rtp) < 12 or rtp[0] >> 6 != 2 or rtp[1] & 127 not in (8, 96):
            continue
        if ip[12:16] == bytes(map(int, gen.split("."))):
            sent += 1
            continue
        seq, stamp, ssrc = struct.unpack(">HII", rtp[2:12])
        clock = 48 if rtp[1] & 127 == 96 else 8  # RTP ticks in a millisecond
        transit = sec * 1000 + usec / 1000 - stamp / clock
        s = streams.setdefault((ip[16:20], ip[22:24], ssrc), {"n": 0, "lost": 0, "jitter": 0.0, "max": 0.0})
        step = (seq - s["seq"]) & 0xFFFF if s["n"] else 1
        if step == 0 or step >= 0x8000:  # a duplicate, or a late one already counted as lost
            s["lost"] -= step != 0
            s["n"] += step != 0
            continue
        if s["n"]:
            s["lost"] += step - 1
            # A restart of the sample moves the timestamps: not jitter.
            if rtp[1] < 128 and abs(transit - s["transit"]) < 500:
                s["jitter"] += (abs(transit - s["transit"]) - s["jitter"]) / 16
                s["max"] = max(s["max"], s["jitter"])
        s.update(n=s["n"] + 1, seq=seq, transit=transit)
    got = sum(s["n"] for s in streams.values())
    jitter = sorted(s["max"] for s in streams.values()) or [0.0]
    return {"streams": len(streams), "sent": sent, "received": got,
            "received_pct": round(100 * got / sent, 2) if sent else None,
            "lost": sum(s["lost"] for s in streams.values()),
            "jitter_ms_median": round(jitter[len(jitter) // 2], 2), "jitter_ms_worst": round(jitter[-1], 2)}


def capture(out, calling):
    """20 s of RTP headers on the generator, from the middle of the calls' plateau."""
    calling.wait()
    time.sleep(CALLS / RATE + max(0, SECONDS - CALLS / RATE) / 2)
    got = subprocess.run(SSH + [f"debian@{GEN}", f"sudo timeout 20 tcpdump -i $(ip route get {SERVER} | grep -oP 'dev \\K\\S+') -nn -s 64 -B 16384 -w - 'udp and host {SERVER} and portrange 16384-65535' 2>/tmp/qpbx-load/tcpdump.log"],
                         capture_output=True).stdout
    out.update(received(got, GEN), capture=on(GEN, "grep -E 'captured|dropped' /tmp/qpbx-load/tcpdump.log").replace("\n", ", "))


def main():
    kind = ("phones, TLS, " + ("RTP" if PLAIN else "SRTP") + ", " if PHONES else "") + CODEC
    print(f"Load test ({kind}{', recorded' if RECORD else ''}): {CALLS} concurrent calls, {RATE}/s, {SECONDS} s each, through {SERVER} from {GEN}.")
    if PHONES:
        app(CLEANUP)
        made = app(PHONES_SETUP)
        tid = made["id"] if isinstance(made, dict) else made
    else:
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
    if PHONES:
        here = os.path.dirname(os.path.abspath(__file__))
        with tempfile.NamedTemporaryFile() as g711:
            g711.write(subprocess.run(SSH + [f"debian@{GEN}", "cat /usr/share/sip-tester/g711a.pcap"], capture_output=True, check=True).stdout)
            g711.flush()
            put(f"{work}/sample.al", alaw_payloads(g711.name))
        for path in ("srtp_phones.py", "tls_phones.py", "../tools/srtp.py"):
            with open(os.path.join(here, path), "rb") as f:
                put(f"{work}/{os.path.basename(path)}", f.read())
        put(f"{work}/phones", "\n".join(made["phones"]).encode())
    for name, uac in [] if PHONES else [("uac", True), ("uas", False)]:
        subprocess.run(SSH + [f"debian@{GEN}", f"cat > {work}/{name}.xml"], input=scenario(name, uac), text=True, check=True)
    time.sleep(10)  # Kamailio reloads the trunks
    total = CALLS * 2  # every call that ends is replaced once
    stop, rows = threading.Event(), []
    sampler = threading.Thread(target=sample, args=(stop, rows), daemon=True)
    sampler.start()
    far, calling, told = {}, threading.Event(), None
    capturer = threading.Thread(target=capture, args=(far, calling), daemon=True)
    capturer.start()
    started = time.time()
    if PHONES:
        told = phones(work, calling)
    else:
        calling.set()
        on(GEN, f"cd {work} && sudo timeout {SECONDS * 4 + 240} sipp {SERVER}:5060 -sf uac.xml -i {GEN} -p 5090 -mi {GEN} -mp 20000 "
            f"-oocsf uas.xml -l {CALLS} -r {RATE} -m {total} -aa -nostdin -trace_stat -stf uac.csv -fd 5 "
            f"-trace_err -error_file err.log >/dev/null 2>&1; echo done",
           timeout=SECONDS * 4 + 300)
    elapsed = time.time() - started
    stop.set()
    sampler.join()
    capturer.join()
    err = on(GEN, f"grep -c . {work}/err.log 2>/dev/null; grep -v '^$' {work}/err.log 2>/dev/null | head -3")
    if told:
        print(f"\nPhones ({'SRTP' if not PLAIN else 'RTP'} over TLS signalling), {total} calls in {elapsed:.0f} s: {told}")
    stat = "" if told else on(GEN, f"tail -1 {work}/uac.csv; head -1 {work}/uac.csv")
    lines = stat.strip().split("\n")
    if len(lines) == 2:
        values, header = lines[0].split(";"), lines[1].split(";")
        s = dict(zip(header, values))
        print(f"\nCalls: {s.get('SuccessfulCall(C)')} successful, {s.get('FailedCall(C)')} failed of {total} in {elapsed:.0f} s")
    if not told:
        print("SIPp errors (lines, first ones):", err.strip().replace("\n", " | ")[:400])
    cores = on(SERVER, "nproc").strip()
    print(f"\nSamples (CPU idle % of {cores} cores; % of one core: FreeSWITCH, Kamailio, app, nginx; calls; load; MB used):")
    for r in rows:
        c = r["cpu"]
        print(f"  idle {r['idle']:>5}  fs {c.get('freeswitch', '0'):>6}  kam {c.get('kamailio', '0'):>6}  "
              f"app {c.get('beam.smp', '0'):>6}  nginx {c.get('nginx', '0'):>5}  calls {r['calls']:>4}  load {r['load']:>5}  mem {r['mem']:>5}")
    calls = [int(r["calls"]) for r in rows if r["calls"].isdigit()]
    busy = [r for r in rows if r["calls"].isdigit() and int(r["calls"]) >= 0.9 * max(calls or [0])]
    time.sleep(15)  # call records come in after each call
    q = app(QUALITY % (tid, tid))
    print(f"\nPeak calls at once: {max(calls or [0])}")
    if busy:
        idle = [float(r["idle"]) for r in busy]
        fs = [float(r["cpu"].get("freeswitch", 0)) for r in busy]
        print(f"At the peak: CPU idle {min(idle):.0f}-{max(idle):.0f}% of {cores} cores; FreeSWITCH {max(fs):.0f}% of one core at most")
    print(f"Call records: {q}")
    print(f"Received by the far ends (20 s): {far}")


if __name__ == "__main__":
    try:
        main()
    finally:
        if (left := app(CLEANUP)) != {}:
            print(f"Cleanup failed, the company `load` may still be on {SERVER}: {left}")
        on(GEN, "rm -rf /tmp/qpbx-load")

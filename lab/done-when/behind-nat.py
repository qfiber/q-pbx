#!/usr/bin/env python3
"""#104 and #128 lab check: the server behind NAT (`qpbx_public_ipv4`), with real calls.

On the server, in network namespaces: a router with the public address 203.0.113.1 whose ports lead
to the server's own (private) address, an outside phone 101, a carrier and a registrar behind it,
and phone 102 on a private network beside the server. Checked: every party outside gets only the
public address (Contact, Record-Route, audio, trunk registration), nothing sent to it names the
private one; 102 gets only the private one; audio both ways and hanging up from either side, also over TLS.
Two carriers on a private line of the router's, one by address and one by registration, whose trunks have our address
there (10.20.30.40): they get only that one, also in changes during a call from either side.

Before: cd ansible && ansible-playbook site.yml --tags app,kamailio --limit qpbx -e qpbx_public_ipv4=203.0.113.1
After:  the same without -e.
usage: behind-nat.py <vm-ip>
"""
import os
import re
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, TOOLS, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
PUBLIC, OUTSIDE, CARRIER, REGISTRAR, INSIDE = "203.0.113.1", "203.0.113.50", "203.0.113.60", "203.0.113.61", "10.98.0.50"
LINE, LINE_CARRIER, LINE_REGISTRAR = "10.20.30.40", "10.20.30.50", "10.20.30.51"
SLUG = f"nat-{RUN}"
DID, MOBILE = "+97248009104", "0501234567"
LINE_DID, LINE_MOBILE, REG_DID, REG_MOBILE = "+97248009105", "0521234567", "+97248009106", "0531234567"

NET_DOWN = """
sudo pkill -f '[q]pbx-nat.*pcap'
for n in natr nato nati natl; do sudo ip netns del $n 2>/dev/null; done
sudo ip link del natr0 2>/dev/null; sudo ip link del nati0 2>/dev/null; true
"""
# On its own: pkill would match a shell whose command names the file.
FILES_GONE = "sudo rm -rf /tmp/qpbx-nat /tmp/qpbx-nat.pcap /tmp/qpbx-nat-line.pcap"
NET_UP = f"""set -e
for n in natr nato nati natl; do sudo ip netns add $n; sudo ip -n $n link set lo up; done
sudo ip link add natr0 type veth peer name in netns natr
sudo ip addr add 10.99.0.1/30 dev natr0 && sudo ip link set natr0 up
sudo ip -n natr addr add 10.99.0.2/30 dev in && sudo ip -n natr link set in up
sudo ip -n natr link add out type veth peer name eth0 netns nato
sudo ip -n natr addr add {PUBLIC}/24 dev out && sudo ip -n natr link set out up
sudo ip -n natr link add line type veth peer name eth0 netns natl
sudo ip -n natr addr add {LINE}/24 dev line && sudo ip -n natr link set line up
sudo ip -n natr route add {VM}/32 via 10.99.0.1
sudo ip netns exec natr sysctl -qw net.ipv4.ip_forward=1
sudo ip netns exec natr nft -f - <<'NFT'
table ip nat {{
  chain pre {{ type nat hook prerouting priority -100; iifname "out" ip daddr {PUBLIC} dnat to {VM}; iifname "line" ip daddr {LINE} dnat to {VM}; }}
  chain post {{ type nat hook postrouting priority 100; oifname "out" snat to {PUBLIC}; oifname "line" snat to {LINE}; }}
}}
NFT
for a in {OUTSIDE} {CARRIER} {REGISTRAR}; do sudo ip -n nato addr add $a/24 dev eth0; done
sudo ip -n nato link set eth0 up
for a in {LINE_CARRIER} {LINE_REGISTRAR}; do sudo ip -n natl addr add $a/24 dev eth0; done
sudo ip -n natl link set eth0 up
sudo ip route add 203.0.113.0/24 via 10.99.0.2 src {VM}
sudo ip route add 10.20.30.0/24 via 10.99.0.2 src {VM}
sudo ip link add nati0 type veth peer name eth0 netns nati
sudo ip addr add 10.98.0.1/24 dev nati0 && sudo ip link set nati0 up
sudo ip -n nati addr add {INSIDE}/24 dev eth0 && sudo ip -n nati link set eth0 up
sudo ip -n nati route add default via 10.98.0.1
sudo ip route replace 10.98.0.0/24 dev nati0 src {VM}
"""


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "nat-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "nat-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
'''


def only(reply, address):
    """Every address of ours in a call's answer or INVITE is `address` (FreeSWITCH's hop is inside)."""
    audio = reply.get("audio") or re.search(r"^c=IN IP4 (\S+)", reply.get("body", ""), re.M).group(1)
    ours = [audio] + re.findall(r"[@:](\d+\.\d+\.\d+\.\d+)", " ".join([reply["contact"]] + reply["record_route"]))
    return set(ours) - {"127.0.0.1"} == {address} and audio == address, ours


def both_ways(first, dialog, name_a, second, name_b):
    """Audio of a call: `name_a` (on `first`) placed it, `name_b` (on `second`) answered it."""
    first(cmd="heard", name=name_a), second(cmd="heard", name=name_b)
    first(cmd="audio", dialog=dialog, seconds=2)
    time.sleep(0.5)
    to_b = second(cmd="heard", name=name_b)["heard"]
    second(cmd="audio", dialog=name_b, seconds=2)
    time.sleep(0.5)
    to_a = first(cmd="heard", name=name_a)["heard"]
    return to_a > 50 and to_b > 50, f"{to_a} and {to_b} packets"


def marked_once(answer, invite):
    """Kamailio's own marks (behind NAT, counted on a media server) are in each side's Record-Route, once."""
    hops = answer["record_route"] + invite["record_route"]
    params = [re.findall(r";([\w-]+)", h) for h in hops]
    check("each Record-Route parameter once, NAT and media load marked", all(len(p) == len(set(p)) for p in params)
          and any("nat" in p for p in params) and any("qpbx-ld" in p for p in params), hops)


def last_invite(do, name):
    return (do(cmd="seen", name=name)["seen"] or [None])[-1]


lab.run(SSH, NET_DOWN)
lab.run(SSH, FILES_GONE)
up = lab.run(SSH, NET_UP)
if up.returncode:
    raise SystemExit("the test network failed:\n" + up.stderr)
agents = []
try:
    S = app(CLEANUP + f'''
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = Core.create_dial_rule(%Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All"}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, tr}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "{CARRIER}", port: 5090}}]}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "out", prefixes: [], destination_class: "local", trunk_ids: [tr.id]}}, a)
{{:ok, line}} = Core.create_trunk(p, %{{name: "{SLUG}-line", auth_mode: "ip", own_address: "{LINE}", addresses: [%{{host: "{LINE_CARRIER}", port: 5090}}]}}, a)
{{:ok, lreg}} = Core.create_trunk(p, %{{name: "{SLUG}-lreg", auth_mode: "registration", username: "line{RUN}", password: Base.encode16(:crypto.strong_rand_bytes(8)), own_address: "{LINE}", addresses: [%{{host: "{LINE_REGISTRAR}", port: 5090}}]}}, a)
for {{prefix, to}} <- [{{"{LINE_MOBILE[1:3]}", line}}, {{"{REG_MOBILE[1:3]}", lreg}}], do: {{:ok, _}} = Core.create_route(s, %{{name: to.name, prefixes: ["+972" <> prefix], destination_class: "local", trunk_ids: [to.id]}}, a)
{{:ok, _}} = Core.create_trunk(p, %{{name: "{SLUG}-reg", auth_mode: "registration", username: "acct{RUN}", password: Base.encode16(:crypto.strong_rand_bytes(8)), addresses: [%{{host: "{REGISTRAR}", port: 5090}}]}}, a)
pw = for n <- ~w(101 102), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, pw}}
end
e = Enum.find(Core.list_extensions(s), &(&1.number == "101"))
{{:ok, d}} = Core.create_did(p, %{{number: "{DID}", trunk_id: tr.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.set_did_destination(s, d, %{{destination_type: "extension", destination_id: e.id}}, a)
for {{number, from}} <- [{{"{LINE_DID}", line}}, {{"{REG_DID}", lreg}}] do
  {{:ok, d}} = Core.create_did(p, %{{number: number, trunk_id: from.id, tenant_id: t.id}}, a)
  {{:ok, _}} = Core.set_did_destination(s, d, %{{destination_type: "extension", destination_id: e.id}}, a)
end
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw, lreg: lreg.id}}))
''')
    lab.run(SSH, "sudo ip netns exec nato sh -c 'tcpdump -i eth0 -U -s0 -w /tmp/qpbx-nat.pcap udp and not portrange 16384-32768 >/dev/null 2>&1 &'")
    lab.run(SSH, "sudo ip netns exec natl sh -c 'tcpdump -i eth0 -U -s0 -w /tmp/qpbx-nat-line.pcap udp and not portrange 16384-32768 >/dev/null 2>&1 &'")
    time.sleep(8)  # Kamailio takes the domain, logins and trunks
    out, p1 = lab.sipua(SSH, PUBLIC, "sudo ip netns exec nato")
    ins, p2 = lab.sipua(SSH, VM, "sudo ip netns exec nati")
    line, p3 = lab.sipua(SSH, LINE, "sudo ip netns exec natl")
    agents = [p1, p2, p3]
    for do, name, ip in [(out, "p101", OUTSIDE), (ins, "p102", INSIDE)]:
        r = do(cmd="phone", name=name, ip=ip, user=name[1:], domain=S["domain"], password=S["pw"][name[1:]], mode="answer")
        check(f"{name[1:]} registers", r["status"] == "200", r["status"])
    out(cmd="carrier", name="C", ip=CARRIER, port=5090, mode="answer")

    r = out(cmd="call", **{"from": "p101"}, to="102", hold=True, wait=15)
    inv = last_invite(ins, "p102")
    check("101 (outside) calls 102 (inside)", r["status"] == "200" and inv, r["status"])
    check("101 is told the public address only", *only(r, PUBLIC))
    check("102 is told the private address only", *only(inv, VM))
    marked_once(r, inv)
    check("audio both ways", *both_ways(out, r["dialog"], "p101", ins, "p102"))
    check("101 hangs up", out(cmd="bye", dialog=r["dialog"])["status"] == "200")

    r = ins(cmd="call", **{"from": "p102"}, to="101", hold=True, wait=15)
    inv = last_invite(out, "p101")
    check("102 (inside) calls 101 (outside)", r["status"] == "200" and inv, r["status"])
    check("102 is told the private address only", *only(r, VM))
    check("101 is told the public address only", *only(inv, PUBLIC))
    marked_once(r, inv)
    check("audio both ways", *both_ways(ins, r["dialog"], "p102", out, "p101"))
    again = ins(cmd="reinvite", dialog=r["dialog"])
    check("102 changes the call: still the private address only", again["status"] == "200" and only(again, VM)[0] and "127.0.0.1" not in again["contact"], again)
    check("102 hangs up", ins(cmd="bye", dialog=r["dialog"])["status"] == "200")

    r = ins(cmd="call", **{"from": "p102"}, to=MOBILE, hold=True, wait=15)
    inv = last_invite(out, "C")
    check("102 calls outside through the carrier", r["status"] == "200" and inv, r["status"])
    check("the carrier is told the public address only", *only(inv, PUBLIC))
    check("the caller's address (From) is the public one", f"@{PUBLIC}" in inv["from"], inv["from"])
    check("audio both ways", *both_ways(ins, r["dialog"], "p102", out, "C"))
    out(cmd="bye", dialog="C")  # the carrier's side hangs up
    time.sleep(2)
    left = app('IO.puts("JSON" <> Jason.encode!(elem(QPBX.Telephony.ESL.Connection.api("127.0.0.1", "show calls count"), 1)))')
    check("the carrier hangs up: the call has ended", left.strip().startswith("0 total"), left.strip())

    r = out(cmd="call", **{"from": "C"}, to=DID, hold=True, wait=15)
    inv = last_invite(out, "p101")
    check("the carrier calls the company's number, 101 answers", r["status"] == "200" and inv, r["status"])
    check("the carrier is told the public address only", *only(r, PUBLIC))
    check("audio both ways", *both_ways(out, r["dialog"], "C", out, "p101"))
    check("the carrier hangs up", out(cmd="bye", dialog=r["dialog"])["status"] == "200")

    for name, ip, mobile, did, ruri in [("L", LINE_CARRIER, LINE_MOBILE, LINE_DID, None), ("R", LINE_REGISTRAR, REG_MOBILE, REG_DID, S["lreg"])]:
        who = "the line's carrier" + (", registered with," if ruri else "")
        line(cmd="carrier", name=name, ip=ip, port=5090, mode="answer")
        r = ins(cmd="call", **{"from": "p102"}, to=mobile, hold=True, wait=15)
        inv = last_invite(line, name)
        check(f"102 calls out through {who}", r["status"] == "200" and inv, r["status"])
        check("it is told its own address for us only", *only(inv, LINE))
        check("audio both ways", *both_ways(ins, r["dialog"], "p102", line, name))
        app('{:ok, j} = QPBX.Telephony.ESL.Connection.api("127.0.0.1", "show channels as json"); '
            'for c <- Jason.decode!(j)["rows"], c["direction"] == "outbound", do: QPBX.Telephony.ESL.Connection.api("127.0.0.1", "uuid_media_reneg " <> c["uuid"]); '
            'IO.puts("JSON{}")')
        time.sleep(1)
        check("audio both ways after we changed the call", *both_ways(ins, r["dialog"], "p102", line, name))
        check("102 hangs up", ins(cmd="bye", dialog=r["dialog"])["status"] == "200")
        r = line(cmd="call", **{"from": name}, to=did, hold=True, wait=15, ruri=ruri)
        inv = last_invite(out, "p101")
        check(f"{who} calls the company's number, 101 answers", r["status"] == "200" and inv, r["status"])
        check("it is told its own address for us only", *only(r, LINE))
        check("101 is told the public address only", *only(inv, PUBLIC))
        check("audio both ways", *both_ways(line, r["dialog"], name, out, "p101"))
        again = line(cmd="reinvite", dialog=r["dialog"])
        check("it changes the call: still its own address for us", again["status"] == "200" and only(again, LINE)[0] and "127.0.0.1" not in again["contact"], again)
        out(cmd="bye", dialog="p101")
        time.sleep(1)
        check("101 hangs up: the line's side has ended", line(cmd="bye", dialog=r["dialog"])["status"] in ("481", "404"))

    for do, name, where, address in [(out, "p101", "outside", PUBLIC), (ins, "p102", "inside", VM)]:
        r = do(cmd="subscribe", **{"from": name}, target="101", event="dialog")
        time.sleep(1)
        n = do(cmd="notifies", name=name)
        check(f"a busy lamp {where}: refreshed at the address it reaches", r["status"] == "200" and f"sip:{address}:" in (n["contact"] or ""), n)

    lab.run(SSH, "mkdir -p /tmp/qpbx-nat")
    for f in ("sips_call.py", "srtp.py"):
        with open(os.path.join(TOOLS, f)) as src:
            lab.run(SSH, f"cat > /tmp/qpbx-nat/{f}", stdin=src.read())
    for ns, server, user in [("nato", PUBLIC, "101"), ("nati", VM, "102")]:
        o = lab.run(SSH, f"sudo ip netns exec {ns} python3 /tmp/qpbx-nat/sips_call.py {server} {user} {S['domain']} {S['pw'][user]}").stdout
        check(f"{user} over TLS: a call answered once and hung up", "received 1 time" in o and re.search(r"BYE -> .*200", o), " / ".join(o.split("\n")))

    # Kamailio registers trunks on a timer: up to 75 s after the trunk was made.
    lab.run(SSH, f"for i in $(seq 25); do sudo tcpdump -r /tmp/qpbx-nat.pcap -n -A 2>/dev/null | grep -q 'REGISTER sip:{REGISTRAR}' && break; sleep 2; done")
    lab.run(SSH, "sudo pkill -INT -f '[q]pbx-nat.*pcap'; sleep 1")
    seen = lab.run(SSH, "sudo tcpdump -r /tmp/qpbx-nat.pcap -n -A 2>/dev/null").stdout
    reg = re.search(rf"REGISTER sip:{re.escape(REGISTRAR)}.*?Contact: <([^>]+)>", seen, re.S)
    check("the trunk registers with the public address", re.search(r"@203\.0\.113\.1:5060", reg.group(1)) if reg else False, reg and reg.group(1))
    # A Call-ID is only a name: nobody sends anything to it.
    leaks = sorted({ln.strip() for ln in seen.split("\n") if VM in ln and not ln.startswith("Call-ID:")})
    check("nothing sent outside names the private address", seen and not leaks, leaks[:5])
    seen = lab.run(SSH, "sudo tcpdump -r /tmp/qpbx-nat-line.pcap -n -A 2>/dev/null").stdout
    reg = re.search(rf"REGISTER sip:{re.escape(LINE_REGISTRAR)}.*?Contact: <([^>]+)>", seen, re.S)
    check("the line's trunk registers with its own address for us", f"@{LINE}:5060" in reg.group(1) if reg else False, reg and reg.group(1))
    # The caller is at the public address (From); Kamailio's own REGISTER and OPTIONS have it in Via: answers go to where they came from.
    packets = re.split(r"\n(?=\d\d:\d\d:\d\d\.\d+ IP )", seen)
    ours = {(m[1], m[2]) for p in packets if (m := re.search(r"([A-Z]+) sip:.*?\nVia: SIP/2.0/UDP ([\d.]+)", p, re.S)) and f"IP {LINE}." in p}
    check("the Via of its calls names that address", {i for how, i in ours if how not in ("REGISTER", "OPTIONS")} == {LINE}, sorted(ours))
    sent = [ln.strip() for p in packets if not re.search(r"(REGISTER|OPTIONS)", p) for ln in p.split("\n") if not re.match(r"(Call-ID|From|To):", ln)]
    leaks = sorted({ln for ln in sent if VM in ln or PUBLIC in ln})
    check("nothing sent on the line names another address of ours", sent and not leaks, leaks[:8])
finally:
    for a in agents:
        a.stdin.close()
    lab.run(SSH, NET_DOWN)
    lab.run(SSH, FILES_GONE)
    app(CLEANUP + '\nIO.puts("JSON{}")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if passed == len(results) else 1)

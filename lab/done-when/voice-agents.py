#!/usr/bin/env python3
"""#68 lab check: AI voice agents with real calls, the agent simulated (`lab/tools/voice_agent.py`) on
the lab server's 127.0.0.90 under names added to its hosts file for the run.

A throwaway tenant: a number and a menu key go to an agent, whose fallback is extension 103. The
agent's login challenge answered, encrypted audio both ways, the caller and the number called in its
INVITE, its inside Contact not followed; a transfer to 102, one to an outside number and an attended
one refused; the agent refusing, redirecting, silent, down; its password in no log; a certificate for another name or from an unknown
authority, also when only Kamailio meets it; an inside address. Then a carrier over TLS.

usage: voice-agents.py <vm-ip>      (the lab CA must exist: lab/tools/lab-ca.sh)
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

SSH = lab.ssh_to(sys.argv[1])
SLUG = f"vag-{RUN}"
DID = "+9723997" + f"{int(time.time()) % 10000:04d}"
IP, PORT, DIR = "127.0.0.90", 5561, "/tmp/qpbx-voice-agent"
OUTSIDE = "+972501230068"
SECRET = f"s3cret-{RUN}"


def app(code):
    return lab.app(SSH, code)


def certificates(folder):
    """good: for agent.lab.test; other: for another name; stranger: an unknown authority's."""
    ca = f"{lab.LAB}/lab-ca"

    def sh(cmd):
        subprocess.run(cmd, shell=True, check=True, cwd=folder, stderr=subprocess.DEVNULL)

    key = "-newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes"
    sh(f"openssl req -x509 {key} -days 2 -subj /CN=stranger -keyout xca.key -out xca.pem")
    for name, host, cert, sign in [("good", "agent.lab.test", f"{ca}/ca.pem", f"{ca}/ca.key"),
                                   ("other", "other.lab.test", f"{ca}/ca.pem", f"{ca}/ca.key"),
                                   ("stranger", "agent.lab.test", "xca.pem", "xca.key")]:
        sh(f"openssl req {key} -subj /CN={host} -keyout {name}.key -out {name}.csr")
        sh(f"printf 'subjectAltName=DNS:{host}' > ext; openssl x509 -req -in {name}.csr -CA '{cert}' -CAkey '{sign}' "
           f"-set_serial {time.time_ns()} -days 2 -extfile ext -out {name}.pem")


def start_agent():
    with tempfile.TemporaryDirectory() as tmp:
        certificates(tmp)
        tools = [os.path.join(lab.TOOLS, t) for t in ("srtp.py", "voice_agent.py")]
        files = [f"{tmp}/{n}.{e}" for n in ("good", "other", "stranger") for e in ("pem", "key")]
        tar = subprocess.run(["tar", "-c", "--transform=s,.*/,,", "-P"] + tools + files, capture_output=True, check=True).stdout
        subprocess.run(SSH + [f"rm -rf {DIR}; mkdir -m 700 {DIR} && tar -x -C {DIR}"], input=tar, check=True)
    p = subprocess.Popen(SSH + [f"cd {DIR} && exec python3 -u voice_agent.py {IP} {PORT}"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def ask(**cmd):
        p.stdin.write(json.dumps(cmd) + "\n")
        p.stdin.flush()
        return json.loads(p.stdout.readline())

    return ask, p


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "vag-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
p = %Core.Scope{kind: :platform}
for old <- Core.list_trunks(p), String.starts_with?(old.name, "vag-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, {:system, "lab"})
  Core.delete_trunk(p, old, {:system, "lab"})
end
'''


def setup():
    return app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ~w(101 102 103), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, agent}} = QPBX.Telephony.create_voice_agent(s, %{{name: "Nora", sip_user: "acme", host: "agent.lab.test", port: {PORT},
  username: "nora", password: "{SECRET}", answer_seconds: 12, fallback_type: "extension", fallback_id: exts["103"].id}}, a)
{{:ok, menu}} = Core.create_ivr(s, %{{name: "Main", options: [%{{key: "1", type: "voice_agent", id: agent.id}}]}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "agent.lab.test", port: {PORT}, transport: "tls"}}]}}, a)
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "voice_agent", destination_id: agent.id}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, tenant: t.id, admin: u.id, agent: agent.id, menu: menu.id, did: did.id, trunk: trunk.id}}))
''')


def change(code):
    """Elixir with `s` (the company's scope), `v` (the agent), `d` (the number) and `a` (who); its last value."""
    return app(f'''
alias QPBX.Core
s = Core.scope_for(Core.get_user("{S["admin"]}"))
v = Core.get_voice_agent!(s, "{S["agent"]}")
d = Core.get_did!(s, "{S["did"]}")
p = %Core.Scope{{kind: :platform}}
a = {{:system, "lab"}}
out = ({code})
IO.puts("JSON" <> Jason.encode!(inspect(out)))
''')


def last_path(n):
    """The `n`th call's path as text, once stored."""
    for _ in range(20):
        rows = app(f'''
import Ecto.Query
rows = QPBX.Repo.all(from p in QPBX.Telephony.CallPath, where: p.tenant_id == ^"{S["tenant"]}", select: p.steps)
rows = rows |> Enum.sort_by(&hd(&1)["at"]) |> Enum.map(fn steps -> for st <- steps, do:
  st |> QPBX.Web.CallPathParts.text() |> String.replace(~r/[\\x{{2066}}-\\x{{2069}}]/u, "") end)
IO.puts("JSON" <> Jason.encode!(rows))
''')
        if len(rows) >= n:
            return rows[n - 1]
        time.sleep(1)
    return []


def call(wait=20, to=DID):
    t = time.time()
    r = do(cmd="call", **{"from": "p101"}, to=to, wait=wait, hold=True)
    return r, time.time() - t


calls = 0


def falls_back(name, limit, **mode):
    """The agent in `mode`: the call reaches 103 within `limit` seconds."""
    global calls
    ask(cmd="mode", **({"mode": "answer", "certs": ["good"]} | mode))
    do(cmd="seen", name="p103")
    r, took = call()
    time.sleep(1)
    do(cmd="bye", dialog=r.get("dialog"))
    calls += 1
    path = last_path(calls)
    check(f"{name}: 103 answers after {took:.1f} s", r["status"] == "200" and took < limit and path[-1:] == ["Rang 103: answered"], path)


lab.run(SSH, "dpkg -s python3-cryptography >/dev/null 2>&1 || sudo apt-get install -y -qq python3-cryptography; "
             f"printf '{IP} agent.lab.test\\n10.1.2.3 inside.lab.test\\n' | sudo tee -a /etc/hosts >/dev/null")
do, ua = lab.sipua(SSH)
ask, agent = start_agent()
try:
    S = setup()
    for i, n in enumerate(["101", "102", "103"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"], password=S["exts"][n]["pw"], mode="answer")
        check(f"{n} registers", r["status"] == "200", r["status"])

    # 1. A number to the agent, which asks for a login.
    ask(cmd="mode", mode="answer", certs=["good"], login=["nora", SECRET])
    r, took = call()
    check(f"a number reaches the agent, its login challenge answered ({took:.1f} s)", r["status"] == "200", r["status"])
    do(cmd="heard", name="p101")
    do(cmd="audio", dialog=r["dialog"], seconds=4)
    time.sleep(3)
    c, heard = ask(cmd="call"), do(cmd="heard", name="p101")["heard"]
    check("the agent hears the caller, encrypted", c["whole"] > 100 and not c["broken"] and c["tone"] > 0.7, c)
    check("the caller hears the agent", heard > 100, heard)
    check("the ACK reaches the agent's checked address, not its inside Contact", c["acked"], c)
    invite = "".join(ask(cmd="seen")["seen"])
    check("audio offered encrypted only", "RTP/SAVP" in invite and "RTP/AVP" not in invite)
    check("the agent gets the number called, the caller and the call's id",
          f"X-Called-Number: {DID}" in invite and re.search(rf"(?m)^From:.*sip:{re.escape(DID)}@{sys.argv[1]}>", invite) and "X-Call-ID: " in invite,
          [x for x in invite.splitlines() if x.startswith(("From", "X-"))])
    check("nothing of Q-PBX's own headers leaves", "X-QPBX" not in invite)

    # 2. It sends the caller on to 102; then what it may not do.
    status = ask(cmd="refer", to="sip:102@pbx.example?Replaces=x%3Bto-tag%3D1%3Bfrom-tag%3D2")["status"]
    check("an attended transfer is refused", status == "403", status)
    status = ask(cmd="refer", to="sip:102@pbx.example")["status"]
    time.sleep(3)
    calls += 1
    check("a transfer to 102: it rings and answers", status == "202" and len(do(cmd="seen", name="p102")["seen"]) == 1, status)
    check("the agent's side has ended", ask(cmd="call")["ended"])
    do(cmd="bye", dialog=r["dialog"])
    path = last_path(calls)
    check("the path: the number, the agent, the transfer, 102",
          path == [f"Came in on {DID}", "AI voice agent Nora", "Rang Nora: answered", "Transferred to 102", "Rang 102: answered"], path)

    r, _ = call()
    time.sleep(1)
    ask(cmd="refer", to=f"sip:{OUTSIDE}@pbx.example")
    time.sleep(3)
    do(cmd="bye", dialog=r["dialog"])
    calls += 1
    path = last_path(calls)
    check("a transfer to an outside number is refused: the fallback, 103, instead", path[-1:] == ["Rang 103: answered"], path)

    # 3. A menu key.
    change(f'{{:ok, _}} = Core.set_did_destination(s, d, %{{destination_type: "ivr", destination_id: "{S["menu"]}"}}, a)')
    r, _ = call()
    time.sleep(2)
    do(cmd="dtmf", dialog=r["dialog"], digits="1")
    time.sleep(3)
    do(cmd="audio", dialog=r["dialog"], seconds=3)
    time.sleep(2)
    c = ask(cmd="call")
    check("a menu key reaches the agent", c["acked"] and not c["ended"] and c["whole"] > 50, c)
    do(cmd="bye", dialog=r["dialog"])
    time.sleep(1)
    check("the caller hanging up ends the agent's side", ask(cmd="call")["ended"])
    calls += 1
    change(f'{{:ok, _}} = Core.set_did_destination(s, d, %{{destination_type: "voice_agent", destination_id: "{S["agent"]}"}}, a)')

    # 4. Without the agent.
    falls_back("the agent refuses", 5, mode="refuse")
    falls_back("a redirect to an outside number is not followed", 5, mode="redirect")
    falls_back("the agent says nothing", 10, mode="silent")
    falls_back("a wrong login", 5, login=["nora", "other"])
    ask(cmd="seen")
    falls_back("a certificate for another name", 5, certs=["other"])
    falls_back("a certificate from an unknown authority", 5, certs=["stranger"])
    check("neither server got the call", ask(cmd="seen")["seen"] == [])
    # Only Kamailio meets the wrong certificate: its connection from before closed first.
    lab.run(SSH, "sudo systemctl restart kamailio")
    time.sleep(3)
    for n in ("101", "102", "103"):
        do(cmd="register", name=f"p{n}")
    ask(cmd="seen")
    falls_back("the right certificate for the app's check, another for Kamailio", 12, certs=["good", "other"])
    seen = ask(cmd="seen")
    check("that server's answer was ignored, its call not connected", seen["connections"] >= 2 and not ask(cmd="call")["acked"], seen["connections"])

    # 5. Addresses.
    out = change('QPBX.Telephony.update_voice_agent(s, v, %{host: "inside.lab.test"}, a) |> elem(1) |> Map.get(:errors)')
    check("an inside address is refused when saved", "points to an internal address" in out, out)
    change('{:ok, _} = Core.update_voice_agent(s, v, %{host: "inside.lab.test"}, a)')
    falls_back("an inside address at the call (its name changed after saving)", 5)
    change('{:ok, _} = Core.update_voice_agent(s, v, %{host: "agent.lab.test"}, a)')
    agent.stdin.close()
    agent.wait(10)
    ask = lambda **_: {"seen": []}  # noqa: E731
    falls_back("the agent down", 5)

    # (The journal also has this script's own commands, under sudo.)
    logs = lab.run(SSH, f"sudo grep -alrs {SECRET} /var/log/freeswitch /var/lib/qpbx/cdr-spool; "
                        f"sudo journalctl -o cat -u qpbx -u kamailio -u freeswitch --since -10min | grep -c {SECRET}").stdout.split()
    check("the agent's password is in no log", logs == ["0"], logs)

    # 6. A carrier over TLS: its certificate's authority is known now.
    ask, agent = start_agent()
    lab.run(SSH, "sudo systemctl restart kamailio")
    time.sleep(3)
    do(cmd="register", name="p101")
    change(f'{{:ok, _}} = Core.create_route(s, %{{name: "out", prefixes: [], destination_class: "local", trunk_ids: ["{S["trunk"]}"]}}, a)')
    ask(cmd="mode", mode="refuse", certs=["good"])
    do(cmd="call", **{"from": "p101"}, to=OUTSIDE, wait=8, hold=False)
    check("a carrier set to TLS gets the call", len(ask(cmd="seen")["seen"]) >= 1)
finally:
    for p in (ua, agent):
        p.stdin.close()
        p.terminate()
    lab.run(SSH, f"sudo sed -i '/ agent.lab.test$/d; / inside.lab.test$/d' /etc/hosts; rm -rf {DIR}")
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

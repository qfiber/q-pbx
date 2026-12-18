#!/usr/bin/env python3
"""#66 lab check: the MCP server's write tools with a real MCP client (the official Python SDK),
through nginx.

A throwaway company with a number going to 102. An agent with a key that may write moves the
number to 103: 101 calls the number and 103 answers. It asks for a dial rule blocking a mobile
number: the reply is "waiting for approval" and 101's call to it is not stopped by the rule; an
admin approves it (the portal page's function), check_change says applied, the same call is now
stopped by the rule (diagnose_call names it). With a key that may control calls, the agent rings
101 and connects it to 102, sees the call live and hangs it up. A read-only key sees no write
tools. Audit entries name the key and the tool.

usage: <venv>/bin/python mcp-writes.py <vm-ip>   (the venv: `python3 -m venv v && v/bin/pip install mcp`)
"""
import os
import sys

# This folder holds lab scripts named like standard modules (queue.py): keep it off the path.
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path = [p for p in sys.path if os.path.abspath(p or ".") != HERE]

import asyncio  # noqa: E402
import json  # noqa: E402
import time  # noqa: E402

import httpx2  # noqa: E402
from mcp import ClientSession  # noqa: E402
from mcp.client.streamable_http import streamable_http_client  # noqa: E402

sys.path.insert(0, os.path.join(HERE, "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"mcpw-{RUN}"
DID = "+9723997" + f"{int(time.time()) % 10000:04d}"
MOBILE = "0541234567"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "mcpw-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
for old <- Core.list_trunks(p), String.starts_with?(old.name, "mcpw-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, {:system, "lab"})
  Core.delete_trunk(p, old, {:system, "lab"})
end
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "Dana Admin"}}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for n <- ~w(101 102 103), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, %{{id: e.id, pw: pw}}}}
end
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "192.0.2.97"}}]}}, a)
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "extension", destination_id: exts["102"].id}}, a)
key = fn name, scopes -> {{:ok, _, tok}} = Core.create_api_key(s, %{{name: name, scopes: scopes}}, a); tok end
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, admin: u.id, tenant: t.id,
  read: key.("reader", ["read"]), write: key.("agent", ["read", "write"]), calls: key.("operator", ["read", "write", "calls"])}}))
''')

lab.point_lab_names_at(VM)
URL = f"https://{SLUG}.pbx.lab.test/mcp"


async def session(token, work):
    async with httpx2.AsyncClient(verify=lab.insecure_tls(), headers={"Authorization": f"Bearer {token}"},
                                  timeout=30) as http:
        async with streamable_http_client(URL, http_client=http) as (read, write, *_):
            async with ClientSession(read, write) as s:
                await s.initialize()
                return await work(s)


def agent(token, work):
    return asyncio.run(session(token, work))


def body(result):
    text = result.content[0].text
    return text if result.is_error else json.loads(text)


def tool(token, name, args):
    async def work(s):
        return body(await s.call_tool(name, args))
    return agent(token, work)


def tools(token):
    async def work(s):
        return [t.name for t in (await s.list_tools()).tools]
    return agent(token, work)


def last_call(to, after):
    """The newest call record to `to` started after `after` (ISO time), with its diagnosis."""
    for _ in range(15):
        rows = [c for c in tool(S["write"], "find_calls", {"number": to})["data"] if c["started_at"] > after]
        if rows:
            return rows[0], tool(S["write"], "diagnose_call", {"id": rows[0]["call_uuid"]})["data"]
        time.sleep(2)
    return None, {}


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - 1))


do, ua = lab.sipua(SSH)
try:
    for i, n in enumerate(["101", "102", "103"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{97 - i}", user=n, domain=S["domain"],
               password=S["exts"][n]["pw"], mode="answer")
        check(f"{n} registers", r["status"] == "200", r["status"])

    names = tools(S["read"])
    check("a read-only key sees no write tools", not {"set_number_destination", "create_dial_rule", "check_change"} & set(names), names)
    names = tools(S["write"])
    check("a key that may write sees them (call control needs its own scope)",
          {"set_number_destination", "create_dial_rule", "check_change"} <= set(names) and "place_call" not in names, names)

    # 1. An everyday change at once: the number to 103, and a real call follows it.
    number = next(d for d in tool(S["write"], "numbers", {})["data"] if d["number"] == DID)
    r = tool(S["write"], "set_number_destination", {"id": number["id"], "destination_type": "extension",
                                                    "destination_id": S["exts"]["103"]["id"], "reason": "102 is on leave"})
    check("set_number_destination applies at once", isinstance(r, dict) and r["data"]["destination_id"] == S["exts"]["103"]["id"], r)
    t0 = now()
    time.sleep(1)  # the cache takes the change
    r = do(cmd="call", **{"from": "p101"}, to=DID, wait=10, hold=True)
    time.sleep(2)
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])
    call, diag = last_call(DID, t0)
    path = json.dumps(diag.get("path", [])) if diag else ""
    check("101 calls the number: 103 answers, not 102", r["status"] == "200" and "103" in path and "102" not in path,
          (r["status"], path[:300]))

    # 2. A protected change waits; approved, it is in effect.
    w = tool(S["write"], "create_dial_rule", {"pattern": MOBILE, "action": "block", "name": f"No {MOBILE}",
                                              "reason": "this number keeps being called by mistake"})
    check("create_dial_rule waits for approval", isinstance(w, dict) and w.get("status") == "waiting_for_approval", w)
    t1 = now()
    do(cmd="call", **{"from": "p101"}, to=MOBILE, wait=8)
    _, before = last_call(MOBILE, t1)
    hints = json.dumps(before.get("hints", []))
    check("before approval, the call is not stopped by the rule", f"No {MOBILE}" not in hints, hints[:300])

    r = app(f'''
alias QPBX.Core
u = Core.get_user("{S["admin"]}")
s = Core.scope_for(u)
{{:ok, c}} = Core.approve_agent_change(s, "{w["change_id"]}", u, &QPBX.Web.Mcp.Writes.apply_change(&1, %{{remote_ip: {{127, 0, 0, 1}}, host: "{SLUG}.pbx.lab.test", scheme: :https, port: 443}}, u.name))
IO.puts("JSON" <> Jason.encode!(%{{state: c.state}}))
''')
    check("an admin approves it: applied", r["state"] == "applied", r)
    c = tool(S["write"], "check_change", {"id": w["change_id"]})
    check("check_change tells the agent it was applied, and by whom",
          c.get("status") == "applied" and c.get("decided_by") == "Dana Admin", c)
    t2 = now()
    time.sleep(1)
    do(cmd="call", **{"from": "p101"}, to=MOBILE, wait=8)
    _, after = last_call(MOBILE, t2)
    hints = json.dumps(after.get("hints", []))
    check("after approval, the same call is stopped by the rule (the diagnosis names it)", f"No {MOBILE}" in hints, hints[:300])

    # 3. Call control: ring 101, connect it to 102, see it live, hang it up.
    r = tool(S["calls"], "place_call", {"extension_id": S["exts"]["101"]["id"], "to": "102"})
    check("place_call rings 101 and connects it to 102", isinstance(r, dict) and r["data"].get("call_id"), r)
    live = []
    for _ in range(10):
        live = tool(S["calls"], "live_calls", {})["data"]
        if any(x.get("answered") for x in live):
            break
        time.sleep(1)
    check("live_calls shows the call talking", bool(live), live)
    if live:
        h = tool(S["calls"], "hang_up_call", {"id": live[0]["call_id"]})
        time.sleep(2)
        left = tool(S["calls"], "live_calls", {})["data"]
        check("hang_up_call ends it", not isinstance(h, str) and left == [], (h, left))

    labels = app(f'''
labels = for e <- QPBX.Core.list_audit_logs(tenant_id: "{S["tenant"]}", limit: 50), do: e.actor_label
IO.puts("JSON" <> Jason.encode!(labels))
''')
    check("the audit log names the key and the tool, and the approving admin",
          any("agent (MCP: set_number_destination)" in (x or "") for x in labels)
          and any("MCP: create_dial_rule, approved by Dana Admin" in (x or "") for x in labels), labels[:8])
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

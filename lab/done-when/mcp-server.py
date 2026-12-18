#!/usr/bin/env python3
"""#65 lab check: the MCP server with a real MCP client (the official Python SDK), through nginx.

A throwaway company: 101 registers and calls 103, whose phone answers busy (a real failing call);
102's phone tries a wrong password. An agent's session on the company's address: initialize and
the tools; find_calls finds the call by number, diagnose_call says the phone refused it as busy;
find_extensions and extension_status say 102 is not registered and that its password was wrong.
Another company's key finds none of it; a platform key is refused.

usage: <venv>/bin/python mcp-server.py <vm-ip>   (the venv: `python3 -m venv v && v/bin/pip install mcp`)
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
SLUG = f"mcp-{RUN}"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "mcp-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
for k <- QPBX.Repo.all(QPBX.Core.ApiKey), String.starts_with?(k.name, "mcp-"), do: QPBX.Repo.delete!(k)
'''

S = app(CLEANUP + f'''
alias QPBX.Core
a = {{:system, "lab"}}
plan = hd(Core.list_plans())
company = fn slug ->
  {{:ok, t}} = Core.create_tenant(%{{name: slug, slug: slug, timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
  {{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
  {{:ok, u}} = Core.create_user(t, %{{email: slug <> "@x.test", name: "A"}}, "tenant_admin", a)
  {{t, Core.scope_for(u)}}
end
{{t, s}} = company.("{SLUG}")
{{_, s2}} = company.("{SLUG}-b")
exts = for n <- ~w(101 102 103), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, pw}}
end
key = fn scope, name -> {{:ok, _, tok}} = Core.create_api_key(scope, %{{name: name, scopes: ["read"]}}, a); tok end
plat = Core.scope_for(hd(Core.list_platform_admins()))
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, exts: exts, key: key.(s, "{SLUG}"), other: key.(s2, "{SLUG}-b"),
  platform: key.(plat, "{SLUG}-p")}}))
''')

lab.point_lab_names_at(VM)
URL = f"https://{SLUG}.pbx.lab.test/mcp"


async def session(token, work):
    async with httpx2.AsyncClient(verify=lab.insecure_tls(), headers={"Authorization": f"Bearer {token}"},
                                  timeout=30) as http:
        async with streamable_http_client(URL, http_client=http) as (read, write, *_):
            async with ClientSession(read, write) as s:
                info = await s.initialize()
                return await work(s, info)


def body(result):
    text = result.content[0].text
    return text if result.is_error else json.loads(text)


async def agent(s, info):
    out = {"server": info.server_info.name, "tools": [t.name for t in (await s.list_tools()).tools]}
    calls = body(await s.call_tool("find_calls", {"number": "103"}))["data"]
    out["calls"] = calls
    if calls:
        out["diagnosis"] = body(await s.call_tool("diagnose_call", {"id": calls[0]["call_uuid"]}))["data"]
    exts = body(await s.call_tool("find_extensions", {}))["data"]
    e102 = next(e for e in exts if e["number"] == "102")
    out["status"] = body(await s.call_tool("extension_status", {"id": e102["id"]}))
    return out


async def outsider(s, info):
    calls = body(await s.call_tool("find_calls", {}))["data"]
    return calls


do, ua = lab.sipua(SSH)
try:
    r = do(cmd="phone", name="p101", ip="127.0.0.97", user="101", domain=S["domain"], password=S["exts"]["101"], mode="answer")
    check("101 registers", r["status"] == "200", r["status"])
    r = do(cmd="phone", name="p103", ip="127.0.0.96", user="103", domain=S["domain"], password=S["exts"]["103"], mode="busy")
    check("103 registers (answers busy)", r["status"] == "200", r["status"])
    r = do(cmd="phone", name="p102", ip="127.0.0.95", user="102", domain=S["domain"], password="wrong-" + RUN, mode="answer")
    check("102 tries a wrong password: refused", r["status"] != "200", r["status"])
    r = do(cmd="call", **{"from": "p101"}, to="103", wait=10)
    check("101 calls 103: refused busy", r["status"] == "486", r["status"])

    got = {}
    for _ in range(15):  # the call's record lands within seconds
        got = asyncio.run(session(S["key"], agent))
        if got["calls"]:
            break
        time.sleep(2)

    check("an agent connects through nginx: initialize and the read-only tools",
          got["server"] == "Q-PBX" and {"find_calls", "diagnose_call", "extension_status"} <= set(got["tools"]), got["tools"])
    check("find_calls finds the call by number", len(got["calls"]) == 1, got["calls"])
    hints = [h["explanation"] for h in got.get("diagnosis", {}).get("hints", [])]
    check("diagnose_call says the phone refused it as busy", any("busy" in h.lower() for h in hints), hints)
    status = json.dumps(got["status"]).lower()
    check("extension_status: 102 not registered, and the wrong password", "password" in status, status[:300])

    check("another company's key sees none of it", asyncio.run(session(S["other"], outsider)) == [])
    try:
        asyncio.run(session(S["platform"], outsider))
        refused, why = False, "it connected"
    except Exception as e:  # the SDK raises (in a task group) on the server's 403
        refused, why = True, repr(e)[:120]
    check("a platform key is refused", refused, why)
finally:
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON1")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

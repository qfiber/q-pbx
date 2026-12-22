#!/usr/bin/env python3
"""R-7 lab check: a reseller's API key through nginx. By itself it makes a company, gives it a
number of the pool and is refused elsewhere; with X-Tenant it works inside that company only (/v1
and the MCP server); a company's alert is on the reseller admin's list, not on another reseller's;
suspended, the key stops. Everything made is removed after.

usage: reseller-api.py <vm-ip>
"""
import json
import os
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
BASE = "https://portal.pbx.lab.test"
lab.point_lab_names_at(VM)
SSH = lab.ssh_to(VM)
CTX = lab.insecure_tls()
DID = "+97239" + str(time.time_ns())[-6:]


def req(method, path, key, body=None, tenant=None):
    h = {"accept": "application/json", "authorization": "Bearer " + key}
    if tenant:
        h["x-tenant"] = tenant
    data = None
    if body is not None:
        data, h["content-type"] = json.dumps(body).encode(), "application/json"
    r = urllib.request.Request(BASE + path, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=15) as res:
            raw = res.read()
            return res.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        return e.code, {}


CLEANUP = '''
alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for {r, _} <- Core.list_resellers(), String.starts_with?(r.slug, "ra-") do
  for t <- Core.reseller_tenants(r), do: QPBX.Telephony.delete_tenant(t, a)
  {:ok, _} = QPBX.Notify.delete_reseller(r, a)
end
for old <- Core.list_trunks(p), String.starts_with?(old.name, "ra-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
'''

S = lab.app(SSH, CLEANUP + f'''
plan = hd(Core.list_plans())
{{:ok, tr}} = Core.create_trunk(p, %{{name: "ra-{RUN}", auth_mode: "ip", addresses: [%{{host: "127.0.0.31", port: 5090}}]}}, a)
[one, two] = for n <- ~w(one two) do
  {{:ok, r}} = Core.create_reseller(%{{name: "Reseller " <> n, slug: "ra-" <> n <> "-{RUN}", plan_ids: [plan.id]}}, a)
  {{:ok, adm}} = Core.create_reseller_admin(r, %{{name: "Robin", email: "ra-" <> n <> "-{RUN}@x.test"}}, a)
  {{:ok, _, token}} = Core.create_api_key(Core.scope_for(adm), %{{name: "lab", scopes: ~w(read write admin)}}, a)
  %{{id: r.id, admin: adm.id, key: token}}
end
{{:ok, d}} = Core.create_did(p, %{{number: "{DID}", trunk_id: tr.id, reseller_id: one.id}}, a)
IO.puts("JSON" <> Jason.encode!(%{{one: one, two: two, plan: plan.id, did: d.id}}))''')
one, two = S["one"], S["two"]

try:
    st, me = req("GET", "/v1/me", one["key"])
    check("the key is a reseller's", st == 200 and me["data"]["kind"] == "reseller", st)

    st, made = req("POST", "/v1/tenants", one["key"], {
        "name": "Dental", "slug": "ra-" + RUN, "timezone": "Asia/Jerusalem", "locale": "en",
        "plan_id": S["plan"], "admin": {"name": "Dana", "email": f"ra-t-{RUN}@x.test"}})
    check("it makes a company", st == 201, st)
    tid = made["data"]["id"]

    st, _ = req("PATCH", f"/v1/numbers/{S['did']}", one["key"], {"tenant_id": tid})
    check("and gives it a number of its pool", st == 200, st)

    codes = [req("GET", p, one["key"])[0] for p in ("/v1/extensions", "/v1/resellers", "/v1/trunks")]
    check("by itself it is refused inside companies and on the platform's", codes == [403] * 3, codes)

    st, _ = req("POST", "/v1/extensions", one["key"], {"number": "101", "name": "Dana"}, tid)
    st2, mine = req("GET", "/v1/numbers", one["key"], tenant=tid)
    check("with X-Tenant it adds an extension and sees the company's number",
          st == 201 and [n["number"] for n in mine["data"]] == [DID], f"{st} {st2}")

    call = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
    codes = [req("POST", "/mcp", one["key"], call, t)[0] for t in (tid, None)]
    check("the MCP server takes it with X-Tenant only", codes == [200, 403], codes)

    codes = [req("GET", f"/v1/tenants/{tid}", two["key"])[0],
             req("GET", "/v1/extensions", two["key"], tenant=tid)[0],
             len(req("GET", "/v1/tenants", two["key"])[1]["data"])]
    check("another reseller's key reaches none of it", codes == [404, 404, 0], codes)

    told = lab.app(SSH, f'''
{{:ok, _}} = QPBX.Notify.raise_alert(%{{kind: "fraud_block", key: "lab:{RUN}", tenant_id: "{tid}", title: "Lab", message: "Lab"}})
count = &(&1 |> QPBX.Core.get_reseller_admin() |> QPBX.Notify.unread_count())
IO.puts("JSON" <> Jason.encode!([count.("{one["admin"]}"), count.("{two["admin"]}")]))''')
    check("the company's alert reaches its reseller's admin only", told == [1, 0], told)

    lab.app(SSH, f'''
{{:ok, _}} = QPBX.Core.suspend(QPBX.Core.get_reseller!("{one["id"]}"), {{:system, "lab"}})
IO.puts("JSON1")''')
    codes = [req("GET", "/v1/me", one["key"])[0], req("GET", "/v1/extensions", one["key"], tenant=tid)[0]]
    check("suspended, its key stops", codes == [403, 403], codes)
finally:
    lab.app(SSH, CLEANUP + 'IO.puts("JSON1")')

print(f"\n{sum(results)} passed, {len(results) - sum(results)} failed")
sys.exit(0 if all(results) else 1)

#!/usr/bin/env python3
"""#62 lab check: the address a carrier keeps for each number (E911, E112).

A throwaway tenant with two numbers, an API key and an event webhook for `location.changed` to
the HTTPS receiver on the backup VM. Through the API (HTTPS through nginx): the numbers without
an address. A default location "HQ" made through the API: the webhook names both numbers; a
location "Branch" calling back from the second: the webhook names that one; the API gives each
number its address and where it comes from; the company's CSV the same.

usage: number-addresses.py <vm-ip> <backup-ip>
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

VM, RX = sys.argv[1], sys.argv[2]
SSH = lab.ssh_to(VM)
PORT = 18444
SLUG = f"na-{RUN}"
N1, N2 = "+97248009071", "+97248009072"
CTX = lab.insecure_tls()


def app(code):
    return lab.app(SSH, code)


def api(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(f"https://{VM}{path}", data=data, method=method,
                               headers={"authorization": "Bearer " + S["key"], "content-type": "application/json",
                                        "host": "portal.pbx.lab.test"})
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=30) as res:
            return res.status, json.loads(res.read() or b"null")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"null")


def changed(seen, secs=30):
    """The next location.changed webhook's data."""
    end = time.time() + secs
    while time.time() < end:
        for h in seen():
            body = json.loads(h["body"])
            if body.get("type") == "location.changed":
                return body["data"]
        time.sleep(1)
    return None


CLEANUP = '''
alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "na-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "na-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
'''

seen, stop_receiver = lab.https_receiver(RX, PORT)
try:
    S = app(CLEANUP + f'''
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@acme.test", name: "Admin"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, tr}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "192.0.2.71"}}]}}, a)
for n <- ["{N1}", "{N2}"], do: {{:ok, _}} = Core.create_did(p, %{{number: n, trunk_id: tr.id, tenant_id: t.id}}, a)
{{:ok, _, key}} = Core.create_api_key(s, %{{name: "na", scopes: ["read", "write"]}}, a)
{{:ok, _, _}} = QPBX.Integrations.create_webhook(s, %{{url: "https://{RX}:{PORT}/event", event_types: ["location.changed"]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{key: key, tenant: t.id}}))
''')
    seen()

    st, body = api("GET", "/v1/numbers/locations")
    rows = {r["number"]: r for r in (body or {}).get("data", [])}
    check("the API: both numbers, no address yet", st == 200 and set(rows) == {N1, N2} and all(r["location"] is None for r in rows.values()), [st, body])

    st, hq = api("POST", "/v1/locations", {"name": "HQ", "country": "IL", "city": "Haifa", "street": "Herzl", "house_number": "10", "is_default": True})
    hq_id = (hq or {}).get("data", {}).get("id")
    d = changed(seen)
    check("a default made: location.changed names both numbers, at HQ",
          d and sorted(n["number"] for n in d["numbers"]) == [N1, N2] and all(n["location_id"] == hq_id for n in d["numbers"]), d)

    st, br = api("POST", "/v1/locations", {"name": "Branch", "country": "IL", "city": "Eilat", "callback_number": N2})
    br_id = (br or {}).get("data", {}).get("id")
    d = changed(seen)
    check("a location calling back from the second: the webhook names that one only",
          d and d["numbers"] == [{"number": N2, "location_id": br_id}], d)

    st, body = api("GET", "/v1/numbers/locations")
    rows = {r["number"]: r for r in (body or {}).get("data", [])}
    check("the API: the first at the default, the second at its call-back location",
          rows.get(N1, {}).get("source") == "default" and rows[N1]["location"]["street"] == "Herzl"
          and rows.get(N2, {}).get("source") == "callback" and rows[N2]["location"]["city"] == "Eilat", rows)
    st, one = api("GET", f"/v1/numbers/{rows.get(N2, {}).get('id')}/location")
    check("one number's address", st == 200 and one["data"]["location"]["name"] == "Branch", [st, one])

    csv = app(f'''
s = %QPBX.Core.Scope{{kind: :tenant, tenant_id: "{S["tenant"]}"}}
IO.puts("JSON" <> Jason.encode!(Enum.map_join(QPBX.Web.NumberLocationsController.rows(s), &QPBX.Web.CSV.line/1)))
''')
    check("the company's CSV: the same addresses",
          f"{N1},{SLUG},HQ,default,IL,,,Haifa,,Herzl,10" in csv and f"{N2},{SLUG},Branch,callback,IL,,,Eilat" in csv, csv)
finally:
    stop_receiver()
    app(CLEANUP + '\nIO.puts("JSON{}")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if passed == len(results) else 1)

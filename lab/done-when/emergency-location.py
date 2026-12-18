#!/usr/bin/env python3
"""#61 lab check: the caller's location sent with an emergency call (NG911, NG112).

A throwaway tenant with extension 101 and its phone, a default location "HQ" (an address and
coordinates), and carrier A, a test carrier answering emergency 100 through a trunk set to send
the location with the call. 101 calls 100: the INVITE the carrier gets is multipart, with the
SDP and a PIDF-LO (the caller: the location's call-back number) whose Content-ID the Geolocation header points at, Geolocation-Routing: yes,
and the location's address and point in it (valid against the schemas, when xmllint is here).
The trunk set to send none: the next call's INVITE has no location and is plain SDP.

usage: emergency-location.py <vm-ip>
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"el-{RUN}"
DID = "+97248009061"
SCHEMA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "test", "support", "pidf_lo", "pidf-lo.xsd")


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "el-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "el-") do
  for e <- Core.list_emergency_routes(), e.trunk_id == old.id, do: Core.delete_emergency_route(p, e.id, a)
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
'''

S = app(CLEANUP + f'''
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@acme.test", name: "Admin"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e}} = Core.create_extension(s, %{{number: "101", name: "Dana"}}, a)
{{:ok, _d, pw}} = Core.add_device(s, e, %{{label: "desk", kind: "desk_phone"}}, a)
{{:ok, ta}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", emergency_location: "with_call", addresses: [%{{host: "127.0.0.30", port: 5090}}]}}, a)
{{:ok, _}} = Core.create_did(p, %{{number: "{DID}", trunk_id: ta.id, tenant_id: t.id}}, a)
for r <- Core.list_emergency_routes(), r.number == "100", do: Core.delete_emergency_route(p, r.id, a)
{{:ok, _}} = Core.create_emergency_route(p, %{{number: "100", trunk_id: ta.id}}, a)
{{:ok, _}} = Core.create_location(s, %{{name: "HQ", country: "IL", city: "Haifa", street: "Herzl", house_number: "10", floor: "3", is_default: true, latitude: 32.8191, longitude: 34.9983, callback_number: "{DID}"}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw, trunk: ta.id}}))
''')


def pidf_part(body, cid):
    """The multipart's part with Content-ID `cid`: its headers and content."""
    for part in re.split(r"\r?\n--[^\r\n]+", "\r\n" + body):
        head, _, content = part.strip("\r\n").partition("\r\n\r\n")
        if re.search(rf"^Content-ID:\s*<{re.escape(cid)}>", head, re.M | re.I):
            return head, content.strip()
    return None, None


def schema_valid(doc):
    if not shutil.which("xmllint"):
        return None
    with tempfile.NamedTemporaryFile("w", suffix=".xml", delete=False) as f:
        f.write(doc)
    r = subprocess.run(["xmllint", "--noout", "--nonet", "--schema", SCHEMA, f.name], capture_output=True, text=True)
    os.unlink(f.name)
    return r.returncode == 0 or r.stderr


time.sleep(8)  # Kamailio takes the new domain, login and trunk (one reload per 5 s at most)
do, ua = lab.sipua(SSH)
try:
    r = do(cmd="phone", name="p101", ip="127.0.0.20", user="101-desk", domain=S["domain"], password=S["pw"])
    check("phone 101 registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="A", ip="127.0.0.30", port=5090, mode="answer")

    r = do(cmd="call", **{"from": "p101", "to": "100", "wait": 10})
    inv = (do(cmd="seen", name="A")["seen"] or [{}])[-1]
    check("the emergency call reaches the carrier and is answered", inv.get("ruri", "").startswith("sip:100@") and r.get("status") == "200", r)
    geo = inv.get("geolocation") or ""
    cid = (re.match(r"<cid:([^>]+)>", geo) or [None, None])[1]
    check("a Geolocation header points at a part (cid:), routing allowed",
          cid is not None and inv.get("geolocation_routing") == "yes", [geo, inv.get("geolocation_routing")])
    check("the INVITE is multipart, the SDP still in it",
          (inv.get("content_type") or "").startswith("multipart/mixed") and "application/sdp" in inv.get("body", ""), inv.get("content_type"))
    head, doc = pidf_part(inv.get("body", ""), cid or "-")
    check("the part with that Content-ID is a PIDF-LO", head is not None and "application/pidf+xml" in head and doc.startswith("<?xml"), head)
    doc = doc or ""
    check("it carries the location: the address and the point",
          "<ca:country>IL</ca:country>" in doc and "<ca:A3>Haifa</ca:A3>" in doc and "<ca:RD>Herzl</ca:RD>" in doc
          and "<ca:HNO>10</ca:HNO>" in doc and "<ca:FLR>3</ca:FLR>" in doc and "<gml:pos>32.8191 34.9983</gml:pos>" in doc, doc[:300])
    check("the caller in it is the call-back number", f'entity="tel:{DID}"' in doc, re.findall(r'entity="[^"]*"', doc))
    v = schema_valid(doc)
    check("the PIDF-LO as received is valid against the schemas", v is True, v if v is not None else "xmllint not installed here")
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])

    app(f'''
alias QPBX.Core
p = %Core.Scope{{kind: :platform}}
{{:ok, _}} = Core.update_trunk(p, Core.get_trunk!(p, "{S["trunk"]}"), %{{emergency_location: "none"}}, {{:system, "lab"}})
IO.puts("JSON{{}}")''')
    time.sleep(2)
    r = do(cmd="call", **{"from": "p101", "to": "100", "wait": 10})
    inv = (do(cmd="seen", name="A")["seen"] or [{}])[-1]
    check("the trunk set to send none: answered, no Geolocation, plain SDP",
          r.get("status") == "200" and not inv.get("geolocation") and (inv.get("content_type") or "") == "application/sdp"
          and "pidf" not in inv.get("body", ""), [r.get("status"), inv.get("geolocation"), inv.get("content_type")])
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])
finally:
    ua.stdin.close()
    app(CLEANUP + '\nIO.puts("JSON{}")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if passed == len(results) else 1)

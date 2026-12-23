#!/usr/bin/env python3
"""#50 lab check: the company phonebook with real calls.

A throwaway tenant with a contact (Dana Levi, 0501234567, speed dial 55) and its number pointing
at extension 101. A test carrier calls in from the contact's number: 101 rings with the contact's
name in the SIP From, and the call's record names the caller; another number calls in without a
name, then with one that is not UTF-8 (still routed and on record). 101 dials 55: the carrier gets the contact's number. A desk phone's phonebook: its config
points at it, without the phone's password 401, with it the contact and the extensions.

usage: phonebook.py <vm-ip>
"""
import os
import re
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"pb-{RUN}"
DID = "+9723996" + f"{int(time.time()) % 10000:04d}"
MAC = "000b82" + f"{int(time.time()) % 0xFFFFFF:06x}"
KNOWN, UNKNOWN = "0501234567", "0509876543"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "pb-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
p = %Core.Scope{kind: :platform}
for old <- Core.list_trunks(p), String.starts_with?(old.name, "pb-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, {:system, "lab"})
  Core.delete_trunk(p, old, {:system, "lab"})
end
'''

S = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e}} = Core.create_extension(s, %{{number: "101", name: "Reception"}}, a)
{{:ok, _, pw}} = Core.add_device(s, e, %{{label: "soft", kind: "softphone"}}, a)
{{:ok, desk, _}} = Core.add_device(s, e, %{{label: "desk", kind: "desk_phone", mac: "{MAC}"}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "127.0.0.37", port: 5097}}, %{{host: "127.0.0.38", port: 5098}}]}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "out", prefixes: [], destination_class: "local", trunk_ids: [trunk.id]}}, a)
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "extension", destination_id: e.id}}, a)
{{:ok, _}} = Core.create_contact(s, %{{name: "Dana Levi", company: "Acme", numbers: ["+972501234567"], speed_dial: "55"}}, a)
secret = QPBX.Repo.get!(QPBX.Core.Device, desk.id).prov_secret
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw, admin: u.id, secret: secret, portal: QPBX.Web.Endpoint.url()}}))
''')


def record_of(caller):
    """The caller name on the newest record of a call from `caller` (waits for the importer)."""
    return app(f'''
s = QPBX.Core.scope_for(QPBX.Core.get_user("{S["admin"]}"))
row = Enum.find_value(1..40, fn _ ->
  rows = QPBX.Telephony.search_cdrs(s, %{{"leg" => "all"}}, "Asia/Jerusalem", limit: 20)
  r = Enum.find(rows, &(&1.leg == "a" and String.ends_with?(&1.caller_number || "", "{caller[1:]}")))
  (r && %{{name: r.caller_name}}) || (Process.sleep(1000); nil)
end)
IO.puts("JSON" <> Jason.encode!(row))
''')


do, ua = lab.sipua(SSH)
try:
    r = do(cmd="phone", name="p101", ip="127.0.0.97", user="101-soft", domain=S["domain"], password=S["pw"], mode="answer")
    check("101 registers", r["status"] == "200", r["status"])
    # A carrier's calls come from its name: one carrier per caller number, on the trunk's addresses.
    do(cmd="carrier", name=KNOWN, ip="127.0.0.37", port=5097, mode="answer")
    do(cmd="carrier", name=UNKNOWN, ip="127.0.0.38", port=5098, mode="answer")
    national = "0" + DID[4:]

    do(cmd="seen", name="p101")
    r = do(cmd="call", **{"from": KNOWN, "to": national})
    got = do(cmd="seen", name="p101")["seen"]
    frm = got[0]["from"] if got else ""
    check("a call from the contact's number: 101 rings with the contact's name", r["status"] == "200" and '"Dana Levi"' in frm, frm or r["status"])
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])

    r = do(cmd="call", **{"from": UNKNOWN, "to": national})
    got = do(cmd="seen", name="p101")["seen"]
    frm = got[0]["from"] if got else ""
    check("a number not in the phonebook: no name", r["status"] == "200" and "Dana" not in frm, frm or r["status"])
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])

    # A Latin-1 "Müller", not UTF-8: still routed, and on record without the byte.
    r = do(cmd="call", **{"from": UNKNOWN, "to": national, "display": b"M\xfcller".decode(errors="surrogateescape")})
    got = do(cmd="seen", name="p101")["seen"]
    check("a caller whose name is not UTF-8 still rings 101", r["status"] == "200" and got, r["status"])
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])
    time.sleep(6)  # the importer's next rounds: the newest record is this call's
    rec = record_of(UNKNOWN)
    check("and the call is on record", rec and rec["name"] == "Mller", rec)

    rec = record_of(KNOWN)
    check("the call's record names the caller", rec and rec["name"] == "Dana Levi", rec)

    do(cmd="seen", name=KNOWN)
    r = do(cmd="call", **{"from": "p101", "to": "55"})
    out = do(cmd="seen", name=KNOWN)["seen"] + do(cmd="seen", name=UNKNOWN)["seen"]
    ruri = out[0]["ruri"] if out else ""
    check("101 dials speed dial 55: the carrier gets the contact's number", "+972501234567@" in ruri, ruri or r["status"])
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])
finally:
    ua.stdin.close()
    ua.terminate()

host = re.sub(r"^https?://", "", S["portal"]).split("/")[0].split(":")[0]
curl = f"curl -sk --resolve {host}:443:127.0.0.1 -w '\\n%{{http_code}}' "
config = lab.run(SSH, curl + f"https://{host}/prov/cfg{MAC}.xml").stdout
check("the desk phone's config points at its phonebook", f"<P331>{host}/prov/pb/{MAC}</P331>" in config and "<P330>3</P330>" in config,
      re.findall(r"<P33[0-3]>[^<]*</P33[0-3]>", config))
plain = lab.run(SSH, curl + f"https://{host}/prov/pb/{MAC}/phonebook.xml").stdout
check("its phonebook without the phone's password: 401", plain.strip().endswith("401"), plain[-60:])
book = lab.run(SSH, curl + f"-u phone:{S['secret']} https://{host}/prov/pb/{MAC}/phonebook.xml").stdout
check("with it: the contact, then the extensions",
      book.strip().endswith("200") and "<FirstName>Dana Levi</FirstName><Company>Acme</Company>" in book
      and "<phonenumber>0501234567</phonenumber>" in book and "<FirstName>Reception</FirstName>" in book, book[:400])

app(CLEANUP + '\nIO.puts("JSON1")')
passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

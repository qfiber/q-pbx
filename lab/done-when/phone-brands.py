#!/usr/bin/env python3
"""#82 to #86 and #67 lab check: Yealink, Fanvil, Poly, Cisco MPP, Snom and Unify provisioning through nginx.

A throwaway tenant: extension 101 with a Yealink T46U (MAC, keys: a busy lamp on 102), a W70B
DECT base with two handsets (101 and 102), 102 with a Fanvil X4U (keys: a busy lamp on 101), and 103 with a Poly VVX 450 (keys: a busy lamp
on 101 at 2) and a Cisco 8851 on multiplatform firmware (keys: a busy lamp on 102 at 4), a Snom D717 on
103 (keys: a busy lamp on 101 at 2), and an OpenStage 60 on 102 (keys: a busy lamp on 103 at 2). Each file asked for as a Yealink asks (its User-Agent):
the account over TLS with SRTP, the keys, fetching and the phonebook with the phone's password;
the base's accounts per handset. The same file name without a Yealink User-Agent is Alcatel's.
The phonebook in Yealink's format with the phone's password only. The Fanvil's file in Fanvil's text format (account over TLS with SRTP, keys, fetching). The
Poly's three: the master naming its settings file, the settings, the directory. The Cisco's
flat profile and its XML directory. The Snom's XML settings and its tbook directory. The
OpenStage's WPI exchange (all items asked for, its settings with the password once, the end). The
accounts and passwords from the files register over SIP.

usage: phone-brands.py <vm-ip>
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
SLUG = f"yl-{RUN}"
SUFFIX = f"{int(time.time()) % 0xFFFF:04x}"
DESK, BASE, FANVIL, POLY = "805ec001" + SUFFIX, "805ec002" + SUFFIX, "0c383e01" + SUFFIX, "0004f201" + SUFFIX
CISCO = "00562b01" + SUFFIX
SNOM = "00041301" + SUFFIX
UNIFY = "0001e301" + SUFFIX
UA = "Yealink SIP-T46U 108.86.0.20"

CLEANUP = '''
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "yl-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
'''

S = lab.app(SSH, CLEANUP + f'''
alias QPBX.Core
a = {{:system, "lab"}}
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, e1}} = Core.create_extension(s, %{{number: "101", name: "Reception"}}, a)
{{:ok, e2}} = Core.create_extension(s, %{{number: "102", name: "Office"}}, a)
{{:ok, desk, _}} = Core.add_device(s, e1, %{{label: "", kind: "desk_phone", mac: "{DESK}", model: "Yealink T46U"}}, a)
{{:ok, _}} = Core.save_device_keys(s, desk.id, [%{{position: 2, extension: "102", label: "Office"}}], a)
{{:ok, h1, _}} = Core.add_device(s, e1, %{{label: "h1", kind: "desk_phone", mac: "{BASE}", model: "W70B", port: 1}}, a)
{{:ok, _, _}} = Core.add_device(s, e2, %{{label: "h2", kind: "desk_phone", mac: "{BASE}", model: "W70B", port: 2}}, a)
{{:ok, fv, _}} = Core.add_device(s, e2, %{{label: "fv", kind: "desk_phone", mac: "{FANVIL}", model: "Fanvil X4U"}}, a)
{{:ok, _}} = Core.save_device_keys(s, fv.id, [%{{position: 3, extension: "101", label: "Reception"}}], a)
{{:ok, e3}} = Core.create_extension(s, %{{number: "103", name: "Hall"}}, a)
{{:ok, py, _}} = Core.add_device(s, e3, %{{label: "", kind: "desk_phone", mac: "{POLY}", model: "Polycom VVX 450"}}, a)
{{:ok, _}} = Core.save_device_keys(s, py.id, [%{{position: 2, extension: "101", label: "Reception"}}], a)
{{:ok, cs, _}} = Core.add_device(s, e3, %{{label: "c", kind: "desk_phone", mac: "{CISCO}", model: "CP-8851-3PCC"}}, a)
{{:ok, _}} = Core.save_device_keys(s, cs.id, [%{{position: 4, extension: "102", label: "Office"}}], a)
{{:ok, sn, _}} = Core.add_device(s, e3, %{{label: "s", kind: "desk_phone", mac: "{SNOM}", model: "Snom D717"}}, a)
{{:ok, _}} = Core.save_device_keys(s, sn.id, [%{{position: 2, extension: "101", label: "Reception"}}], a)
{{:ok, os, _}} = Core.add_device(s, e2, %{{label: "u", kind: "desk_phone", mac: "{UNIFY}", model: "OpenStage 60"}}, a)
{{:ok, _}} = Core.save_device_keys(s, os.id, [%{{position: 2, extension: "103", label: "Hall"}}], a)
{{:ok, _}} = Core.create_contact(s, %{{name: "Dana Levi", numbers: ["+972501234567"]}}, a)
dev = &QPBX.Repo.get!(QPBX.Core.Device, &1.id)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, desk: dev.(desk).prov_secret, base: dev.(h1).prov_secret, fanvil: dev.(fv).prov_secret, poly: dev.(py).prov_secret, cisco: dev.(cs).prov_secret, snom: dev.(sn).prov_secret, portal: QPBX.Web.Endpoint.url()}}))
''')

host = re.sub(r"^https?://", "", S["portal"]).split("/")[0].split(":")[0]


def get(path, ua=UA, user=None):
    auth = f"-u phone:{user} " if user else ""
    out = lab.run(SSH, f"curl -sk --resolve {host}:443:127.0.0.1 -A '{ua}' {auth}-w '\\n%{{http_code}}' https://{host}{path}").stdout
    body, _, code = out.rpartition("\n")
    return code.strip(), body


def settings(body):
    return dict(line.split(" = ", 1) for line in body.splitlines()[1:] if " = " in line)


code, body = get(f"/prov/{DESK}.cfg")
c = settings(body)
check("a Yealink's <mac>.cfg: Yealink's format", code == "200" and body.startswith("#!version:1.0.0.1\n"), (code, body[:60]))
check("the account over TLS with SRTP, every 2 minutes",
      c.get("account.1.user_name") == "101" and c.get("account.1.sip_server.1.address") == S["domain"]
      and c.get("account.1.sip_server.1.port") == "5061" and c.get("account.1.sip_server.1.transport_type") == "2"
      and c.get("account.1.srtp_encryption") == "1" and c.get("account.1.sip_server.1.expires") == "120",
      {k: v for k, v in c.items() if k.startswith("account.1.sip")})
check("keys: line 1, a busy lamp on 102, the T46U's sixteen",
      c.get("linekey.1.type") == "15" and c.get("linekey.2.type") == "16" and c.get("linekey.2.value") == "102"
      and c.get("linekey.2.label") == "Office" and c.get("linekey.16.type") == "0" and "linekey.17.type" not in c,
      {k: v for k, v in c.items() if k.startswith("linekey.2.")})
check("fetching here and the phonebook, with the phone's own password",
      c.get("static.auto_provision.server.url") == f"https://{host}/prov/"
      and c.get("static.auto_provision.server.password") == S["desk"]
      and c.get("remote_phonebook.data.1.url") == f"https://{host}/prov/pb/{DESK}/yealink.xml"
      and c.get("remote_phonebook.data.1.password") == S["desk"],
      c.get("remote_phonebook.data.1.url"))
check("the time zone and summer time", c.get("local_time.time_zone") == "+2" and c.get("local_time.summer_time") == "1",
      {k: v for k, v in c.items() if k.startswith("local_time")})

code, body = get(f"/prov/{DESK}.cfg", ua="Alcatel SP2503G 1.6.0")
check("the same name without a Yealink User-Agent: Alcatel's", code == "200" and body.startswith("<<VOIP CONFIG FILE>>"), body[:40])

code, body = get(f"/prov/{BASE}.cfg")
b = settings(body)
check("a DECT base: handset 1's and 2's accounts, the others off, no keys",
      b.get("account.1.user_name") == "101-h1" and b.get("account.2.user_name") == "102-h2"
      and b.get("handset.2.incoming_lines") == "2" and b.get("account.3.enable") == "0" and "linekey.1.type" not in b,
      {k: v for k, v in b.items() if k.startswith(("account.1.user", "account.2.user", "handset.2", "account.3"))})

code, _ = get(f"/prov/pb/{DESK}/yealink.xml")
check("the phonebook without the phone's password: 401", code == "401", code)
code, book = get(f"/prov/pb/{DESK}/yealink.xml", user=S["desk"])
check("with it, in Yealink's format: the contact and the extensions",
      code == "200" and "<YealinkIPPhoneDirectory>" in book
      and "<Name>Dana Levi</Name><Telephone>0501234567</Telephone>" in book and "<Name>Office</Name><Telephone>102</Telephone>" in book,
      book[:300])

code, body = get(f"/prov/{FANVIL}.cfg", ua="Fanvil X4U 2.12.20 " + FANVIL)
f = {k.rstrip(): v for k, _, v in (line.partition(":") for line in body.splitlines()) if v and not k.startswith(("<", "--"))}
check("a Fanvil's <mac>.cfg: Fanvil's text format", code == "200" and body.startswith("<<VOIP CONFIG FILE>>") and "SIP1 NAT UDPUpdate" in f,
      (code, body[:60]))
check("the account over TLS 1.2 with SRTP",
      f.get("SIP1 Register User") == "102-fv" and f.get("SIP1 Register Addr") == S["domain"] and f.get("SIP1 Register Port") == "5061"
      and f.get("SIP1 Transport") == "3" and f.get("SIP1 TLS Version") == "2" and f.get("SIP1 Media Crypto") == "2",
      {k: v for k, v in f.items() if k.startswith("SIP1 ") and "Pswd" not in k})
check("keys: line 1, a busy lamp on 101 at 3, sixteen",
      f.get("Fkey1 Type") == "2" and f.get("Fkey3 Value") == "101@1/bc101" and f.get("Fkey3 Title") == "Reception"
      and f.get("Fkey16 Type") == "0" and "Fkey17 Type" not in f, {k: v for k, v in f.items() if k.startswith("Fkey3")})
check("fetching here over HTTPS with its own password, daily",
      f.get("Download Server IP") == f"https://{host}/prov" and f.get("Download Password") == S["fanvil"]
      and f.get("Download Protocol") == "5" and f.get("Download Interval") == "24", f.get("Download Server IP"))

PUA = "FileTransport PolycomVVX-VVX_450-UA/6.4.6.2685 Type/Application"
code, body = get(f"/prov/{POLY}.cfg", ua=PUA)
check("a Poly's master file names its settings file and the directory's place",
      code == "200" and 'CONFIG_FILES="[PHONE_MAC_ADDRESS]-qpbx.cfg"' in body and f'CONTACTS_DIRECTORY="https://{host}/prov"' in body, body[-160:])
code, body = get(f"/prov/{POLY}-qpbx.cfg", ua=PUA)
p = dict(re.findall(r' ([\w.]+)="([^"]*)"', body))
check("its settings: the account over TLS with SRTP, fetching here with its own password",
      code == "200" and p.get("reg.1.address") == "103@" + S["domain"] and p.get("reg.1.server.1.transport") == "TLS"
      and p.get("reg.1.server.1.port") == "5061" and p.get("reg.1.srtp.offer") == "1"
      and p.get("device.prov.serverName") == f"https://{host}/prov" and p.get("device.prov.password") == S["poly"],
      {k: v for k, v in p.items() if k.startswith("reg.1.server")})
check("keys: line 1, a busy lamp on 101 at 2, the VVX 450's twelve",
      p.get("lineKey.1.category") == "line" and p.get("lineKey.2.category") == "BLF" and p.get("attendant.resourceList.1.address") == "101"
      and p.get("lineKey.12.category") == "unassigned" and "lineKey.13.category" not in p,
      {k: v for k, v in p.items() if k.startswith(("lineKey.2", "attendant"))})
code, body = get(f"/prov/{POLY}-directory.xml", ua=PUA, user=S["poly"])
check("its directory: the contact and the extensions", code == "200" and "<item><fn>Dana Levi</fn><ct>0501234567</ct></item>" in body
      and "<item><fn>Hall</fn><ct>103</ct></item>" in body, body[:200])

CUA = f"Cisco-CP-8851-3PCC/11.3.7 ({CISCO})"
code, body = get(f"/prov/{CISCO}.xml", ua=CUA)
x = dict(re.findall(r'<(\w+) ua="na">([^<]*)<', body))
check("a Cisco's <mac>.xml: line 1 over TLS with SRTP",
      code == "200" and x.get("User_ID_1_") == "103-c" and x.get("Proxy_1_") == S["domain"] + ":5061"
      and x.get("SIP_Transport_1_") == "TLS" and x.get("Secure_Call_Option_1_") == "Optional",
      {k: v for k, v in x.items() if k.endswith("_1_") and "Password" not in k})
check("keys: line 1, a busy lamp on 102 at 4, the 8851's ten",
      x.get("Extension_1_") == "1" and x.get("Extension_4_") == "Disabled"
      and x.get("Extended_Function_4_") == "fnc=blf+sd;sub=102@$PROXY;nme=Office" and "Extension_11_" not in x,
      x.get("Extended_Function_4_"))
check("fetching itself again with its own password, its directory too",
      x.get("Profile_Rule") == f"[--uid phone --pwd {S['cisco']}]https://{host}/prov/$MA.xml"
      and x.get("XML_Directory_Service_URL") == f"https://{host}/prov/pb/{CISCO}/cisco.xml", x.get("XML_Directory_Service_URL"))
code, body = get(f"/prov/pb/{CISCO}/cisco.xml", user=S["cisco"])
check("its directory in Cisco's format", code == "200" and "<DirectoryEntry><Name>Dana Levi</Name><Telephone>0501234567</Telephone></DirectoryEntry>" in body,
      body[:200])

SUA = f"Mozilla/4.0 (compatible; snomD717-SIP 10.1.175.16 2010.12-00004 {SNOM.upper()} SXM:0 UXM:0)"
code, body = get(f"/prov/snomD717-{SNOM.upper()}.htm", ua=SUA)
n = {(k + "." + i if i else k): v for k, i, v in re.findall(r'<(\w+)(?: idx="(\d+)")? perm="R">([^<]*)<', body)}
check("a Snom's snom<model>-<MAC>.htm: identity 1 over TLS with SRTP",
      code == "200" and n.get("user_name.1") == "103-s" and n.get("user_host.1") == S["domain"]
      and n.get("user_outbound.1") == S["domain"] + ":5061;transport=tls" and n.get("user_srtp.1") == "on",
      {k: v for k, v in n.items() if k.endswith(".1") and "pass" not in k})
check("keys: line 1, a busy lamp on 101 at 2, the D717's three",
      '<fkey idx="1" context="active" label="Reception" perm="R">blf 101|**</fkey>' in body
      and 'idx="0" context="active" label="" perm="R">line<' in body and 'idx="3" context' not in body, body[-400:])
check("fetching <MAC>.xml with its own password, its directory too",
      n.get("setting_server") == f"https://{host}/prov/{{mac}}.xml" and n.get("http_client_pass") == S["snom"]
      and n.get("extdir_url.1") == f"https://{host}/prov/pb/{SNOM}/snom.xml", n.get("extdir_url.1"))
code, _ = get(f"/prov/{SNOM.upper()}.xml", ua=SUA, user=S["snom"])
check("…which it is served with that password", code == "200", code)
code, body = get(f"/prov/pb/{SNOM}/snom.xml", user=S["snom"])
check("its directory in Snom's tbook", code == "200" and '<number no="0501234567" type="business" outgoing_id="0"/>' in body,
      body[:200])



def wpi(reason, attrs="", items=()):
    item_xml = "".join(f'<Item name="{k}">{v}</Item>' for k, v in items)
    body = ('<?xml version="1.0" encoding="utf-8"?><WorkpointMessage xmlns="http://www.siemens.com/DLS">'
            f'<Message nonce="0123456789ABCDEF0123456789ABCDEF" maxItems="-1"><ReasonForContact{attrs}>{reason}'
            f'</ReasonForContact><ItemList>{item_xml}</ItemList></Message></WorkpointMessage>')
    out = lab.run(SSH, f"curl -sk --resolve {host}:443:127.0.0.1 -H 'Content-Type: text/xml' --data-binary @- "
                       f"-w '\n%{{http_code}}' https://{host}/DeploymentService/LoginService", input=body).stdout
    xml, _, code = out.rpartition("\n")
    act = re.search(r"<Action>(\w+)</Action>", xml)
    return code.strip(), act and act.group(1), {(k + "/" + i if i else k): v for k, i, v in
                                                re.findall(r'<Item name="([^"]+)"(?: index="(\d+)")?>([^<]*)</Item>', xml)}


me = [("mac-addr", ":".join(UNIFY[i:i + 2] for i in range(0, 12, 2))), ("device-type", "OpenStage 60"),
      ("software-version", "V3 R5.21.0")]
code, act, _ = wpi("start-up", items=me[:2])
check("an OpenStage's start-up: all its items asked for", code == "200" and act == "ReadAllItems", (code, act))
code, act, u = wpi("reply-to", ' action="ReadAllItems" status="accepted"', me)
check("its items: its settings, the account over TLS with the password",
      act == "WriteItems" and u.get("sip-user-id") == "102-u" and u.get("reg-addr") == S["domain"]
      and u.get("reg-port") == "5061" and u.get("sip-transport-user") == "2" and bool(u.get("sip-pwd")),
      {k: v for k, v in u.items() if "pwd" not in k and "/" not in k})
check("keys: a busy lamp on 103 at 2, the OpenStage 60's eight",
      u.get("function-key-def/2") == "59" and u.get("stimulus-led-control-uri/2") == "103"
      and u.get("key-label/2") == "Hall" and "function-key-def/8" in u and "function-key-def/9" not in u,
      {k: v for k, v in u.items() if "/" in k})
code, act, _ = wpi("reply-to", ' action="WriteItems" status="accepted"')
check("its confirmation: the end", act == "CleanUp", act)
code, act, again = wpi("reply-to", ' action="ReadAllItems" status="accepted"', me)
check("a later exchange: everything but the password", act == "WriteItems" and "sip-pwd" not in again
      and again.get("sip-user-id") == "102-u", sorted(again)[:5])

do, ua = lab.sipua(SSH)
try:
    r = do(cmd="phone", name="yl101", ip="127.0.0.97", user=c["account.1.user_name"], domain=S["domain"],
           password=c["account.1.password"], mode="answer")
    check("the account and password from the file register", r["status"] == "200", r["status"])
    r = do(cmd="phone", name="yl102", ip="127.0.0.98", user=b["account.2.user_name"], domain=S["domain"],
           password=b["account.2.password"], mode="answer")
    check("…and handset 2's from the base's", r["status"] == "200", r["status"])
    r = do(cmd="phone", name="fv102", ip="127.0.0.99", user=f["SIP1 Register User"], domain=S["domain"],
           password=f["SIP1 Register Pswd"], mode="answer")
    check("…and the Fanvil's", r["status"] == "200", r["status"])
    r = do(cmd="phone", name="py103", ip="127.0.0.100", user=p["reg.1.auth.userId"], domain=S["domain"],
           password=p["reg.1.auth.password"], mode="answer")
    check("…and the Poly's", r["status"] == "200", r["status"])
    r = do(cmd="phone", name="cs103", ip="127.0.0.101", user=x["User_ID_1_"], domain=S["domain"],
           password=x["Password_1_"], mode="answer")
    check("…and the Cisco's", r["status"] == "200", r["status"])
    r = do(cmd="phone", name="sn103", ip="127.0.0.102", user=n["user_name.1"], domain=S["domain"],
           password=n["user_pass.1"], mode="answer")
    check("…and the Snom's", r["status"] == "200", r["status"])
    r = do(cmd="phone", name="os102", ip="127.0.0.103", user=u["sip-user-id"], domain=S["domain"],
           password=u["sip-pwd"], mode="answer")
    check("…and the OpenStage's", r["status"] == "200", r["status"])
finally:
    ua.stdin.close()
    ua.terminate()

lab.app(SSH, CLEANUP + '\nIO.puts("JSON1")')
passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

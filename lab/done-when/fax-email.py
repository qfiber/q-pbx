#!/usr/bin/env python3
"""#20 lab check: a fax sent by email, for real, and what must never become one.

The backup VM is three things here: a company's mail server (SMTP to port 25 of the server, with
TLS), the DNS that holds its SPF and DKIM records (dnsmasq; the server asks it for `*.faxmail.test`
only while this runs), and the fax peer the faxes go to. A signed and an SPF-proven PDF arrive as
faxes and their sender gets the report; a forged sender, a signed message sent on to another
number, an unknown organization, a relay attempt and a message too large are refused while the mail
server is connected. Someone not allowed and a Word file are answered with an email that says why; a
server that keeps being refused is blocked by the firewall on the mail port only, and one that opens
connections too fast is held back. With the app stopped it is told to try
again later, as it is past the company's own limit for a sender (#71).

usage: fax-email.py <vm-ip> <backup-vm-ip>   (about 3 minutes)
"""
import json
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM, PEER = sys.argv[1], sys.argv[2]
SSH, MX = lab.ssh_to(VM), lab.ssh_to(PEER)
SLUG = f"fm-{RUN}"
FAX = f"@fax.{SLUG}.pbx.lab.test"
DID = "+97239876501"
MAILDIR = "/tmp/qpbx-fax-reports"
WORK = "/tmp/qpbx-fax-mail"
# The lab's own network is on the firewall's allow list: the abuser is a second address of the backup VM.
ABUSER = "198.18.0.25"

CLEANUP = '''
alias QPBX.Core
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "fm-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
for d <- Core.list_dids(p), d.number == "%s", do: Core.delete_did(p, d, {:system, "lab"})
for tr <- Core.list_trunks(p), String.starts_with?(tr.name, "fm-"), do: Core.delete_trunk(p, tr, {:system, "lab"})
for pl <- Core.list_plans(), String.starts_with?(pl.name, "fm-"), do: QPBX.Repo.delete!(pl)
'''.replace("%s", DID)

# The firewall entry this run caused, and the limits back to what they are from the start.
UNBLOCK = '''
for e <- QPBX.Firewall.list_entries(level: "platform"), e.scope == "mail", e.cidr == "%s", do: QPBX.Firewall.delete_entry(e, {:system, "lab"})
{:ok, _} = QPBX.Fax.update_mail_settings(%%{refusals_per_hour: 20, block_minutes: 60}, {:system, "lab"})
''' % ABUSER

# Runs on the backup VM: how many of N connections from the abuser's address to a port get through.
KNOCK = '''
import socket, sys
got = 0
for _ in range(int(sys.argv[2])):
    try:
        socket.create_connection(("%s", int(sys.argv[1])), 1, ("%s", 0)).close()
        got += 1
    except OSError:
        pass
print(got)
''' % (VM, ABUSER)

# Runs on the backup VM: what the caught emails say.
TOLD = r'''
import email, email.policy, glob, sys
for f in glob.glob(sys.argv[1] + "/*"):
    m = email.message_from_bytes(open(f, "rb").read().split(b"\n", 1)[1], policy=email.policy.default)
    if m["Subject"].startswith("Not faxed"):
        html = m.get_body(("html",)).get_content()
        print(m["Auto-Submitted"], "html" if "Your email to" in html else "", "logo" if "cid:qpbx-logo" in html else "", m.get_body(("plain",)).get_content())
'''

# Runs on the backup VM: one message from the JSON on stdin; prints the server's answer.
SENDER = r'''
import json, smtplib, ssl, sys
from email.message import EmailMessage
from email.utils import formatdate
import dkim
o = json.load(sys.stdin)
m = EmailMessage()
m["From"], m["To"], m["Subject"] = o["from"], o["to"], "A fax"
m["Date"], m["Message-ID"] = formatdate(), o["id"]
m.set_content("See attached. Grüße")
data = open(o["file"], "rb").read() if o["file"] else b"PK word" if o["name"].endswith("x") else b"%%PDF" + b"x" * 15_000_000
m.add_attachment(data, maintype="application", subtype="octet-stream", filename=o["name"])
raw = m.as_bytes(policy=m.policy.clone(linesep="\r\n"))
if o["sign"]:
    raw = dkim.sign(raw, b"s1", o["sign"].encode(), open("%(work)s/dkim.key", "rb").read(),
                    include_headers=[b"from", b"to", b"date", b"message-id", b"subject"]) + raw
tls = ssl.create_default_context(); tls.check_hostname = False; tls.verify_mode = ssl.CERT_NONE
s = smtplib.SMTP("%(vm)s", 25, local_hostname="mx.faxmail.test", timeout=100, source_address=(o["source"], 0))
try:
    s.starttls(context=tls)
    s.sendmail(o["envelope"], [o["rcpt"] or o["to"]], raw)
    print(json.dumps([250, s.sock.version()]))
except smtplib.SMTPRecipientsRefused as e:
    print(json.dumps([*list(e.recipients.values())[0][:1], list(e.recipients.values())[0][1].decode()]))
except smtplib.SMTPResponseException as e:
    print(json.dumps([e.smtp_code, e.smtp_error.decode()]))
''' % {"work": WORK, "vm": VM}


def send(to, sender="dana@signed.faxmail.test", envelope=None, sign=None, rcpt=None, name="fax.pdf", file=f"{WORK}/doc.pdf", mid=None, source=""):
    o = {"to": to, "from": sender, "envelope": envelope or sender, "sign": sign, "rcpt": rcpt, "name": name,
         "file": file, "id": mid or f"<{time.time()}@faxmail.test>", "source": source}
    p = lab.run(MX, f"python3 {WORK}/send.py", stdin=json.dumps(o))
    try:
        return json.loads(p.stdout)
    except ValueError:
        return [0, (p.stdout + p.stderr)[-300:]]


def faxes():
    return lab.app(SSH, f'''
t = QPBX.Core.list_tenants() |> Enum.find(&(&1.slug == "{SLUG}"))
IO.puts("JSON" <> Jason.encode!(for f <- QPBX.Fax.list(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, :tenant),
  do: [f.remote_number, f.status, f.pages, f.report_email, f.result_text]))''')


lab.app(SSH, CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}", features: %{{"fax" => true}}, outbound_minutes_per_month: 1000}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, tr}} = Core.create_trunk(p, %{{name: "fm-peer-{RUN}", auth_mode: "ip", addresses: [%{{host: "{PEER}", port: 5060}}]}}, a)
{{:ok, b}} = Core.create_fax_box(s, %{{name: "By email", allowed_senders: ["dana@signed.faxmail.test", "spf.faxmail.test"]}}, a)
{{:ok, d}} = Core.create_did(p, %{{number: "{DID}", trunk_id: tr.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.set_did_destination(s, d, %{{destination_type: "fax_box", destination_id: b.id}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "to the peer", prefixes: ["+9723999"], destination_class: "local", trunk_ids: [tr.id]}}, a)
IO.puts("JSON1")
''')

START = int(lab.run(SSH, "date +%s").stdout)
iface = lab.run(SSH, "ip -o route get 1.1.1.1 | sed 's/.* dev \\([^ ]*\\).*/\\1/'").stdout.strip()
try:
    lab.run(MX, "dpkg -s dnsmasq-base python3-dkim >/dev/null 2>&1 || "
                "(sudo apt-get -qq update; sudo apt-get -qq install -y dnsmasq-base python3-dkim)")
    lab.run(MX, f"pkill -f 'sink.py 252[5]'; sudo pkill -F {WORK}/dns.pid; rm -rf {WORK} {MAILDIR}; mkdir -p {WORK}")
    lab.run(MX, f"cat > {WORK}/send.py", stdin=SENDER)
    lab.run(MX, f"cat > {WORK}/told.py", stdin=TOLD)
    lab.run(MX, f"cat > {WORK}/knock.py", stdin=KNOCK)
    page = "/Helvetica findfont 36 scalefont setfont 72 700 moveto (By email) show showpage"
    lab.run(MX, f"cd {WORK} && openssl genrsa -traditional -out dkim.key 2048 2>/dev/null || openssl genrsa -out {WORK}/dkim.key 2048; "
                f"gs -q -dNOPAUSE -dBATCH -sDEVICE=pdfwrite -sPAPERSIZE=a4 -sOutputFile={WORK}/doc.pdf -c '{page} {page}'")
    pub = lab.run(MX, f"openssl rsa -in {WORK}/dkim.key -pubout -outform DER 2>/dev/null | base64 -w0").stdout.strip()
    # A DNS string holds 255 characters: the key goes in two.
    dns = [f'txt-record=s1._domainkey.signed.faxmail.test,"v=DKIM1; k=rsa; p={pub[:200]}","{pub[200:]}"',
           'txt-record=signed.faxmail.test,"v=spf1 -all"', f'txt-record=spf.faxmail.test,"v=spf1 ip4:{PEER} -all"',
           'local=/faxmail.test/', 'no-resolv', 'no-hosts', 'port=5353', 'bind-interfaces', f'listen-address={PEER}']
    lab.run(MX, f"cat > {WORK}/dns.conf", stdin="\n".join(dns) + "\n")
    lab.run(MX, f"sudo nft insert rule inet qpbx input udp dport 5353 accept 2>/dev/null; sudo dnsmasq -C {WORK}/dns.conf -x {WORK}/dns.pid -u root")
    lab.run(SSH, f"sudo resolvectl dns {iface} {PEER}:5353 && sudo resolvectl domain {iface} '~faxmail.test' && sudo resolvectl flush-caches")
    with open(os.path.join(lab.TOOLS, "smtp_sink.py")) as f:
        lab.run(MX, f"cat > {WORK}/sink.py", stdin=f.read())
    lab.run(MX, f"nohup python3 {WORK}/sink.py 2525 {MAILDIR} >/dev/null 2>&1 &")
    got = lab.run(SSH, "resolvectl query -t TXT spf.faxmail.test").stdout
    check("the server's DNS has the sender's records", "v=spf1" in got, "" if "v=spf1" in got else got[:200])
    time.sleep(8)  # Kamailio reloads trunks

    a = send("+97239990001" + FAX, sign="signed.faxmail.test", mid="<once@faxmail.test>")
    check("a PDF signed by the sender's domain (DKIM) is taken, over TLS", a[0] == 250 and "TLS" in a[1], a)
    a = send("+97239990001" + FAX, sign="signed.faxmail.test", mid="<once@faxmail.test>")
    check("the same message again is taken and not a second fax", a[0] == 250 and len(faxes()) == 1, a)
    a = send("039990002" + FAX, sender="Any One <any.one@spf.faxmail.test>", envelope="any.one@spf.faxmail.test")
    check("a PDF from a server the domain allows (SPF), the number as dialled", a[0] == 250, a)

    before = len(faxes())
    a = send("+97239990003" + FAX)
    check("a forged From (an allowed sender, nothing proves it) is refused", a[0] == 550 and "nothing proves" in a[1], a)
    a = send("+97239990001" + FAX, sign="signed.faxmail.test", rcpt="+97239990003" + FAX)
    check("a signed message sent on to another number is refused", a[0] == 550 and "nothing proves" in a[1], a)
    a = send("+97239990003" + FAX, sender="eve@signed.faxmail.test", sign="signed.faxmail.test")
    check("a proven sender who is not allowed: taken, to be told by email", a[0] == 250, a)
    a = send("+97239990003@fax.nobody.pbx.lab.test", sign="signed.faxmail.test")
    check("an organization that does not exist is refused", a[0] == 550, a)
    a = send("someone@example.com", sign="signed.faxmail.test")
    check("nothing is relayed to other domains", a[0] == 554, a)
    a = send("+97239990003" + FAX, sign="signed.faxmail.test", name="letter.docx", file=None)
    check("a Word file from an allowed sender: the same", a[0] == 250, a)
    a = send("accounts" + FAX, sign="signed.faxmail.test")
    check("an address without a number: the same", a[0] == 250, a)
    a = send("+97239990003" + FAX, sign="signed.faxmail.test", name="big.pdf", file=None)
    check("a message over the size limit is refused", a[0] == 552, a)
    check("none of them became a fax", len(faxes()) == before, faxes())
    alert = lab.app(SSH, f'''
t = QPBX.Core.list_tenants() |> Enum.find(&(&1.slug == "{SLUG}"))
IO.puts("JSON" <> Jason.encode!(QPBX.Repo.query!("select kind, count from alerts where tenant_id = $1", [Ecto.UUID.dump!(t.id)]).rows))''')
    check("the forged sender raised an alert for the organization", any(k == "fax_mail_forged" for k, *_ in alert), alert)

    end = time.time() + 150
    while time.time() < end and [f[1] for f in faxes()].count("sent") < 2:
        time.sleep(4)
    check("both faxes were sent, two pages each", sorted((f[0], f[1], f[2]) for f in faxes()) ==
          [("+97239990001", "sent", 2), ("+97239990002", "sent", 2)], faxes())
    time.sleep(4)
    reports = lab.run(MX, f"grep -h ^X-Rcpt-To {MAILDIR}/* 2>/dev/null").stdout
    check("each sender got the report by email", "dana@signed.faxmail.test" in reports and "any.one@spf.faxmail.test" in reports, reports)

    def limit(n):
        lab.app(SSH, f'''
t = QPBX.Core.list_tenants() |> Enum.find(&(&1.slug == "{SLUG}"))
{{:ok, _}} = QPBX.Core.save_call_settings(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{fax_mail_sender_per_hour: {n}}}, {{:system, "lab"}})
IO.puts("JSON1")''')
    limit(1)
    a = send("+97239990001" + FAX, sign="signed.faxmail.test")
    check("past the company's own limit for a sender, the mail server is told to try later", a[0] == 452, a)
    limit(30)

    told = lab.run(MX, f"python3 -I {WORK}/told.py {MAILDIR}").stdout
    check("each was told why by email, in the branded layout, not answerable by a machine",
          all(t in told for t in ["eve@signed.faxmail.test may not send faxes here", "“letter.docx” cannot be faxed",
                                  "has no fax number in it"]) and told.count("auto-replied html logo") == 3, told)

    # Three refusals are enough here.
    lab.run(MX, f"sudo ip addr add {ABUSER}/32 dev lo")
    lab.run(SSH, f"sudo ip route add {ABUSER} via {PEER}")
    lab.app(SSH, '''
{:ok, _} = QPBX.Fax.update_mail_settings(%{refusals_per_hour: 3, block_minutes: 5}, {:system, "lab"})
IO.puts("JSON1")''')
    for _ in range(3):
        a = send("+97239990003" + FAX, source=ABUSER)
    time.sleep(3)
    sets = lab.run(SSH, "sudo nft list set inet qpbx block_mail_v4; sudo nft list set inet qpbx block_https_v4").stdout

    def through(port, n=1):
        return int(lab.run(MX, f"python3 -I {WORK}/knock.py {port} {n}").stdout)

    check("after three refusals the address is in the firewall, for mail only", a[0] == 550 and sets.count(ABUSER) == 1 and "expires" in sets, (a, sets[:400]))
    check("…its mail server no longer reaches port 25, its people still reach the portal", through(25) == 0 and through(443) == 1)
    lab.app(SSH, UNBLOCK + 'IO.puts("JSON1")')
    time.sleep(3)
    check("…and does again once the block is removed", through(25) == 1)
    n = through(25, 50)
    check("50 connections in a row: about 30 get through, the rest wait", 20 <= n < 45, n)
    lab.run(SSH, "sudo systemctl stop qpbx")
    a = send("+97239990001" + FAX, sign="signed.faxmail.test")
    check("with the app stopped, the mail server is told to try again later", 400 <= a[0] < 500, a)
    kept = lab.run(SSH, "sudo find /var/spool/postfix/{incoming,active,deferred,hold,maildrop} -type f | wc -l; sudo ls /run/qpbx-media | grep -c mail-").stdout.split()
    check("no mail is left on the server", kept == ["0", "0"], kept)
    denied = lab.run(SSH, "sudo journalctl -k --since @{START} | grep 'apparmor=\"DENIED\"' | grep -i 'mailcheck\\|fax-mail' | head -5").stdout
    check("the sandbox denied nothing it needs", denied == "", denied[:600])
finally:
    lab.run(SSH, f"sudo systemctl start qpbx; sudo resolvectl revert {iface}; sudo ip route del {ABUSER}")
    lab.run(MX, f"sudo ip addr del {ABUSER}/32 dev lo")
    lab.run(MX, f"pkill -f 'sink.py 252[5]'; sudo pkill -F {WORK}/dns.pid; rm -rf {WORK} {MAILDIR}")
    for _ in range(30):
        if lab.run(SSH, "curl -s -o /dev/null http://127.0.0.1:4000/health || sudo curl -sf -o /dev/null http://127.0.0.1:4000/health").returncode == 0:
            break
        time.sleep(1)
    lab.app(SSH, CLEANUP + UNBLOCK + 'IO.puts("JSON1")')

print(f"\n{results.count(True)} passed, {results.count(False)} failed")
sys.exit(0 if all(results) else 1)

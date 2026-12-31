#!/usr/bin/env python3
"""Lab check: a phone renews its voicemail light and its busy lamp where the server told it to, over UDP,
TCP and TLS (and over IPv6 when an address is given): on a new connection to the Contact of the answer, as
strict phones do (Grandstream over TLS), then ends them there. Somebody else's subscription is not renewed.
usage: subscription-renewal.py <vm-ip> [<vm-ipv6>]   (from this machine; the tenant is removed after)"""

import os
import re
import socket
import ssl
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab
from qpbx_lab import RUN, check, md5, results

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUGS = [f"sub{n}{RUN}" for n in "ab"]


def app(code):
    return lab.app(SSH, code)


class Link:
    """One connection (or UDP socket) to the server."""

    def __init__(self, transport, host, port):
        self.name, self.buf = transport.upper(), b""
        if transport == "udp":
            self.s = socket.socket(socket.AF_INET6 if ":" in host else socket.AF_INET, socket.SOCK_DGRAM)
            self.s.connect((host, port))
        else:
            self.s = socket.create_connection((host, port), timeout=5)
        if transport == "tls":
            self.s.settimeout(5)
            self.s = lab.insecure_tls().wrap_socket(self.s)
        ip, self.port = self.s.getsockname()[:2]
        self.ip = f"[{ip}]" if ":" in ip else ip

    def read(self, seconds):
        until = time.time() + seconds
        while True:
            head, sep, rest = self.buf.partition(b"\r\n\r\n")
            if sep:
                size = int((re.search(rb"(?im)^content-length:\s*(\d+)", head) or [0, 0])[1])
                if len(rest) >= size:
                    self.buf = rest[size:]
                    return (head + sep + rest[:size]).decode(errors="replace")
            left = until - time.time()
            if left <= 0:
                return None
            self.s.settimeout(left)
            try:
                got = self.s.recv(65535)
            except (TimeoutError, ssl.SSLError, OSError):
                return None
            if not got:
                return None
            self.buf += got


def hdr(msg, name):
    m = re.search(rf"(?im)^{name}:\s*(.*?)\r?$", msg or "")
    return m[1] if m else ""


class Subscription:
    def __init__(self, link, domain, user, password, target, event):
        self.domain, self.user, self.password, self.event = domain, user, password, event
        self.uri, self.to = f"sip:{target}@{domain}", f"<sip:{target}@{domain}>"
        self.call_id, self.tag, self.cseq = os.urandom(8).hex(), os.urandom(4).hex(), 0
        self.answer, self.notified = self.send(link, 600), None
        self.to = hdr(self.answer, "To") or self.to
        self.contact = (re.search(r"<(.*)>", hdr(self.answer, "Contact")) or [None, None])[1]

    def send(self, link, expires):
        """The final answer to a SUBSCRIBE, after the password was asked for."""
        auth = ""
        for _ in range(2):
            self.cseq += 1
            link.s.sendall((
                f"SUBSCRIBE {self.uri} SIP/2.0\r\nVia: SIP/2.0/{link.name} {link.ip}:{link.port};branch=z9hG4bK{os.urandom(6).hex()};rport\r\n"
                f"From: <sip:{self.user}@{self.domain}>;tag={self.tag}\r\nTo: {self.to}\r\nCall-ID: {self.call_id}\r\n"
                f"CSeq: {self.cseq} SUBSCRIBE\r\nContact: <sip:{self.user}@{link.ip}:{link.port};transport={link.name.lower()}>\r\n"
                f"Event: {self.event}\r\nExpires: {expires}\r\nMax-Forwards: 70\r\n{auth}Content-Length: 0\r\n\r\n").encode())
            answer = self.final(link)
            if code(answer) not in ("401", "407"):
                return answer
            name = "WWW-Authenticate" if code(answer) == "401" else "Proxy-Authenticate"
            realm, nonce = (re.search(rf'{k}="([^"]+)"', hdr(answer, name))[1] for k in ("realm", "nonce"))
            response = md5(f"{md5(f'{self.user}:{realm}:{self.password}')}:{nonce}:{md5(f'SUBSCRIBE:{self.uri}')}")
            kind = "Authorization" if code(answer) == "401" else "Proxy-Authorization"
            auth = (f'{kind}: Digest username="{self.user}", realm="{realm}", nonce="{nonce}", uri="{self.uri}", '
                    f'response="{response}", algorithm=MD5\r\n')
        return answer

    def final(self, link):
        until = time.time() + 6
        while (left := until - time.time()) > 0 and (msg := link.read(left)):
            if msg.startswith("NOTIFY"):
                self.notify(link, msg)
            elif hdr(msg, "CSeq") == f"{self.cseq} SUBSCRIBE" and not msg.startswith("SIP/2.0 1"):
                return msg
        return None

    def notify(self, link, msg):
        copied = "".join(f"{n}: {v}\r\n" for n in ("Via", "From", "To", "Call-ID", "CSeq") for v in re.findall(rf"(?im)^{n}:\s*(.*?)\r?$", msg))
        link.s.sendall(f"SIP/2.0 200 OK\r\n{copied}Content-Length: 0\r\n\r\n".encode())
        self.notified = hdr(msg, "Subscription-State")

    def told(self, link, seconds=4):
        """The state in the next NOTIFY."""
        until = time.time() + seconds
        while not self.notified and (left := until - time.time()) > 0 and (msg := link.read(left)):
            if msg.startswith("NOTIFY"):
                self.notify(link, msg)
        said, self.notified = self.notified, None
        return said or ""


def code(msg):
    return msg.split(" ")[1] if msg else "timeout"


def place(contact):
    """Host, port and transport a phone connects to for this address."""
    m = re.match(r"sips?:(?:[^@]*@)?(\[[^\]]+\]|[^:;]+)(?::(\d+))?(?:.*;transport=(\w+))?", contact or "")
    return (m[1].strip("[]"), int(m[2] or 5060), (m[3] or "udp").lower()) if m else None


def renews(where, event, target):
    host, transport = where
    name = f"{'IPv6 ' if ':' in host else ''}{transport.upper()}, {'voicemail light' if event == 'message-summary' else 'busy lamp'}"
    link = Link(transport, host, 5061 if transport == "tls" else 5060)
    sub = Subscription(link, one["domain"], "101-desk", one["pw"], target, event)
    first = sub.told(link)
    to = place(sub.contact)
    check(f"{name}: subscribed, told to renew on the same address, port and transport",
          code(sub.answer) in ("200", "202") and "active" in first and to == (host, 5061 if transport == "tls" else 5060, transport),
          f"{code(sub.answer)}, {first}, {sub.contact}")
    if not to:
        return None
    sub.uri = sub.contact
    try:
        again = Link(to[2], to[0], to[1])
        answer = sub.send(again, 600)
        check(f"{name}: renewed there on a new connection, and told the state there", code(answer) in ("200", "202") and "active" in sub.told(again), code(answer))
        answer = sub.send(again, 0)
        check(f"{name}: ended there", code(answer) in ("200", "202") and "terminated" in sub.told(again), code(answer))
    except OSError as e:
        check(f"{name}: renewed there on a new connection, and told the state there", False, repr(e))


SETUP = '''
alias QPBX.Core
a = {:system, "subscription-renewal"}
{:ok, plan} = Core.create_plan(%{name: "sub-RUN", max_extensions: 5, allowed_destination_classes: ["local"]}, a)
made = for slug <- ~w(SLUGS) do
  {:ok, t} = Core.create_tenant(%{name: slug, slug: slug, plan_id: plan.id, timezone: "Asia/Jerusalem"}, a)
  {:ok, u} = Core.create_user(t, %{email: slug <> "@x.test", name: "A"}, "tenant_admin", a)
  s = Core.scope_for(u)
  {:ok, e} = Core.create_extension(s, %{number: "101", name: "Ext 101"}, a)
  {:ok, _} = Core.create_extension(s, %{number: "102", name: "Ext 102"}, a)
  {:ok, _, pw} = Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, a)
  %{domain: t.sip_domain, pw: pw}
end
IO.puts("JSON" <> Jason.encode!(made))
'''.replace("RUN", RUN).replace("SLUGS", " ".join(SLUGS))
CLEANUP = f'''
a = {{:system, "subscription-renewal"}}
for t <- QPBX.Core.list_tenants(), t.slug in ~w({" ".join(SLUGS)}), do: QPBX.Core.delete_tenant(t, a)
for p <- QPBX.Core.list_plans(), p.name == "sub-{RUN}", do: QPBX.Repo.delete!(p)
IO.puts("JSON1")
'''

one, two = app(SETUP)
try:
    time.sleep(8)  # Kamailio reloads domains and credentials
    for host in sys.argv[1:3]:
        for transport in ("udp", "tcp", "tls"):
            renews((host, transport), "message-summary", "101-desk")
            renews((host, transport), "dialog", "102")

    # Another company's phone that knows everything about a subscription but its password.
    link = Link("tcp", VM, 5060)
    sub = Subscription(link, one["domain"], "101-desk", one["pw"], "102", "dialog")
    sub.told(link)
    sub.uri, sub.password = sub.contact, two["pw"]
    check("renewed with another password: refused", code(sub.send(link, 0)) in ("401", "407", "403"))
    sub.domain, sub.password = two["domain"], two["pw"]
    answer = sub.send(link, 600)
    said = sub.told(link, 2)
    check("renewed with another company's login: refused, nothing told", code(answer) == "403" and not said, f"{code(answer)}, {said}")
    # Not in any subscription: only addresses of its own company.
    sub = Subscription(link, one["domain"], "101-desk", one["pw"], "102", "dialog")
    sub.to, sub.uri = f"<sip:102@{two['domain']}>", f"sip:102@{two['domain']}"
    check("a new subscription at another company's address: refused", code(sub.send(link, 600)) == "403")
finally:
    app(CLEANUP)

failed = results.count(False)
print(f"\n{len(results) - failed} passed, {failed} failed.")
sys.exit(1 if failed else 0)

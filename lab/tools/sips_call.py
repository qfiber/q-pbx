#!/usr/bin/env python3
"""Lab tool: a phone over TLS that uses sips: URIs, as Grandstream phones do: registers, calls
*43 (the echo test), sends the ACK along the Record-Route, then hangs up. Prints "REGISTER <code>",
"200 OK received <n> time(s)" (more than once: the ACK never reached FreeSWITCH, the call would
drop at 32 s) and "BYE -> <reply>".
usage: sips_call.py <server-ip> <user> <domain> <password>"""

import hashlib
import random
import re
import socket
import ssl
import sys
import time

server, user, domain, password = sys.argv[1:5]
ctx = ssl.create_default_context()
ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
s = ctx.wrap_socket(socket.create_connection((server, 5061), timeout=5))
lip, lport = s.getsockname()[:2]
buf = b""


def md5(x):
    return hashlib.md5(x.encode()).hexdigest()


def read_msg(t):
    global buf
    s.settimeout(t)
    while True:
        if b"\r\n\r\n" in buf:
            h, r = buf.split(b"\r\n\r\n", 1)
            m = re.search(rb"(?im)^content-length:\s*(\d+)", h)
            n = int(m.group(1)) if m else 0
            if len(r) >= n:
                buf = r[n:]
                return (h + b"\r\n\r\n" + r[:n]).decode(errors="replace")
        try:
            c = s.recv(65535)
        except (socket.timeout, ssl.SSLError):
            return None
        if not c:
            return None
        buf += c


def hdr(m, n):
    x = re.search(rf"(?im)^{n}:\s*(.*)$", m)
    return x.group(1).strip() if x else ""


def allh(m, n):
    return [v.strip() for v in re.findall(rf"(?im)^{n}:\s*(.*)$", m)]


def br():
    return f"z9hG4bK{random.getrandbits(32):x}"


D = f"{domain}:5061"
tag = f"{random.getrandbits(32):x}"


def digest(ch, method, uri):
    realm, nonce = re.search(r'realm="([^"]+)"', ch).group(1), re.search(r'nonce="([^"]+)"', ch).group(1)
    resp = md5(f"{md5(f'{user}:{realm}:{password}')}:{nonce}:{md5(f'{method}:{uri}')}")
    return f'username="{user}", realm="{realm}", nonce="{nonce}", uri="{uri}", response="{resp}", algorithm=MD5'


# REGISTER
cid = f"{random.getrandbits(64):x}@lab"


def reg(cseq, auth=""):
    s.sendall(
        (
            f"REGISTER sips:{D} SIP/2.0\r\nVia: SIP/2.0/TLS {lip}:{lport};branch={br()};rport;alias\r\nFrom: <sips:{user}@{D}>;tag={tag}\r\n"
            f"To: <sips:{user}@{D}>\r\nCall-ID: {cid}\r\nCSeq: {cseq} REGISTER\r\nContact: <sips:{user}@{lip}:{lport};transport=tls>\r\n"
            f"Expires: 300\r\nMax-Forwards: 70\r\n{auth}Content-Length: 0\r\n\r\n"
        ).encode()
    )
    return read_msg(5)


r = reg(1)
if r and " 401 " in r.split("\r\n")[0]:
    r = reg(2, f"Authorization: Digest {digest(hdr(r, 'WWW-Authenticate'), 'REGISTER', f'sips:{D}')}\r\n")
print("REGISTER", r.split(" ")[1] if r else None)
# INVITE sips:*43
cid2 = f"{random.getrandbits(64):x}@lab"
target = f"sips:*43@{D}"
sdp = f"v=0\r\no=- 1 1 IN IP4 {lip}\r\ns=-\r\nc=IN IP4 {lip}\r\nt=0 0\r\nm=audio 7200 RTP/AVP 0 8\r\na=rtpmap:0 PCMU/8000\r\na=rtpmap:8 PCMA/8000\r\n"


def invite(cseq, auth=""):
    s.sendall(
        (
            f"INVITE {target} SIP/2.0\r\nVia: SIP/2.0/TLS {lip}:{lport};branch={br()};rport;alias\r\nFrom: <sips:{user}@{D}>;tag={tag}\r\n"
            f"To: <{target}>\r\nCall-ID: {cid2}\r\nCSeq: {cseq} INVITE\r\nContact: <sips:{user}@{lip}:{lport};transport=tls>\r\nMax-Forwards: 70\r\n"
            f"{auth}Content-Type: application/sdp\r\nContent-Length: {len(sdp)}\r\n\r\n{sdp}"
        ).encode()
    )


invite(1)
ok, oks, cseq = None, 0, 1
end = time.time() + 15
while time.time() < end:
    m = read_msg(1)
    if not m:
        continue
    first = m.split("\r\n")[0]
    if " 407 " in first or " 401 " in first:
        s.sendall(
            (
                f"ACK {target} SIP/2.0\r\nVia: {allh(m, 'Via')[0]}\r\nFrom: {hdr(m, 'From')}\r\nTo: {hdr(m, 'To')}\r\nCall-ID: {cid2}\r\nCSeq: {cseq} ACK\r\nContent-Length: 0\r\n\r\n"
            ).encode()
        )
        cseq = 2
        invite(2, f"Proxy-Authorization: Digest {digest(hdr(m, 'Proxy-Authenticate') or hdr(m, 'WWW-Authenticate'), 'INVITE', target)}\r\n")
    elif " 200 " in first and "INVITE" in hdr(m, "CSeq"):
        oks += 1
        if ok is None:
            ok = m
            print("200 OK Contact:", hdr(m, "Contact"))
            routes = list(reversed(allh(m, "Record-Route")))
            contact = re.search(r"<([^>]+)>", hdr(m, "Contact")).group(1)
            rt = "".join(f"Route: {r}\r\n" for r in ", ".join(routes).split(", "))
            dlg = f"From: <sips:{user}@{D}>;tag={tag}\r\nTo: {hdr(m, 'To')}\r\nCall-ID: {cid2}\r\n"
            s.sendall(
                (
                    f"ACK {contact} SIP/2.0\r\nVia: SIP/2.0/TLS {lip}:{lport};branch={br()};rport;alias\r\n{rt}{dlg}CSeq: {cseq} ACK\r\nMax-Forwards: 70\r\nContent-Length: 0\r\n\r\n"
                ).encode()
            )
            end = time.time() + 6
print("200 OK received", oks, "time(s)", "(ACK lost)" if oks > 1 else "(ACK delivered)")
if ok:
    s.sendall(
        (
            f"BYE {contact} SIP/2.0\r\nVia: SIP/2.0/TLS {lip}:{lport};branch={br()};rport;alias\r\n{rt}{dlg}CSeq: {cseq + 1} BYE\r\nMax-Forwards: 70\r\nContent-Length: 0\r\n\r\n"
        ).encode()
    )
    t = time.time() + 5
    while time.time() < t:
        m = read_msg(1)
        if m and "BYE" in hdr(m, "CSeq"):
            print("BYE ->", m.split("\r\n")[0])
            break

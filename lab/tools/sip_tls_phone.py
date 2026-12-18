#!/usr/bin/env python3
"""Lab tool: a phone over SIP TLS (IPv4 or IPv6) that registers with digest auth and answers
one call on its own connection (SIPp's TLS client fails the handshake on Debian 13).
Prints "REGISTERED <code>", "OFFER srtp" or "OFFER plain" for the call's SDP (a=crypto or not)
and, when it was answered and hung up, "ANSWERED". With --srtp it answers with SRTP (a=crypto).
usage: sip_tls_phone.py <server-ip> <user> <domain> <password> [seconds-to-wait] [--srtp] [-v]"""
import base64
import os
import hashlib
import random
import re
import socket
import ssl
import sys
import time

server, user, domain, password = sys.argv[1:5]
wait = float(sys.argv[5]) if len(sys.argv) > 5 and not sys.argv[5].startswith("-") else 20
fam = socket.AF_INET6 if ":" in server else socket.AF_INET
ctx = ssl.create_default_context()
ctx.minimum_version = ssl.TLSVersion.TLSv1_2
ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE  # the lab's own certificate
raw = socket.socket(fam, socket.SOCK_STREAM)
raw.settimeout(5)
raw.connect((server, 5061))
s = ctx.wrap_socket(raw)
lip, lport = s.getsockname()[:2]
host = f"[{lip}]" if ":" in lip else lip
call_id, tag = f"{random.getrandbits(64):x}@lab", f"{random.getrandbits(32):x}"
buf = b""


def md5(x): return hashlib.md5(x.encode()).hexdigest()


def read_msg(timeout):
    """One SIP message from the stream (headers and body), or None."""
    global buf
    s.settimeout(timeout)
    while True:
        if b"\r\n\r\n" in buf:
            head, rest = buf.split(b"\r\n\r\n", 1)
            m = re.search(rb"(?im)^content-length:\s*(\d+)", head)
            n = int(m.group(1)) if m else 0
            if len(rest) >= n:
                buf = rest[n:]
                return (head + b"\r\n\r\n" + rest[:n]).decode(errors="replace")
        try:
            chunk = s.recv(65535)
        except (socket.timeout, ssl.SSLError):
            return None
        if not chunk:
            return None
        buf += chunk


def hdr(msg, name):
    m = re.search(rf"(?im)^{name}:\s*(.*)$", msg)
    return m.group(1).strip() if m else ""


def all_hdr(msg, name):
    return [v.strip() for v in re.findall(rf"(?im)^{name}:\s*(.*)$", msg)]


def register(cseq, auth=""):
    s.sendall((f"REGISTER sip:{domain} SIP/2.0\r\nVia: SIP/2.0/TLS {host}:{lport};branch=z9hG4bK{random.getrandbits(32):x};rport\r\n"
               f"From: <sip:{user}@{domain}>;tag={tag}\r\nTo: <sip:{user}@{domain}>\r\nCall-ID: {call_id}\r\nCSeq: {cseq} REGISTER\r\n"
               f"Contact: <sip:{user}@{host}:{lport};transport=tls>\r\nExpires: 300\r\nMax-Forwards: 70\r\n{auth}Content-Length: 0\r\n\r\n").encode())
    return read_msg(5)


reply = register(1)
if reply and " 401 " in reply.split("\r\n", 1)[0]:
    ch = hdr(reply, "WWW-Authenticate")
    realm, nonce = re.search(r'realm="([^"]+)"', ch).group(1), re.search(r'nonce="([^"]+)"', ch).group(1)
    uri = f"sip:{domain}"
    resp = md5(f"{md5(f'{user}:{realm}:{password}')}:{nonce}:{md5(f'REGISTER:{uri}')}")
    auth = f'Authorization: Digest username="{user}", realm="{realm}", nonce="{nonce}", uri="{uri}", response="{resp}", algorithm=MD5\r\n'
    reply = register(2, auth)
code = reply.split(" ", 2)[1] if reply else "none"
print(f"REGISTERED {code}", flush=True)
if code != "200":
    sys.exit(1)

# Wait for a call on this connection: ring, answer with G.711, then the ACK and the BYE.
deadline, answered = time.time() + wait, False
while time.time() < deadline:
    msg = read_msg(max(0.1, deadline - time.time()))
    if msg is None:
        continue
    first = msg.split("\r\n", 1)[0]
    if "-v" in sys.argv:
        print("<<", first, file=sys.stderr, flush=True)
    if first.startswith("INVITE"):
        common = "".join(f"Via: {v}\r\n" for v in all_hdr(msg, "Via")) + "".join(f"Record-Route: {v}\r\n" for v in all_hdr(msg, "Record-Route"))
        common += f"From: {hdr(msg, 'From')}\r\nTo: {hdr(msg, 'To')};tag={tag}a\r\nCall-ID: {hdr(msg, 'Call-ID')}\r\nCSeq: {hdr(msg, 'CSeq')}\r\n"
        fam_sdp = "IP6" if ":" in lip else "IP4"
        print("OFFER " + ("srtp" if "a=crypto:" in msg else "plain"), flush=True)
        sdp = f"v=0\r\no=- 1 1 IN {fam_sdp} {lip}\r\ns=-\r\nc=IN {fam_sdp} {lip}\r\nt=0 0\r\nm=audio 7100 RTP/AVP 8 0\r\na=rtpmap:8 PCMA/8000\r\na=rtpmap:0 PCMU/8000\r\n"
        if "--srtp" in sys.argv:
            key = base64.b64encode(os.urandom(30)).decode()
            sdp += f"a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:{key}\r\n"
        s.sendall(f"SIP/2.0 180 Ringing\r\n{common}Contact: <sip:{user}@{host}:{lport};transport=tls>\r\nContent-Length: 0\r\n\r\n".encode())
        s.sendall((f"SIP/2.0 200 OK\r\n{common}Contact: <sip:{user}@{host}:{lport};transport=tls>\r\n"
                   f"Content-Type: application/sdp\r\nContent-Length: {len(sdp)}\r\n\r\n{sdp}").encode())
    elif first.startswith("ACK"):
        answered = True
    elif first.startswith("BYE") or first.startswith("CANCEL"):
        vias = "".join(f"Via: {v}\r\n" for v in all_hdr(msg, "Via"))
        s.sendall((f"SIP/2.0 200 OK\r\n{vias}From: {hdr(msg, 'From')}\r\nTo: {hdr(msg, 'To')}\r\nCall-ID: {hdr(msg, 'Call-ID')}\r\n"
                   f"CSeq: {hdr(msg, 'CSeq')}\r\nContent-Length: 0\r\n\r\n").encode())
        if answered:
            print("ANSWERED", flush=True)
            break
    elif first.startswith("OPTIONS") or first.startswith("NOTIFY"):
        vias = "".join(f"Via: {v}\r\n" for v in all_hdr(msg, "Via"))
        s.sendall((f"SIP/2.0 200 OK\r\n{vias}From: {hdr(msg, 'From')}\r\nTo: {hdr(msg, 'To')}\r\nCall-ID: {hdr(msg, 'Call-ID')}\r\n"
                   f"CSeq: {hdr(msg, 'CSeq')}\r\nContent-Length: 0\r\n\r\n").encode())
s.close()

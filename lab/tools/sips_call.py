#!/usr/bin/env python3
"""Lab tool: a phone over TLS that uses sips: URIs, as Grandstream phones do: registers, calls
*43 (the echo test), sends the ACK along the Record-Route, then hangs up. Prints "REGISTER <code>",
"200 OK received <n> time(s)" (more than once: the ACK never reached FreeSWITCH, the call would
drop at 32 s) and "BYE -> <reply>".
With --srtp the call is encrypted (SRTP, written here and not with FreeSWITCH's library, so both
must follow the standard): it sends a 440 Hz tone for 14 s and prints how many packets came back
whole, how many were forged or broken, and whether the tone came back from the echo test. Needs
python3-cryptography.
usage: sips_call.py <server-ip> <user> <domain> <password> [--srtp]"""

import base64
import hashlib
import hmac
import math
import os
import random
import re
import socket
import ssl
import struct
import sys
import time

SRTP = "--srtp" in sys.argv
if SRTP:
    sys.argv.remove("--srtp")
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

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


class Srtp:
    """One direction of AES_CM_128_HMAC_SHA1_80 (RFC 3711), for calls shorter than 65536 packets."""

    def __init__(self, inline):
        raw = base64.b64decode(inline)
        key, self.salt = raw[:16], int.from_bytes(raw[16:30], "big")
        self.key, self.auth = self.aes(key, self.salt << 16, 16), self.aes(key, (self.salt ^ 1 << 48) << 16, 20)
        self.salt = int.from_bytes(self.aes(key, (self.salt ^ 2 << 48) << 16, 14), "big")

    @staticmethod
    def aes(key, iv, data):
        data = bytes(data) if isinstance(data, int) else data
        return Cipher(algorithms.AES(key), modes.CTR(iv.to_bytes(16, "big"))).encryptor().update(data)

    def crypt(self, head, body):
        seq, ssrc = struct.unpack("!H", head[2:4])[0], struct.unpack("!I", head[8:12])[0]
        return self.aes(self.key, self.salt << 16 ^ ssrc << 64 ^ seq << 16, body)

    def mark(self, packet):
        return hmac.new(self.auth, packet + bytes(4), "sha1").digest()[:10]

    def seal(self, head, body):
        packet = head + self.crypt(head, body)
        return packet + self.mark(packet)

    def open(self, packet):
        """The audio in it, or None when its signature is wrong."""
        if self.mark(packet[:-10]) != packet[-10:]:
            return None
        return self.crypt(packet[:12], packet[12:-10])


def ulaw(x):
    sign, x = (0x80, -x) if x < 0 else (0, x)
    x = min(x, 32635) + 132
    e = x.bit_length() - 8
    return ~(sign | e << 4 | x >> e + 3 & 15) & 255


def linear(u):
    u = ~u & 255
    x = ((u & 15) << 3) + 132 << (u >> 4 & 7)
    return 132 - x if u & 0x80 else x - 132


def share(audio, hz):
    """How much of the audio's energy is at `hz` (0 to 1)."""
    w = 2 * math.pi * hz / 8000
    a, b = (sum(x * f(w * i) for i, x in enumerate(audio)) for f in (math.sin, math.cos))
    return 2 * (a * a + b * b) / (len(audio) * sum(x * x for x in audio) or 1)


def talk(answer, seconds=14):
    """Sends the tone and reads what comes back, both encrypted."""
    port = int(re.search(r"m=audio (\d+)", answer).group(1))
    peer = re.search(r"c=IN IP4 (\S+)", answer).group(1)
    crypto = re.search(r"a=crypto:\d+ AES_CM_128_HMAC_SHA1_80 inline:([\w+/=]+)", answer)
    if not crypto:
        print("SRTP refused")
        return
    out, into = Srtp(my_key), Srtp(crypto.group(1))
    good, bad, audio, start, n = 0, 0, [], time.time(), 0
    while n < seconds * 50:
        pcm = (int(9000 * math.sin(2 * math.pi * 440 * (n * 160 + i) / 8000)) for i in range(160))
        rtp.sendto(out.seal(struct.pack("!BBHII", 128, 0, n, n * 160, 4242), bytes(map(ulaw, pcm))), (peer, port))
        n += 1
        while (left := start + n * 0.02 - time.time()) > 0:
            rtp.settimeout(left)
            try:
                packet = rtp.recv(2048)
            except TimeoutError:
                break
            if packet[1] & 127 != 0:  # RTCP, comfort noise
                continue
            body = into.open(packet)
            good, bad = good + (body is not None), bad + (body is None)
            audio += map(linear, body or b"")
    print(f"SRTP received {good} whole, {bad} broken; the tone at the end: {share(audio[-8000:], 440):.2f}, before it: {share(audio[8000:24000], 440):.2f}")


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
if SRTP:
    rtp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rtp.bind((lip, 0))
    my_key = base64.b64encode(os.urandom(30)).decode()
    sdp = sdp.replace("audio 7200 RTP/AVP 0 8", f"audio {rtp.getsockname()[1]} RTP/SAVP 0").replace("a=rtpmap:8 PCMA/8000\r\n", "")
    sdp += f"a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:{my_key}\r\n"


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
if ok and SRTP:
    talk(ok)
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

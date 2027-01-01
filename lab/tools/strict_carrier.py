#!/usr/bin/env python3
"""Lab tool: a carrier Q-PBX registers with, as strict as RFC 3261 allows (#16, #106), driven by JSON
lines on stdin, one reply line each.

Challenges REGISTER and INVITE. A repeated INVITE needs a higher CSeq, else it is a new call and
challenged again; with "from_account" the From user must be the account; with "srtp" plain audio is
refused (488). Every ACK, CANCEL and BYE must carry the CSeq its INVITE had here (BYE a higher one). An
answered call gets a 440 Hz tone and is listened to. Runs on the lab server, next to `srtp.py`.

usage: strict_carrier.py <ip> <port> <account> <password> [udp|tls [<login> <domain>]]    (tls: cert.pem, key.pem here)

With a login and a domain (#116) the digest's user must be that login, and the account is known at that domain only.

Commands:
  {"cmd": "mode", "mode": answer|busy|ring, "from_account": bool, "srtp": bool}
  {"cmd": "seen"}     what happened since the last "seen": the messages' first lines and CSeq, and
                      "wrong", each broken rule in words
  {"cmd": "contact"}  the registered Contact
  {"cmd": "invite"}   the last accepted INVITE
  {"cmd": "call", "to": NUMBER}   calls the registered Contact; the final status
  {"cmd": "audio"}    of the last answered call: packets heard, "secure", the share of a 400 Hz tone, "ended"
  {"cmd": "bye"}      hangs up the last answered call; the status
"""
import base64
import hashlib
import json
import math
import os
import random
import re
import socket
import ssl
import struct
import sys
import threading
import time

from srtp import Srtp, linear, share, ulaw

IP, PORT, USER, PASSWORD = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
TLS = sys.argv[5:6] == ["tls"]
LOGIN, DOMAIN = sys.argv[6:8] or (USER, None)
VIA = "TLS" if TLS else "UDP"
state = {"mode": "answer", "from_account": False, "srtp": False, "seen": [], "wrong": [], "contact": None, "invite": None, "call": None}
calls = {}  # Call-ID: {"challenged": CSeq, "accepted": CSeq, "tag": ours}
replies = {}  # (Call-ID, CSeq): the final reply


def rnd():
    return f"{random.getrandbits(64):x}"


def hdr(msg, name):
    m = re.search(rf"(?im)^{name}:[ \t]*(.*?)\r?$", msg)
    return m.group(1) if m else ""


def all_hdr(msg, name):
    return re.findall(rf"(?im)^{name}:[ \t]*(.*?)\r?$", msg)


def md5(text):
    return hashlib.md5(text.encode()).hexdigest()


def cseq(msg):
    return int(hdr(msg, "CSeq").split()[0])


def wrong(text):
    state["wrong"].append(text)


def authorized(msg, method):
    given = dict(re.findall(r'(\w+)="?([^",]+)', hdr(msg, "Authorization")))
    want = md5(f"{md5(f'{LOGIN}:strict:{PASSWORD}')}:n0nce:{md5(method + ':' + given.get('uri', ''))}")
    return given.get("username") == LOGIN and given.get("response") == want


class Media:
    """Our side of a call's audio: SRTP when `secure`."""

    def __init__(self, secure):
        self.rtp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.rtp.bind((IP, 0))
        self.key = base64.b64encode(os.urandom(30)).decode() if secure else None
        self.crypto, self.heard, self.audio, self.ended = "1", 0, [], False
        self.dialog = None  # (send, invite or 200 OK, our From, their To, their Contact, routes, CSeq)

    def sdp(self):
        key = f"a=crypto:{self.crypto} AES_CM_128_HMAC_SHA1_80 inline:{self.key}\r\n" if self.key else ""
        return (f"v=0\r\no=- 1 1 IN IP4 {IP}\r\ns=-\r\nc=IN IP4 {IP}\r\nt=0 0\r\nm=audio {self.rtp.getsockname()[1]} "
                f"RTP/{'SAVP' if self.key else 'AVP'} 0\r\na=rtpmap:0 PCMU/8000\r\n{key}")

    def start(self, theirs):
        self.peer = (re.search(r"c=IN IP4 (\S+)", theirs).group(1), int(re.search(r"m=audio (\d+)", theirs).group(1)))
        self.into = self.out = None
        if self.key:
            self.into = Srtp(re.search(r"AES_CM_128_HMAC_SHA1_80 inline:([\w+/=]+)", theirs).group(1))
            self.out = Srtp(self.key)
        threading.Thread(target=self.talk, daemon=True).start()

    def talk(self):
        start = time.time()
        for n in range(60 * 50):
            if self.ended:
                return
            head = struct.pack("!BBHII", 128, 0, n, n * 160, 77)
            body = bytes(ulaw(int(9000 * math.sin(2 * math.pi * 440 * (n * 160 + i) / 8000))) for i in range(160))
            self.rtp.sendto(self.out.seal(head, body) if self.out else head + body, self.peer)
            while (left := start + (n + 1) * 0.02 - time.time()) > 0:
                self.rtp.settimeout(left)
                try:
                    packet = self.rtp.recv(2048)
                except TimeoutError:
                    break
                if packet[1] & 127 == 0:
                    body = self.into.open(packet) if self.into else packet[12:]
                    self.heard += body is not None
                    self.audio += map(linear, body or b"")


def reply(send, req, status, extra="", body="", tag=None):
    to = hdr(req, "To") + (f";tag={tag}" if tag and "tag=" not in hdr(req, "To") else "")
    lines = [f"Via: {v}" for v in all_hdr(req, "Via")] + [f"Record-Route: {r}" for r in all_hdr(req, "Record-Route")]
    lines += [f"From: {hdr(req, 'From')}", f"To: {to}", f"Call-ID: {hdr(req, 'Call-ID')}", f"CSeq: {hdr(req, 'CSeq')}"]
    send(f"SIP/2.0 {status}\r\n" + "\r\n".join(lines) + f"\r\n{extra}Content-Length: {len(body)}\r\n\r\n{body}")


def challenge(send, msg):
    reply(send, msg, "401 Unauthorized", 'WWW-Authenticate: Digest realm="strict", nonce="n0nce", algorithm=MD5\r\n', tag=rnd())


def on_invite(send, msg):
    call = calls.setdefault(hdr(msg, "Call-ID"), {})
    n = cseq(msg)
    branch = hdr(msg, "Via")
    if branch in call.setdefault("branches", []):
        return  # a retransmission
    call["branches"].append(branch)
    call.setdefault("done", []).append(n)
    if not hdr(msg, "Authorization"):
        call["challenged"] = n
        return challenge(send, msg)
    if n <= call.get("challenged", 0):
        wrong(f"INVITE repeated with CSeq {n}")
        return challenge(send, msg)
    if not authorized(msg, "INVITE"):
        wrong("INVITE with a wrong digest")
        return reply(send, msg, "403 Forbidden", tag=rnd())
    if state["from_account"] and f"sip:{USER}@{DOMAIN + '>' if DOMAIN else ''}" not in hdr(msg, "From"):
        wrong(f"From is {hdr(msg, 'From')}")
        return challenge(send, msg)
    secure = "RTP/SAVP" in msg
    if state["srtp"] and not secure:
        wrong("plain audio offered")
        return reply(send, msg, "488 Not Acceptable Here", tag=rnd())
    call.update(accepted=n, tag=rnd(), invite=msg)
    state["invite"] = msg
    if state["mode"] == "busy":
        return reply(send, msg, "486 Busy Here", tag=call["tag"])
    if state["mode"] == "ring":
        return reply(send, msg, "180 Ringing", tag=call["tag"])
    media = state["call"] = call["media"] = Media(secure)
    crypto = re.search(r"a=crypto:(\d+) AES_CM_128_HMAC_SHA1_80 ", msg)
    media.crypto = crypto.group(1) if crypto else "1"
    media.dialog = (send, f"{hdr(msg, 'To')};tag={call['tag']}", hdr(msg, "From"), hdr(msg, "Contact"), all_hdr(msg, "Record-Route"), hdr(msg, "Call-ID"))
    reply(send, msg, "200 OK", f"Contact: <sip:{USER}@{IP}:{PORT};transport={VIA.lower()}>\r\nContent-Type: application/sdp\r\n", media.sdp(), call["tag"])
    media.start(msg)


def handle(send, msg):
    method = msg.split(" ")[0]
    if method == "SIP/2.0":
        if msg.split(" ")[1] >= "200":
            replies[(hdr(msg, "Call-ID"), cseq(msg))] = msg
        return
    if method != "OPTIONS":
        state["seen"].append(f"{msg.split(chr(13))[0]} | {hdr(msg, 'CSeq')}")
    call = calls.get(hdr(msg, "Call-ID"), {})
    if method == "REGISTER":
        if not authorized(msg, "REGISTER"):
            return challenge(send, msg)
        if DOMAIN and not (f"sip:{USER}@{DOMAIN}>" in hdr(msg, "To") and f"sip:{USER}@{DOMAIN}>" in hdr(msg, "From")):
            wrong(f"registers {hdr(msg, 'To')}")
            return reply(send, msg, "404 Not Found", tag=rnd())
        state["contact"] = re.search(r"<([^>]+)>", hdr(msg, "Contact")).group(1)
        state["send"] = send
        reply(send, msg, "200 OK", f"Contact: {hdr(msg, 'Contact')};expires=300\r\n", tag=rnd())
    elif method == "INVITE":
        on_invite(send, msg)
    elif method == "ACK":
        if cseq(msg) not in call.get("done", [cseq(msg)]):
            wrong(f"ACK with CSeq {cseq(msg)}, INVITEs had {call['done']}")
        call["acked"] = cseq(msg)
    elif method == "CANCEL":
        reply(send, msg, "200 OK", tag=call.get("tag"))
        if cseq(msg) != call.get("accepted"):
            wrong(f"CANCEL with CSeq {cseq(msg)}, not {call.get('accepted')}")
        elif "invite" in call:
            reply(send, call["invite"], "487 Request Terminated", tag=call["tag"])
    else:
        if method == "BYE":
            if cseq(msg) <= call.get("accepted", 0):
                wrong(f"BYE with CSeq {cseq(msg)}, not above {call['accepted']}")
                return reply(send, msg, "500 Server Internal Error")
            if state["call"]:
                state["call"].ended = True
        reply(send, msg, "200 OK")


def request(send, method, uri, sender, to, call_id, n, routes=(), body=""):
    """Sends a request and waits for its final reply."""
    lines = [f"Via: SIP/2.0/{VIA} {IP}:{PORT};branch=z9hG4bK{rnd()};rport"] + [f"Route: {r}" for r in routes]
    lines += [f"From: {sender}", f"To: {to}", f"Call-ID: {call_id}", f"CSeq: {n} {method}", "Max-Forwards: 70",
              f"Contact: <sip:{USER}@{IP}:{PORT};transport={VIA.lower()}>"] + (["Content-Type: application/sdp"] if body else [])
    send(f"{method} {uri} SIP/2.0\r\n" + "\r\n".join(lines) + f"\r\nContent-Length: {len(body)}\r\n\r\n{body}")
    for _ in range(0 if method == "ACK" else 200):
        if (call_id, n) in replies:
            return replies.pop((call_id, n))
        time.sleep(0.1)
    return ""


def place(to):
    send, uri, call_id = state["send"], state["contact"], rnd()
    media, sender = Media(state["srtp"]), f"<sip:+15550009999@{IP}>;tag={rnd()}"
    answer = request(send, "INVITE", uri, sender, f"<sip:{to}@{IP}>", call_id, 1, body=media.sdp())
    status = answer.split(" ")[1] if answer else "none"
    if status == "200":
        routes = all_hdr(answer, "Record-Route")[::-1]
        media.dialog = (send, sender, hdr(answer, "To"), hdr(answer, "Contact"), routes, call_id)
        request(send, "ACK", re.search(r"<([^>]+)>", hdr(answer, "Contact")).group(1), sender, hdr(answer, "To"), call_id, 1, routes)
        media.start(answer)
        state["call"] = media
    return {"status": status, "contact": hdr(answer, "Contact")}


def udp():
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((IP, PORT))
    while True:
        data, addr = sock.recvfrom(65535)
        if data.strip():
            guard(lambda text, addr=addr: sock.sendto(text.encode(), addr), data.decode())


def tls():
    server = socket.create_server((IP, PORT))
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain("cert.pem", "key.pem")
    while True:
        threading.Thread(target=connection, args=(ctx, server.accept()[0]), daemon=True).start()


def connection(ctx, raw):
    lock, buf = threading.Lock(), b""
    try:
        sock = ctx.wrap_socket(raw, server_side=True)

        def send(text):
            with lock:
                sock.sendall(text.encode())

        while chunk := sock.recv(65535):
            buf = (buf + chunk).lstrip(b"\r\n")
            while b"\r\n\r\n" in buf:
                head, rest = buf.split(b"\r\n\r\n", 1)
                n = int(hdr(head.decode() + "\r\n", "Content-Length") or 0)
                if len(rest) < n:
                    break
                buf = rest[n:]
                guard(send, head.decode() + "\r\n\r\n" + rest[:n].decode())
    except OSError:
        pass


def guard(send, msg):
    try:
        handle(send, msg)
    except Exception as ex:  # report, keep serving
        wrong(f"the simulator failed: {ex!r}")


def command(c):
    if c["cmd"] == "mode":
        state.update({k: v for k, v in c.items() if k != "cmd"})
        return {"status": "ok"}
    if c["cmd"] == "seen":
        out = {"seen": state["seen"], "wrong": state["wrong"]}
        state.update(seen=[], wrong=[])
        return out
    if c["cmd"] in ("contact", "invite"):
        return {c["cmd"]: state[c["cmd"]]}
    if c["cmd"] == "call":
        return place(c["to"])
    call = state["call"]
    if c["cmd"] == "audio":
        return {"heard": call.heard, "secure": bool(call.key), "ended": call.ended,
                "tone": round(share(call.audio[-8000:], 400), 2) if call.audio else 0}
    if c["cmd"] == "bye":
        call.ended = True
        send, sender, to, contact, routes, call_id = call.dialog
        uri = re.search(r"<([^>]+)>", contact).group(1)
        return {"status": (request(send, "BYE", uri, sender, to, call_id, 500, routes).split(" ") + ["none"] * 2)[1]}
    return {"error": "unknown command"}


threading.Thread(target=tls if TLS else udp, daemon=True).start()
for line in sys.stdin:
    try:
        out = command(json.loads(line))
    except Exception as ex:  # report, keep serving
        out = {"error": repr(ex)}
    print(json.dumps(out), flush=True)

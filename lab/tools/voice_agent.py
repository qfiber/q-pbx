#!/usr/bin/env python3
"""Lab tool: an AI voice agent's SIP side (#68), driven by JSON lines on stdin, one reply line each.

Listens for SIP over TLS on an address, answers calls with encrypted audio (SRTP, PCMU): sends a 440 Hz
tone and measures what it hears. Its answers name an inside address as their Contact, which Q-PBX must
not follow. Runs on the lab server, next to `srtp.py`. Needs python3-cryptography.

usage: voice_agent.py <ip> <port>     certificates: <name>.pem and <name>.key in the current folder

Commands:
  {"cmd": "mode", "mode": M, "certs": [NAME, ...], "login": [USER, PASSWORD] or null}
        M: answer | refuse (486) | redirect (302, to an outside number) | silent; certs: the one each new connection gets, the last repeated
  {"cmd": "seen"}              INVITEs received since the last "seen", and connections made
  {"cmd": "call"}              the last call: acked, ended, packets heard whole and broken, the share
                               of a 400 Hz tone in the last second heard
  {"cmd": "refer", "to": URI}  sends its caller to URI; the reply's status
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

IP, PORT = sys.argv[1], int(sys.argv[2])
state = {"mode": "answer", "certs": ["good"], "login": None, "seen": [], "connections": 0, "call": None}


def rnd():
    return f"{random.getrandbits(64):x}"


def hdr(msg, name):
    m = re.search(rf"(?im)^{name}:\s*(.*?)\r?$", msg)
    return m.group(1) if m else ""


def all_hdr(msg, name):
    return re.findall(rf"(?im)^{name}:\s*(.*?)\r?$", msg)


def md5(text):
    return hashlib.md5(text.encode()).hexdigest()


class Call:
    """An answered call: its dialog, and its audio both ways."""

    def __init__(self, conn, invite):
        self.conn, self.invite, self.tag = conn, invite, rnd()
        self.acked = self.ended = False
        self.whole, self.broken, self.audio, self.replies = 0, 0, [], {}
        self.rtp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.rtp.bind((IP, 0))
        self.key = base64.b64encode(os.urandom(30)).decode()
        self.peer = (re.search(r"c=IN IP4 (\S+)", invite).group(1), int(re.search(r"m=audio (\d+)", invite).group(1)))
        theirs = re.search(r"a=crypto:(\d+) AES_CM_128_HMAC_SHA1_80 inline:([\w+/=]+)", invite)
        self.crypto, self.into, self.out = theirs.group(1), Srtp(theirs.group(2)), Srtp(self.key)

    def sdp(self):
        return (f"v=0\r\no=- 1 1 IN IP4 {IP}\r\ns=-\r\nc=IN IP4 {IP}\r\nt=0 0\r\nm=audio {self.rtp.getsockname()[1]} RTP/SAVP 0\r\n"
                f"a=rtpmap:0 PCMU/8000\r\na=crypto:{self.crypto} AES_CM_128_HMAC_SHA1_80 inline:{self.key}\r\n")

    def talk(self):
        start = time.time()
        for n in range(60 * 50):
            if self.ended:
                return
            pcm = (int(9000 * math.sin(2 * math.pi * 440 * (n * 160 + i) / 8000)) for i in range(160))
            self.rtp.sendto(self.out.seal(struct.pack("!BBHII", 128, 0, n, n * 160, 77), bytes(map(ulaw, pcm))), self.peer)
            while (left := start + (n + 1) * 0.02 - time.time()) > 0:
                self.rtp.settimeout(left)
                try:
                    packet = self.rtp.recv(2048)
                except TimeoutError:
                    break
                if packet[1] & 127 == 0:
                    body = self.into.open(packet)
                    self.whole, self.broken = self.whole + (body is not None), self.broken + (body is None)
                    self.audio += map(linear, body or b"")

    def refer(self, to):
        uri = re.search(r"<([^>]+)>", hdr(self.invite, "Contact")).group(1)
        routes = "".join(f"Route: {r}\r\n" for r in all_hdr(self.invite, "Record-Route"))
        cseq = random.randrange(1, 9999)
        self.conn.send(f"REFER {uri} SIP/2.0\r\nVia: SIP/2.0/TLS {IP}:{PORT};branch=z9hG4bK{rnd()};rport\r\n{routes}"
                       f"From: {hdr(self.invite, 'To')};tag={self.tag}\r\nTo: {hdr(self.invite, 'From')}\r\nCall-ID: {hdr(self.invite, 'Call-ID')}\r\n"
                       f"CSeq: {cseq} REFER\r\nMax-Forwards: 70\r\nContact: <sip:agent@{IP}:{PORT};transport=tls>\r\nRefer-To: <{to}>\r\n")
        for _ in range(50):
            if str(cseq) in self.replies:
                return self.replies[str(cseq)]
            time.sleep(0.1)
        return "none"


class Conn:
    """One TLS connection from Q-PBX (its certificate check, or Kamailio)."""

    def __init__(self, sock):
        self.sock, self.lock = sock, threading.Lock()

    def send(self, head, body=""):
        with self.lock:
            self.sock.sendall(f"{head}Content-Length: {len(body)}\r\n\r\n{body}".encode())

    def reply(self, req, status, extra="", body="", tag=None):
        to = hdr(req, "To") + (f";tag={tag}" if tag and "tag=" not in hdr(req, "To") else "")
        lines = [f"Via: {v}" for v in all_hdr(req, "Via")] + [f"Record-Route: {r}" for r in all_hdr(req, "Record-Route")]
        lines += [f"From: {hdr(req, 'From')}", f"To: {to}", f"Call-ID: {hdr(req, 'Call-ID')}", f"CSeq: {hdr(req, 'CSeq')}"]
        self.send(f"SIP/2.0 {status}\r\n" + "\r\n".join(lines) + f"\r\n{extra}", body)

    def serve(self):
        buf = b""
        while chunk := self.sock.recv(65535):
            buf += chunk
            while b"\r\n\r\n" in buf:
                head, rest = buf.split(b"\r\n\r\n", 1)
                n = int(hdr(head.decode() + "\r\n", "Content-Length") or 0)
                if len(rest) < n:
                    break
                buf = rest[n:]
                self.handle(head.decode() + "\r\n\r\n" + rest[:n].decode())

    def handle(self, msg):
        method, call = msg.split(" ")[0], state["call"]
        ours = call and hdr(call.invite, "Call-ID") == hdr(msg, "Call-ID")
        if method == "SIP/2.0":
            if ours:
                call.replies[hdr(msg, "CSeq").split()[0]] = msg.split(" ")[1]
        elif method == "INVITE":
            self.invited(msg)
        elif method == "ACK":
            if ours:
                call.acked = True
        else:
            if method == "BYE" and ours:
                call.ended = True
            self.reply(msg, "200 OK")

    def invited(self, msg):
        if state["login"] and not self.login(msg):
            self.reply(msg, "401 Unauthorized", 'WWW-Authenticate: Digest realm="agent", nonce="n0nce", algorithm=MD5\r\n', tag=rnd())
            return
        state["seen"].append(msg)
        if state["mode"] == "refuse":
            self.reply(msg, "486 Busy Here", tag=rnd())
        elif state["mode"] == "redirect":
            self.reply(msg, "302 Moved", f"Contact: <sip:+972501230068@{IP}:{PORT}>\r\n", tag=rnd())
        elif state["mode"] == "answer":
            call = state["call"] = Call(self, msg)
            self.reply(msg, "200 OK", "Contact: <sip:agent@10.9.9.9:5099;transport=tls>\r\nContent-Type: application/sdp\r\n", call.sdp(), call.tag)
            threading.Thread(target=call.talk, daemon=True).start()

    @staticmethod
    def login(msg):
        given = dict(re.findall(r'(\w+)="?([^",]+)', hdr(msg, "Authorization")))
        user, password = state["login"]
        want = md5(f"{md5(f'{user}:agent:{password}')}:n0nce:{md5('INVITE:' + given.get('uri', ''))}")
        return given.get("username") == user and given.get("response") == want


def accept(listener):
    while True:
        sock, _ = listener.accept()
        certs = state["certs"]
        name = certs.pop(0) if len(certs) > 1 else certs[0]
        state["connections"] += 1
        threading.Thread(target=connection, args=(sock, name), daemon=True).start()


def connection(sock, cert):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(f"{cert}.pem", f"{cert}.key")
    try:
        Conn(ctx.wrap_socket(sock, server_side=True)).serve()
    except OSError:  # a refused certificate, a closed connection
        pass


def handle(c):
    if c["cmd"] == "mode":
        state.update(mode=c["mode"], certs=c["certs"], login=c.get("login"))
        return {"status": "ok"}
    if c["cmd"] == "seen":
        seen, n = state["seen"], state["connections"]
        state.update(seen=[], connections=0)
        return {"seen": seen, "connections": n}
    call = state["call"]
    if c["cmd"] == "refer":
        return {"status": call.refer(c["to"])}
    if c["cmd"] == "call":
        return {"acked": call.acked, "ended": call.ended, "whole": call.whole, "broken": call.broken,
                "tone": round(share(call.audio[-8000:], 400), 2) if call.audio else 0}
    return {"error": "unknown command"}


server = socket.create_server((IP, PORT))
threading.Thread(target=accept, args=(server,), daemon=True).start()
for line in sys.stdin:
    try:
        out = handle(json.loads(line))
    except Exception as ex:  # report, keep serving
        out = {"error": repr(ex)}
    print(json.dumps(out), flush=True)

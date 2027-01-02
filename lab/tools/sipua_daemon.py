#!/usr/bin/env python3
"""Lab SIP endpoints, driven by JSON lines on stdin (one reply line each on stdout).

Phones register with digest auth, place calls (answering 401/407), and answer incoming calls in
a chosen way; carriers answer OPTIONS and treat incoming INVITEs the same way. Every endpoint
records the INVITEs it receives. Runs on the lab server so each endpoint can have its own
loopback address (Kamailio tells carriers from phones by source address); with an address as
argument, from anywhere against the Kamailio there.

Commands:
  {"cmd": "phone", "name": N, "ip": IP, "user": U, "domain": D, "password": P, "mode": M,
   "contact_ip": PRIVATE}                         contact_ip: registers as a phone behind NAT
  {"cmd": "carrier", "name": N, "ip": IP, "port": PORT, "mode": M}
  {"cmd": "unregister", "name": N}                REGISTER with Expires: 0
  {"cmd": "register", "name": N}                  REGISTER again (same address and port)
  {"cmd": "answer", "name": N}                    answers the calls ringing on N (mode ring)
  {"cmd": "ringing", "name": N}                   how many calls ring on N now (cancelled ones do not)
  {"cmd": "decline", "name": N}                   refuses the calls ringing on N (486)
  {"cmd": "mode", "name": N, "mode": M}          M: answer | busy | ring | 503 | silent | answer_bye | answer_late | auto | g711
                                                 (silent: answers nothing, a lost NAT mapping;
                                                 answer_bye: answers, hangs up 2 s later;
                                                 answer_late: answers after 8 s;
                                                 auto: answers when Call-Info asks for it, else rings;
                                                 g711: refuses with 488 when offered neither PCMU nor PCMA)
  {"cmd": "call", "from": N, "to": NUMBER, "hold": bool, "wait": SECONDS,
   "display": NAME, "ruri": USER}                the caller's name; U+DCXX in it sends the byte XX; the request
                                                 line's user when it is not NUMBER (a carrier calling a registration)
  {"cmd": "reinvite", "dialog": ID}              the same audio offered again inside the call (on a call N made)
  {"cmd": "bye", "dialog": ID}                   (ID of a call N answered: N)
  {"cmd": "seen", "name": N}                     INVITEs received since the last "seen"
  (call and seen also give the other side's "contact", "record_route" and, call, "audio" address)
  {"cmd": "subscribe", "from": N, "target": EXT, "event": dialog|presence|message-summary}
  {"cmd": "notifies", "name": N}                 NOTIFYs received (event, state) since the last call
  {"cmd": "audio", "dialog": ID, "seconds": S}   sends a 400 Hz tone (PCMU) on an answered call
                                                 (ID of a call N answered: N)
  {"cmd": "heard", "name": N}                    loud RTP packets (20 ms each) N got since the last "heard"
  {"cmd": "dtmf", "dialog": ID, "digits": "12#"} sends keypad digits (RFC 4733 telephone-events)
"""
import hashlib
import json
import math
import queue
import random
import re
import socket
import struct
import sys
import threading
import time

KAMAILIO = (sys.argv[1] if len(sys.argv) > 1 else "127.0.0.1", 5060)
def md5(s):
    return hashlib.md5(s.encode()).hexdigest()
def rnd(bits=32):
    return format(random.getrandbits(bits), "x")
endpoints, dialogs, media = {}, {}, {}


def hdr(msg, name):
    m = re.search(rf"^{name}:\s*(.*?)\r?$", msg, re.M | re.I)
    return m.group(1).strip() if m else None


def all_hdr(msg, name):
    return [v.strip() for v in re.findall(rf"^{name}:\s*(.*?)\r?$", msg, re.M | re.I)]


CODECS = {"opus": ("96", "opus/48000/2"), "pcmu": ("0", "PCMU/8000"), "pcma": ("8", "PCMA/8000"), "g722": ("9", "G722/8000")}


def sdp(ip, port, codecs=("pcmu", "pcma"), crypto=False):
    pts = " ".join(CODECS[c][0] for c in codecs)
    maps = "".join(f"a=rtpmap:{CODECS[c][0]} {CODECS[c][1]}\r\n" for c in codecs)
    key = "a=crypto:1 AES_CM_128_HMAC_SHA1_80 inline:" + "QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVphYmNk\r\n" if crypto else ""
    return (f"v=0\r\no=- 1 1 IN IP4 {ip}\r\ns=-\r\nc=IN IP4 {ip}\r\nt=0 0\r\n"
            f"m=audio {port} RTP/AVP {pts} 101\r\n{maps}a=rtpmap:101 telephone-event/8000\r\n"
            f"a=fmtp:101 0-16\r\na=sendrecv\r\n{key}")


def ulaw(sample):
    """16-bit linear sample to G.711 mu-law."""
    sign = 0x80 if sample < 0 else 0
    sample = min(abs(sample), 32635) + 132
    exp = max(0, min(7, int(math.log2(sample >> 7)) if sample >> 7 else 0))
    mant = (sample >> (exp + 3)) & 0x0F
    return ~(sign | (exp << 4) | mant) & 0xFF


TONE = bytes(ulaw(int(8000 * math.sin(2 * math.pi * 400 * n / 8000))) for n in range(160))


class Rtp:
    """Our side of a call's media: sequence, timestamp, SSRC; sends to the far end's address."""
    def __init__(self, sock, addr):
        self.sock, self.addr = sock, addr
        self.seq, self.ts, self.ssrc = random.randint(0, 9999), random.randint(0, 99999), random.getrandbits(32)

    def packet(self, pt, payload, marker=False, advance=True):
        hdr_ = struct.pack("!BBHII", 0x80, (0x80 if marker else 0) | pt, self.seq & 0xFFFF, self.ts & 0xFFFFFFFF, self.ssrc)
        self.sock.sendto(hdr_ + payload, self.addr)
        self.seq += 1
        if advance:
            self.ts += 160

    def audio(self, seconds):
        for _ in range(int(seconds * 50)):
            self.packet(0, TONE)
            time.sleep(0.02)

    def dtmf(self, digits):
        codes = {**{str(d): d for d in range(10)}, "*": 10, "#": 11}
        for d in digits:
            self.audio(0.2)
            ev = codes[d]
            for i in range(1, 9):  # 160 ms of the key, then three end packets
                self.packet(101, struct.pack("!BBH", ev, 10, i * 160), marker=(i == 1), advance=False)
                time.sleep(0.02)
            for _ in range(3):
                self.packet(101, struct.pack("!BBH", ev, 0x80 | 10, 9 * 160), advance=False)
            self.ts += 9 * 160
        self.audio(0.3)


class Endpoint(threading.Thread):
    def __init__(self, name, ip, port, mode, user=None, domain=None, password=None):
        super().__init__(daemon=True)
        self.name, self.ip, self.mode, self.contact_ip, self.display = name, ip, mode, None, ""
        self.user, self.domain, self.password = user, domain, password
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind((ip, port))
        self.port = self.sock.getsockname()[1]
        self.rtp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.rtp.bind((ip, 0))
        self.notify_contact = None
        self.responses, self.seen, self.ringing, self.notifies = queue.Queue(), [], {}, []

    def send(self, msg, addr=KAMAILIO):
        self.sock.sendto(msg.encode(errors="surrogateescape"), addr)

    def reply(self, req, addr, code, reason, extra="", body=""):
        vias = "".join(f"Via: {v}\r\n" for v in all_hdr(req, "Via"))
        rr = "".join(f"Record-Route: {v}\r\n" for v in all_hdr(req, "Record-Route"))
        to = hdr(req, "To")
        if code > 100 and ";tag=" not in to:
            to += ";tag=" + self.tag_for(hdr(req, "Call-ID"))
        ctype = "Content-Type: application/sdp\r\n" if body else ""
        self.send(f"SIP/2.0 {code} {reason}\r\n{vias}{rr}From: {hdr(req, 'From')}\r\nTo: {to}\r\nCall-ID: {hdr(req, 'Call-ID')}\r\n"
                  f"CSeq: {hdr(req, 'CSeq')}\r\n{extra}{ctype}Content-Length: {len(body)}\r\n\r\n{body}", addr)

    def tag_for(self, call_id):
        return md5(call_id + self.name)[:10]

    def run(self):
        while True:
            data, addr = self.sock.recvfrom(65535)
            msg = data.decode(errors="replace")
            if self.mode == "silent":
                continue
            if msg.startswith("SIP/2.0"):
                self.responses.put(msg)
                continue
            method = msg.split(" ", 1)[0]
            if method == "INVITE":
                self.on_invite(msg, addr)
            elif method == "CANCEL":
                self.reply(msg, addr, 200, "OK")
                inv = self.ringing.pop(hdr(msg, "Call-ID"), None)
                if inv:
                    self.reply(inv, addr, 487, "Request Terminated")
            elif method == "NOTIFY":
                self.notifies.append(summarize(msg))
                self.notify_contact = hdr(msg, "Contact")
                self.reply(msg, addr, 200, "OK")
            elif method in ("OPTIONS", "BYE"):
                self.reply(msg, addr, 200, "OK")

    def on_invite(self, msg, addr):
        if ";tag=" in (hdr(msg, "To") or ""):  # re-INVITE inside a dialog
            self.reply(msg, addr, 200, "OK", f"Contact: <sip:{self.name}@{self.ip}:{self.port}>\r\n", sdp(self.ip, self.rtp.getsockname()[1]))
            return
        self.seen.append({"ruri": msg.split(" ")[1], "from": hdr(msg, "From"), "headers": [ln for ln in msg.split("\r\n") if ln.startswith("X-")],
                          "pai": hdr(msg, "P-Asserted-Identity"), "geolocation": hdr(msg, "Geolocation"),
                          "geolocation_routing": hdr(msg, "Geolocation-Routing"), "content_type": hdr(msg, "Content-Type"),
                          "contact": hdr(msg, "Contact"), "record_route": all_hdr(msg, "Record-Route"), "body": msg.partition("\r\n\r\n")[2]})
        self.reply(msg, addr, 100, "Trying")
        if self.mode == "busy":
            self.reply(msg, addr, 486, "Busy Here")
        elif self.mode == "g711" and not re.search(r"^m=audio \d+ \S+ (.* )?[08]\b", msg, re.M):
            self.reply(msg, addr, 488, "Not Acceptable Here")
        elif self.mode == "503":
            self.reply(msg, addr, 503, "Service Unavailable")
        elif self.mode == "ring" or (self.mode == "auto" and "answer-after=0" not in (hdr(msg, "Call-Info") or "")):
            self.reply(msg, addr, 180, "Ringing", f"Contact: <sip:{self.name}@{self.ip}:{self.port}>\r\n")
            self.ringing[hdr(msg, "Call-ID")] = msg
            self.ring_addr = addr
        elif self.mode == "answer_late":
            self.reply(msg, addr, 180, "Ringing", f"Contact: <sip:{self.name}@{self.ip}:{self.port}>\r\n")
            threading.Timer(8, self.pick_up, (msg, addr)).start()
        else:
            self.reply(msg, addr, 180, "Ringing", f"Contact: <sip:{self.name}@{self.ip}:{self.port}>\r\n")
            self.pick_up(msg, addr)
            if self.mode == "answer_bye":
                threading.Timer(2, self.bye_incoming, (msg, addr)).start()

    # Answers an INVITE: the call is then the dialog named after this endpoint.
    def pick_up(self, msg, addr):
        self.reply(msg, addr, 200, "OK", f"Contact: <sip:{self.name}@{self.ip}:{self.port}>\r\n", sdp(self.ip, self.rtp.getsockname()[1]))
        c_ip, m_port = re.search(r"^c=IN IP4 (\S+)", msg, re.M), re.search(r"^m=audio (\d+)", msg, re.M)
        if c_ip and m_port:
            media[self.name] = Rtp(self.rtp, (c_ip.group(1), int(m_port.group(1))))
        self.answered = (msg, addr)

    # Hangs up a call it answered (the called side's BYE).
    def bye_incoming(self, inv, addr):
        uri = re.search(r"<([^>]+)>", hdr(inv, "Contact")).group(1)
        to = hdr(inv, "To") + ";tag=" + self.tag_for(hdr(inv, "Call-ID"))
        routes = "".join(f"Route: {v}\r\n" for v in all_hdr(inv, "Record-Route"))
        self.send(f"BYE {uri} SIP/2.0\r\nVia: SIP/2.0/UDP {self.ip}:{self.port};rport;branch=z9hG4bK{rnd(48)}\r\n"
                  f"Max-Forwards: 70\r\nFrom: {to}\r\nTo: {hdr(inv, 'From')}\r\nCall-ID: {hdr(inv, 'Call-ID')}\r\n"
                  f"CSeq: 1 BYE\r\n{routes}Content-Length: 0\r\n\r\n", addr)

    def heard(self):
        """Loud packets waiting on the RTP socket (PCMU or PCMA), read and dropped."""
        loud = 0
        while True:
            try:
                data = self.rtp.recv(2048, socket.MSG_DONTWAIT)
            except BlockingIOError:
                return loud
            # The exponent bits of G.711: 5 and up is louder than about a tenth of full scale.
            flip = {0: 0xFF, 8: 0x55}.get(data[1] & 0x7F)
            if flip is not None and sum((b ^ flip) >> 4 & 7 >= 5 for b in data[12:]) > 40:
                loud += 1

    # Outgoing requests: wait for the final response to this transaction.
    def final(self, call_id, cseq, wait):
        end = time.time() + wait
        while time.time() < end:
            try:
                r = self.responses.get(timeout=0.2)
            except queue.Empty:
                continue
            if hdr(r, "Call-ID") == call_id and hdr(r, "CSeq").startswith(f"{cseq} ") and int(r.split(" ")[1]) >= 200:
                return r
        return None

    def request(self, method, uri, call_id, cseq, from_tag, to, extra="", body="", branch=None):
        ctype = "Content-Type: application/sdp\r\n" if body else ""
        user = self.user or self.name
        name = f'"{self.display}" ' if self.display else ""
        frm = f"{name}<sip:{user}@{self.domain or self.ip}>;tag={from_tag}"
        self.send(f"{method} {uri} SIP/2.0\r\nVia: SIP/2.0/UDP {self.ip}:{self.port};rport;branch={branch or 'z9hG4bK' + rnd(48)}\r\n"
                  f"Max-Forwards: 70\r\nFrom: {frm}\r\nTo: {to}\r\nCall-ID: {call_id}\r\nCSeq: {cseq} {method}\r\n"
                  f"Contact: <sip:{user}@{self.contact_ip or self.ip}:{self.port}>\r\n{extra}{ctype}Content-Length: {len(body)}\r\n\r\n{body}")
        return frm

    def auth_header(self, resp, method, uri):
        chal = hdr(resp, "WWW-Authenticate") or hdr(resp, "Proxy-Authenticate")
        realm, nonce = re.search(r'realm="([^"]+)"', chal).group(1), re.search(r'nonce="([^"]+)"', chal).group(1)
        ha1, ha2, cn = md5(f"{self.user}:{realm}:{self.password}"), md5(f"{method}:{uri}"), rnd()
        r = md5(f"{ha1}:{nonce}:00000001:{cn}:auth:{ha2}")
        name = "Authorization" if resp.startswith("SIP/2.0 401") else "Proxy-Authorization"
        return (f'{name}: Digest username="{self.user}", realm="{realm}", nonce="{nonce}", uri="{uri}", response="{r}", '
                f'algorithm=MD5, qop=auth, nc=00000001, cnonce="{cn}"\r\n')

    def register(self, expires=600):
        uri, call_id, tag = f"sip:{self.domain}", rnd(64), rnd()
        to = f"<sip:{self.user}@{self.domain}>"
        self.request("REGISTER", uri, call_id, 1, tag, to, f"Expires: {expires}\r\n")
        r = self.final(call_id, 1, 5)
        if r and r.split(" ")[1] in ("401", "407"):
            self.request("REGISTER", uri, call_id, 2, tag, to, f"Expires: {expires}\r\n" + self.auth_header(r, "REGISTER", uri))
            r = self.final(call_id, 2, 5)
        return r.split(" ")[1] if r else "timeout"

    def call(self, to_number, hold, wait, codecs=("pcmu", "pcma"), crypto=False, ruri=None):
        domain = self.domain or "127.0.0.1"
        callee, uri = f"sip:{to_number}@{domain}", f"sip:{ruri or to_number}@{domain}"
        call_id, tag = rnd(64), rnd()
        body = sdp(self.ip, self.rtp.getsockname()[1], codecs, crypto)
        self.last_answer = None
        branch = "z9hG4bK" + rnd(48)
        self.request("INVITE", uri, call_id, 1, tag, f"<{callee}>", body=body, branch=branch)
        r = self.final(call_id, 1, wait)
        cseq = 1
        if r and r.split(" ")[1] in ("401", "407"):
            self.ack_negative(r, uri, call_id, tag, branch)
            cseq, branch = 2, "z9hG4bK" + rnd(48)
            self.request("INVITE", uri, call_id, 2, tag, f"<{callee}>", self.auth_header(r, "INVITE", uri), body, branch=branch)
            r = self.final(call_id, 2, wait)
        if not r:
            return {"status": "timeout"}
        code = r.split(" ")[1]
        self.last_answer = "\r\n".join(ln for ln in r.split("\r\n") if ln.startswith(("m=", "a=rtpmap", "a=crypto")))
        if code != "200":
            self.ack_negative(r, uri, call_id, tag, branch)
            return {"status": code}
        # 2xx: ACK (and later BYE) along the route set (the caller's: reversed), to the far end's Contact.
        routes = "".join(f"Route: {v}\r\n" for v in reversed(all_hdr(r, "Record-Route")))
        target = re.search(r"<([^>]+)>", hdr(r, "Contact")).group(1)
        to = hdr(r, "To")
        self.request("ACK", target, call_id, cseq, tag, to, routes)
        dialog = rnd()
        dialogs[dialog] = (self, target, call_id, cseq + 1, tag, to, routes)
        c_ip = re.search(r"^c=IN IP4 (\S+)", r, re.M)
        m_port = re.search(r"^m=audio (\d+)", r, re.M)
        if c_ip and m_port:
            media[dialog] = Rtp(self.rtp, (c_ip.group(1), int(m_port.group(1))))
        if not hold:
            time.sleep(1)
            self.bye(dialog)
        return {"status": "200", "dialog": dialog, "answer": self.last_answer, "contact": target,
                "record_route": all_hdr(r, "Record-Route"), "audio": c_ip and c_ip.group(1)}

    def subscribe(self, target, event):
        accept = {"dialog": "application/dialog-info+xml", "presence": "application/pidf+xml",
                  "message-summary": "application/simple-message-summary"}[event]
        uri, call_id, tag = f"sip:{target}@{self.domain}", rnd(64), rnd()
        extra = f"Event: {event}\r\nAccept: {accept}\r\nExpires: 600\r\n"
        self.request("SUBSCRIBE", uri, call_id, 1, tag, f"<{uri}>", extra)
        r = self.final(call_id, 1, 5)
        if r and r.split(" ")[1] in ("401", "407"):
            self.request("SUBSCRIBE", uri, call_id, 2, tag, f"<{uri}>", extra + self.auth_header(r, "SUBSCRIBE", uri))
            r = self.final(call_id, 2, 5)
        return r.split(" ")[1] if r else "timeout"

    def ack_negative(self, r, uri, call_id, tag, branch):
        self.request("ACK", uri, call_id, int(hdr(r, "CSeq").split()[0]), tag, hdr(r, "To"), branch=branch)

    def reinvite(self, dialog):
        _, target, call_id, cseq, tag, to, routes = dialogs[dialog]
        self.request("INVITE", target, call_id, cseq, tag, to, routes, sdp(self.ip, self.rtp.getsockname()[1]))
        r = self.final(call_id, cseq, 5)
        dialogs[dialog] = (self, target, call_id, cseq + 1, tag, to, routes)
        if not r or r.split(" ")[1] != "200":
            return {"status": r.split(" ")[1] if r else "timeout"}
        self.request("ACK", target, call_id, cseq, tag, to, routes)
        return {"status": "200", "contact": re.search(r"<([^>]+)>", hdr(r, "Contact")).group(1), "record_route": [],
                "audio": re.search(r"^c=IN IP4 (\S+)", r, re.M).group(1)}

    def bye(self, dialog):
        _, target, call_id, cseq, tag, to, routes = dialogs.pop(dialog)
        self.request("BYE", target, call_id, cseq, tag, to, routes)
        r = self.final(call_id, cseq, 5)
        return r.split(" ")[1] if r else "timeout"


def summarize(msg):
    """(event, state) of a NOTIFY: the dialog state, the presence basic, or Messages-Waiting."""
    body = msg.split("\r\n\r\n", 1)[1] if "\r\n\r\n" in msg else ""
    event = (hdr(msg, "Event") or "").split(";")[0]
    if event == "dialog":
        states = re.findall(r"<state[^>]*>([^<]+)</state>", body)
        direction = re.search(r'direction="([^"]+)"', body)
        state = states[0] if states else "idle"
        return {"event": event, "state": state, "direction": direction.group(1) if direction else None,
                "peer": (re.findall(r"<identity[^>]*>([^<]+)</identity>", body) or [None])[-1]}
    if event == "presence":
        basic = re.search(r"<basic>([^<]+)</basic>", body)
        return {"event": event, "state": basic.group(1) if basic else None}
    waiting = re.search(r"Messages-Waiting:\s*(\w+)", body, re.I)
    return {"event": event, "state": waiting.group(1).lower() if waiting else None}


def handle(c):
    cmd = c["cmd"]
    if cmd == "phone":
        e = Endpoint(c["name"], c["ip"], 0, c.get("mode", "answer"), c["user"], c["domain"], c["password"])
        e.contact_ip = c.get("contact_ip")
        e.start()
        endpoints[c["name"]] = e
        return {"status": e.register()}
    if cmd == "carrier":
        e = Endpoint(c["name"], c["ip"], c["port"], c.get("mode", "answer"))
        e.start()
        endpoints[c["name"]] = e
        return {"status": "ok"}
    if cmd == "unregister":
        return {"status": endpoints[c["name"]].register(0)}
    if cmd == "register":
        return {"status": endpoints[c["name"]].register()}
    if cmd == "answer":
        e = endpoints[c["name"]]
        for call_id in list(e.ringing):
            e.pick_up(e.ringing.pop(call_id), e.ring_addr)
        return {"status": "ok"}
    if cmd == "decline":
        e = endpoints[c["name"]]
        for call_id in list(e.ringing):
            e.reply(e.ringing.pop(call_id), e.ring_addr, 486, "Busy Here")
        return {"status": "ok"}
    if cmd == "ringing":
        return {"ringing": len(endpoints[c["name"]].ringing)}
    if cmd == "mode":
        endpoints[c["name"]].mode = c["mode"]
        return {"status": "ok"}
    if cmd == "call":
        endpoints[c["from"]].display = c.get("display", "")
        return endpoints[c["from"]].call(c["to"], c.get("hold", False), c.get("wait", 30),
                                         tuple(c.get("codecs", ["pcmu", "pcma"])), c.get("crypto", False), c.get("ruri"))
    if cmd == "reinvite":
        return dialogs[c["dialog"]][0].reinvite(c["dialog"])
    if cmd == "audio":
        media[c["dialog"]].audio(c["seconds"])
        return {"status": "ok"}
    if cmd == "dtmf":
        media[c["dialog"]].dtmf(c["digits"])
        return {"status": "ok"}
    if cmd == "bye" and c["dialog"] in endpoints:
        e = endpoints[c["dialog"]]
        e.bye_incoming(*e.answered)
        return {"status": "ok"}
    if cmd == "bye":
        return {"status": dialogs[c["dialog"]][0].bye(c["dialog"])}
    if cmd == "subscribe":
        return {"status": endpoints[c["from"]].subscribe(c["target"], c["event"])}
    if cmd == "notifies":
        e = endpoints[c["name"]]
        n, e.notifies = e.notifies, []
        return {"notifies": n, "contact": e.notify_contact}
    if cmd == "heard":
        return {"heard": endpoints[c["name"]].heard()}
    if cmd == "seen":
        e = endpoints[c["name"]]
        seen, e.seen = e.seen, []
        return {"seen": seen}
    return {"error": "unknown command"}


for line in sys.stdin:
    try:
        out = handle(json.loads(line))
    except Exception as ex:  # report, keep serving
        out = {"error": repr(ex)}
    print(json.dumps(out), flush=True)

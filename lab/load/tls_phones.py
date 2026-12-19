#!/usr/bin/env python3
"""Many SIP phones over TLS from one machine, for the edge load test (copied alone to the
generator by edge_load.py, so it imports nothing of ours).

usage: tls_phones.py <server-ip> <phones-file> [--rate 200] [--every 120] [--seconds 600]

Each phone opens its own TLS connection to <server-ip>:5061, REGISTERs with digest auth and
keeps registering every --every seconds (spread out), answers OPTIONS and NOTIFY with 200 and
INVITE with 486 (counted: a call reached the phone over its connection). Phones start at --rate
a second. Every 10 s one line of JSON on stdout: connected, registered, failures, INVITEs, and
the REGISTER round trip (p50, p99 in ms) since the last line. Runs --seconds after the last
phone started. The phones file has one phone a line: `number domain password`.
"""
import asyncio
import asyncio.sslproto
import hashlib
import json
import random
import re
import resource
import ssl
import sys
import time

# asyncio gives each TLS connection a 256 KB read buffer (3.7 GB at 12,600 phones); SIP
# messages are a few KB.
asyncio.sslproto.SSLProtocol.max_size = 16 * 1024
args = sys.argv[1:]


def opt(name, default):
    return args[args.index(name) + 1] if name in args else default


SERVER, PHONES = args[0], [line.split() for line in open(args[1]) if line.strip()]
RATE, EVERY, SECONDS = float(opt("--rate", 200)), int(opt("--every", 120)), int(opt("--seconds", 600))
stats = {"connected": 0, "registered": 0, "failed": 0, "invites": 0, "dropped": 0}
rtts = []


def md5(s):
    return hashlib.md5(s.encode()).hexdigest()


def header(msg, name):
    m = re.search(rf"^{name}:\s*(.*?)\r$", msg, re.M | re.I)
    return m.group(1) if m else ""


class Phone:
    def __init__(self, user, domain, password):
        self.user, self.domain, self.password, self.cseq = user, domain, password, 0
        self.call_id = f"{random.getrandbits(64):x}@load"
        self.tag = f"{random.getrandbits(32):x}"
        self.waiting = None
        self.registered = False

    def register(self, auth=""):
        self.cseq += 1
        host, port = self.writer.get_extra_info("sockname")[:2]
        return (f"REGISTER sip:{self.domain} SIP/2.0\r\n"
                f"Via: SIP/2.0/TLS {host}:{port};rport;branch=z9hG4bK{random.getrandbits(48):x}\r\n"
                f"Max-Forwards: 70\r\nFrom: <sip:{self.user}@{self.domain}>;tag={self.tag}\r\n"
                f"To: <sip:{self.user}@{self.domain}>\r\nCall-ID: {self.call_id}\r\nCSeq: {self.cseq} REGISTER\r\n"
                f"Contact: <sip:{self.user}@{host}:{port};transport=tls>\r\nExpires: {EVERY * 2}\r\n"
                f"User-Agent: qpbx-load\r\n{auth}Content-Length: 0\r\n\r\n")

    def authorization(self, challenge, method="REGISTER", uri=None):
        realm = re.search(r'realm="([^"]*)"', challenge).group(1)
        nonce = re.search(r'nonce="([^"]*)"', challenge).group(1)
        uri = uri or f"sip:{self.domain}"
        ha1, ha2 = md5(f"{self.user}:{realm}:{self.password}"), md5(f"{method}:{uri}")
        extra = ""
        if re.search(r'qop="?[^",]*auth', challenge):
            cnonce = f"{random.getrandbits(32):x}"
            resp = md5(f"{ha1}:{nonce}:00000001:{cnonce}:auth:{ha2}")
            extra = f', qop=auth, nc=00000001, cnonce="{cnonce}"'
        else:
            resp = md5(f"{ha1}:{nonce}:{ha2}")
        return (f'Authorization: Digest username="{self.user}", realm="{realm}", nonce="{nonce}", '
                f'uri="{uri}", response="{resp}", algorithm=MD5{extra}\r\n')

    async def run(self, ctx):
        try:
            self.reader, self.writer = await asyncio.wait_for(
                asyncio.open_connection(SERVER, 5061, ssl=ctx, server_hostname=self.domain), 30)
        except (OSError, asyncio.TimeoutError, ssl.SSLError):
            stats["failed"] += 1
            return
        stats["connected"] += 1
        reading = asyncio.create_task(self.read())
        delay = 0
        try:
            while True:
                await asyncio.sleep(delay)
                ok = await self.register_once()
                if ok and not self.registered:
                    stats["registered"] += 1
                elif not ok and self.registered:
                    stats["registered"] -= 1
                if not ok:
                    stats["failed"] += 1
                self.registered = ok
                delay = EVERY * random.uniform(0.9, 1.0) if ok else 30
        except (OSError, ConnectionError, asyncio.IncompleteReadError):
            pass
        finally:
            reading.cancel()
            stats["connected"] -= 1
            stats["dropped"] += 1
            if self.registered:
                stats["registered"] -= 1

    async def register_once(self):
        started = time.monotonic()
        auth = ""
        for _ in range(2):
            self.waiting = asyncio.get_running_loop().create_future()
            self.writer.write(self.register(auth).encode())
            await self.writer.drain()
            try:
                reply = await asyncio.wait_for(self.waiting, 30)
            except asyncio.TimeoutError:
                return False
            code = int(reply.split(" ", 2)[1])
            if code == 200:
                rtts.append((time.monotonic() - started) * 1000)
                return True
            if code != 401 or auth:
                return False
            auth = self.authorization(header(reply, "WWW-Authenticate"))
        return False

    async def read(self):
        buf = b""
        while True:
            data = await self.reader.read(16384)
            if not data:
                self.writer.close()
                raise ConnectionError
            buf += data
            while b"\r\n\r\n" in buf:
                head, rest = buf.split(b"\r\n\r\n", 1)
                text = head.decode(errors="replace") + "\r\n"
                length = int(header(text, "Content-Length") or 0)
                if len(rest) < length:
                    break
                buf = rest[length:]
                self.handle(text, rest[:length].decode(errors="replace"))

    def handle(self, msg, _body=""):
        first = msg.split("\r\n", 1)[0]
        if first.startswith("SIP/2.0"):
            if " REGISTER" in header(msg, "CSeq") and self.waiting and not self.waiting.done():
                self.waiting.set_result(msg)
            return
        method = first.split(" ", 1)[0]
        if method == "ACK":
            return
        if method == "INVITE":
            stats["invites"] += 1
        code = "486 Busy Here" if method == "INVITE" else "200 OK"
        copy = "".join(f"{h}: {v}\r\n" for h in ("Via", "From", "Call-ID", "CSeq")
                       for v in re.findall(rf"^{h}:\s*(.*?)\r$", msg, re.M | re.I))
        to = header(msg, "To")
        if "tag=" not in to:
            to += f";tag={self.tag}"
        self.writer.write(f"SIP/2.0 {code}\r\n{copy}To: {to}\r\nContent-Length: 0\r\n\r\n".encode())


def pct(values, q):
    return round(values[min(len(values) - 1, int(q * len(values)))], 1) if values else None


async def report(stop):
    while not stop.is_set():
        await asyncio.sleep(10)
        got = sorted(rtts)
        rtts.clear()
        print(json.dumps({"t": round(time.time()), **stats, "registers": len(got),
                          "p50": pct(got, 0.5), "p99": pct(got, 0.99),
                          "rss_mb": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss // 1024}), flush=True)


async def main():
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE  # the lab's own certificate authority
    stop = asyncio.Event()
    reporter = asyncio.create_task(report(stop))
    tasks = []
    for user, domain, password in PHONES:
        tasks.append(asyncio.create_task(Phone(user, domain, password).run(ctx)))
        await asyncio.sleep(1 / RATE)
    await asyncio.sleep(SECONDS)
    stop.set()
    for t in tasks:
        t.cancel()
    await reporter


if __name__ == "__main__":
    asyncio.run(main())

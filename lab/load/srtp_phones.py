#!/usr/bin/env python3
"""Pairs of phones that call each other over TLS with encrypted audio, for the load test (copied
to the generator by load.py with tls_phones.py, srtp.py and sample.al).

usage: srtp_phones.py <server-ip> <phones-file> [--rate 4] [--seconds 90] [--plain]

The file's 1st phone calls the 2nd, the 3rd the 4th, and so on, --rate new calls a second, each
--seconds long and made twice. Every phone has its own TLS connection. The audio is SRTP
(AES_CM_128_HMAC_SHA1_80) in 20 ms A-law packets, as desk phones send; every packet that comes
back must carry a right signature, and one in 50 is decrypted and compared with the speech sent.
--plain: the same phones and TLS, audio not encrypted (what encryption costs is the difference).
Prints "calling" once all are registered, then one line of JSON.
"""
import asyncio
import base64
import collections
import json
import multiprocessing
import os
import random
import re
import ssl
import struct
import sys
import time

from srtp import Srtp
from tls_phones import PHONES, SECONDS, Phone, header, opt

PLAIN, RATE, WORKERS = "--plain" in sys.argv, float(opt("--rate", 4)), 4
SPEECH = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "sample.al"), "rb").read()
FRAMES = [SPEECH[i:i + 160] for i in range(0, len(SPEECH) - 159, 160)]
KNOWN = set(FRAMES)
count, late = collections.Counter(), []


def every(msg, name):
    return re.findall(rf"^{name}:\s*(.*?)\r$", msg, re.M | re.I)


class Audio(asyncio.DatagramProtocol):
    """One phone's side of a call's audio."""

    def __init__(self):
        self.key, self.into, self.peer, self.talking, self.last = base64.b64encode(os.urandom(30)).decode(), None, None, None, None
        self.out, self.got = Srtp(self.key), 0

    def connection_made(self, transport):
        self.transport = transport

    def sdp(self, ip, profile, tag=1):
        crypto = "" if PLAIN else f"a=crypto:{tag} AES_CM_128_HMAC_SHA1_80 inline:{self.key}\r\n"
        return (f"v=0\r\no=- 1 1 IN IP4 {ip}\r\ns=-\r\nc=IN IP4 {ip}\r\nt=0 0\r\n"
                f"m=audio {self.transport.get_extra_info('sockname')[1]} {profile} 8\r\na=rtpmap:8 PCMA/8000\r\na=ptime:20\r\n{crypto}")

    def meet(self, sdp):
        """Reads the other side's address and key; returns its profile and the key's number."""
        port, profile = re.search(r"^m=audio (\d+) (\S+)", sdp, re.M).groups()
        self.peer = re.search(r"^c=IN IP4 (\S+)", sdp, re.M).group(1), int(port)
        crypto = re.search(r"^a=crypto:(\d+) AES_CM_128_HMAC_SHA1_80 inline:([\w+/=]+)", sdp, re.M)
        if PLAIN:
            return profile, 1
        if not crypto:
            count["not encrypted"] += 1
            raise ValueError("no SRTP key in the SDP")
        self.into = Srtp(crypto.group(2))
        return profile, int(crypto.group(1))

    def datagram_received(self, data, _addr):
        if len(data) < 12 or data[1] & 127 != 8:
            return
        if self.into and self.into.whole(data) is None:
            count["bad signature"] += 1
            return
        self.got += 1
        count["received"] += 1
        seq, stream = struct.unpack("!H", data[2:4])[0], data[8:12]
        if self.last and self.last[1] == stream and 0 < (step := seq - self.last[0] & 0xFFFF) < 0x8000:
            count["lost"] += step - 1
        self.last = seq, stream
        if self.got % 50 == 0:
            sound = self.into.crypt(data[:12], data[12:-10], self.into.index(data)) if self.into else data[12:]
            count["speech checked"] += 1
            count["speech right"] += sound in KNOWN

    async def talk(self):
        ssrc, start, first = random.getrandbits(32), time.monotonic(), random.randrange(len(FRAMES))
        for n in range(65536):
            head, frame = struct.pack("!BBHII", 128, 8, n, n * 160, ssrc), FRAMES[(first + n) % len(FRAMES)]
            self.transport.sendto(head + frame if PLAIN else self.out.seal(head, frame), self.peer)
            count["sent"] += 1
            if (wait := start + (n + 1) * 0.02 - time.monotonic()) > 0:
                await asyncio.sleep(wait)
            if n % 10 == 0:
                late.append((time.monotonic() - start - (n + 1) * 0.02) * 1000)

    def start(self):
        self.talking = self.talking or asyncio.create_task(self.talk())

    def stop(self):
        if self.talking:
            self.talking.cancel()
        self.transport.close()


class Talker(Phone):
    """A phone that calls another, or answers."""

    def __init__(self, *login):
        super().__init__(*login)
        self.replies, self.ended, self.audio, self.answered = asyncio.Queue(), asyncio.Event(), None, None

    async def listen(self):
        ip = self.writer.get_extra_info("sockname")[0]
        _, audio = await asyncio.get_running_loop().create_datagram_endpoint(Audio, local_addr=(ip, 0))
        return ip, audio

    def send(self, first, headers, body=""):
        kind = "Content-Type: application/sdp\r\n" if body else ""
        self.writer.write(f"{first}\r\n{headers}{kind}Content-Length: {len(body)}\r\n\r\n{body}".encode())

    def handle(self, msg, body=""):
        method = msg.split(" ", 1)[0]
        if method == "SIP/2.0" and " REGISTER" not in header(msg, "CSeq"):
            self.replies.put_nowait((msg, body))
        elif method == "INVITE":
            self.task = asyncio.create_task(self.answer(msg, body))
        elif method == "ACK":
            if self.audio and self.answered:
                self.audio.start()
        else:
            super().handle(msg)
            if method == "BYE":
                self.ended.set()
                if self.answered and self.audio:
                    self.audio.stop()
                    self.audio = self.answered = None

    async def answer(self, msg, body):
        if not self.answered:
            ip, self.audio = await self.listen()
            self.answered = self.audio.sdp(ip, *self.audio.meet(body))
        copy = "".join(f"{h}: {v}\r\n" for h in ("Via", "Record-Route", "From", "Call-ID", "CSeq") for v in every(msg, h))
        to = header(msg, "To")
        to += "" if "tag=" in to else f";tag={self.tag}"
        self.send("SIP/2.0 200 OK", f"{copy}To: {to}\r\n{self.contact()}", self.answered)

    def contact(self):
        host, port = self.writer.get_extra_info("sockname")[:2]
        return f"Contact: <sip:{self.user}@{host}:{port};transport=tls>\r\n"

    def via(self):
        host, port = self.writer.get_extra_info("sockname")[:2]
        return f"Via: SIP/2.0/TLS {host}:{port};rport;branch=z9hG4bK{random.getrandbits(48):x}\r\nMax-Forwards: 70\r\n"

    async def final(self, call_id, method):
        while True:
            msg, body = await asyncio.wait_for(self.replies.get(), 30)
            code = int(msg.split(" ", 2)[1])
            if code >= 200 and header(msg, "Call-ID") == call_id and header(msg, "CSeq").endswith(method):
                return code, msg, body

    async def call(self, number):
        call_id, target = f"{random.getrandbits(64):x}@load", f"sip:{number}@{self.domain}"
        me = f"From: <sip:{self.user}@{self.domain}>;tag={random.getrandbits(32):x}\r\nCall-ID: {call_id}\r\n"
        self.ended.clear()
        ip, audio = await self.listen()
        try:
            offer, auth = audio.sdp(ip, "RTP/AVP" if PLAIN else "RTP/SAVP"), ""
            for cseq in (1, 2):
                self.send(f"INVITE {target} SIP/2.0", f"{self.via()}{me}To: <{target}>\r\nCSeq: {cseq} INVITE\r\n{self.contact()}{auth}", offer)
                code, msg, body = await self.final(call_id, "INVITE")
                if code == 200:
                    break
                self.send(f"ACK {target} SIP/2.0", f"Via: {every(msg, 'Via')[0]}\r\n{me}To: {header(msg, 'To')}\r\nCSeq: {cseq} ACK\r\n")
                if code not in (401, 407) or auth:
                    raise ConnectionError(f"INVITE {code}")
                proxy = header(msg, "Proxy-Authenticate")
                auth = ("Proxy-" if proxy else "") + self.authorization(proxy or header(msg, "WWW-Authenticate"), "INVITE", target)
            routes = "".join(f"Route: {r}\r\n" for r in reversed(", ".join(every(msg, "Record-Route")).split(", ")) if r)
            there = re.search(r"<([^>]+)>", header(msg, "Contact")).group(1)
            dialog = f"{routes}{me}To: {header(msg, 'To')}\r\n"
            self.send(f"ACK {there} SIP/2.0", f"{self.via()}{dialog}CSeq: {cseq} ACK\r\n")
            audio.meet(body)
            audio.start()
            try:
                await asyncio.wait_for(self.ended.wait(), SECONDS)
                raise ConnectionError("hung up by the server")
            except asyncio.TimeoutError:
                pass
            self.send(f"BYE {there} SIP/2.0", f"{self.via()}{dialog}CSeq: {cseq + 1} BYE\r\n")
            code, _, _ = await self.final(call_id, "BYE")
            if code != 200 or audio.got < SECONDS * 40:
                raise ConnectionError(f"BYE {code}, {audio.got} packets heard")
        finally:
            audio.stop()


async def pair(i, caller, callee, zero):
    await asyncio.sleep(zero + i / RATE - time.time())
    for _ in range(2):
        try:
            await caller.call(callee.user)
            count["calls"] += 1
        except (ValueError, OSError, asyncio.TimeoutError) as e:
            count["failed"] += 1
            count[f"failed: {type(e).__name__} {e}"] += 1


async def work(mine, ready, go, zero):
    ctx = ssl.create_default_context()
    ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE  # the lab's own certificate
    phones = [(i, Talker(*PHONES[2 * i]), Talker(*PHONES[2 * i + 1])) for i in mine]
    lines = []
    for p in (p for _, *two in phones for p in two):
        lines.append(asyncio.create_task(p.run(ctx)))
        await asyncio.sleep(0.05)
    end = time.time() + 90
    while time.time() < end and not all(a.registered and b.registered for _, a, b in phones):
        await asyncio.sleep(0.2)
    ready.put(sum(a.registered + b.registered for _, a, b in phones))
    await asyncio.get_running_loop().run_in_executor(None, go.wait)
    late.clear()
    await asyncio.gather(*(pair(i, a, b, zero.value) for i, a, b in phones))
    for line in lines:
        line.cancel()


def worker(mine, ready, go, zero, results):
    asyncio.run(work(mine, ready, go, zero))
    results.put((count, sorted(late)))


def main():
    ready, results, go, zero = multiprocessing.Queue(), multiprocessing.Queue(), multiprocessing.Event(), multiprocessing.Value("d", 0)
    pairs = range(len(PHONES) // 2)
    procs = [multiprocessing.Process(target=worker, args=(pairs[k::WORKERS], ready, go, zero, results), daemon=True) for k in range(WORKERS)]
    for p in procs:
        p.start()
    registered = sum(ready.get(timeout=180) for _ in procs)
    if registered != 2 * len(pairs):
        sys.exit(f"only {registered} of {2 * len(pairs)} phones registered")
    print("calling", flush=True)
    zero.value = time.time() + 0.5
    go.set()
    total, slow = collections.Counter(), []
    for _ in procs:
        c, s = results.get(timeout=2 * SECONDS + len(pairs) / RATE + 300)
        total += c
        slow += s
    slow.sort()
    print(json.dumps({"encrypted": not PLAIN, "phones": registered, **total,
                      "late_ms_p99": round(slow[int(len(slow) * 0.99)], 1) if slow else None}), flush=True)


if __name__ == "__main__":
    main()

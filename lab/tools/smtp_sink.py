#!/usr/bin/env python3
"""Lab mail catcher: accepts every message on <port> and saves it as a file in <dir> (one
.eml each), refusing recipients at bounce.test with 550 (a hard bounce). Lab only.

usage: smtp_sink.py <port> <dir>
"""
import os
import socketserver
import sys
import time

PORT, DIR = int(sys.argv[1]), sys.argv[2]
os.makedirs(DIR, exist_ok=True)


class Mail(socketserver.StreamRequestHandler):
    def say(self, line):
        self.wfile.write(line.encode() + b"\r\n")

    def handle(self):
        self.say("220 lab")
        rcpt = []
        for line in self.rfile:
            command = line.strip().upper()
            if command.startswith(b"RCPT"):
                address = line.decode().split("<", 1)[1].split(">", 1)[0]
                if address.endswith("@bounce.test"):
                    self.say("550 5.1.1 no such user")
                    continue
                rcpt.append(address)
            elif command == b"DATA":
                self.say("354 go on")
                self.save(rcpt)
                rcpt = []
            elif command == b"QUIT":
                return self.say("221 bye")
            self.say("250 ok")

    def save(self, rcpt):
        lines = []
        while (line := self.rfile.readline()) not in (b".\r\n", b""):
            lines.append(line[1:] if line.startswith(b"..") else line)
        name = os.path.join(DIR, f"{time.time():.6f}.eml")
        with open(name + ".part", "wb") as f:
            f.write(b"X-Rcpt-To: " + ",".join(rcpt).encode() + b"\n" + b"".join(lines).replace(b"\r\n", b"\n"))
        os.rename(name + ".part", name)


socketserver.ThreadingTCPServer.allow_reuse_address = True
socketserver.ThreadingTCPServer(("0.0.0.0", PORT), Mail).serve_forever()

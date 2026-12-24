#!/usr/bin/env python3
"""Lab only: a syslog server over TLS (RFC 5425) that writes each line to a file.

usage: syslog_sink.py <port> <cert.pem> <key.pem> <file>
"""
import socketserver
import ssl
import sys

PORT, CERT, KEY, OUT = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
CTX = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
CTX.load_cert_chain(CERT, KEY)


class Handler(socketserver.StreamRequestHandler):
    def setup(self):
        self.request = CTX.wrap_socket(self.request, server_side=True)
        super().setup()

    def handle(self):
        while True:
            size = b""
            while not size.endswith(b" "):
                c = self.rfile.read(1)
                if not c:
                    return
                size += c
            line = self.rfile.read(int(size))
            with open(OUT, "ab") as f:
                f.write(line.rstrip(b"\n") + b"\n")


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


Server(("", PORT), Handler).serve_forever()

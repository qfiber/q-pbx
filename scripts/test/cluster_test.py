#!/usr/bin/env python3
"""Tests for `qpbx cluster` (ansible/roles/qpbx_app/files/qpbx-cluster): which servers make a
cell, who waits for whom, and the inventory and variables the playbook gets."""
import importlib.machinery
import importlib.util
import json
import http.server
import os
import ssl
import subprocess
import tempfile
import threading
import time
import unittest

PATH = os.path.join(os.path.dirname(__file__), "../../ansible/roles/qpbx_app/files/qpbx-cluster")
loader = importlib.machinery.SourceFileLoader("cluster", PATH)
cluster = importlib.util.module_from_spec(importlib.util.spec_from_loader("cluster", loader))
loader.exec_module(cluster)

FULL = ["edge", "media", "app", "data"]


def server(name, roles, n, applied=False, **more):
    return {"name": name, "roles": roles, "address": f"192.0.2.{n}", "cell_ip": f"10.213.77.{n}", "key": f"key{n}", "applied": applied, **more}


class Cluster(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        cluster.STATE, cluster.FILE = self.dir.name, self.dir.name + "/cluster.json"
        self.a = server("a", FULL, 1, applied=True, first=True)
        self.b, self.w = server("b", FULL, 2), server("w", ["witness"], 3)

    def test_what_is_a_cell(self):
        p = cluster.problem
        self.assertIsNone(p([self.a], False))
        self.assertIsNone(p([self.a, self.b, self.w], True))
        self.assertIn("needs two", p([self.a, server("e", ["edge"], 4)], False))
        self.assertIn("S3", p([self.a, self.b, self.w], False))
        self.assertIn("need a witness", p([self.a, self.b], True))
        self.assertIn("needs two", p([self.a, self.w], True))
        self.assertIn("at most", p([self.a, self.b, server("c", ["data"], 4)], True))

    def test_a_database_server_and_the_witness_wait_for_each_other(self):
        names = lambda servers: [s["name"] for s in cluster.ready(servers, True)]  # noqa: E731
        edge = server("e", ["edge"], 4)
        self.assertEqual(names([self.a, self.b]), ["a"])
        self.assertEqual(names([self.a, self.w]), ["a"])
        self.assertEqual(names([self.a, self.b, edge]), ["a"])
        self.assertEqual(names([self.a, self.w, self.b]), ["a", "w", "b"])

    def test_a_cell_without_one_vote_works_on(self):
        self.b["applied"] = self.w["applied"] = True
        new = server("c", FULL, 5)
        for left in ([self.a, self.b], [self.a, self.w]):
            self.assertIsNone(cluster.problem(left, True))
            self.assertEqual(cluster.ready(left, True), left)
        self.assertEqual(cluster.ready([self.a, self.w, new], True), [self.a, self.w, new])

    def test_what_can_be_removed(self):
        self.b["applied"] = self.w["applied"] = True
        why = cluster.unremovable
        edge = server("e", ["edge"], 4, applied=True)
        cell = [self.a, self.b, self.w, edge]
        self.assertIn("first server", why(cell, self.a))
        for s in (self.b, self.w, edge):
            self.assertIsNone(why(cell, s))
        self.assertIn("two of its three", why([self.a, self.w], self.w))
        self.assertIn("two of its three", why([self.a, self.b], self.b))
        self.assertIsNone(why([self.a, edge], edge))
        only = server("m", ["media"], 5, applied=True)
        self.assertIn("role media", why([server("a", ["edge", "app", "data"], 1, applied=True, first=True), only], only))
        self.assertIsNone(why([self.a, self.w, server("c", FULL, 6)], server("c", FULL, 6)))

    def test_a_restored_server_keeps_its_file_store(self):
        with tempfile.TemporaryDirectory() as d:
            cluster.STATE = d
            env = {"STORAGE": "s3", "S3_ENDPOINT": "s3.example.test", "S3_PORT": "9000", "S3_BUCKET": "files", "S3_REGION": "r1",
                   "S3_URI_STYLE": "path", "S3_ACCESS_KEY": "ak", "S3_SECRET_KEY": "sk=", "S3_CA_FILE": d + "/ca"}
            for name, text in (("ca", "PEM"), ("vars.json", "{}"), ("env", "".join(f"QPBX_{k}={v}\n" for k, v in env.items()))):
                with open(f"{d}/{name}", "w") as f:
                    f.write(text)
            # Answers from before the cell, and later ones naming a certificate this machine has not.
            for old in ("", 'QPBX_STORAGE_S3_ENDPOINT="x"\nQPBX_STORAGE_S3_CA_FILE="/nowhere"\n'):
                with open(d + "/answers.env", "w") as f:
                    f.write('QPBX_DOMAIN="example.test"\n' + old)
                cluster.single_storage(d + "/env")
                v = cluster.variables()
                self.assertEqual((v["qpbx_storage_s3_endpoint"], v["qpbx_storage_s3_port"], v["qpbx_storage_s3_uri_style"]),
                                 ("s3.example.test", 9000, "path"))
                self.assertEqual((v["qpbx_storage_s3_secret_key"], v["qpbx_storage_s3_ca_pem"]), ("sk=", "PEM"))
                self.assertEqual(cluster.answers()["QPBX_DOMAIN"], "example.test")

    def test_a_store_is_tried_before_it_is_used(self):
        d, files, broken = self.dir.name, {}, []

        class Store(http.server.BaseHTTPRequestHandler):
            def answer(self):
                body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
                if "Credential=ak/" not in self.headers["Authorization"] or self.command in broken:
                    code, out = 403, b"<Code>AccessDenied</Code>"
                elif self.command == "PUT":
                    code, out = 200, b""
                    files[self.path] = body
                else:
                    code, out = 200, files[self.path] if self.command == "GET" else files.pop(self.path) and b""
                self.send_response(code)
                self.send_header("Content-Length", str(len(out)))
                self.end_headers()
                self.wfile.write(out)
            do_GET = do_PUT = do_DELETE = answer
            log_message = lambda *_: None  # noqa: E731

        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes", "-days", "2", "-subj", "/CN=x",
                        "-addext", "subjectAltName=IP:127.0.0.1", "-keyout", d + "/key", "-out", d + "/ca"], check=True, capture_output=True)
        srv = http.server.HTTPServer(("127.0.0.1", 0), Store)
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(d + "/ca", d + "/key")
        srv.socket = tls.wrap_socket(srv.socket, server_side=True)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        a = {"QPBX_STORAGE_S3_" + k: v for k, v in {"ENDPOINT": f"127.0.0.1:{srv.server_port}", "BUCKET": "files", "ACCESS_KEY": "ak",
                                                    "SECRET_KEY": "s\\k", "PATH_STYLE": "yes", "CA_FILE": d + "/ca"}.items()}
        cluster.check_store(a)
        self.assertEqual(files, {})
        for wrong, what in (("PUT", "written in the S3 store .*403 AccessDenied"), ("DELETE", "deleted")):
            broken[:] = [wrong]
            with self.assertRaisesRegex(SystemExit, what):
                cluster.check_store(a)
        with self.assertRaisesRegex(SystemExit, "written"):
            cluster.check_store({**a, "QPBX_STORAGE_S3_ACCESS_KEY": "other"})

    def test_the_same_store_written_two_ways(self):
        a = {"QPBX_STORAGE_S3_" + k: k for k in ("ENDPOINT", "BUCKET", "ACCESS_KEY", "SECRET_KEY")}
        self.assertEqual(cluster.place(a), cluster.place({**a, "QPBX_STORAGE_S3_ENDPOINT": "ENDPOINT:443"}))
        self.assertNotEqual(cluster.place(a), cluster.place({**a, "QPBX_STORAGE_S3_BUCKET": "other"}))

    def test_a_vote_is_never_forgotten_unasked(self):
        self.b["applied"] = self.w["applied"] = True
        asked = []
        old = cluster.get, cluster.wait, cluster.ssh, cluster.time.sleep
        self.addCleanup(lambda: [setattr(*x) for x in zip((cluster, cluster, cluster, cluster.time), ("get", "wait", "ssh", "sleep"), old)])
        cluster.wait, cluster.ssh, cluster.time.sleep = lambda what, *_: what(), lambda *_: None, lambda *_: None
        cluster.get = lambda url, body=None: None
        with self.assertRaisesRegex(SystemExit, "does not name its members"):
            cluster.leave_votes(self.b, [self.a, self.w])
        members = {"members": [{"ID": "7", "peerURLs": ["http://10.213.77.2:2380"]}, {"ID": "8", "peerURLs": ["http://10.213.77.3:2380"]}]}
        cluster.get = lambda url, body=None: members if url.endswith("list") else asked.append(body) or {"header": 1}
        cluster.leave_votes(self.b, [self.a, self.w])
        self.assertEqual(asked, [{"ID": "7"}])

    def test_inventory(self):
        with open(self.dir.name + "/vars.json", "w") as f:
            json.dump({"qpbx_domain": "pbx.example.com", "qpbx_roles": FULL, "qpbx_service_ipv4": "192.0.2.9"}, f)
        with open(self.dir.name + "/answers.env", "w") as f:
            f.write('QPBX_STORAGE_S3_ENDPOINT="s3.example.com:9000"\nQPBX_STORAGE_S3_BUCKET="files"\nQPBX_STORAGE_S3_REGION="eu"\n'
                    'QPBX_STORAGE_S3_ACCESS_KEY="k"\nQPBX_STORAGE_S3_SECRET_KEY="s"\nQPBX_STORAGE_S3_PATH_STYLE="yes"\n')
        self.a["service_ip"] = "192.0.2.9"
        cluster.save({"network": "10.213.77.0/24", "servers": [self.a, self.b, self.w], "invites": [{"address": "192.0.2.4", "expires": time.time() + 60}, {"address": "192.0.2.5", "expires": 1}]})
        cluster.write_inventory()
        with open(self.dir.name + "/inventory.yml") as f:
            hosts = json.load(f)["all"]["children"]["qpbx"]["hosts"]
        with open(self.dir.name + "/vars.json") as f:
            v = json.load(f)
        self.assertEqual(list(hosts), ["a", "b", "w"])
        self.assertEqual((hosts["a"]["ansible_connection"], hosts["a"]["qpbx_service_ipv4"]), ("local", "192.0.2.9"))
        self.assertEqual(hosts["b"]["ansible_host"], "10.213.77.2")
        self.assertEqual([h["qpbx_cert_holder"] for h in hosts.values()], [True, False, False])
        # One server's own settings are no longer everyone's.
        self.assertFalse({"qpbx_roles", "qpbx_service_ipv4"} & set(v))
        self.assertEqual((v["qpbx_storage_type"], v["qpbx_storage_s3_port"], v["qpbx_storage_s3_uri_style"]), ("s3", 9000, "path"))
        self.assertEqual(v["qpbx_join_ips"], ["192.0.2.4"])


if __name__ == "__main__":
    unittest.main()

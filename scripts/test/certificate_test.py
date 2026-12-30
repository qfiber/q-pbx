"""Tests for `qpbx certificate` (ansible/roles/certificates/files/qpbx-certificate): what it refuses, and that a
refused certificate leaves the one in use. Real openssl; runuser stands in. python3 scripts/test/certificate_test.py"""
import os
import pathlib
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "ansible/roles/certificates/files/qpbx-certificate"
NAMES = ["portal.pbx.test", "sip.pbx.test", "*.pbx.test"]


class Certificate(unittest.TestCase):
    def setUp(self):
        self.tmp = pathlib.Path(tempfile.mkdtemp())
        self.tls, bin_ = self.tmp / "tls", self.tmp / "bin"
        self.tls.mkdir()
        bin_.mkdir()
        (bin_ / "runuser").write_text('#!/bin/sh\nshift 3\nexec "$@"\n')
        (bin_ / "runuser").chmod(0o755)
        (self.tmp / "names").write_text("".join(n + "\n" for n in NAMES))
        self.env = {**os.environ, "PATH": f"{bin_}:{os.environ['PATH']}", "QPBX_TLS_DIR": str(self.tls),
                    "QPBX_CERT_NAMES_FILE": str(self.tmp / "names")}

    def make(self, name, names=("*.pbx.test",), days=30):
        cert, key = self.tmp / f"{name}.pem", self.tmp / f"{name}.key"
        subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
                        "-subj", "/CN=test", "-addext", "subjectAltName=" + ",".join("DNS:" + n for n in names),
                        "-keyout", key, "-out", cert, "-days", str(days)], check=True, capture_output=True)
        return str(cert), str(key)

    def expired(self):
        """By `openssl ca`: older versions give `req` no dates."""
        cert, key = self.make("old")
        (self.tmp / "index").touch()
        conf = self.tmp / "ca.conf"
        conf.write_text(f"[ca]\ndefault_ca = c\n[c]\ndatabase = {self.tmp}/index\nnew_certs_dir = {self.tmp}\n"
                        "default_md = sha256\npolicy = p\nrand_serial = yes\n[p]\ncommonName = supplied\n")
        subprocess.run(["openssl", "ca", "-batch", "-notext", "-config", conf, "-ss_cert", cert, "-cert", cert, "-keyfile", key,
                        "-startdate", "20250101000000Z", "-enddate", "20250201000000Z", "-out", self.tmp / "expired.pem"],
                       check=True, capture_output=True)
        return str(self.tmp / "expired.pem"), key

    def run_with(self, *args, **env):
        return subprocess.run(["bash", str(SCRIPT), *args], env={**self.env, **env}, capture_output=True, text=True)

    def refused(self, says, *args):
        r = self.run_with(*args)
        self.assertEqual(r.returncode, 1, r.stderr)
        self.assertIn(says, r.stderr)
        self.assertEqual(list(self.tls.iterdir()), [])

    def in_use(self):
        return (self.tls / "fullchain.pem").read_text()

    def test_a_good_one_is_put_in_use(self):
        cert, key = self.make("good")
        r = self.run_with(cert, key)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.in_use(), pathlib.Path(cert).read_text())
        self.assertEqual((self.tls / "privkey.pem").read_text(), pathlib.Path(key).read_text())
        self.assertEqual((self.tls / "privkey.pem").stat().st_mode & 0o777, 0o640)
        self.assertIn("cannot verify", r.stderr)  # its own authority: said, not refused

    def test_refused(self):
        cert, key = self.make("good")
        _, other = self.make("other")
        self.refused("does not belong", cert, other)
        self.refused("no certificate", key, key)
        self.refused("cannot be read", cert, cert)
        locked = self.tmp / "locked.key"
        subprocess.run(["openssl", "pkey", "-in", key, "-aes256", "-passout", "pass:x", "-out", locked], check=True)
        self.refused("passphrase", cert, str(locked))
        self.refused("does not cover sip.pbx.test", *self.make("portal", ["portal.pbx.test"]))
        self.refused("expired", *self.expired())
        self.refused("No such file", str(self.tmp / "missing.pem"), key)

    def test_without_a_wildcard_only_a_warning(self):
        r = self.run_with(*self.make("names", ["portal.pbx.test", "sip.pbx.test"]))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("does not cover *.pbx.test", r.stderr)

    def test_check_changes_nothing(self):
        r = self.run_with("check", *self.make("good"), QPBX_CERT_NAMES="portal.pbx.test *.pbx.test")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(list(self.tls.iterdir()), [])

    def test_the_playbook_never_goes_back_nor_fails_over_old_files(self):
        first, renewed = self.make("first", days=30), self.make("renewed", days=60)
        self.assertEqual(self.run_with("given", *first).returncode, 0)
        self.assertEqual(self.run_with(*renewed).returncode, 0)
        wrong = self.make("wrong", ["elsewhere.test"], days=90)
        for files in (first, wrong, (first[0] + ".gone", first[1])):
            r = self.run_with("given", *files)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(self.in_use(), pathlib.Path(renewed[0]).read_text())
        newest = self.make("newest", days=120)
        self.run_with("given", *newest)
        self.assertEqual(self.in_use(), pathlib.Path(newest[0]).read_text())

    def test_refused_in_another_mode(self):
        (self.tmp / "names").unlink()
        self.refused("QPBX_CERT_MODE=external", *self.make("good"))


if __name__ == "__main__":
    unittest.main()

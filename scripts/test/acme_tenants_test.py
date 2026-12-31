"""Tests for the tenant certificate script (ansible/roles/certificates/templates/qpbx-acme-tenants.j2):
Let's Encrypt is asked only when a domain resolves to the portal's address or this server's.
Runs the rendered script with stand-ins for getent, ip and acme.sh. python3 scripts/test/acme_tenants_test.py"""
import os
import pathlib
import re
import subprocess
import tempfile
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
TEMPLATE = ROOT / "ansible/roles/certificates/templates/qpbx-acme-tenants.j2"

# DNS: name -> address; this server's own address is private (behind NAT), the portal's public.
DNS = {"portal.pbx.test": "198.51.100.7", "good.pbx.test": "198.51.100.7", "local.pbx.test": "10.0.0.5",
       "wrong.pbx.test": "203.0.113.9", "refused.pbx.test": "198.51.100.7"}


class AcmeTenants(unittest.TestCase):
    def setUp(self):
        self.tmp = pathlib.Path(tempfile.mkdtemp())
        self.tls, self.bin = self.tmp / "tls", self.tmp / "bin"
        (self.tls / "tenants").mkdir(parents=True)
        self.bin.mkdir()
        self.calls = self.tmp / "calls"
        self.calls.touch()
        lines = "\n".join(f"  {n}) echo '{a}   STREAM {n}' ;;" for n, a in DNS.items())
        self.stub("getent", f'case $2 in\n{lines}\n  *) exit 2 ;;\nesac')
        self.stub("ip", "echo '2: eth0    inet 10.0.0.5/24 brd 10.0.0.255 scope global eth0'")
        self.stub("qpbx-acme", f"""echo "$*" >> {self.calls}
case "$*" in
  *--issue*refused.pbx.test*) echo '[x] Error, verify failed: 403 unauthorized'; exit 1 ;;
  *--install-cert*) while [ $# -gt 0 ]; do [ "$1" = --fullchain-file ] && echo cert > "$2"; shift; done ;;
esac""")
        script = TEMPLATE.read_text()
        for var, value in {"ansible_managed": "test", "qpbx_portal_host": "portal.pbx.test", "qpbx_public_ipv4": "",
                           "qpbx_tls_dir": str(self.tls), "certificates_webroot": "/srv/acme",
                           "certificates_acme_config": str(self.tmp / "acme")}.items():
            script = script.replace("{{ %s }}" % var, value)
        script = script.replace("{{ qpbx_domain }}", "pbx.test").replace("/usr/local/sbin/qpbx-acme", str(self.bin / "qpbx-acme"))
        self.script = self.tmp / "qpbx-acme-tenants"
        # As in per_host mode, without the other modes' lines; and as in external mode.
        self.script.write_text(re.sub(r"{% if .*?{% endif %}\n", "", script, flags=re.S))
        self.external = re.sub(r"{% if .*?{% elif [^\n]*'external' %}\n(.*?){% endif %}\n", r"\1", script, flags=re.S)

    def stub(self, name, body):
        p = self.bin / name
        p.write_text("#!/bin/sh\n" + body + "\n")
        p.chmod(0o755)

    def run_for(self, *domains):
        listing = self.tmp / "domains"
        listing.write_text("".join(d + "\n" for d in domains))
        env = {**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}"}
        subprocess.run(["sh", str(self.script), str(listing)], env=env, check=True, capture_output=True)

    def path(self, domain, name):
        return self.tls / "tenants" / domain / name

    def issues(self, domain):
        return [c for c in self.calls.read_text().splitlines() if "--issue" in c and domain in c]

    def test_no_record_waits_without_asking(self):
        self.run_for("missing.pbx.test")
        self.assertIn("no DNS record for missing.pbx.test; point it at 198.51.100.7",
                      self.path("missing.pbx.test", "waiting").read_text())
        self.assertEqual(self.issues("missing"), [])

    def test_no_longer_listed_is_dropped(self):
        self.run_for("good.pbx.test", "local.pbx.test")
        self.run_for("local.pbx.test")
        self.assertFalse(self.path("good.pbx.test", "").exists())
        self.assertTrue(self.path("local.pbx.test", "fullchain.pem").exists())

    def test_the_operators_certificate_replaces_what_it_covers(self):
        self.run_for("good.pbx.test")
        self.script.write_text(self.external)
        for names, kept in (("DNS:portal.pbx.test", True), ("DNS:*.pbx.test", False)):
            subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes",
                            "-subj", "/CN=test", "-addext", f"subjectAltName={names}", "-keyout", os.devnull,
                            "-out", self.tls / "fullchain.pem"], check=True, capture_output=True)
            self.run_for("good.pbx.test")
            self.assertEqual(self.path("good.pbx.test", "fullchain.pem").exists(), kept, names)
        self.assertEqual(len(self.issues("good")), 1)

    def test_elsewhere_waits_without_asking(self):
        self.run_for("wrong.pbx.test")
        self.assertIn("points at 203.0.113.9, not at this server (198.51.100.7)",
                      self.path("wrong.pbx.test", "waiting").read_text())
        self.assertEqual(self.issues("wrong"), [])

    def test_pointing_here_is_issued_and_the_wait_cleared(self):
        self.path("good.pbx.test", "").mkdir()
        self.path("good.pbx.test", "waiting").write_text("old")
        self.run_for("good.pbx.test", "local.pbx.test")
        for d in ("good.pbx.test", "local.pbx.test"):
            self.assertTrue(self.path(d, "fullchain.pem").exists(), d)
            self.assertFalse(self.path(d, "waiting").exists(), d)
        self.run_for("good.pbx.test")
        self.assertEqual(len(self.issues("good")), 1)

    def test_behind_nat_the_public_address_is_this_server(self):
        # The local DNS answers the portal's name with the private address.
        self.stub("getent", "case $2 in portal.pbx.test) echo '10.0.0.5 STREAM' ;; own.test) echo '198.51.100.9 STREAM' ;; *) exit 2 ;; esac")
        self.run_for("own.test")
        self.assertIn("not at this server (10.0.0.5)", self.path("own.test", "waiting").read_text())
        self.script.write_text(self.script.read_text().replace('PUBLIC=""', 'PUBLIC="198.51.100.9"'))
        self.run_for("own.test", "missing.test")
        self.assertTrue(self.path("own.test", "fullchain.pem").exists())
        self.assertIn("point it at 198.51.100.9", self.path("missing.test", "waiting").read_text())

    def test_refused_is_written_and_not_retried_within_the_hour(self):
        self.run_for("refused.pbx.test")
        self.assertIn("403 unauthorized", self.path("refused.pbx.test", "failed").read_text())
        self.run_for("refused.pbx.test")
        self.assertEqual(len(self.issues("refused")), 1)
        old = time.time() - 61 * 60
        os.utime(self.path("refused.pbx.test", "failed"), (old, old))
        self.run_for("refused.pbx.test")
        self.assertEqual(len(self.issues("refused")), 2)



class TlsReload(unittest.TestCase):
    """qpbx-tls-reload.j2: a certificate dropped while it runs must not leave the others unserved."""

    def test_a_change_while_running_is_applied_too(self):
        tmp = pathlib.Path(tempfile.mkdtemp())
        tenants, sites, bin_ = tmp / "tls/tenants", tmp / "sites", tmp / "bin"
        sites.mkdir()
        bin_.mkdir()
        for domain in ("gone.pbx.test", "kept.pbx.test"):
            (tenants / domain).mkdir(parents=True)
            for name in ("fullchain.pem", "privkey.pem"):
                (tenants / domain / name).write_text("x")
        # The first check of nginx: a certificate it was just given is dropped. It refuses a server
        # without its certificate; each reload notes the servers it loads.
        reloads = tmp / "reloads"
        stubs = {"nginx": f"rm -rf {tenants}/gone.pbx.test; for f in {sites}/*.conf; do"
                          f" [ -d {tenants}/$(basename $f .conf) ] || exit 1; done",
                 "systemctl": f'[ "$1" != reload ] || echo $(ls {sites}) >> {reloads}',
                 "chgrp": "exit 0", "curl": "exit 1"}
        for name, body in stubs.items():
            (bin_ / name).write_text(f"#!/bin/sh\n{body}\n")
            (bin_ / name).chmod(0o755)
        script = tmp / "qpbx-tls-reload"
        text = (ROOT / "ansible/roles/certificates/templates/qpbx-tls-reload.j2").read_text()
        for old, new in {"{{ ansible_managed }}": "test", "{{ qpbx_tls_dir }}": str(tmp / "tls"),
                         "/etc/nginx/qpbx-tenants.d": str(sites), "/usr/local/sbin/qpbx-kamailio-tls": "/nonexistent"}.items():
            text = text.replace(old, new)
        script.write_text(text)
        script.chmod(0o755)
        env = {**os.environ, "PATH": f"{bin_}:{os.environ['PATH']}"}
        subprocess.run([str(script)], env=env, capture_output=True, timeout=20)
        self.assertEqual([p.name for p in sites.iterdir()], ["kept.pbx.test.conf"])
        # Twice (the change is looked at again), and the one kept is served all along.
        self.assertEqual(reloads.read_text().splitlines(), ["kept.pbx.test.conf"] * 2)


if __name__ == "__main__":
    unittest.main()

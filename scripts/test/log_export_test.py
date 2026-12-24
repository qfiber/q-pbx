"""Tests for ansible/roles/monitoring/files/qpbx-log-export: python3 scripts/test/log_export_test.py"""
import importlib.util
import pathlib
import unittest
from importlib.machinery import SourceFileLoader

PATH = pathlib.Path(__file__).parents[2] / "ansible/roles/monitoring/files/qpbx-log-export"
loader = SourceFileLoader("log_export", str(PATH))
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("log_export", loader))
loader.exec_module(m)

GOOD = {"on": True, "host": "logs.example.com", "port": 6514, "transport": "tls", "ca_pem": None}


class LogExport(unittest.TestCase):
    def test_nothing_unexpected_reaches_the_configuration(self):
        self.assertEqual(m.checked(GOOD), GOOD)
        for bad in ({"host": 'x" action(type="omprog"'}, {"host": ""}, {"host": None}, {"port": 0}, {"port": "1"},
                    {"transport": "exec"}, {"ca_pem": "-----BEGIN CERTIFICATE-----\nA\n"}, {"ca_pem": "x"}):
            with self.assertRaises(ValueError):
                m.checked({**GOOD, **bad})

    def test_tls_checks_the_name_and_plain_has_none(self):
        tls = m.config(GOOD)
        self.assertIn('StreamDriverPermittedPeers="logs.example.com"', tls)
        self.assertIn('StreamDriverAuthMode="x509/name"', tls)
        self.assertNotIn("StreamDriver", m.config({**GOOD, "transport": "tcp"}))
        self.assertIn('protocol="udp"', m.config({**GOOD, "transport": "udp"}))


if __name__ == "__main__":
    unittest.main()

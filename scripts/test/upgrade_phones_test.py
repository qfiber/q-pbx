"""Tests for the phones `qpbx upgrade` names as not back (ansible/roles/qpbx_app/files/qpbx-upgrade): its own
functions, with runuser standing in for the database. python3 scripts/test/upgrade_phones_test.py"""
import os
import pathlib
import re
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "ansible/roles/qpbx_app/files/qpbx-upgrade"
FUNCTIONS = re.search(r"^phones\(\) \{.*?(?=^## Changing versions)", SCRIPT.read_text(), re.M | re.S)[0]


class Phones(unittest.TestCase):
    def after(self, before, *answers):
        """What is said when `before` were registered and the database then answers each of `answers` in turn."""
        tmp = pathlib.Path(tempfile.mkdtemp())
        (tmp / "phones").write_text("".join(p + "\n" for p in before))
        for i, a in enumerate(answers):
            (tmp / f"answer{i}").write_text("fail" if a is None else "".join(p + "\n" for p in a))
        fake = tmp / "runuser"
        fake.write_text(f'#!/bin/bash\ncd {tmp}; a=$(ls answer* | head -1); grep -qx fail $a && exit 1; cat $a\n'
                        '[[ $(ls answer* | wc -l) == 1 ]] || rm $a\n')
        fake.chmod(0o755)
        code = f'set -euo pipefail\nWORK={tmp}\nPHONES_WAIT=1\nsay() {{ echo "$*"; }}\nsleep() {{ command sleep 0.6; }}\n{FUNCTIONS}\nphones_back'
        r = subprocess.run(["bash", "-c", code], env={**os.environ, "PATH": f"{tmp}:{os.environ['PATH']}"}, capture_output=True, text=True)
        self.assertEqual((r.returncode, r.stderr), (0, ""))
        return r.stdout

    def test_all_back(self):
        self.assertIn("all of them", self.after(["1@a", "2@a"], ["2@a", "1@a", "3@b"]))

    def test_one_back_late(self):
        self.assertIn("all of them", self.after(["1@a", "2@a"], ["1@a"], ["1@a", "2@a"]))

    def test_the_missing_are_named(self):
        said = self.after(["1@a", "2-B@a", "2@a"], ["1@a"])
        self.assertIn("not registered yet: 2.", said)
        self.assertEqual([x.strip() for x in said.splitlines()[-2:]], ["2-B@a", "2@a"])

    def test_none_back(self):
        self.assertIn("not registered yet: 1.", self.after(["1@a"], []))

    def test_no_phones_before(self):
        self.assertEqual(self.after([], []), "")

    def test_the_database_does_not_answer(self):
        self.assertIn("could not be read", self.after(["1@a"], None))


if __name__ == "__main__":
    unittest.main()

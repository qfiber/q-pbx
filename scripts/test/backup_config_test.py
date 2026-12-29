"""Tests for ansible/roles/backup/files/qpbx-backup-config: the checks and the files it writes."""
import copy
import importlib.machinery
import json
import os
import subprocess
import tempfile
from unittest import mock
import importlib.util
import pathlib
import sys
import unittest

sys.dont_write_bytecode = True
path = pathlib.Path(__file__).resolve().parents[2] / "ansible/roles/backup/files/qpbx-backup-config"
loader = importlib.machinery.SourceFileLoader("backup_config", str(path))
spec = importlib.util.spec_from_loader("backup_config", loader)
bc = importlib.util.module_from_spec(spec)
loader.exec_module(bc)

S3 = {
    "name": "pbx.example.test", "type": "s3", "password": "p" * 20,
    "s3": {"endpoint": "s3.example.test", "port": 443, "bucket": "qpbx-backups", "region": "auto",
           "access_key": "AKID", "secret_key": "se/cret+1", "uri_style": "path", "ca_pem": ""},
    "sftp": {"host": None, "port": 22, "user": "qpbx-backup"},
    "keep": {"full": 4, "daily": 7, "weekly": 4, "monthly": 6}, "lock_days": 14,
    "db_time": "*-*-* 01:30:00", "files_time": "*-*-* 02:30:00", "data_dir": "/var/lib/qpbx", "pg_version": "17",
}


def changed(**parts):
    s = copy.deepcopy(S3)
    for key, value in parts.items():
        section, _, field = key.partition("__")
        if field:
            s[section][field] = value
        else:
            s[section] = value
    return s


class Check(unittest.TestCase):
    def refused(self, s):
        with self.assertRaises(bc.Refused):
            bc.check(s)

    def test_valid_s3_and_sftp(self):
        bc.check(copy.deepcopy(S3))
        bc.check(changed(type="sftp", sftp={"host": "backup.example.test", "port": 2222, "user": "qpbx-backup"}))

    def test_values_that_would_break_a_file(self):
        self.refused(changed(s3__secret_key="a\nrepo1-path=/"))
        self.refused(changed(s3__endpoint="https://s3.example.test"))
        self.refused(changed(name="pbx example"))
        self.refused(changed(password="short"))
        self.refused(changed(cipher="has space" * 5))

    def test_lock_longer_than_kept(self):
        self.refused(changed(lock_days=22))

    def test_a_certificate_authority_is_certificates_only(self):
        pem = "-----BEGIN CERTIFICATE-----\nMIIB+/8=\n-----END CERTIFICATE-----\n"
        bc.check(changed(s3={**S3["s3"], "ca_pem": pem}))
        for bad in ("{{ lookup('pipe', 'id') }}", pem + "{{ x }}", ["x"]):
            self.refused(changed(s3={**S3["s3"], "ca_pem": bad}))

    def test_sftp_needs_its_host(self):
        self.refused(changed(type="sftp"))


class Archiving(unittest.TestCase):
    def test_a_server_set_up_by_the_old_role_is_not_restarted(self):
        old = ("# Managed by Ansible (Q-PBX).\narchive_mode = on\n"
               "archive_command = 'pgbackrest --stanza=qpbx archive-push %p'\nwal_level = replica\n")
        new = ("# Written by qpbx-backup-config.\narchive_mode = on\n"
               "archive_command = 'pgbackrest --stanza=qpbx archive-push %p'\nwal_level = replica\n")
        self.assertEqual(bc.settings_lines(old), bc.settings_lines(new))
        self.assertNotEqual(bc.settings_lines(old), bc.settings_lines(""))


class Portal(unittest.TestCase):
    """Every outcome writes a result for the portal and clears the request."""

    def outcome(self, apply):
        d = tempfile.mkdtemp()
        open(d + "/request", "w").close()
        written = {}
        with mock.patch.object(bc, "portal_apply", apply), \
                mock.patch.object(bc, "status_put", lambda d, name, text: written.update({f"{d}/{name}": text})), \
                mock.patch.object(sys, "argv", ["qpbx-backup-config", "portal", d]):
            with self.assertRaises(SystemExit):
                bc.portal()
        return json.loads(written[d + "/result.json"]), os.path.exists(d + "/request")

    def test_refused(self):
        def refuse():
            bc.fail("not_authorized")
        self.assertEqual(self.outcome(refuse)[0]["detail"], "not_authorized")
        self.assertFalse(self.outcome(refuse)[1])

    def test_a_tool_failing_with_bytes(self):
        def broken():
            raise subprocess.CalledProcessError(1, ["restic", "init"], stderr=b"config file already exists\n")
        result, request = self.outcome(broken)
        self.assertEqual((result["ok"], result["detail"], request), (False, "config file already exists", False))

    def test_on(self):
        self.assertEqual(self.outcome(lambda: "on")[0]["ok"], True)


class UsedFolder(unittest.TestCase):
    """A target folder holding another database's or password's backups is refused in words."""

    def apply(self, stanza_rc=0, stanza_out="", restic_rc=10):
        calls = []

        def fake(cmd, **_):
            nonlocal restic_rc
            calls.append(cmd[0] if cmd[0] != "runuser" else "pgbackrest")
            if cmd[:2] == ["restic", "cat"] and "--no-lock" not in cmd:
                restic_rc = 11  # restic: locked, by the nightly cleanup
            rc, out = (stanza_rc, stanza_out) if cmd[0] == "runuser" else (restic_rc, "")
            return subprocess.CompletedProcess(cmd, 0 if cmd[1:2] == ["init"] else rc, out, "")
        with mock.patch.object(bc, "write", lambda s: None), mock.patch.object(bc, "cipher", lambda s: "c" * 40), \
                mock.patch.object(bc, "units", lambda s: None), mock.patch.object(bc, "put", lambda *a, **k: None), \
                mock.patch.object(bc, "status_put", lambda *a: None), \
                mock.patch.object(bc.subprocess, "run", fake), mock.patch.object(bc.os.path, "exists", lambda p: True):
            bc.apply(changed())
        return calls

    def test_new_folder_is_created(self):
        self.assertEqual(self.apply(), ["pgbackrest", "restic", "restic"])

    def test_a_running_cleanup_does_not_stop_an_upgrade(self):
        self.assertEqual(self.apply(restic_rc=0), ["pgbackrest", "restic"])

    def test_restic_with_another_password(self):
        with self.assertRaisesRegex(bc.Refused, "already holds backups"):
            self.apply(restic_rc=12)

    def test_pgbackrest_of_another_database(self):
        with self.assertRaisesRegex(bc.Refused, "already holds backups"):
            self.apply(stanza_rc=28, stanza_out="ERROR: [028]: backup and archive info files exist but do not match the database")

    def test_other_failures_keep_the_tool_message(self):
        with self.assertRaises(subprocess.CalledProcessError):
            self.apply(restic_rc=1)

    def test_message_fits_the_portal(self):
        try:
            self.apply(restic_rc=12)
        except bc.Refused as e:
            self.assertLessEqual(len(str(e)), 300)


class Files(unittest.TestCase):
    def test_pgbackrest_single_server(self):
        conf = bc.pgbackrest_conf(S3, "cipher")
        for line in ("repo1-type=s3", "repo1-path=/pbx.example.test/pgbackrest", "repo1-s3-key-secret=se/cret+1",
                     "repo1-cipher-pass=cipher", "repo1-retention-full=4", "resume=n",
                     "pg1-path=/var/lib/postgresql/17/main"):
            self.assertIn(line + "\n", conf)
        self.assertNotIn("repo1-storage-ca-file", conf)

    def test_pgbackrest_cell_and_sftp(self):
        s = changed(type="sftp", sftp={"host": "b.example.test", "port": 22, "user": "u"}, lock_days=0,
                    pg_hosts=["10.0.0.2", "10.0.0.3"], pg_local=False)
        conf = bc.pgbackrest_conf(s, "c")
        self.assertIn("repo1-path=/data/pbx.example.test/pgbackrest\n", conf)
        self.assertIn("pg2-host=10.0.0.3\n", conf)
        self.assertNotIn("resume=n", conf)
        self.assertIn("pg1-host=10.0.0.2\npg1-host-user=postgres\n", conf)
        both = bc.pgbackrest_conf(changed(pg_hosts=["10.0.0.2"], pg_local=True), "c")
        self.assertIn("pg1-path=/var/lib/postgresql/17/main\npg2-host=10.0.0.2\n", both)

    def test_restic(self):
        env = bc.restic_env(S3)
        self.assertIn("RESTIC_REPOSITORY=s3:https://s3.example.test:443/qpbx-backups/pbx.example.test/restic\n", env)
        self.assertIn("RESTIC_S3_BUCKET_LOOKUP=path\n", env)
        sftp = bc.restic_env(changed(type="sftp"))
        self.assertIn("RESTIC_REPOSITORY=sftp:qpbx-backup-target:/data/pbx.example.test/restic\n", sftp)

    def test_status_setup_has_no_secrets(self):
        text = bc.status_setup(S3)
        self.assertNotIn("se/cret", text)
        self.assertNotIn(S3["password"], text)
        self.assertIn("s3://qpbx-backups/pbx.example.test at s3.example.test", text)


if __name__ == "__main__":
    unittest.main()

"""Tests for priv/fax/mail_check.py: signed, forged, replayed and broken mail, with a fake DNS.

Needs python3-dkim, python3-spf, python3-publicsuffix2 and openssl (Debian 13):
  podman run --rm -v "$PWD:/src:ro,z" debian:13 bash -c 'apt-get update -qq && apt-get install -qqy \
    python3-dkim python3-spf python3-publicsuffix2 openssl >/dev/null && python3 /src/scripts/test/mail_check_test.py'
"""
import base64
import pathlib
import subprocess
import sys
import tempfile
import time
import unittest
from email.message import EmailMessage
from email.utils import formatdate

sys.dont_write_bytecode = True
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "priv" / "fax"))
import dkim  # noqa: E402
import mail_check  # noqa: E402
import spf  # noqa: E402

KEY = subprocess.run(["openssl", "genrsa", "-traditional", "2048"], capture_output=True, check=True).stdout
PUB = subprocess.run(["openssl", "rsa", "-pubout", "-outform", "DER"], input=KEY, capture_output=True,
                     check=True).stdout
TXT = {
    "acme-co.test": "v=spf1 ip4:192.0.2.10 -all",
    "evil.test": "v=spf1 ip4:203.0.113.9 -all",
    "s1._domainkey.acme-co.test": "v=DKIM1; k=rsa; p=" + base64.b64encode(PUB).decode(),
    "s1._domainkey.evil.test": "v=DKIM1; k=rsa; p=" + base64.b64encode(PUB).decode(),
}
FAX = "+97221234567@fax.acme.pbx.test"
PDF = b"%PDF-1.4 a page"
PNG = b"\x89PNG\r\n\x1a\nlogo"
GOOD_IP, OTHER_IP = "192.0.2.10", "198.51.100.7"


def lookup(name, qtype, strict=True, timeout=20):
    name = name.lower().rstrip(".")
    if DOWN:
        raise spf.TempError("DNS down")
    return [((name, "TXT"), (TXT[name].encode(),))] if qtype == "TXT" and name in TXT else []


def txt(name, timeout=5):
    if DOWN:
        raise TimeoutError("DNS down")
    return TXT.get(name.decode().lower().rstrip("."), "").encode() or None


DOWN = False
spf.DNSLookup = lookup
dkim.get_txt = txt


def mail(sender="Dana <dana@acme-co.test>", to=FAX, date=None, attach=((PDF, "application", "pdf", "a.pdf"),)):
    m = EmailMessage()
    m["From"], m["To"], m["Subject"] = sender, to, "A fax"
    m["Date"], m["Message-ID"] = formatdate(date or time.time()), "<1@acme-co.test>"
    m.set_content("See attached.")
    for data, main, sub, name in attach:
        m.add_attachment(data, maintype=main, subtype=sub, filename=name)
    return m.as_bytes(policy=m.policy.clone(linesep="\r\n"))


def sign(raw, domain=b"acme-co.test", include=(b"from", b"to", b"date", b"message-id", b"subject"), **kw):
    return dkim.sign(raw, b"s1", domain, KEY, include_headers=list(include), **kw) + raw


def check(raw, ip=OTHER_IP, envelope="bounce@relay.test"):
    with tempfile.TemporaryDirectory() as d:
        path = pathlib.Path(d) / "mail-x"
        path.write_bytes(raw)
        r = mail_check.check(str(path), ip, "mx.test", envelope)
        r["data"] = [pathlib.Path(f["path"]).read_bytes() for f in r["files"]]
        return r


def proven(r):
    return r["spf"] or r["dkim_to"] is not None


class Proof(unittest.TestCase):
    def test_spf_for_the_from_domain(self):
        r = check(mail(), GOOD_IP, "dana@acme-co.test")
        self.assertTrue(r["spf"])
        self.assertEqual((r["from"], r["data"]), ("dana@acme-co.test", [PDF]))

    def test_without_a_message_id_each_message_is_its_own(self):
        bare = mail().replace(b"Message-ID: <1@acme-co.test>\r\n", b"")
        ids = {check(m, GOOD_IP, "dana@acme-co.test")["message_id"] for m in (bare, bare, bare + b"x\r\n")}
        self.assertEqual(len(ids), 2)

    def test_forged_from(self):
        self.assertFalse(proven(check(mail(), OTHER_IP, "dana@acme-co.test")))
        # The forger's own domain passes SPF and DKIM: not the From's.
        self.assertFalse(proven(check(mail(), "203.0.113.9", "x@evil.test")))
        self.assertFalse(proven(check(sign(mail(), b"evil.test"))))

    def test_signed_by_the_from_domain_or_its_subdomain(self):
        r = check(sign(mail()))
        self.assertEqual((r["spf"], r["dkim_to"], r["data"]), (False, [FAX.lower()], [PDF]))
        # No organizational domain under a top-level domain the list does not know: the same name only.
        self.assertFalse(proven(check(sign(mail("Dana <dana@mail.acme-co.test>")))))

    def test_one_organization(self):
        same = mail_check.same_organization
        self.assertTrue(same("mail.acme.com", "ACME.com"))
        self.assertTrue(same("a.acme.co.il", "b.acme.co.il"))
        for a, b in (("acme.co.il", "evil.co.il"), ("a.github.io", "b.github.io"), ("a.zzzz", "b.zzzz"), ("", "acme.com")):
            self.assertFalse(same(a, b), (a, b))

    def test_signed_then_changed(self):
        raw = sign(mail())
        self.assertFalse(proven(check(raw.replace(b"See attached", b"Pay attached"))))
        self.assertFalse(proven(check(raw.replace(b"+97221234567", b"+19005551234"))))

    def test_signatures_that_prove_too_little(self):
        self.assertFalse(proven(check(sign(mail(), include=(b"from", b"date", b"message-id")))))
        self.assertFalse(proven(check(sign(mail(), length=True))))
        self.assertFalse(proven(check(sign(mail(), signature_algorithm=b"rsa-sha1"))))
        self.assertFalse(proven(check(sign(mail(date=time.time() - 30 * 86400)))))

    def test_headers_added_on_top(self):
        for extra in (b"To: +19005551234@fax.acme.pbx.test\r\n", b"Message-ID: <2@x>\r\n",
                      b"Cc: a@b.test\r\nCc: c@d.test\r\n"):
            self.assertFalse(proven(check(extra + sign(mail()))), extra)
        # One Cc the signature does not cover: the fax address there is not proven.
        r = check(b"Cc: +19005551234@fax.acme.pbx.test\r\n" + sign(mail()))
        self.assertEqual(r["dkim_to"], [FAX.lower()])

    def test_from_must_be_one_address(self):
        for sender in ("a@acme-co.test, b@acme-co.test", "nobody"):
            raw = mail().replace(b"From: Dana <dana@acme-co.test>", b"From: " + sender.encode())
            with self.assertRaises(mail_check.Refused):
                check(raw)
        with self.assertRaises(mail_check.Refused):
            check(b"From: boss@acme-co.test\r\n" + mail())
        r = check(mail('"dana@acme-co.test" <x@evil.test>'), "203.0.113.9", "x@evil.test")
        self.assertEqual(r["from"], "x@evil.test")

    def test_mail_no_person_wrote_is_marked(self):
        self.assertFalse(check(mail(), GOOD_IP, "dana@acme-co.test")["automatic"])
        self.assertTrue(check(mail(), GOOD_IP, "")["automatic"])
        self.assertTrue(check(mail(sender="no-reply@acme-co.test"), GOOD_IP, "dana@acme-co.test")["automatic"])
        for line in (b"Auto-Submitted: auto-replied", b"Precedence: bulk", b"List-Id: <x.acme-co.test>"):
            self.assertTrue(check(line + b"\r\n" + mail(), GOOD_IP, "dana@acme-co.test")["automatic"], line)
        self.assertFalse(check(b"Auto-Submitted: no\r\n" + mail(), GOOD_IP, "dana@acme-co.test")["automatic"])

    def test_dns_down_is_temporary(self):
        global DOWN
        DOWN = True
        try:
            self.assertTrue(check(sign(mail()))["temporary"])
            self.assertTrue(check(mail(), GOOD_IP, "dana@acme-co.test")["temporary"])
        finally:
            DOWN = False
        self.assertFalse(check(mail())["temporary"])


    def test_another_envelope_sender_of_the_domain(self):
        # SPF passes for the domain alone; the signature says more, so it is looked at too.
        r = check(mail(), GOOD_IP, "mallory@acme-co.test")
        self.assertEqual((r["spf"], r["dkim_to"]), (True, None))
        r = check(sign(mail()), GOOD_IP, "mallory@acme-co.test")
        self.assertEqual((r["spf"], r["dkim_to"]), (True, [FAX.lower()]))


class Documents(unittest.TestCase):
    def files(self, raw):
        return check(raw, GOOD_IP, "dana@acme-co.test")

    def test_built_to_break_the_parser(self):
        top = b"From: dana@acme-co.test\r\nTo: " + FAX.encode() + b"\r\nMIME-Version: 1.0\r\n"
        deep = top + b"".join(b"Content-Type: multipart/mixed; boundary=b%d\r\n\r\n--b%d\r\n" % (i, i) for i in range(5000))
        wide = top + b"Content-Type: multipart/mixed; boundary=b\r\n\r\n" + b"--b\r\n\r\nx\r\n" * 5000 + b"--b--\r\n"
        for raw in (deep, wide):
            with self.assertRaises(mail_check.Refused):
                self.files(raw)

    def test_unproven_mail_is_not_opened(self):
        self.assertEqual(check(mail())["files"], [])

    def test_other_attachments_are_named(self):
        r = self.files(mail(attach=((b"PK\x03\x04", "application", "msword", "a/b.docx"),)))
        self.assertEqual((r["files"], r["other"]), ([], ["a_b.docx"]))

    def test_the_first_bytes_decide_not_the_name(self):
        r = self.files(mail(attach=((b"MZ", "application", "pdf", "x.pdf"), (PDF, "application", "octet-stream", "y"))))
        self.assertEqual((r["data"], r["other"]), ([PDF], ["x.pdf"]))

    def test_a_logo_in_the_text_is_not_a_page(self):
        m = EmailMessage()
        m["From"], m["To"] = "dana@acme-co.test", FAX
        m.set_content("text")
        m.add_alternative("<img src='cid:logo'>", subtype="html")
        m.get_payload()[1].add_related(PNG, "image", "png", cid="<logo>")
        m.add_attachment(PNG + b"scan", maintype="image", subtype="png", filename="scan.png")
        self.assertEqual(self.files(m.as_bytes())["data"], [PNG + b"scan"])


if __name__ == "__main__":
    unittest.main()

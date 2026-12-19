#!/usr/bin/python3 -I
"""Who really sent an email, and the documents in it, for faxes sent by email.

Run by QPBX.Fax.MailCheck in its own limited process: mail_check.py MAIL OUT.json IP HELO ENVELOPE_FROM
MAIL is the raw message. Each document goes to a file next to it (MAIL-1, MAIL-2...); OUT.json says:
  from        the address in the one From header (its domain proven by spf or dkim below)
  message_id  the Message-ID, or a hash of the message when it has none
  spf         the sending server may send for the envelope sender, whose domain is From's (its
              address may be another one there)
  dkim_to     the To and Cc addresses a valid DKIM signature of From's domain covers (else null):
              a signed message proves nothing about the addresses it does not cover, since
              anyone who was ever sent one can send it on somewhere else
  temporary   no signature proves it, and a DNS lookup failed on the way: worth another try
  automatic   no person wrote it (a bounce, a vacation reply, a mailing list): never to be answered
  files       [{path, name}], PDF, TIFF, JPEG or PNG by their first bytes
  other       the names of attachments that are none of these
"Domain is From's" is DMARC's relaxed alignment: the same organizational domain. It is asked
whether or not the domain publishes a DMARC policy.
"""
import email
import email.policy
import hashlib
import json
import re
import sys
import time
from itertools import islice
from email.utils import getaddresses, mktime_tz, parsedate_tz

import dkim
import publicsuffix2
import spf

ADDRESS = re.compile(r"[^\s@<>\"(),:;\\\[\]]+@[a-z0-9.-]+\.[a-z0-9-]+")
ROBOT = re.compile(r"(no-?reply|do-?not-?reply|mailer-daemon|postmaster|bounces?)([+-].*)?@.*")
# What a DKIM signature must cover to prove more than the domain (see dkim_to).
SIGNED = {"from", "to", "date", "message-id"}
# A signed message is taken this long after its Date (mail servers retry for up to five days).
SIGNED_FOR = 5 * 24 * 3600
MAX_SIGNATURES = 5
# Parts of a message: far more than any real one, few enough to look at.
MAX_PARTS = 500
MAGIC = (b"%PDF", b"II*\x00", b"MM\x00*", b"\xff\xd8\xff", b"\x89PNG\r\n\x1a\n")
IMAGES = MAGIC[3:]
# Parts mail programs add by themselves.
IGNORED = {"application/pkcs7-signature", "application/x-pkcs7-signature",
           "application/pgp-signature", "text/vcard", "text/x-vcard", "text/calendar"}


class Refused(Exception):
    """The message cannot be taken; the text goes to the sender."""


def same_organization(a, b):
    a, b = a.lower().rstrip("."), b.lower().rstrip(".")
    # strict: None for a top-level domain the list does not have, which then needs the same name.
    org = publicsuffix2.get_sld(a, strict=True)
    return a == b or (org is not None and org == publicsuffix2.get_sld(b, strict=True))


def addresses(value):
    return [a.lower() for _, a in getaddresses([value]) if a]


def headers(message):
    """{name: [values]}, as the DKIM library reads them: what it verifies is what we use."""
    found = {}
    for name, value in message.headers:
        text = value.decode("utf-8", "replace").replace("\r", "").replace("\n", " ").strip()
        found.setdefault(name.decode("ascii", "replace").strip().lower(), []).append(text)
    return found


def sender(found):
    values = found.get("from", [])
    who = addresses(values[0]) if len(values) == 1 else []
    if len(who) != 1 or not ADDRESS.fullmatch(who[0]):
        raise Refused("the message needs one From address")
    return who[0]


def automatic(found, who, envelope):
    """RFC 3834: what must not be answered, or two machines write to each other for ever."""
    def first(name):
        return (found.get(name) or [""])[0].strip().lower()
    return (envelope in ("", "<>") or ROBOT.fullmatch(who) is not None
            or first("auto-submitted") not in ("", "no") or first("precedence") in ("bulk", "junk", "list")
            or "list-id" in found or "list-unsubscribe" in found)


def recent(found):
    parsed = parsedate_tz(found["date"][0])
    return parsed is not None and abs(time.time() - mktime_tz(parsed)) < SIGNED_FOR


def check_dkim(message, found, domain):
    """(dkim_to, a lookup failed)."""
    failed = False

    def lookup(name, timeout=5):
        # The library takes a failed lookup for a bad signature.
        nonlocal failed
        try:
            return dkim.get_txt(name, timeout)
        except Exception:
            failed = True
            raise

    once = all(len(found.get(h, [])) == 1 for h in SIGNED) and len(found.get("cc", [])) <= 1
    if not once or not recent(found):
        return None, False
    for i in range(min(len(found.get("dkim-signature", [])), MAX_SIGNATURES)):
        try:
            valid = message.verify(i, dnsfunc=lookup)
        except Exception:  # noqa: BLE001 - a broken signature, or a failed lookup (noted above)
            continue
        tags = message.signature_fields
        covered = {h.strip().lower() for h in tags.get(b"h", b"").decode("ascii", "replace").split(":")}
        # l= lets anyone add to the body, an attachment included; SHA-1 can be forged.
        if (valid and b"l" not in tags and tags.get(b"a", b"").lower().endswith(b"sha256")
                and SIGNED <= covered
                and same_organization(tags.get(b"d", b"").decode("ascii", "replace"), domain)):
            to = addresses(found["to"][0])
            return to + (addresses(found["cc"][0]) if "cc" in covered and "cc" in found else []), False
    return None, failed


def check_spf(ip, helo, envelope, domain):
    """(passed for From's domain, a lookup failed)."""
    if "@" not in envelope or not same_organization(envelope.rpartition("@")[2], domain):
        return False, False
    result = spf.check2(i=ip, s=envelope, h=helo)[0]
    return result == "pass", result == "temperror"


def documents(raw, path):
    files, other = [], []
    message = email.message_from_bytes(raw, policy=email.policy.compat32)
    parts = list(islice(message.walk(), MAX_PARTS + 1))
    if len(parts) > MAX_PARTS:
        raise Refused("the message has too many parts")
    # Pictures in a multipart/related belong to the text (a logo in the signature).
    inside = {id(part) for parent in parts if parent.get_content_type() == "multipart/related"
              and parent.is_multipart() for part in parent.get_payload()}
    for part in parts:
        kind = part.get_content_type()
        attached = part.get_content_disposition() == "attachment"
        if part.is_multipart() or kind in IGNORED or (kind in ("text/plain", "text/html") and not attached):
            continue
        name = re.sub(r"[^\w .()-]", "_", str(part.get_filename() or kind))[:100]
        data = part.get_payload(decode=True) or b""
        if data.startswith(IMAGES) and id(part) in inside:
            continue
        if data.startswith(MAGIC):
            out = f"{path}-{len(files) + 1}"
            with open(out, "wb") as f:
                f.write(data)
            files.append({"path": out, "name": name})
        else:
            other.append(name)
    return files, other


def check(path, ip, helo, envelope):
    with open(path, "rb") as f:
        raw = f.read()
    try:
        message = dkim.DKIM(raw)
    except dkim.DKIMException:
        raise Refused("the message's headers cannot be read") from None
    found = headers(message)
    who = sender(found)
    domain = who.rpartition("@")[2]
    passed, spf_failed = check_spf(ip, helo, envelope, domain)
    # SPF says nothing of who in the domain wrote it: with another envelope sender the signature is
    # looked at too (QPBX.Fax.ByMail decides which it needs).
    same = passed and envelope.lower() == who
    dkim_to, dkim_failed = (None, False) if same else check_dkim(message, found, domain)
    proven = passed or dkim_to is not None
    try:
        files, other = documents(raw, path) if proven else ([], [])
    except (Refused, OSError):
        raise
    except Exception:  # noqa: BLE001 - a message built to break the parser (nested too deep, ...)
        raise Refused("the message's parts cannot be read") from None
    return {"from": who, "message_id": (found.get("message-id") or [""])[0] or hashlib.sha256(raw).hexdigest(), "spf": passed,
            "dkim_to": dkim_to, "temporary": dkim_to is None and (spf_failed or dkim_failed),
            "automatic": automatic(found, who, envelope), "files": files, "other": other}


if __name__ == "__main__":
    if len(sys.argv) != 6:
        sys.exit("usage: mail_check.py MAIL OUT.json IP HELO ENVELOPE_FROM")
    try:
        result = check(sys.argv[1], *sys.argv[3:])
    except Refused as e:
        result = {"refused": str(e)}
    except Exception as e:  # noqa: BLE001 - one line for the app's log, no traceback
        sys.exit(f"mail_check: {type(e).__name__}: {e}")
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        json.dump(result, f)

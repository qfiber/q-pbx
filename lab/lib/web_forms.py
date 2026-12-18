"""Lab only: a web client that sends forms as a browser does (every default value, the checked
radio buttons and boxes, the selected options), for test servers driven through their own pages
(`lab/tools/freepbx_sample.py`, `lab/tools/fusionpbx_sample.py`)."""
import html.parser
import http.cookiejar
import re
import ssl
import urllib.error
import urllib.parse
import urllib.request
import uuid


class Form(html.parser.HTMLParser):
    """The fields of each <form> as a browser would send them, and each select's options."""

    def __init__(self):
        super().__init__()
        self.forms, self.cur, self.sel, self.text = [], None, None, None

    def handle_starttag(self, tag, a):
        a = dict(a)
        if tag == "form":
            self.cur = {"attrs": a, "fields": [], "selects": {}}
            self.forms.append(self.cur)
        if self.cur is None:
            return
        name = a.get("name")
        if tag == "input" and name:
            kind = (a.get("type") or "text").lower()
            if kind in ("submit", "button", "image", "file", "reset"):
                return
            if kind in ("radio", "checkbox") and "checked" not in a:
                return
            self.cur["fields"].append((name, a.get("value", "on" if kind == "checkbox" else "")))
        elif tag == "select" and name:
            self.sel = {"name": name, "first": None, "chosen": None, "multiple": "multiple" in a}
            self.cur["selects"][name] = []
        elif tag == "option" and self.sel:
            v = a.get("value", "")
            self.cur["selects"][self.sel["name"]].append(v)
            self.sel["first"] = v if self.sel["first"] is None else self.sel["first"]
            if "selected" in a:
                if self.sel["multiple"]:
                    self.cur["fields"].append((self.sel["name"], v))
                else:
                    self.sel["chosen"] = v
        elif tag == "textarea" and name:
            self.text = [name, ""]

    def handle_data(self, d):
        if self.text:
            self.text[1] += d

    def handle_endtag(self, tag):
        if tag == "select" and self.sel:
            v = self.sel["chosen"] if self.sel["chosen"] is not None else self.sel["first"]
            if not self.sel["multiple"] and v is not None:
                self.cur["fields"].append((self.sel["name"], v))
            self.sel = None
        elif tag == "textarea" and self.text:
            self.cur["fields"].append(tuple(self.text))
            self.text = None
        elif tag == "form":
            self.cur = None


class Browser:
    """Cookies, a browser's headers, and forms filled in from their defaults."""

    def __init__(self, base, referer="/"):
        self.base = base
        ctx = ssl.create_default_context()
        ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE  # lab servers' own certificates
        self.op = urllib.request.build_opener(
            urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
            urllib.request.HTTPSHandler(context=ctx))
        self.op.addheaders = [("Referer", base + referer),
                              ("User-Agent", "Mozilla/5.0 (X11; Linux x86_64) qpbx-lab")]

    def req(self, path, data=None):
        body = urllib.parse.urlencode(data, doseq=True).encode() if data is not None else None
        try:
            return self.op.open(self.base + path, body, timeout=180).read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            page = re.sub(r"(?s)<script.*?</script>|<style.*?</style>|<[^>]+>", " ", e.read().decode())
            raise SystemExit(f"{path}: {e.code} {' '.join(page.split())[:600]}")

    @staticmethod
    def form_of(page, pick=lambda f: True):
        """The page's largest form (or the largest `pick` accepts), or None."""
        p = Form()
        p.feed(page)
        forms = [f for f in p.forms if f["fields"] and pick(f)]
        return max(forms, key=lambda f: len(f["fields"])) if forms else None

    def form(self, path, pick=lambda f: True):
        return self.form_of(self.req(path), pick)

    def submit(self, path, values, drop=(), pick=lambda f: True, page_dir="/"):
        """Posts a page's form with `values` in place of its defaults (a list: the field repeated)."""
        f = self.form(path, pick)
        data = [(k, v) for k, v in f["fields"] if k not in values and k not in drop]
        for k, v in values.items():
            data += [(k, x) for x in (v if isinstance(v, list) else [v])]
        action = f["attrs"].get("action") or path
        if action.startswith("?"):
            action = path.split("?")[0] + action
        elif not action.startswith("/"):
            action = page_dir + action
        return self.req(action, data)

    def upload(self, path, values, file_field, file_name, content, pick=lambda f: True):
        """Posts a page's upload form (multipart) with one file and `values` over its defaults."""
        f = self.form(path, pick)
        fields = dict(f["fields"])
        fields.update(values)
        boundary = "----qpbxlab" + uuid.uuid4().hex
        parts = [f'--{boundary}\r\nContent-Disposition: form-data; name="{k}"\r\n\r\n{v}\r\n'.encode()
                 for k, v in fields.items()]
        parts.append((f'--{boundary}\r\nContent-Disposition: form-data; name="{file_field}"; '
                      f'filename="{file_name}"\r\nContent-Type: application/octet-stream\r\n\r\n').encode()
                     + content + b"\r\n")
        body = b"".join(parts) + f"--{boundary}--\r\n".encode()
        request = urllib.request.Request(self.base + path, body, {
            "Content-Type": f"multipart/form-data; boundary={boundary}"})
        return self.op.open(request, timeout=180).read().decode("utf-8", "replace")

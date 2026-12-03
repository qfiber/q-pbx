#!/usr/bin/env python3
"""4-26 lab check: bulk CSV import through the API on a real server, then the phones register.

A throwaway tenant gets 100 extensions from one CSV (half with their SIP password given, half
with one made up and read from the report; some with voicemail, MACs, forwarding, follow-me and
DND): the template, a dry run that writes nothing, the import, a second run that leaves them,
then every phone REGISTERs over UDP with its password and the server sees all 100. Numbers:
the platform imports 10 to a trunk and the tenant with destinations, the tenant repoints some.
Removed at the end.

usage: phase4-csv.py <vm-ip>
"""
import json, os, re, shlex, ssl, subprocess, sys, time, urllib.error, urllib.request

VM = sys.argv[1]
LAB = os.path.expanduser("~/.local/share/qpbx-lab")
HERE = os.path.dirname(os.path.abspath(__file__))
SSH = ["ssh", "-o", "IdentitiesOnly=yes", "-i", f"{LAB}/id_ed25519", "-o", f"UserKnownHostsFile={LAB}/known_hosts"]
BASE = f"https://{VM}"
RUN = format(int(time.time()), "x")
SLUG = f"csv-{RUN}"
CTX = ssl.create_default_context()
CTX.check_hostname, CTX.verify_mode = False, ssl.CERT_NONE  # the lab's self-signed certificate
results = []


def check(name, ok, detail=""):
    ok = bool(ok)
    results.append(ok)
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  ({detail})" if detail else ""), flush=True)


def app(code):
    p = subprocess.run(SSH + [f"debian@{VM}", "sudo /usr/local/sbin/qpbx rpc " + shlex.quote(code)], capture_output=True, text=True)
    m = re.search(r"JSON(.*)$", p.stdout, re.M)
    if not m:
        raise SystemExit("app call failed:\n" + p.stdout + p.stderr)
    return json.loads(m.group(1))


def api(key, method, path, body=None):
    data = body.encode() if isinstance(body, str) else None
    r = urllib.request.Request(BASE + path, data=data, method=method,
                               headers={"authorization": "Bearer " + key, "content-type": "text/csv",
                                        "host": "portal.pbx.lab.test"})
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=60) as res:
            out = res.read()
            kind = res.headers.get("content-type", "")
            return res.status, (json.loads(out) if "json" in kind else out.decode())
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


CLEANUP = '''
p = %QPBX.Core.Scope{kind: :platform}
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "csv-") do
  for d <- QPBX.Core.list_dids(p), d.tenant_id == t.id, do: QPBX.Core.delete_did(p, d, {:system, "lab"})
  QPBX.Repo.delete!(t)
end
for d <- QPBX.Core.list_dids(p), String.starts_with?(d.number, "+9723955"), do: QPBX.Core.delete_did(p, d, {:system, "lab"})
for tr <- QPBX.Core.list_trunks(p), String.starts_with?(tr.name, "csv-"), do: QPBX.Core.delete_trunk(p, tr, {:system, "lab"})
for pl <- QPBX.Core.list_plans(), String.starts_with?(pl.name, "csv-"), do: QPBX.Repo.delete!(pl)
'''

S = app(CLEANUP + f'''
alias QPBX.Core
a = {{:system, "lab"}}
p = %Core.Scope{{kind: :platform}}
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}", max_extensions: 150}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
{{:ok, _}} = Core.create_ring_group(s, %{{name: "Sales", number: "600"}}, a)
{{:ok, _}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "192.0.2.55"}}]}}, a)
{{:ok, _, tk}} = Core.create_api_key(s, %{{name: "csv", scopes: ["read", "write"]}}, a)
{{:ok, _, pk}} = Core.create_api_key(p, %{{name: "csv", scopes: ["read", "write"]}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, tkey: tk, pkey: pk}}))
''')
T, P, DOMAIN = S["tkey"], S["pkey"], S["domain"]

try:
    st, tpl = api(T, "GET", "/v1/extensions/import-template")
    check("the extensions template downloads", st == 200 and tpl.startswith("number,name,caller_id"), tpl.split("\r\n")[0])

    # 300..399: even numbers bring their password, odd ones get one made up.
    rows = ["number,name,caller_id,sip_password,mac,voicemail,voicemail_pin,voicemail_email,dnd,forward_busy,follow_me"]
    given = {}
    for n in range(300, 400):
        pw = f"Lab-{RUN}-{n}x" if n % 2 == 0 else ""
        if pw:
            given[str(n)] = pw
        rows.append(",".join([str(n), f'"Levi, Dana {n}"', "03-999-0001" if n == 300 else "", pw,
                              f"00:0B:82:00:{n // 100:02X}:{n % 100:02X}" if n % 10 == 0 else "",
                              "yes" if n % 3 == 0 else "", "739154" if n % 6 == 0 else "",
                              f"u{n}@x.test" if n % 3 == 0 else "", "yes" if n == 399 else "",
                              "600" if n == 301 else "", "0501234567 301" if n == 302 else ""]))
    csv = "\r\n".join(rows) + "\r\n"

    st, dry = api(T, "POST", "/v1/extensions/import", csv)
    items = dry["data"]["items"] if st == 200 else []
    _, exts = api(T, "GET", "/v1/extensions?limit=200")
    check("a dry run of 100 rows: all new, nothing written",
          len(items) == 100 and all(i["status"] == "new" for i in items) and exts["data"] == [],
          f"{st}, {len(items)} rows")

    t0 = time.time()
    st, done = api(T, "POST", "/v1/extensions/import?apply=true", csv)
    items = done["data"]["items"] if st == 200 else []
    secs = time.time() - t0
    check("the import: 100 extensions created", len(items) == 100 and all(i["status"] == "new" for i in items),
          f"{st}, {len(items)} rows in {secs:.1f} s")

    passwords = dict(given)
    for i in items:
        for note in i["notes"]:
            m = re.match(r"SIP login (\d+), new password: (\S+)", note)
            if m:
                passwords[m.group(1)] = m.group(2)
    pins = sum(1 for i in items for note in i["notes"] if note.startswith("voicemail PIN made up"))
    check("made-up passwords in the report for the 50 without one; PINs for the 17 without one",
          len(passwords) == 100 and pins == 17, f"{len(passwords)} passwords, {pins} PINs")

    _, exts = api(T, "GET", "/v1/extensions?limit=200")
    by = {e["number"]: e for e in exts["data"]}
    ok = (len(by) == 100 and by["300"]["external_caller_id"] == "+97239990001" and by["399"]["dnd"]
          and by["301"]["forward_busy"] == "600" and by["302"]["follow_me_numbers"] == ["+972501234567", "301"]
          and by["302"]["follow_me_enabled"])
    check("the values landed (caller ID as E.164, DND, forwarding, follow-me)", ok)

    st, again = api(T, "POST", "/v1/extensions/import?apply=true", csv)
    check("a second run leaves them", st == 200 and all(i["status"] == "exists" for i in again["data"]["items"]))

    # Every phone registers with its password.
    t0 = time.time()
    ok = 0
    for n, pw in sorted(passwords.items()):
        r = subprocess.run([sys.executable, os.path.join(HERE, "..", "tools", "sip_register.py"), VM, n, DOMAIN, pw],
                           capture_output=True, text=True, timeout=15)
        ok += r.stdout.startswith("SIP/2.0 200")
    check("all 100 phones register with the imported passwords", ok == 100, f"{ok}/100 in {time.time() - t0:.0f} s")
    seen = app(f'IO.puts("JSON" <> Jason.encode!(Enum.count(QPBX.Edge.registered_devices(), fn {{_, d}} -> d == "{DOMAIN}" end)))')
    check("the server sees 100 registered phones for the tenant", seen == 100, seen)

    # Numbers: the platform adds 10 with destinations, the tenant repoints 5.
    st, tpl = api(P, "GET", "/v1/numbers/import-template")
    check("the platform's numbers template", st == 200 and tpl.startswith("number,trunk,company"))
    rows = ["number,trunk,company,destination_type,destination"] + [
        f"0395500{n:02},{SLUG},{SLUG},{'extension' if n < 5 else 'ring_group'},{300 + n if n < 5 else 'sales'}" for n in range(10)]
    st, done = api(P, "POST", "/v1/numbers/import?apply=true", "\n".join(rows))
    check("the platform imports 10 numbers to the trunk and the tenant, pointed",
          st == 200 and [i["status"] for i in done["data"]["items"]] == ["new"] * 10)

    rows = ["number,destination_type,destination"] + [f"0395500{n:02},voicemail,{300 + n}" for n in range(5)]
    st, done = api(T, "POST", "/v1/numbers/import?apply=true", "\n".join(rows))
    _, nums = api(T, "GET", "/v1/numbers?limit=50")
    types = sorted(d["destination_type"] for d in nums["data"])
    check("the tenant repoints 5 to voicemail", st == 200 and types == ["ring_group"] * 5 + ["voicemail"] * 5, types)

    st, bad = api(T, "POST", "/v1/extensions/import", "name\nAnn\n")
    check("a file without a number column is refused", st == 400 and "number" in bad, st)
finally:
    app(CLEANUP + 'IO.puts("JSON{}")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if passed == len(results) else 1)

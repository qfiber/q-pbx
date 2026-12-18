#!/usr/bin/env python3
"""Lab check: an office's internet address changes under its phones.

Two phones behind one NAT address (127.0.0.61, private Contacts so Kamailio treats them as
behind NAT and pings them). The address changes: 202 registers again from the new one
(127.0.0.62), 201 does not and stops answering (its NAT path is gone). Checked: the company
gets one "internet address changed" alert naming 201 at once; Kamailio drops 201 after the
keep-alive timeout (about 2.5 minutes) and reports it unregistered; a call to 201 then ends at
once instead of ringing into nothing; 201 registering from the new address resolves the alert.
Every UDP phone is pinged, not only those behind NAT: 203 (its own public address in its
Contact, like a phone that learns it) is dropped the same way when it goes silent, 204 (the same,
answering) stays, and 205 on TLS (not pinged; its connection tells) stays.

usage: address-change.py <vm-ip>   (takes about four minutes)
"""
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
do, ua = lab.sipua(SSH)
SLUG = f"ka-{RUN}"
OLD, NEW = "127.0.0.61", "127.0.0.62"


def app(code):
    return lab.app(SSH, code)


CLEANUP = '''
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "ka-"), do: QPBX.Repo.delete!(t)
for p <- QPBX.Core.list_plans(), String.starts_with?(p.name, "ka-"), do: QPBX.Repo.delete!(p)
'''
TENANT = f'Enum.find(QPBX.Core.list_tenants(), &(&1.slug == "{SLUG}"))'
ALERT = f'''
import Ecto.Query
t = {TENANT}
a = QPBX.Repo.one(from(a in QPBX.Notify.Alerts.Alert, where: a.tenant_id == ^t.id and a.kind == "address_changed", order_by: [desc: a.inserted_at], limit: 1))
IO.puts("JSON" <> Jason.encode!(a && %{{state: a.state, title: a.title, message: a.message}}))
'''
CONTACTS = '''
{:ok, d} = QPBX.Edge.rpc("ul.dump", [])
IO.puts("JSON" <> Jason.encode!(for %{"Domain" => %{"AoRs" => aors}} <- d["Domains"], a <- aors, info = a["Info"] || a, user = hd(String.split(info["AoR"], "@")), user in ~w(201 203 204 205), do: user))
'''

setup = app(CLEANUP + f'''
a = {{:system, "lab"}}
{{:ok, plan}} = QPBX.Core.create_plan(%{{name: "{SLUG}"}}, a)
{{:ok, t}} = QPBX.Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "UTC", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = QPBX.Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = QPBX.Core.scope_for(u)
pw = for n <- ~w(201 202 203 204 205), into: %{{}} do
  {{:ok, e}} = QPBX.Core.create_extension(s, %{{number: n, name: "Ext " <> n, no_answer_seconds: 20}}, a)
  {{:ok, _, pw}} = QPBX.Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  {{n, pw}}
end
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pw: pw}}))
''')
time.sleep(8)  # Kamailio reloads domains and credentials


def phone(name, ip, user, private):
    r = do(cmd="phone", name=name, ip=ip, user=user, domain=setup["domain"], password=setup["pw"][user],
           mode="answer", contact_ip=private)
    return r["status"]


try:
    check("201 and 202 register behind the office's NAT address",
          phone("p201", OLD, "201", "192.168.77.11") == "200" and phone("p202", OLD, "202", "192.168.77.12") == "200")
    check("203 and 204 register with their own (public-style) address",
          phone("p203", "127.0.0.63", "203", None) == "200" and phone("p204", "127.0.0.64", "204", None) == "200")
    tls = subprocess.Popen([sys.executable, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools", "sip_tls_phone.py"),
                            VM, "205", setup["domain"], setup["pw"]["205"], "400"], stdout=subprocess.PIPE, text=True)
    check("205 registers over TLS", (tls.stdout.readline() or "").startswith("REGISTERED 200"))
    time.sleep(2)
    do(cmd="mode", name="p203", mode="silent")

    # The address changes: 202 comes back from the new one; 201's NAT path is gone.
    do(cmd="mode", name="p201", mode="silent")
    do(cmd="mode", name="p202", mode="silent")
    check("202 registers again from the new address", phone("p202b", NEW, "202", "192.168.77.12") == "200")
    time.sleep(2)
    a = app(ALERT)
    check("one alert: the internet address changed, naming 201",
          a and a["state"] == "open" and OLD in a["title"] and NEW in a["title"] and "201" in a["message"], str(a))

    # Kamailio drops 201 once it has missed the keep-alives (timeout 120 s, pings every 30 s).
    started, gone = time.time(), False
    while time.time() - started < 240 and not gone:
        time.sleep(10)
        left = app(CONTACTS)
        gone = "201" not in left and "203" not in left
    check("Kamailio drops 201 (behind NAT) and 203 (public address) after the keep-alive timeout", gone, f"{time.time() - started:.0f} s, left {left}")
    check("…and keeps 204 (answering the pings) and 205 (TLS)", "204" in left and "205" in left, str(left))
    out = lab.run(SSH, "sudo journalctl -u qpbx --since '-5min' --no-pager").stdout
    check("…and reported to the app as unregistered", "kamailio/registration" in out and gone)

    started = time.time()
    r = do(cmd="call", **{"from": "p202b", "to": "201"}, wait=30)
    took = time.time() - started
    check("a call to 201 ends at once instead of ringing 20 s into nothing", r["status"] != "200" and took < 8,
          f"{r['status']} after {took:.1f} s")

    check("201 registers again from the new address", phone("p201b", NEW, "201", "192.168.77.11") == "200")
    time.sleep(2)
    a = app(ALERT)
    check("…and the alert resolves", a and a["state"] == "resolved", str(a))
finally:
    if "tls" in dir():
        tls.terminate()
    ua.stdin.close()
    ua.terminate()
    app(CLEANUP + '\nIO.puts("JSON{}")')

failed = results.count(False)
print(f"\n{len(results) - failed} passed, {failed} failed.")
sys.exit(1 if failed else 0)

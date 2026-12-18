#!/usr/bin/env python3
"""#25 lab check: a tenant with 20,000 extensions (one device each) loads and routes calls
within normal memory. Two of its phones register (lab/tools/sipua_daemon.py on the server), call
each other a few times; the app's memory, its cache and the CDR importer are measured before and
after, and the app must not have restarted. The tenant (and its plan) is removed at the end.

usage: large-tenant.py <vm-ip> [extensions]
"""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import check, results  # noqa: E402

VM = sys.argv[1]
COUNT = int(sys.argv[2]) if len(sys.argv) > 2 else 20000
SSH = lab.ssh_to(VM)
SLUG = "large-tenant"
BATCH = 2000


def app(code):
    return lab.app(SSH, code)


def memory():
    """The app's resident memory (MB), its cache's (MB), the CDR importer's (MB) and its PID."""
    return app(r'''
mb = fn b -> div(b, 1_048_576) end
os_pid = System.pid()
[_, kb] = Regex.run(~r/VmRSS:\s+(\d+)/, File.read!("/proc/self/status"))
rss = div(String.to_integer(kb), 1024)
imp = case Process.whereis(QPBX.Telephony.CdrImporter) do
  nil -> 0
  p -> mb.(elem(Process.info(p, :memory), 1))
end
IO.puts("JSON" <> Jason.encode!(%{rss: rss, cache: mb.(:ets.info(QPBX.Telephony.Cache, :memory) * :erlang.system_info(:wordsize)),
  importer: imp, pid: os_pid}))
''')


def remove():
    app(f'''
for t <- QPBX.Core.list_tenants(), t.slug == "{SLUG}", do: {{:ok, _, _}} = QPBX.Telephony.delete_tenant(t, {{:system, "lab"}})
IO.puts("JSON1")
''')


remove()
setup = app(f'''
alias QPBX.Core
a = {{:system, "lab"}}
{{:ok, plan}} = Core.create_plan(%{{name: "large-tenant-" <> Integer.to_string(System.unique_integer([:positive]))}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "Large tenant", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
IO.puts("JSON" <> Jason.encode!(%{{id: t.id, domain: t.sip_domain}}))
''')
tid, domain = setup["id"], setup["domain"]
before = memory()
t0 = time.monotonic()
pw = {}
for start in range(10000, 10000 + COUNT, BATCH):
    got = app(f'''
alias QPBX.Core
a = {{:system, "lab"}}
s = %Core.Scope{{kind: :tenant, tenant_id: "{tid}"}}
pw = for n <- {start}..{min(start + BATCH, 10000 + COUNT) - 1}, into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: Integer.to_string(n), name: "L" <> Integer.to_string(n)}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "desk", kind: "desk_phone"}}, a)
  {{n, pw}}
end
IO.puts("JSON" <> Jason.encode!(Map.take(pw, [10000, 10001])))
''')
    pw.update(got)
print(f"{COUNT} extensions made in {time.monotonic() - t0:.0f} s", flush=True)
time.sleep(8)  # Kamailio reloads the credentials

do, ua = lab.sipua(SSH)
try:
    for i, n in enumerate(["10000", "10001"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{40 + i}", user=f"{n}-desk", domain=domain, password=pw[n])
        check(f"phone {n} of the large tenant registers", r["status"] == "200", r["status"])
    answered = 0
    t0 = time.monotonic()
    for _ in range(5):
        answered += do(cmd="call", **{"from": "p10000", "to": "10001"})["status"] == "200"
    took = time.monotonic() - t0
    check("its calls are routed and answered", answered == 5, f"{answered} of 5 in {took:.1f} s")
    r = do(cmd="call", **{"from": "p10001", "to": "10000"})
    check("…the other way too", r["status"] == "200", r["status"])
finally:
    ua.stdin.close()
    ua.terminate()

time.sleep(10)  # the CDR importer reads the calls' records
after = memory()
print(f"memory before {before}, after {after}", flush=True)
check("the app did not restart", before["pid"] == after["pid"])
check("the app's memory stays normal (under 600 MB more)", after["rss"] - before["rss"] < 600,
      f"{before['rss']} MB to {after['rss']} MB, cache {after['cache']} MB")
check("the CDR importer stays small (under 50 MB)", after["importer"] < 50, f"{after['importer']} MB")
remove()
print(f"{sum(results)}/{len(results)} passed")
sys.exit(0 if all(results) else 1)

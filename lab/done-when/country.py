#!/usr/bin/env python3
"""#70 lab check: the platform's country decides how calls work, with real calls.

The lab platform is put in the United Kingdom for the length of the check (and back after), with
a throwaway tenant that has no number format of its own. Its phone dials the British way and the
carrier gets the E.164 number; the old Israeli way reaches nobody. A caller waiting in a queue
without hold music hears the British ring tone (400 and 450 Hz), then, with another country's
tone chosen, that one (Israel's: 400 Hz alone). The company then moves to another country's number
format: that country's special numbers, set by the platform, reach the carrier as dialled. Without a number format no company can be made.

usage: country.py <vm-ip>
"""
import os
import subprocess
import sys
import time

import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
import qpbx_lab as lab  # noqa: E402
from qpbx_lab import RUN, check, results  # noqa: E402

VM = sys.argv[1]
SSH = lab.ssh_to(VM)
SLUG = f"cty-{RUN}"
DID = "+4420794" + f"{int(time.time()) % 100000:05d}"
TMP = "/run/qpbx-media"


def app(code):
    return lab.app(SSH, "alias QPBX.Core\na = {:system, \"lab\"}\np = %Core.Scope{kind: :platform}\n" + code)


FIELDS = "[:country_code, :national_prefix, :international_prefixes, :area_code, :special_numbers, :ring_tone]"
CLEANUP = f'''
for t <- Core.list_tenants(), String.starts_with?(t.slug, "cty-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "cty-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
for s <- Core.list_special_numbers(), s.country_code == "972", s.numbers == ["1700XXXXXX"], do: Core.delete_special_numbers(p, s.id, a)
for f <- Path.wildcard("{TMP}/cty-*.wav"), do: File.rm(f)
'''
KEPT = "/var/lib/qpbx/cty-number-rule"


def ring(n):
    """The share of 400 and 450 Hz in what a caller waiting in the queue hears."""
    path = f"{TMP}/cty-{n}.wav"
    r = lab.recorded_call(SSH, do, "p102", DID, path)
    time.sleep(8)
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])
    time.sleep(1)
    audio = lab.audio_samples(subprocess.run(SSH + [f"sudo cat {path}"], capture_output=True, check=True).stdout)
    spectrum = np.abs(np.fft.rfft(audio)) ** 2
    hz = np.fft.rfftfreq(len(audio), 1 / 8000)
    share = [float(spectrum[abs(hz - f) < 8].sum() / spectrum.sum()) for f in (400, 450)]
    return share, r["status"]


S = app(CLEANUP + f'''
File.write!("{KEPT}", :erlang.term_to_binary(Map.take(Core.number_rule(p), {FIELDS})))
{{:ok, _}} = Core.put_number_rule(p, Map.put(Core.number_format_of("GB"), :ring_tone, nil), a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Europe/London", locale: "en", plan_id: hd(Core.list_plans()).id}}, a)
{{:ok, _}} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{{kind: :tenant, tenant_id: t.id}}, %{{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}}, {{:system, "lab"}})
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
pws = for n <- ~w(101 102) do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: n}}, a)
  {{:ok, _, pw}} = Core.add_device(s, e, %{{label: "", kind: "softphone"}}, a)
  pw
end
{{:ok, q}} = Core.create_queue(s, %{{name: "Wait", number: "601", max_wait_seconds: 60}}, a)
{{:ok, trunk}} = Core.create_trunk(p, %{{name: "{SLUG}", auth_mode: "ip", addresses: [%{{host: "127.0.0.39", port: 5099}}]}}, a)
{{:ok, _}} = Core.create_route(s, %{{name: "out", prefixes: [], destination_class: "local", trunk_ids: [trunk.id]}}, a)
{{:ok, did}} = Core.create_did(p, %{{number: "{DID}", trunk_id: trunk.id, tenant_id: t.id}}, a)
{{:ok, _}} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{{destination_type: "queue", destination_id: q.id}}, a)
IO.puts("JSON" <> Jason.encode!(%{{domain: t.sip_domain, pws: pws, rule: QPBX.Telephony.Cache.tenant(t.id).rule.country_code}}))
''')

do, ua = lab.sipua(SSH)
try:
    check("call control has the platform's country for a company without its own", S["rule"] == "44", S["rule"])
    for n, pw in zip(("101", "102"), S["pws"]):
        r = do(cmd="phone", name=f"p{n}", ip=f"127.0.0.{n}", user=n, domain=S["domain"], password=pw, mode="answer")
        check(f"{n} registers", r["status"] == "200", r["status"])
    do(cmd="carrier", name="gb", ip="127.0.0.39", port=5099, mode="answer")

    r = do(cmd="call", **{"from": "p101", "to": "07700900123"})
    seen = do(cmd="seen", name="gb")["seen"]
    check("dialled the British way: the carrier gets the E.164 number",
          r["status"] == "200" and "+447700900123@" in (seen[0]["ruri"] if seen else ""), seen[0]["ruri"] if seen else r["status"])
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])

    r = do(cmd="call", **{"from": "p101", "to": "0501234567"})
    seen = do(cmd="seen", name="gb")["seen"]
    check("no number is read as Israeli", not any("972" in c["ruri"] for c in seen), seen[0]["ruri"] if seen else r["status"])
    if r.get("dialog"):
        do(cmd="bye", dialog=r["dialog"])

    (f400, f450), status = ring("gb")
    check("a caller waiting without music hears the British ring tone", f400 > 0.3 and f450 > 0.3, f"{status} 400 Hz {f400:.2f}, 450 Hz {f450:.2f}")
    app('{:ok, _} = Core.put_number_rule(p, %{ring_tone: "IL"}, a)\nIO.puts("JSON1")')
    time.sleep(1)
    (f400, f450), status = ring("il")
    check("another country's tone chosen: heard from the next call", f400 > 0.6 and f450 < 0.1, f"{status} 400 Hz {f400:.2f}, 450 Hz {f450:.2f}")

    def special():
        r = do(cmd="call", **{"from": "p101", "to": "1700123456"})
        time.sleep(1.5)
        calls = do(cmd="seen", name="gb")["seen"]
        return r["status"], any("sip:1700123456@" in c["ruri"] for c in calls)

    app(f'''t = Enum.find(Core.list_tenants(), &(&1.slug == "{SLUG}"))
{{:ok, _}} = Core.put_tenant_number_rule(p, t.id, Core.number_format_of("IL"), a)
IO.puts("JSON1")''')
    time.sleep(1)
    st, out = special()
    check("a company in another country: none of its special numbers until the platform sets them", not out, st)
    app('{:ok, _} = Core.put_special_numbers(p, %{country_code: "972", numbers: ["1700XXXXXX"]}, a)\nIO.puts("JSON1")')
    time.sleep(1)
    st, out = special()
    check("set by the platform for that country: sent to the carrier as dialled", st == "200" and out, st)

    refused = app('''
import Ecto.Query
{:error, out} = QPBX.Repo.transaction(fn ->
  QPBX.Repo.delete_all(from r in "number_rules", where: is_nil(r.tenant_id))
  r = Core.create_tenant(%{name: "x", slug: "cty-none", timezone: "Etc/UTC", locale: "en", plan_id: hd(Core.list_plans()).id}, a)
  QPBX.Repo.rollback(match?({:error, %{errors: [base: _]}}, r))
end)
IO.puts("JSON" <> Jason.encode!(out))
''')
    check("without a number format no company can be made", refused is True, refused)
finally:
    ua.stdin.close()
    ua.terminate()
    back = app(CLEANUP + f'''
kept = :erlang.binary_to_term(File.read!("{KEPT}"))
{{:ok, _}} = Core.put_number_rule(p, kept, a)
File.rm("{KEPT}")
IO.puts("JSON" <> Jason.encode!(Map.take(Core.number_rule(p), {FIELDS}) == kept))
''')
    check("the lab's own number format is back", back is True, back)

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if all(results) else 1)

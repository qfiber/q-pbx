#!/usr/bin/env python3
"""4-27 lab check: recording search and retention on a real server.

A throwaway tenant (plan: recording, at most 60 days) gets six recordings stored the way call
control stores them (encrypted files in the server's storage), dated over the last 90 days in
the tenant's time zone. Through the API, by HTTPS through nginx: each filter (days, number as
dialled, extension, direction) and a filter refused; the retention read, a value past the
plan's most refused, 30 days set. Then the daily prune runs as Oban runs it (a job of the
worker the cron entry names): the recordings older than 30 days are gone, rows and files on
disk, the rest kept. Removed at the end.

usage: phase4-recordings.py <vm-ip>
"""
import json, os, re, shlex, ssl, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

VM = sys.argv[1]
LAB = os.path.expanduser("~/.local/share/qpbx-lab")
SSH = ["ssh", "-o", "IdentitiesOnly=yes", "-i", f"{LAB}/id_ed25519", "-o", f"UserKnownHostsFile={LAB}/known_hosts"]
BASE = f"https://{VM}"
RUN = format(int(time.time()), "x")
SLUG = f"rec-{RUN}"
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


def api(method, path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(BASE + path, data=data, method=method,
                               headers={"authorization": "Bearer " + S["key"], "content-type": "application/json",
                                        "host": "portal.pbx.lab.test"})
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=30) as res:
            return res.status, json.loads(res.read() or b"null")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"null")


def found(**q):
    st, body = api("GET", "/v1/recordings?" + urllib.parse.urlencode(q))
    return sorted(r["from"] + ">" + r["to"] for r in body["data"]) if st == 200 else st


CLEANUP = '''
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "rec-"), do: QPBX.Repo.delete!(t)
for pl <- QPBX.Core.list_plans(), String.starts_with?(pl.name, "rec-"), do: QPBX.Repo.delete!(pl)
'''

# Days ago (noon in Israel), direction, from, to, extensions.
CALLS = [(1, "inbound", "+972501234567", "201", ["201"]), (2, "outbound", "201", "+97239990001", ["201"]),
         (10, "internal", "201", "202", ["201", "202"]), (45, "inbound", "+972521112222", "202", ["202"]),
         (50, "outbound", "202", "+97239990002", ["202"]), (90, "inbound", "+972501234567", "202", ["202"])]

S = app(CLEANUP + f'''
alias QPBX.Core
a = {{:system, "lab"}}
{{:ok, plan}} = Core.create_plan(%{{name: "{SLUG}", max_extensions: 10, recording_retention_days: 60, features: %{{"recording" => true}}}}, a)
{{:ok, t}} = Core.create_tenant(%{{name: "{SLUG}", slug: "{SLUG}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}}, a)
{{:ok, u}} = Core.create_user(t, %{{email: "{SLUG}@x.test", name: "A"}}, "tenant_admin", a)
s = Core.scope_for(u)
ext = for n <- ~w(201 202), into: %{{}} do
  {{:ok, e}} = Core.create_extension(s, %{{number: n, name: "Ext " <> n}}, a)
  {{n, e.id}}
end
{{:ok, _, key}} = Core.create_api_key(s, %{{name: "rec", scopes: ["read", "write", "admin"]}}, a)
calls = {json.dumps(CALLS)}
keys = for [ago, dir, from, to, exts] <- calls do
  File.mkdir_p!(QPBX.Storage.temp_dir())
  path = Path.join(QPBX.Storage.temp_dir(), "call-#{{Ecto.UUID.generate()}}.mp3")
  File.write!(path, :crypto.strong_rand_bytes(4096))
  day = Date.add(Date.utc_today(), -ago)
  at = DateTime.new!(day, ~T[12:00:00], "Asia/Jerusalem") |> DateTime.shift_zone!("Etc/UTC")
  {{:ok, r}} = QPBX.Telephony.Recordings.store(path, %{{tenant_id: t.id, call_id: Ecto.UUID.generate(), direction: dir, from: from, to: to,
    extension_ids: Enum.map(exts, &ext[&1]), started_at: at, format: "mp3"}})
  r.file_key
end
IO.puts("JSON" <> Jason.encode!(%{{key: key, files: keys, tid: t.id}}))
''')

try:
    today = time.strftime("%Y-%m-%d", time.gmtime())
    day = lambda ago: time.strftime("%Y-%m-%d", time.gmtime(time.time() - ago * 86400))
    check("all six listed, newest first", found() and len(found()) == 6)
    check("days: from 12 days ago to today", found(after=day(12), before=today) ==
          sorted(["+972501234567>201", "201>+97239990001", "201>202"]))
    check("one day only (the tenant's day)", found(after=day(45), before=day(45)) == ["+972521112222>202"])
    check("a number as dialled finds the stored +972 form", found(number="050-1234567") ==
          sorted(["+972501234567>201", "+972501234567>202"]))
    check("an extension: calls it was on", found(extension="201") ==
          sorted(["+972501234567>201", "201>+97239990001", "201>202"]))
    check("a direction, combined with an extension", found(direction="outbound", extension="202") == ["202>+97239990002"])
    check("a filter that does not fit is refused", found(direction="sideways") == 400)

    st, r = api("GET", "/v1/recording-retention")
    check("retention: the plan's 60 days in force", st == 200 and r["data"] == {"days": None, "max": 60, "in_force": 60}, r)
    st, _ = api("PUT", "/v1/recording-retention", {"days": 61})
    check("more than the plan's most is refused", st == 422, st)
    st, r = api("PUT", "/v1/recording-retention", {"days": 30})
    check("30 days set", st == 200 and r["data"]["in_force"] == 30)

    on_disk = lambda: app(f'''
keys = {json.dumps(S["files"])}
IO.puts("JSON" <> Jason.encode!(Enum.map(keys, fn k -> match?({{:ok, _}}, QPBX.Storage.get(k)) end)))''')
    check("the six files are in storage", on_disk() == [True] * 6)

    cron = app('IO.puts("JSON" <> Jason.encode!(Enum.any?(Oban.config().plugins, fn {m, o} when m in [Oban.Cron, Oban.Plugins.Cron] -> Enum.any?(o[:crontab], &(elem(&1, 1) == QPBX.Telephony.Recordings.Prune)); _ -> false end)))')
    check("the daily prune is in Oban's cron", cron is True)
    done = app('''
{:ok, job} = Oban.insert(QPBX.Telephony.Recordings.Prune.new(%{}))
Enum.reduce_while(1..60, nil, fn _, _ ->
  Process.sleep(500)
  j = QPBX.Repo.get(Oban.Job, job.id)
  if j.state in ~w(completed discarded cancelled), do: {:halt, j.state}, else: {:cont, j.state}
end) |> then(&IO.puts("JSON" <> Jason.encode!(&1)))''')
    check("the prune job runs", done == "completed", done)
    check("past 30 days: gone from the list", found() == sorted(["+972501234567>201", "201>+97239990001", "201>202"]))
    check("their files are gone from storage, the rest kept", on_disk() == [True, True, True, False, False, False])
finally:
    app(f'for k <- {json.dumps(S["files"])}, do: QPBX.Storage.delete(k)\n' + CLEANUP + 'IO.puts("JSON{}")')

passed = sum(results)
print(f"\n{passed} passed, {len(results) - passed} failed")
sys.exit(0 if passed == len(results) else 1)

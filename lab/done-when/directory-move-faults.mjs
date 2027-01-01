// Lab check (#10, M-6): a company moves from one cell of a directory to another and back while everything around it fails.
//   systemd-inhibit --what=sleep node lab/done-when/directory-move-faults.mjs <directory-ip> <cell-a-ip> <cell-b-ip>
// The servers of lab/done-when/directory-move.mjs; no Pebble: both cells get a self-signed certificate for the company's address.
// Copying: the line between the cells cut, each cell's app killed, the directory stopped. Paused: the line cut and the new cell stopped
// for longer than the pause may take (the old cell goes on), then the directory stopped and the old cell killed. Switched: the new
// cell killed between the directory's yes and its own commit, with the old one off. Late records over a cut line. The copy's removal
// with files that cannot be deleted, and the cell killed. Back again: the directory's yes lost. Both databases are looked at twice a second
// all the time: the company never works in two cells. About 15 minutes.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { dir, a, b, run, check, done, actor, browser, json, until, platform, company, carrier, cleanUp, join, phones } from "./directory-lab.mjs";
import { sipuaOn, sleep, sshArgs } from "./lib.mjs";

await browser.close();
const FILES = 300, slug = "dp-fault-" + run, did = "+97239" + String(Date.now()).slice(-6);
const sql = (server, q) => server.ssh(`echo ${Buffer.from(q).toString("base64")} | base64 -d | sudo -u postgres psql -qAt -v ON_ERROR_STOP=1 qpbx`).trim();
const kill = (server) => server.ssh("sudo systemctl kill -s KILL qpbx");
const stop = (server) => server.ssh("sudo systemctl stop qpbx");
const start = (server) => server.ssh("sudo systemctl start qpbx");
const cut = () => b.ssh(`sudo nft 'table inet labcut { chain o { type filter hook output priority -300; ip daddr ${a.ip} drop; }; chain i { type filter hook input priority -300; ip saddr ${a.ip} drop; }; }'`);
const mend = () => b.ssh("sudo nft delete table inet labcut 2>/dev/null || true");
// Waits without the three seconds between two looks of `until`: a pause is short.
const soon = async (what, seconds) => {
  for (const t = Date.now(); Date.now() - t < seconds * 1000; await sleep(300)) if (what()) return Math.round((Date.now() - t) / 1000) + 1;
  return false;
};
let co, move, pace;
const row = () => {
  const [state, tries, held, problem, arrived, removed, prepared] = sql(dir, `SELECT state, try, held_at, problem, arrived_at, removed_at, said->>'prepared_at' FROM directory_moves WHERE id = '${move}'`).split("|");
  return { state, try: +tries, held, problem, arrived, removed, prepared };
};
const copied = (cell) => +sql(cell, `SELECT files_done FROM moves WHERE id = '${move}'`);
const has = (cell) => sql(cell, `SELECT count(*) FROM tenants WHERE id = '${co.id}'`) === "1";
const certify = (server) => {
  const at = "/etc/qpbx/tls/tenants/" + co.domain;
  server.ssh(`sudo mkdir -p ${at} && sudo openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 -subj /CN=lab -addext subjectAltName=DNS:${co.domain} -keyout ${at}/privkey.pem -out ${at}/fullchain.pem 2>/dev/null; sudo chown -R qpbx-acme:qpbx-tls ${at}; sudo chmod 2750 ${at}; sudo sh -c 'chmod 0640 ${at}/*.pem'; sudo /usr/local/sbin/qpbx-tls-reload`);
};
const answers = (server) => until(() => { try { return server.rpc(json("true")); } catch { return false; } }, 90);

// What each cell has of it, seen all the time: "on" where it works, "held" (paused, or a copy), "none".
const now = {}, both = [], watchers = [];
const sample = (name, server) => {
  const loop = `while :; do sudo -u postgres psql -qAt qpbx -c "SELECT coalesce((SELECT CASE WHEN moving_at IS NULL THEN 'on' ELSE 'held' END FROM tenants WHERE id = '${co.id}'), 'none')" || echo unknown; sleep 0.5; done`;
  const w = spawn("ssh", [...sshArgs, `debian@${server.ip}`, loop]);
  watchers.push(w);
  createInterface({ input: w.stdout }).on("line", (l) => {
    now[name] = l;
    now[name + "_seen"] = (now[name + "_seen"] ?? 0) + 1;
    if (now.a === "on" && now.b === "on") both.push(new Date().toISOString());
  });
};

const begin = (to) => dir.rpc(`{:ok, m} = QPBX.Directory.start_move("${co.id}", "${to}", ${actor}); ${json("m.id")}`);
const ask = async () => dir.rpc(`
m = Enum.find(QPBX.Directory.list_moves(), &(&1.id == "${move}"))
theirs = Map.new(m.said["trunks"] || [], &{&1["name"], &1["id"]})
trunks = Map.new(m.old_said["trunks"] || [], &{&1["id"], theirs[&1["name"]]})
r = QPBX.Directory.switch_move(m.id, %{trunks: trunks, wait_minutes: 2, pause_minutes: 1}, ${actor})
${json("case r do {:ok, m} -> m.state; e -> inspect(e) end")}`);
const switching = async () => {
  let said;
  await until(async () => (said = await ask()) === "moving", 200);
  if (said !== "moving") throw new Error("not switched: " + said);
};
const digests = (cell) => cell.rpc(`
# The trunk is another one there; the rest differs by what each cell does with it itself.
tables = for t <- QPBX.Moves.Tables.copied(), not t.trunk, t.name not in ~w(tenants audit_logs), do: t
${json(`Map.new(tables, &{&1.name, QPBX.Moves.Company.buckets("${co.id}", &1)})`)}`);
const sums = (cell) => cell.rpc(`
import Ecto.Query
keys = for t <- ["recordings", "voicemails"], k <- QPBX.Repo.all(from r in t, where: r.tenant_id == type(^"${co.id}", :binary_id), select: r.file_key), do: k
sums = for k <- Enum.sort(keys), do: [k, case QPBX.Storage.get(k) do {:ok, bin} -> Base.encode16(:crypto.hash(:sha256, bin)); e -> inspect(e) end]
${json("%{files: length(sums), sum: Base.encode16(:crypto.hash(:sha256, :erlang.term_to_binary(sums))), bad: Enum.count(sums, fn [_, s] -> byte_size(s) != 64 end)}")}`);
const same = (from, to) => {
  const [x, y] = [digests(from), digests(to)];
  const differ = Object.keys(x).filter((t) => JSON.stringify(Object.entries(x[t]).sort()) !== JSON.stringify(Object.entries(y[t]).sort()));
  const [f, g] = [sums(from), sums(to)];
  return { ok: differ.length === 0 && f.files >= FILES + 1 && f.bad === 0 && f.sum === g.sum, said: `differ: ${differ.join() || "none"}; files ${f.files} and ${g.files}, unreadable ${f.bad} and ${g.bad}` };
};
const calling = async (server) => {
  const ua = sipuaOn(server.ip);
  phones.push(ua);
  const got = [];
  for (const [n, ip] of [["101", "127.0.0.81"], ["102", "127.0.0.82"]])
    got.push((await ua.send({ cmd: "phone", name: "p" + n, ip, user: n + "-desk", domain: co.domain, password: co.pw[n] })).status);
  await ua.send({ cmd: "carrier", name: "c", ip: "127.0.0.30", port: 5090, mode: "answer" });
  for (const [from, to] of [["p102", "101"], ["c", did]]) {
    const c = await ua.send({ cmd: "call", from, to, hold: true, wait: 15 });
    got.push(c.status);
    if (c.status === "200") await ua.send({ cmd: "bye", dialog: c.dialog });
  }
  ua.kill();
  return got.join();
};
// A commit takes long: the moment between two of them to be hit.
const slow = (server, table, when, seconds) => sql(server, `
CREATE FUNCTION lab_slow() RETURNS trigger LANGUAGE plpgsql AS $f$ BEGIN PERFORM pg_sleep(${seconds}); RETURN NULL; END $f$;
CREATE CONSTRAINT TRIGGER lab_slow AFTER ${when} ON ${table} DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION lab_slow();`);
const quick = (server) => sql(server, "DROP FUNCTION IF EXISTS lab_slow() CASCADE");
const ended = (server) => sql(server, "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE query NOT LIKE '%pg_stat_activity%' AND wait_event = 'PgSleep'");
const stored = (cell) => +cell.ssh("sudo find /var/lib/qpbx/recordings /var/lib/qpbx/voicemail -type f 2>/dev/null | wc -l");

try {
  for (const s of [dir, a, b]) { start(s); quick(s); }
  mend();
  // 10 Mbit/s: 300 recordings of 200 KB take most of a minute, so that it can be cut off.
  pace = dir.rpc(`was = QPBX.Core.platform_limits().move_mbit_per_second; {:ok, _} = QPBX.Core.update_platform_limits(%{move_mbit_per_second: 10}, ${actor}); ${json("was")}`);
  const planId = await join();
  co = company(a, slug, planId);
  carrier(a); carrier(b);
  a.rpc(`
s = %QPBX.Core.Scope{kind: :tenant, tenant_id: "${co.id}"}
tr = Enum.find(QPBX.Core.list_trunks(${platform}), &(&1.name == "dp-${run}"))
e = Enum.find(QPBX.Core.list_extensions(s), &(&1.number == "101"))
{:ok, d} = QPBX.Core.create_did(${platform}, %{number: "${did}", trunk_id: tr.id, tenant_id: "${co.id}"}, ${actor})
{:ok, _} = QPBX.Core.set_did_destination(s, d, %{destination_type: "extension", destination_id: e.id}, ${actor})
{:ok, _} = QPBX.Telephony.save_mailbox(s, e.id, %{pin: "4831"}, ${actor})
id = Ecto.UUID.dump!("${co.id}")
at = DateTime.utc_now(:second) |> DateTime.add(-7200) |> DateTime.to_naive()
file = fn area -> {:ok, key} = QPBX.Storage.put(area, :crypto.strong_rand_bytes(200_000)); key end
uuid = fn -> Ecto.UUID.bingenerate() end
QPBX.Repo.insert_all("recordings", for(_ <- 1..${FILES}, do: %{id: uuid.(), tenant_id: id, call_id: uuid.(), file_key: file.("recordings"), format: "wav", size: 200_000, duration: 12, started_at: at, inserted_at: at, updated_at: at}))
%{rows: [[box]]} = QPBX.Repo.query!("SELECT id FROM mailboxes WHERE tenant_id = $1", [id])
QPBX.Repo.insert_all("voicemails", [%{id: uuid.(), tenant_id: id, mailbox_id: box, duration: 12, file_key: file.("voicemail"), format: "wav", inserted_at: at, updated_at: at}])
${json("1")}`);
  await until(() => a.rpc(json("QPBX.Core.platform_limits().move_mbit_per_second")) === 10, 150);
  sample("a", a); sample("b", b);

  // ---- While it is copied
  move = begin("b");
  const reach = (n) => soon(() => { try { return copied(b) >= n; } catch { return false; } }, 150);
  await reach(20);
  cut();
  await sleep(3000);
  const at_cut = copied(b);
  await sleep(12000);
  check("copying: with the line cut nothing comes, and the company works", copied(b) === at_cut && at_cut < FILES && now.a === "on", `${at_cut} files`);
  mend();
  await reach(at_cut + 20);
  const at_kill = copied(b);
  kill(b);
  await answers(b);
  const more = await soon(() => copied(b) > at_kill, 150);
  check("copying: the new cell killed goes on where it was", at_kill > at_cut && more, `${at_kill} files then, on after ${more} s`);
  kill(a);
  await answers(a);
  const at_dir = copied(b);
  stop(dir);
  const alone = await soon(() => copied(b) > at_dir, 150);
  check("copying: the old cell killed, the directory stopped: it goes on without the directory", alone, `${at_dir} files then, on after ${alone} s`);
  start(dir);
  await answers(dir);
  const whole = await until(() => { const r = row(); return r.prepared && copied(b) >= FILES + 1; }, 300);
  check("then all of it is in the new cell, kept aside", whole && now.a === "on" && now.b === "none", `${copied(b)} files after ${whole} s`);

  // ---- While it is paused
  // Only once its rows came: the certificates' timer takes those of other names away.
  certify(b);
  const resumed = async (what) => {
    const ok = await until(() => row().state === "preparing" && now.a === "on", 240);
    const r = row();
    check(what, ok && r.problem && now.b === "none", `after ${ok} s: ${r.problem}`);
  };
  await switching();
  check("the old cell pauses it", await soon(() => now.a === "held", 200));
  cut();
  await resumed("paused: the line cut for longer than the pause: the old cell goes on");
  mend();
  await switching();
  await soon(() => now.a === "held", 400);
  stop(b);
  await resumed("paused: the new cell stopped for as long: the old cell goes on");
  start(b);
  await answers(b);

  // ---- The switch
  await switching();
  slow(b, "tenants", "INSERT", 30);
  await soon(() => now.a === "held", 400);
  stop(dir);
  kill(a);
  await sleep(15000);
  check("paused: the directory stopped and the old cell killed: it stays paused, and is nowhere else", now.a === "held" && now.b === "none");
  start(dir);
  const moved = await soon(() => { try { return row().state === "moved"; } catch { return false; } }, 240);
  stop(a);
  kill(b);
  const open = ended(b);
  check("the new cell killed between the directory's yes and its own commit", moved && open === "1" && !has(b), `switched after ${moved} s, ${open} commit cut off`);
  quick(b);
  const came = await until(() => now.b === "on", 200);
  check("it has the company once it is back, with the old cell off", came && now.a === "held", `after ${came} s`);
  start(a);
  await answers(a);
  const gone = await until(() => sql(a, `SELECT moved_to FROM tenants WHERE id = '${co.id}'`) === "b", 150);
  check("the old cell learns that it is gone", gone, `after ${gone} s`);
  const equal = same(a, b);
  check("every row and file is the same in both", equal.ok, equal.said);
  const rang = await calling(b);
  check("its phones register in the new cell, call each other and get its number's calls", rang === "200,200,200,200", rang);

  // ---- What the old cell stored late
  cut();
  const key = a.rpc(`
id = Ecto.UUID.dump!("${co.id}")
{:ok, key} = QPBX.Storage.put("voicemail", "late message")
at = DateTime.utc_now(:second) |> DateTime.add(-900) |> DateTime.to_naive()
QPBX.Repo.query!("UPDATE tenants SET moving_at = moving_at - interval '30 minutes' WHERE id = $1", [id])
%{rows: [[box]]} = QPBX.Repo.query!("SELECT id FROM mailboxes WHERE tenant_id = $1", [id])
QPBX.Repo.insert_all("voicemails", [%{id: Ecto.UUID.bingenerate(), tenant_id: id, mailbox_id: box, duration: 3, file_key: key, format: "wav", inserted_at: at, updated_at: at}])
${json("key")}`);
  sql(b, `UPDATE moves SET late_until = now() AT TIME ZONE 'utc' - interval '30 minutes' WHERE id = '${move}'`);
  await sleep(20000);
  mend();
  const late = await until(() => sql(b, `SELECT count(*) FROM voicemails WHERE file_key = '${key}'`) === "1", 400);
  check("a message the old cell stored late comes, over a line that was cut", late && b.rpc(json(`elem(QPBX.Storage.get("${key}"), 1)`)) === "late message", `after ${late} s`);

  // ---- The copy
  const folder = a.ssh("sudo find /var/lib/qpbx/recordings -mindepth 2 -maxdepth 2 -type d | sort | tail -1").trim();
  const had = stored(a);
  a.ssh(`sudo chattr +i ${folder}`);
  try {
    dir.rpc(`{:ok, _} = QPBX.Directory.remove_move_copy("${move}", ${actor}); ${json("1")}`);
    const rows = await until(() => now.a === "none", 200);
    await sleep(5000);
    kill(a);
    await answers(a);
    await sleep(65000);
    const left = sql(a, "SELECT count(*) FROM move_files");
    check("removal: with files that cannot be deleted, and the cell killed, it is not called removed", rows && +left === FILES && !row().removed, `${left} files noted`);
  } finally { a.ssh(`sudo chattr -i ${folder}`); }
  const clean = await until(() => row().removed, 200);
  check("then the rest goes, and the old cell has no file of it", clean && had - stored(a) === FILES + 2 && sql(a, "SELECT count(*) FROM move_files") === "0", `after ${clean} s, files ${had} -> ${stored(a)}`);

  // ---- Back, the directory's yes lost
  move = begin("a");
  await until(() => row().prepared, 300);
  certify(a);
  await switching();
  await soon(() => now.b === "held", 400);
  slow(dir, "directory_moves", "UPDATE OF moved_at", 14);
  const again = await soon(() => row().state === "moved", 240);
  const lost = now.a === "none" && now.b === "held";
  quick(dir);
  const back = await until(() => now.a === "on", 200);
  check("back again: the directory's yes lost, neither cell works until the next look, then the new one", again && lost && back, `switched after ${again} s, there after ${back} s`);
  const last = same(b, a);
  check("every row and file came back", last.ok, last.said);
  const home = await calling(a);
  check("its phones work in the first cell again", home === "200,200,200,200", home);
  sql(b, `UPDATE cdrs SET inserted_at = inserted_at - interval '40 minutes' WHERE tenant_id = '${co.id}'`);
  await until(() => sql(b, `SELECT coalesce(moved_to, '') FROM tenants WHERE id = '${co.id}'`) === "a", 150);
  await until(() => row().arrived, 150);
  dir.rpc(`{:ok, _} = QPBX.Directory.remove_move_copy("${move}", ${actor}); ${json("1")}`);
  const end = await until(() => row().removed, 300);
  check("and the other one keeps nothing", end && now.b === "none" && sql(b, "SELECT count(*) FROM move_files") === "0", `after ${end} s`);
  check("never did it work in both cells", both.length === 0 && now.a_seen > 500 && now.b_seen > 500, `${now.a_seen} and ${now.b_seen} looks; ${both.slice(0, 3).join()}`);
} finally {
  for (const w of watchers) w.kill();
  for (const p of phones) p.kill();
  mend();
  for (const s of [dir, a, b]) { start(s); quick(s); }
  await answers(dir);
  if (pace) dir.rpc(`{:ok, _} = QPBX.Core.update_platform_limits(%{move_mbit_per_second: ${pace}}, ${actor}); ${json("1")}`);
  for (const s of [a, b]) { await answers(s); cleanUp(s); if (co) s.ssh(`sudo rm -rf /etc/qpbx/tls/tenants/${co.domain}; sudo /usr/local/sbin/qpbx-tls-reload`); }
}
process.exit(done());

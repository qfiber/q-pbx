// Lab check (#9, G-7): a reseller's calls at once as one limit over the cells of a directory, given out in shares, with
// real calls.
//   node lab/done-when/directory-calls.mjs <directory-ip> <cell-a-ip> <cell-b-ip>
// The three servers of lab/done-when/directory.mjs (what they need is at its top). What an earlier run left is
// taken back first. A reseller with a limit of 4 and a company in each cell: one cell busy, both busy, emergency and
// Reach calls, a cell's app restarted, the directory stopped, a cell cut off, the limit lowered to 2 and to 1 during
// calls. In the end every call started is held against the limit by the call records of both cells. About 25 minutes.
import { mkdirSync, readFileSync } from "node:fs";
import {
  dir, a, b, run, check, done, actor, json, until, MINUTE, BOTH, company, carrier, browser, csp, eq, text, open, phones, mayTry,
  join, newReseller, platformAdmin, resellerAdmin, rows, shooter, key, v1, status, running, curl,
} from "./directory-lab.mjs";
import { lab, sipuaOn, sleep } from "./lib.mjs";

const shots = lab + "/work/directory-calls";
mkdirSync(shots, { recursive: true });
const shotAll = shooter(shots);
const cells = { a, b };
const both = ["a", "b"];
const ua = {}, held = { a: [], b: [] }, co = {}, refusals = [];
const limits = []; // [from, calls at once]
const secs = (since) => Math.round((Date.now() - since) / 1000);

const register = async () => { for (const n of both) for (const p of ["r101", "r102"]) await ua[n].send({ cmd: "register", name: p }); };
// One more call in a cell, held: its SIP status, and how long that took.
const ring = async (n, to = "102") => {
  const start = Date.now();
  const c = await ua[n].send({ cmd: "call", from: "r101", to, hold: true, wait: 10 });
  if (c.status === "200") held[n].push(c.dialog);
  else refusals.push(c.status);
  return { status: c.status, ms: Date.now() - start };
};
const drop = async (n, count = held[n].length) => { for (const d of held[n].splice(0, count)) await ua[n].send({ cmd: "bye", dialog: d }); };
// Tries until a cell has so many calls: the seconds it took, or false.
const grow = async (n, count, seconds) => {
  const start = Date.now();
  while (held[n].length < count) {
    if (Date.now() - start > seconds * 1000) return false;
    if ((await ring(n)).status !== "200") await sleep(2000);
  }
  return Math.max(1, secs(start));
};
const refused = (n) => cells[n].rpc(`
import Ecto.Query
${json('QPBX.Repo.one(from x in QPBX.Core.AuditLog, where: x.action == "call.refused", order_by: [desc: x.inserted_at], limit: 1, select: x.changes)')}`);

try {
  const planId = await join();
  mayTry();
  dir.rpc('{:ok, _} = QPBX.Core.update_plan(QPBX.Core.get_plan!("' + planId + '"), %{features: %{"reach" => true}}, ' + actor + ");" + json("1"));
  const id = newReseller("Calls", planId, ", max_concurrent_calls: 4");
  const share = () => Object.fromEntries(dir.rpc(json('QPBX.Directory.reseller_calls("' + id + '")')).map((r) => [r.cell, [r.used, r.share]]));
  const limit = (n) => { limits.push([Date.now(), n]); dir.rpc('{:ok, _} = QPBX.Core.update_reseller(QPBX.Core.get_reseller!("' + id + '"), %{max_concurrent_calls: ' + n + "}, " + actor + ");" + json("1")); };
  const live = (n) => cells[n].rpc(json('QPBX.Telephony.reseller_calls("' + id + '")'));
  await until(() => both.every((n) => cells[n].rpc(json('QPBX.Core.get_reseller("' + id + '") != nil'))), MINUTE);
  for (const n of both) {
    co[n] = company(cells[n], "dp-calls-" + n + "-" + run, planId, id);
    carrier(cells[n]);
    ua[n] = sipuaOn(cells[n].ip);
    phones.push(ua[n]);
  }
  limits.push([0, 4]);
  await sleep(9000);
  for (const n of both) {
    for (const [e, ip] of [["101", "127.0.0.91"], ["102", "127.0.0.92"]])
      await ua[n].send({ cmd: "phone", name: "r" + e, ip, user: e + "-desk", domain: co[n].domain, password: co[n].pw[e] });
    await ua[n].send({ cmd: "carrier", name: "c", ip: "127.0.0.30", port: 5090, mode: "answer" });
  }
  const even = await until(() => eq(share(), { a: [0, 2], b: [0, 2] }), 3 * MINUTE);
  check("two idle cells with a company each get half of the limit", even, even + " s: " + JSON.stringify(share()));

  // ---- One busy
  let start = Date.now();
  const three = await grow("a", 3, 240);
  check("cell a busy, b idle: a has 3 calls at once within two minutes", three && three <= 125, three + " s, " + JSON.stringify(share()));
  const fourth = await ring("a");
  const why = refused("a");
  check("a fourth there is refused at once, for the share", fourth.status !== "200" && fourth.ms < 3000 && why.limit === "reseller_max_concurrent_calls" && why.detail === "cell_share", fourth.status + " in " + fourth.ms + " ms, " + JSON.stringify(why));
  const last = await ring("b");
  const fifth = [await ring("b"), await ring("a")];
  check("the one kept for b is there at once, and a fifth over both is refused in either", last.status === "200" && fifth.every((c) => c.status !== "200" && c.ms < 3000), last.status + "; " + JSON.stringify(fifth) + " " + JSON.stringify(refused("b")));

  // ---- What the pages say
  await until(() => eq(share(), { a: [3, 3], b: [1, 1] }), MINUTE);
  const boss = await platformAdmin(dir, "boss");
  await open(boss, dir, "/platform/resellers/" + id);
  const table = await boss.$$eval("#call-shares-table tr:has(td)", (l) => l.map((r) => [...r.cells].map((c) => c.innerText.trim()).filter(Boolean)));
  check("the reseller's page shows the calls and each cell's share", eq(table, [["a", "3", "3"], ["b", "1", "1"]]) && /4 of 4/.test(await text(boss, "#call-shares")), JSON.stringify(table) + " " + (await text(boss, "#call-shares p")));
  await shotAll(boss, "shares", "/platform/resellers/" + id);
  const rob = await resellerAdmin("rob", id);
  await open(rob, dir, "/reseller");
  const home = await text(rob, "#stat-live");
  check("its own admin sees the calls of its limit, not the shares", /4\D+4/.test(home) && !/share/i.test(await text(rob, "main")), home);
  await shotAll(rob, "home", "/reseller");

  // ---- Emergency calls pass, and count
  await register();
  const help = [await ring("a", "100"), await ring("b", "100")];
  check("with the limit full an emergency call passes in both cells", help.every((c) => c.status === "200"), JSON.stringify(help) + ", in progress " + both.map(live));
  for (const n of both) await ua[n].send({ cmd: "bye", dialog: held[n].pop() });

  // ---- Both busy: what one gives up the other gets
  await sleep(3000);
  await drop("a", 2);
  const half = await grow("b", 2, 240), more = await grow("b", 3, 100);
  check("a gives up two and has one call left: b gets one of them, a keeps one free", half && half <= 125 && more === false, half + " s, " + JSON.stringify(share()));
  await drop("a");
  const moved = await grow("b", 3, 240);
  await grow("a", 1, 5);
  check("a has none left: b has 3 within two minutes", moved && moved <= 125, moved + " s, " + JSON.stringify(share()));
  const full = [await ring("b"), await ring("a")];
  check("and no fifth in either", full.every((c) => c.status !== "200"), JSON.stringify(full) + ", in progress " + both.map(live));

  // ---- Reach calls
  await drop("b"); await drop("a");
  const reachKey = b.rpc(`
s = %QPBX.Core.Scope{kind: :tenant, tenant_id: "${co.b.id}"}
p = %QPBX.Core.Scope{kind: :platform}
tr = Enum.find(QPBX.Core.list_trunks(p), &(&1.name == "dp-${run}"))
{:ok, _} = QPBX.Core.create_dial_rule(s, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All"}, ${actor})
{:ok, _} = QPBX.Core.create_route(s, %{name: "out", prefixes: [], destination_class: "local", trunk_ids: [tr.id]}, ${actor})
{:ok, _} = QPBX.Core.create_did(p, %{number: "+9723${String(Date.now()).slice(-7)}", trunk_id: tr.id, tenant_id: s.tenant_id}, ${actor})
{:ok, _} = QPBX.Reach.put_settings(s, %{rules: [], calls_per_number: nil}, ${actor})
{:ok, _, k} = QPBX.Core.create_api_key(s, %{name: "dp-${run}", scopes: ["read", "write", "calls", "admin"]}, ${actor})
${json("k")}`);
  const sound = readFileSync(new URL("../../packaging/sounds/files/en/us/callie/ivr/8000/ivr-thank_you_for_calling.wav", import.meta.url)).toString("base64");
  const ivr = b.rpc(`
s = %QPBX.Core.Scope{kind: :tenant, tenant_id: "${co.b.id}"}
{:ok, m} = QPBX.Telephony.upload_prompt(s, "Menu", Base.decode64!("${sound}"), ${actor})
{:ok, i} = QPBX.Core.create_ivr(s, %{name: "Reach", prompt_id: m.id, timeout_seconds: 10, options: [%{key: "2", type: "hangup"}]}, ${actor})
${json("i.id")}`);
  const two = await grow("a", 3, 240) && await grow("b", 1, 30);
  const wanted = v1(b, reachKey, "POST", "/reach/calls", { number: "0521234567", ivr_id: ivr, external_id: "one" });
  await sleep(12000);
  const state = () => curl(b, "-H 'Authorization: Bearer " + reachKey + "' " + b.url + "/v1/reach/calls").match(/"status":"(\w+)"/)?.[1];
  const waits = [state(), live("b")];
  check("a Reach call waits while its reseller has no call free", two && status(wanted) === "202" && waits[1] === 1 && waits[0] === "waiting", wanted.slice(0, 150) + " ... " + waits);
  await drop("a", 2);
  start = Date.now();
  const goes = await until(() => live("b") === 2, 150);
  const counted = live("b");
  check("and goes once one is, counted", goes, goes + " s, in progress in b " + counted + ", " + state());
  await ua.b.send({ cmd: "bye", dialog: "c" });
  await drop("a"); await drop("b");

  // ---- A cell's app restarted
  await register();
  await grow("a", 3, 240);
  await drop("a");
  a.ssh("sudo systemctl restart qpbx");
  await until(() => running(a), 60);
  await sleep(5000);
  const after = [];
  for (let i = 0; i < 4; i++) after.push((await ring("a")).status);
  // Idle again, a may have been brought back to its half meanwhile, or to one while b's last word was that it is full.
  const passed = after.filter((s) => s === "200").length;
  check("a's app restarted: it goes by its share at once", passed >= 1 && passed <= 3 && after[3] !== "200" && passed === share().a[1], after.join(" ") + ", " + JSON.stringify(share()));

  // ---- The directory stopped
  await register();
  dir.ssh("sudo systemctl stop qpbx");
  await sleep(70000);
  const alone = [await ring("a"), await ring("b"), await ring("b")].map((c) => c.status);
  await drop("a", 1);
  const again = await ring("a");
  check("the directory stopped: each cell goes on with its share and no more", eq(alone.map((s) => s === "200"), [false, true, false]) && again.status === "200", alone.join(" ") + ", again " + again.status);
  b.ssh("sudo systemctl restart qpbx");
  await until(() => running(b), 60);
  await drop("b");
  await sleep(5000);
  await register();
  const fromStore = [await ring("b"), await ring("b")].map((c) => c.status);
  check("also after b's app was restarted meanwhile", fromStore[0] === "200" && fromStore[1] !== "200", fromStore.join(" "));
  dir.ssh("sudo systemctl start qpbx");
  await until(() => running(dir), 60);
  await drop("a");
  const back = await grow("b", 3, 240);
  check("once it is back, b gets what a gave up", back && back <= 185, back + " s, " + JSON.stringify(share()));

  // ---- Cell b cut off
  await register();
  const cut = (on) => b.ssh(on
    ? "sudo nft 'add table inet labcut; add chain inet labcut out { type filter hook output priority -10; }; add rule inet labcut out ip daddr " + dir.ip + " tcp dport 443 drop'"
    : "sudo nft delete table inet labcut 2>/dev/null || true");
  cut(true);
  const had = share().b[1];
  await drop("b", 2);
  const inB = [await ring("b"), await ring("b"), await ring("b")].map((c) => c.status);
  check("b cut off keeps its share of " + had + ": calls go on up to it", inB.filter((s) => s === "200").length === had - 1 && inB.at(-1) !== "200", inB.join(" "));
  const only = await grow("a", 2, 200);
  check("a gets no call of it, however long it waits", only === false && held.a.length === 4 - had, "after 200 s a has " + held.a.length + ", b " + held.b.length);
  cut(false);
  await drop("b", 2);
  const free = await grow("a", 3, 240);
  check("b back: a gets what it does not use", free, free + " s, " + JSON.stringify(share()));

  // ---- The limit lowered during calls
  // Anew: the media server ends a call of these silent phones after 5 minutes.
  await drop("a"); await drop("b");
  await register();
  await grow("a", 3, 240);
  await grow("b", 1, 60);
  const before = both.map(live);
  limit(2);
  await sleep(BOTH * 1000);
  const kept = both.map(live);
  const none = [await ring("a"), await ring("b")].map((c) => c.status);
  check("the limit lowered to 2 during 4 calls: none ends, no new one starts", eq(before, [3, 1]) && eq(kept, before) && none.every((s) => s !== "200"), before + " then " + kept + ", new ones " + none.join(" ") + ", " + JSON.stringify(share()));
  await drop("a");
  const second = await grow("b", 2, 10);
  await drop("a");
  const one = await grow("a", 1, 150);
  const third = [await ring("a"), await ring("b")].map((c) => c.status);
  check("with three hung up there is one more, and no third", (second || one) && third.every((s) => s !== "200"), "in b " + second + ", in a " + one + " s, then " + third.join(" "));

  // ---- One call at once
  await drop("a"); await drop("b");
  limit(1);
  const later = await platformAdmin(dir, "later"); // the first one's session has ended meanwhile
  await open(later, dir, "/platform/resellers/" + id);
  const hint = await text(later, "#calls-below-cells");
  check("a limit of 1 for two cells: the page says what that means", /\(2\)/.test(hint), hint);
  await register();
  await sleep(BOTH * 1000);
  const first = [await ring("a"), await ring("b")].map((c) => c.status);
  const n = held.a.length ? "a" : "b", m = n === "a" ? "b" : "a";
  check("one call in one cell, none in the other", first.filter((s) => s === "200").length === 1, first.join(" ") + ", " + JSON.stringify(share()));
  await sleep(20000);
  const stays = (await ring(m)).status;
  await drop(n);
  const turn = await grow(m, 1, 200);
  check("it ends: the other cell's turn", stays !== "200" && turn, turn + " s, " + JSON.stringify(share()));
  await register();
  const mine = (await ring(n)).status;
  await drop(m);
  const swap = await grow(n, 1, 200);
  check("and back", mine !== "200" && swap, swap + " s");
  await drop(n);
  check("no CSP violations", csp.length === 0, csp.slice(0, 2).join(" | "));

  // ---- Never more than the limit, by the call records of both cells
  await sleep(8000);
  const records = both.flatMap((c) => cells[c].rpc(`
import Ecto.Query
${json(`QPBX.Repo.all(from c in QPBX.Telephony.Cdr, where: c.tenant_id == ^"${co[c].id}" and not is_nil(c.answered_at), order_by: c.started_at, select: map(c, [:call_uuid, :destination, :answered_at, :started_at, :ended_at, :leg]))`)}`).map((r) => ({ ...r, cell: c })));
  const all = [...new Map(records.map((r) => [r.call_uuid, r])).values()].map((r) => ({ ...r, from: Date.parse(r.started_at), to: Date.parse(r.ended_at) }));
  const at = (t) => limits.filter(([from]) => from <= t).at(-1)[1];
  const over = all.filter((r) => r.destination !== "100")
    .map((r) => ({ r, n: all.filter((o) => o.destination !== "100" && o.from <= r.from && o.to > r.from).length }))
    .filter(({ r, n }) => n > at(r.from));
  const most = Math.max(...all.map((r) => all.filter((o) => o.destination !== "100" && o.from <= r.from && o.to > r.from).length));
  check("by the call records of both cells no call ever started over the limit", all.length > 30 && over.length === 0, all.length + " answered calls, " + refusals.length + " refused, at most " + most + " at once" + (over.length ? "; over: " + JSON.stringify(over.slice(0, 5)) : ""));
} finally {
  for (const p of phones) p.kill();
  dir.ssh("sudo systemctl start qpbx nginx");
  a.ssh("sudo systemctl start qpbx");
  b.ssh("sudo nft delete table inet labcut 2>/dev/null; sudo systemctl start qpbx");
  await browser.close();
}
process.exit(done(shots));

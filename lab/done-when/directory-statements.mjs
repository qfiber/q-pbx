// Lab check (#9, G-7): the monthly statements of a directory, made from the days its cells give, against sums worked out
// here by hand; with real calls and a real browser.
//   node lab/done-when/directory-statements.mjs <directory-ip> <cell-a-ip> <cell-b-ip>
// The three servers of lab/done-when/directory.mjs (what they need is at its top). What an earlier run left is
// taken back first, and every statement and day of billing on the directory. A reseller with a company in each cell and
// a direct company in cell b, each calling out for real. Only a month that is over is worked out, so the day the calls
// were recorded on is copied by SQL onto days of the last four months (SPEC below says which), and the cells are made to
// have joined four months ago (billing_handover in the cells, directory_cells and directory_reseller_months). Then, by
// the hourly and daily jobs' own functions: a cell stopped, a month worked out without it, the further statement once it
// is back, approval, CSV, the reseller's view, a cell that left in the middle, one invited anew under another name whose
// months are accepted, then refused. In the end every company's month is on exactly one statement of the three servers.
// Screenshots into ~/.local/share/qpbx-lab/work/statements. About 8 minutes.
import { mkdirSync } from "node:fs";
import {
  dir, a, b, run, check, done, actor, json, cli, until, MINUTE, company, carrier, browser, csp, eq, platform, text, press, open,
  phones, mayTry, join, newReseller, tick, platformAdmin, resellerAdmin, rows, shooter, key, v1, status, running,
} from "./directory-lab.mjs";
import { lab, sipuaOn, sleep } from "./lib.mjs";

const shots = lab + "/work/statements";
mkdirSync(shots, { recursive: true });
const shotAll = shooter(shots);
const sql = (server, q) => server.rpc("r = QPBX.Repo.query!(" + JSON.stringify(q) + ");" + json("r.num_rows"));

// ---- What is owed, by docs/BILLING.md alone
const now = new Date();
const monthOf = (back) => new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - back, 1)).toISOString().slice(0, 10);
const daysIn = (month) => new Date(Date.UTC(+month.slice(0, 4), +month.slice(5, 7), 0)).getUTCDate();
const [M1, M2, M3, M4] = [1, 2, 3, 4].map(monthOf);
const PRICE = { monthly: 44.9, included: 1, extension: 3.35, minutes: 3, perMinute: { mobile: 0.085, local: 0.02 } };
const DISCOUNT = { reseller: 12.5, direct: 10 };
// By month and company: the days it was there, its extensions, and how many of those days had the calls.
const SPEC = {
  [M4]: { ma: [1, 28, 2, 3] },
  [M3]: { ma: [1, 30, 2, 9], mb: [1, 30, 2, 12], md: [4, 17, 2, 5] },
  [M2]: { ma: [10, 31, 2, 20], mb: [1, 31, 3, 14], md: [1, 31, 2, 1] },
  [M1]: { ma: [1, 30, 2, 2], mb: [1, 30, 2, 30], md: [15, 30, 4, 6] },
};
const cents = (x) => Math.round(x * 100 + 1e-6);
const seconds = {}; // of each company's calls, by its call records
const owed = (month, name) => {
  const [first, to, extensions, calling] = SPEC[month][name];
  const last = Math.min(to, daysIn(month)), days = last - first + 1, part = days / daysIn(month);
  let free = Math.ceil((PRICE.minutes * days) / daysIn(month)), sum = cents(PRICE.monthly * part) + cents(PRICE.extension * (extensions - PRICE.included) * part);
  for (const c of ["mobile", "local"]) {
    const used = Math.ceil(((seconds[name][c] ?? 0) * Math.min(calling, days)) / 60), off = Math.min(used, free);
    free -= off;
    sum += cents((used - off) * PRICE.perMinute[c]);
  }
  return sum;
};
const total = (month, names, discount) => {
  const sum = names.reduce((s, n) => s + owed(month, n), 0);
  return sum - Math.round((sum * discount) / 100 + 1e-6);
};

const phase = async (what) => console.log("---- " + what);
const co = {}, ua = {}, where = { ma: a, mb: b, md: b };
try {
  for (const s of [dir, a, b]) for (const t of ["billing_statements", "billing_days", "billing_sources", "billing_cell_discounts", "directory_reseller_months"])
    sql(s, "DELETE FROM " + t);
  const planId = await join();
  mayTry();
  for (const s of [a, b]) sql(s, "DELETE FROM billing_handover WHERE until IS NOT NULL");
  dir.rpc(`
{:ok, _} = QPBX.Core.update_platform_settings(%{billing_currency: "EUR"}, ${actor})
{:ok, _} = QPBX.Billing.put_prices(QPBX.Core.get_plan!("${planId}"), %{monthly: "${PRICE.monthly}", included_extensions: ${PRICE.included}, extension_price: "${PRICE.extension}", included_minutes: ${PRICE.minutes}, included_classes: ["local", "mobile"], minute_prices: %{"local" => "${PRICE.perMinute.local}", "mobile" => "${PRICE.perMinute.mobile}"}}, ${actor})
for x <- ["+972501", "+972521"], not Enum.any?(QPBX.Core.list_number_classes(), &(&1.prefix == x)), do: {:ok, _} = QPBX.Core.create_number_class(${platform}, %{prefix: x, class: "mobile"}, ${actor})
${json("1")}`);
  const id = newReseller("Money", planId, "");
  dir.rpc('{:ok, _} = QPBX.Billing.put_discount(QPBX.Core.get_reseller!("' + id + '"), "' + DISCOUNT.reseller + '", ' + actor + ");" + json("1"));
  await until(() => [a, b].every((s) => s.rpc(json('QPBX.Core.get_reseller("' + id + '") != nil and Enum.any?(QPBX.Core.list_number_classes(), &(&1.prefix == "+972521"))'))), 2 * MINUTE);

  // ---- Real calls out of each company
  for (const [n, s] of Object.entries(where)) co[n] = company(s, "dp-" + n + "-" + run, planId, n === "md" ? undefined : id);
  for (const s of [a, b]) carrier(s);
  b.rpc('{:ok, _} = QPBX.Billing.put_discount(QPBX.Core.get_tenant!("' + co.md.id + '"), "' + DISCOUNT.direct + '", ' + actor + ");" + json("1"));
  for (const [n, s] of Object.entries(where))
    s.rpc(`
s = %QPBX.Core.Scope{kind: :tenant, tenant_id: "${co[n].id}"}
tr = Enum.find(QPBX.Core.list_trunks(${platform}), &(&1.name == "dp-${run}"))
{:ok, _} = QPBX.Core.create_dial_rule(s, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All"}, ${actor})
{:ok, _} = QPBX.Core.create_route(s, %{name: "out", prefixes: [], destination_class: "local", trunk_ids: [tr.id]}, ${actor})
${json("1")}`);
  await sleep(9000);
  for (const [k, s] of [["a", a], ["b", b]]) {
    ua[k] = sipuaOn(s.ip);
    phones.push(ua[k]);
    await ua[k].send({ cmd: "carrier", name: "c", ip: "127.0.0.30", port: 5090, mode: "answer" });
  }
  const said = [];
  for (const [n, list] of [["ma", [["021234567", 4], ["0521234567", 9]]], ["mb", [["0501234567", 14], ["021234567", 6], ["0521234567", 3]]], ["md", [["021234567", 11]]]]) {
    const u = where[n] === a ? ua.a : ua.b;
    await u.send({ cmd: "phone", name: n, ip: "127.0.0.9" + Object.keys(where).indexOf(n), user: "101-desk", domain: co[n].domain, password: co[n].pw["101"] });
    for (const [to, secs] of list) {
      const c = await u.send({ cmd: "call", from: n, to, hold: true, wait: 12 });
      said.push(n + " " + to + " " + c.status);
      await sleep(secs * 1000);
      await u.send({ cmd: "bye", dialog: c.dialog });
    }
  }
  await sleep(8000);
  for (const [n, s] of Object.entries(where)) {
    const records = s.rpc(`
import Ecto.Query
${json(`QPBX.Repo.all(from c in QPBX.Telephony.Cdr, where: c.tenant_id == ^"${co[n].id}" and c.leg == "b" and c.billsec > 0, select: map(c, [:destination, :billsec]))`)}`);
    seconds[n] = {};
    for (const r of records) { const c = /^\+9725/.test(r.destination) ? "mobile" : "local"; seconds[n][c] = (seconds[n][c] ?? 0) + r.billsec; }
  }
  const recorded = Object.fromEntries(Object.entries(where).map(([n, s]) => [n, s.rpc(`
:ok = QPBX.Billing.Day.record()
import Ecto.Query
${json(`QPBX.Repo.one(from d in QPBX.Billing.Day, where: d.tenant_id == ^"${co[n].id}", select: d.seconds)`)}`)]));
  const sorted = (o) => JSON.stringify(Object.entries(o).sort());
  check("real calls out of all three, and each cell's day has the seconds of its call records", said.every((s) => s.endsWith("200")) && Object.keys(where).every((n) => sorted(recorded[n]) === sorted(seconds[n])), said.join(", ") + "; " + JSON.stringify(seconds));

  // ---- Four months made of that day
  const fill = (n, month) => {
    const [first, last, extensions, calling] = SPEC[month][n];
    sql(where[n], "INSERT INTO billing_days (tenant_id, day, tenant_name, reseller_id, reseller_name, plan_id, extensions, suspended, seconds, own, billed) " +
      "SELECT d.tenant_id, '" + month + "'::date + g - 1, d.tenant_name, d.reseller_id, d.reseller_name, d.plan_id, CASE WHEN g = " + first + " THEN " + extensions + " ELSE 2 END, false, CASE WHEN g < " + (first + calling) + " THEN d.seconds ELSE '{}' END, false, false " +
      "FROM billing_days d, generate_series(" + first + ", " + Math.min(last, daysIn(month)) + ") g WHERE d.tenant_id = '" + co[n].id + "' AND d.day > '" + monthOf(0) + "'::date - 1 ORDER BY 2 ON CONFLICT DO NOTHING");
  };
  for (const n of Object.keys(where)) for (const m of [M3, M2, M1]) fill(n, m);
  for (const s of [a, b]) sql(s, "UPDATE billing_handover SET since = '" + M3 + "'");
  sql(dir, "UPDATE directory_cells SET inserted_at = '" + M3 + "', joined_at = '" + M3 + "'");
  const noted = (cell) => { for (const m of [M4, M3, M2, M1]) sql(dir, "INSERT INTO directory_reseller_months (cell_id, reseller_id, month, name, cell) SELECT c.id, '" + id + "', '" + m + "', 'Dp Money', c.name FROM directory_cells c WHERE c.name = '" + cell + "' ON CONFLICT DO NOTHING"); };
  noted("a"); noted("b");

  const collect = (today) => dir.rpc(":ok = QPBX.Directory.BillingDays.collect(" + (today ? 'Date.from_iso8601!("' + today + '")' : "") + ");" + json("1"));
  const daily = () => dir.rpc("{:ok, made} = QPBX.Billing.Statements.draft_last_month();" + json("length(made)"));
  const list = (server) => server.rpc(json(`for s <- QPBX.Billing.list_statements(${platform}), do: %{id: s.id, month: s.month, who: s.customer_name, total: s.total, status: s.status, number: s.number, further: s.further, companies: Enum.map(s.sections, & &1.name)}`));
  const of = (month, all = list(dir)) => all.filter((s) => s.month === month);
  const name = (n) => "dp-" + n + "-" + run;
  const sum = (s) => cents(Number(s.total));
  const brief = (l) => l.map((s) => s.who.replace("-" + run, "") + (s.further ? " further " : " ") + s.total + " " + s.status + " [" + s.companies.map((c) => c.replace("-" + run, "").slice(3)) + "]").join("; ");

  // ---- Cell b stopped
  await phase("cell b stopped");
  b.ssh("sudo systemctl stop qpbx");
  collect(M2.slice(0, 8) + "05"); // as if it were then: one month over
  const made0 = daily();
  check("cell b stopped: no draft by itself", made0 === 0 && list(dir).length === 0, made0 + " drafts");
  const boss = await platformAdmin(dir, "boss");
  const billing = "/platform/billing/statements";
  const see = async (month) => { await open(boss, dir, billing + "?month=" + month.slice(0, 7)); await sleep(800); };
  await see(M3);
  const held = await text(boss, "#statements-held");
  check("Statements names it and why, and cell a not", /\bb\b/.test(await text(boss, "#held-b")) && !(await boss.$("#held-a")), held.slice(0, 420));
  await shotAll(boss, "held", billing + "?month=" + M3.slice(0, 7));
  const dk = key(dir, platform);
  const api = v1(dir, dk, "POST", "/billing/statements/draft", { month: M3 });
  check("the API refuses to work it out, naming the cell", status(api) === "422" && /cells_missing/.test(api) && /"b"/.test(api), api.slice(0, 220));
  await see(M3);
  await press(boss, "#draft");
  await sleep(1500);
  let m3 = of(M3);
  const ledger = dir.rpc(json('Enum.find(QPBX.Core.list_audit_logs(limit: 50), &(&1.action == "billing.drafted_incomplete")).changes'));
  check("an admin works it out all the same: a statement with cell a's company alone, to the cent, audited with the cell's name", m3.length === 1 && eq(m3[0].companies, [name("ma")]) && sum(m3[0]) === total(M3, ["ma"], DISCOUNT.reseller) && eq(ledger.cells, ["b"]), brief(m3) + " by hand " + total(M3, ["ma"], DISCOUNT.reseller) + " cents; " + JSON.stringify(ledger));
  await open(boss, dir, billing + "/" + m3[0].id);
  await press(boss, "#approve");
  await sleep(1500);
  check("approved on its page", of(M3)[0].status === "approved" && /Approved, no\. \d+/.test(await text(boss, "main")), (await text(boss, "main")).slice(0, 160));

  // ---- It is back
  await phase("cell b back");
  b.ssh("sudo systemctl start qpbx");
  await until(() => running(b), 60);
  await sleep(5000);
  const third = M1.slice(0, 8) + "03"; // last month has only begun
  collect(third);
  const made = daily();
  m3 = of(M3);
  const further = m3.find((s) => s.further), direct3 = m3.find((s) => s.who === name("md"));
  check("b back: a further statement with its company alone, and its direct one's, to the cent", m3.length === 3 && further && eq(further.companies, [name("mb")]) && sum(further) === total(M3, ["mb"], DISCOUNT.reseller) && sum(direct3) === total(M3, ["md"], DISCOUNT.direct),
    made + " drafts: " + brief(m3) + "; by hand " + total(M3, ["mb"], DISCOUNT.reseller) + " and " + total(M3, ["md"], DISCOUNT.direct) + " cents");
  const m2 = of(M2);
  const whole = m2.find((s) => s.who === "Dp Money"), direct2 = m2.find((s) => s.who === name("md"));
  check("the month every cell gave: one statement with the companies of both cells, to the cent, and the direct one's", m2.length === 2 && !whole.further && eq(whole.companies, [name("ma"), name("mb")]) && sum(whole) === total(M2, ["ma", "mb"], DISCOUNT.reseller) && sum(direct2) === total(M2, ["md"], DISCOUNT.direct),
    brief(m2) + "; by hand " + total(M2, ["ma", "mb"], DISCOUNT.reseller) + " and " + total(M2, ["md"], DISCOUNT.direct) + " cents");
  const before = list(dir);
  collect(third); daily();
  check("both jobs a second time change nothing", eq(list(dir), before), before.length + " statements");
  await shotAll(boss, "month", billing + "?month=" + M2.slice(0, 7));
  await shotAll(boss, "statement", billing + "/" + further.id);

  // ---- The reseller's view
  await phase("the reseller");
  const rob = await resellerAdmin("rob", id);
  const rk = key(dir, '%QPBX.Core.Scope{kind: :reseller, reseller_id: "' + id + '"}');
  const theirs = () => JSON.parse(v1(dir, rk, "GET", "/billing/statements", {}).slice(0, -4)).data;
  await open(rob, dir, "/reseller/statements");
  const early = [(await rows(rob, "statements")).length, theirs().length];
  for (const s of [further, direct3, whole, direct2]) v1(dir, dk, "POST", "/billing/statements/" + s.id + "/approve", {});
  await open(rob, dir, "/reseller/statements");
  const robs = await rows(rob, "statements");
  check("the reseller sees the approved ones only, its own, the further one named so", eq(early, [1, 1]) && robs.length === 3 && theirs().length === 3 && robs.filter((r) => /Further/.test(r.join())).length === 1 && theirs().filter((s) => s.further).length === 1, JSON.stringify(early) + " then " + JSON.stringify(robs));
  await shotAll(rob, "reseller", "/reseller/statements");
  const csvOf = (p, path) => p.evaluate(async (u) => (await fetch(u)).text(), path);
  const parse = (t) => { const [head, ...l] = t.trim().split(/\r?\n/).map((x) => x.split(",")); return l.map((r) => Object.fromEntries(head.map((h, i) => [h, r[i]]))); };
  await see(M3);
  const all = [M3, M2].map((m) => of(m));
  const csvs = [];
  for (const m of [M3, M2]) csvs.push(parse(await csvOf(boss, billing + "/export?month=" + m.slice(0, 7))));
  const adds = csvs.every((l, i) => all[i].every((s) => l.filter((r) => Number(r.number) === s.number).reduce((x, r) => x + Math.round(Number(r.amount) * 100), 0) === sum(s)));
  check("the CSV's rows add up to every statement, its last column says which is a further one", adds && csvs[0].some((r) => r.further === "true") && csvs[0].some((r) => r.further === "false") && csvs[1].every((r) => r.further === "false"), csvs.map((l) => l.length + " rows").join(", "));
  const own = parse(await csvOf(rob, "/reseller/statements/export"));
  check("the reseller's CSV has its own only", own.length > 0 && own.every((r) => r.customer === "Dp Money"), own.length + " rows");
  const again = v1(dir, dk, "POST", "/billing/statements/" + whole.id + "/approve", {});
  check("an approved one is not approved twice", status(again) === "422" && /approved/.test(again), again.slice(0, 160));

  // ---- What a cell says of these months
  const inCell = await platformAdmin(b, "local");
  await open(inCell, b, billing + "?month=" + M2.slice(0, 7));
  const bk = key(b, platform);
  const refused = v1(b, bk, "POST", "/billing/statements/draft", { month: M2 });
  check("in the cell Statements leads to the directory and works nothing out", (await text(inCell, "#statements-elsewhere")).includes(dir.url) && !(await inCell.$("#draft")) && /422|409/.test(status(refused)), (await text(inCell, "#statements-elsewhere")).slice(0, 200) + " " + refused.slice(0, 150));

  // ---- Cell b leaves in the middle of last month
  await phase("cell b leaves");
  collect(M1.slice(0, 8) + "10"); // some of its days are here already
  const some = dir.rpc(json('(import Ecto.Query; QPBX.Repo.aggregate(from(d in QPBX.Billing.Day, where: d.tenant_id == ^"' + co.mb.id + '" and d.day >= ^Date.from_iso8601!("' + M1 + '")), :count))'));
  cli(b, "directory_leave()");
  sql(b, "UPDATE billing_handover SET until = '" + M1 + "'"); // as if it had left then
  const left = cli(dir, 'directory_remove("b")');
  collect(); daily();
  let m1 = of(M1);
  check("b gone in the middle of a month, after " + some + " days of it: the directory bills a's company only", some > 0 && m1.length === 1 && eq(m1[0].companies, [name("ma")]) && sum(m1[0]) === total(M1, ["ma"], DISCOUNT.reseller), brief(m1) + "; " + left);
  await see(M1);
  check("and says that b bills it itself", /\bb\b/.test(await text(boss, "#statements-in-cells")), (await text(boss, "#statements-in-cells")).slice(0, 260));
  const own1 = v1(b, bk, "POST", "/billing/statements/draft", { month: M1 });
  const inB = of(M1, list(b));
  check("b works the whole month out itself, its reseller without the directory's discount", status(own1) === "204" && inB.length === 2 && sum(inB.find((s) => s.who === "Dp Money")) === total(M1, ["mb"], 0) && sum(inB.find((s) => s.who === name("md"))) === total(M1, ["md"], DISCOUNT.direct), own1.slice(0, 120) + " " + brief(inB) + "; by hand " + total(M1, ["mb"], 0) + " and " + total(M1, ["md"], DISCOUNT.direct));
  await open(inCell, b, billing + "?month=" + M2.slice(0, 7));
  const warned = await text(inCell, "#statements-left");
  const twice = v1(b, bk, "POST", "/billing/statements/draft", { month: M2 });
  check("the months before were the directory's: not worked out there unless confirmed", /directory/.test(warned) && status(twice) === "422" && of(M2, list(b)).length === 0, warned.slice(0, 160) + " " + twice.slice(0, 140));

  // ---- Cell a invited anew under another name: accepted
  await phase("cell a under another name");
  const renamed = async (from, to) => {
    cli(dir, 'directory_remove("' + from + '")');
    cli(dir, 'directory_release("' + from + '")');
    const token = cli(dir, 'directory_invite("' + to + '", "' + a.url + '")').split("\n").pop();
    a.ssh("echo '" + token + "' | sudo /usr/local/sbin/qpbx rpc 'QPBX.Release.directory_join(\"" + dir.url + "\")'");
    tick(id, [to]);
    noted(to);
  };
  const settled = brief(list(dir));
  await renamed("a", "c");
  const removed = () => JSON.parse(v1(dir, dk, "GET", "/billing/removed-cells", {}).slice(0, -4)).data.filter((c) => c.name === "a").map((c) => [c.months, c.stay]);
  const gone = removed();
  const old = dir.rpc(json('QPBX.Repo.query!("SELECT cell_id::text FROM billing_sources WHERE cell = $1 LIMIT 1", ["a"]).rows |> hd() |> hd()'));
  collect(); daily();
  const shared = removed(), drop = v1(dir, dk, "DELETE", "/billing/removed-cells/" + old, {});
  check("a month it gave under both names and nobody approved: the old name's days cannot be dropped any more", eq(gone, [[[M1], []]]) && shared.length === 0 && /^4/.test(status(drop)) && of(M1).length === 1 && of(M1)[0].status === "draft", JSON.stringify(gone) + " then " + JSON.stringify(shared) + " " + drop.slice(0, 160) + "; " + brief(of(M1)));
  await see(M1);
  const claim = await text(boss, "[id^=claim-]");
  check("a cell invited anew under another name: the months it claims wait for an admin", /\bc\b/.test(claim) && brief(list(dir)) === settled, claim.slice(0, 330));
  await shotAll(boss, "claim", billing + "?month=" + M1.slice(0, 7));
  await see(M1);
  await press(boss, "[id^=claim-] button[phx-click=accept_months]");
  await sleep(1500);
  collect(); daily();
  check("accepted: asked for again, and nobody is billed twice", !(await boss.$("[id^=claim-]")) && brief(list(dir)) === settled, brief(of(M1)));
  v1(dir, dk, "POST", "/billing/statements/" + of(M1)[0].id + "/approve", {});

  // ---- And once more: refused
  fill("ma", M4);
  sql(a, "UPDATE billing_handover SET since = '" + M4 + "' WHERE until IS NULL");
  await renamed("c", "d");
  collect(); daily();
  await see(M1);
  const claim2 = await text(boss, "[id^=claim-]");
  await press(boss, "[id^=claim-] button[phx-click=refuse_months]");
  await sleep(1500);
  collect(); daily();
  const own4 = of(M4);
  const whose = a.rpc(json('Enum.map(["' + [M4, M3, M2, M1, monthOf(0)].join('", "') + '"], &QPBX.Billing.whose_month(Date.from_iso8601!(&1)))'));
  check("refused: on no statement here, and the cell is told that they are its own", own4.length === 0 && whose[0] === "left" && whose[4] === "directory", claim2.slice(0, 200) + " ... " + JSON.stringify(whose));
  const inA = await platformAdmin(a, "locala");
  await open(inA, a, billing + "?month=" + M4.slice(0, 7));
  await press(inA, "#draft");
  await sleep(1500);
  const a4 = of(M4, list(a));
  check("the cell's admin works that month out there, after a confirmation", a4.length === 1 && sum(a4[0]) === total(M4, ["ma"], 0), brief(a4) + "; by hand " + total(M4, ["ma"], 0) + " cents; " + (await text(inA, "#statements-left")).slice(0, 120));

  // ---- Nobody twice, nobody not at all
  const billed = {};
  for (const [k, s] of [["directory", dir], ["a", a], ["b", b]]) for (const s2 of list(s)) for (const c of s2.companies) (billed[s2.month + " " + c.replace("-" + run, "").slice(3)] ??= []).push(k);
  const want = Object.entries(SPEC).flatMap(([m, l]) => Object.keys(l).map((n) => m + " " + n));
  check("over the three servers every company's month is on exactly one statement", want.every((w) => billed[w]?.length === 1) && Object.keys(billed).length === want.length, JSON.stringify(billed));
  check("no CSP violations", csp.length === 0, csp.slice(0, 2).join(" | "));
} finally {
  for (const p of phones) p.kill();
  dir.ssh("sudo systemctl start qpbx nginx");
  b.ssh("sudo systemctl start qpbx");
  await browser.close();
}
process.exit(done(shots));

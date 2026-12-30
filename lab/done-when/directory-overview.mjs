// Lab check (#9, G-6): the directory's pages over all cells and a reseller's limits counted over them, with a
// real browser and real calls.
//   node lab/done-when/directory-overview.mjs <directory-ip> <cell-a-ip> <cell-b-ip>
// The three servers of lab/done-when/directory.mjs (what they need is at its top). What an earlier run left is
// taken back first. The platform's and a reseller's pages (companies, calls, cells) against what the cells hold, a
// cell's nginx stopped or frozen and its app stopped, a cell unticked, a reseller suspended and its admin removed
// with a page open; limits used in one cell and refused in the other, in the portal and through /v1, also with the
// directory down; nothing made on the directory; an installation in no directory. Phones call throughout.
// Screenshots, English and Arabic, wide and phone, into ~/.local/share/qpbx-lab/work/overview. About 19 minutes.
import { mkdirSync, writeFileSync } from "node:fs";
import {
  dir, a, b, run, password, check, done, actor, json, cli, link, until, MINUTE, company, carrier, browser, csp, watch,
  beside, text, at, press, open, goOn, calls, phones, mayTry, keepCalling, quiet, join, curl,
} from "./directory-lab.mjs";
import { fill, lab, setUpAccount, shot, sipuaOn, sleep, submit } from "./lib.mjs";

const shots = lab + "/work/overview";
mkdirSync(shots, { recursive: true });
const platform = "%QPBX.Core.Scope{kind: :platform}";
const cells = { a, b };
const eq = (x, y) => JSON.stringify(x) === JSON.stringify(y);
const list = (names) => "[" + names.map((n) => '"' + n + '"').join() + "]";

// What a cell really holds, to compare the pages with.
const truth = (cell) => cell.rpc("import Ecto.Query\n" +
  json("for t <- QPBX.Core.list_tenants(), do: %{name: t.name, ext: QPBX.Repo.aggregate(from(e in QPBX.Core.Extension, where: e.tenant_id == ^t.id), :count)}"));
const newReseller = (name, planId, limits) => dir.rpc(
  '{:ok, r} = QPBX.Core.create_reseller(%{name: "Dp ' + name + '", slug: "dp-' + name.toLowerCase() + "-" + run + '", plan_ids: ["' + planId + '"]' + limits + "}, " + actor + ")\n" +
  ':ok = QPBX.Directory.put_reseller_cells(r, ["a", "b"], ' + actor + ")\n{:ok, _} = QPBX.Core.finish_reseller_onboarding(r, " + actor + ")\n" + json("r.id"));
const tick = (id, names) => dir.rpc(':ok = QPBX.Directory.put_reseller_cells(QPBX.Core.get_reseller!("' + id + '"), ' + list(names) + ", " + actor + ");" + json("1"));
const setReseller = (id, what) => dir.rpc("{:ok, _} = QPBX.Core." + what + '(QPBX.Core.get_reseller!("' + id + '"), ' + actor + ");" + json("1"));
const terms = (server, email) => server.rpc('{:ok, _} = QPBX.Core.accept_terms(QPBX.Repo.get_by!(QPBX.Core.PlatformAdmin, email: "' + email + '"));' + json("1"));
const platformAdmin = async (server, name) => {
  const email = "dp-" + name + "-" + run + "@dir.test";
  const page = watch(await setUpAccount(browser, link(server, 'create_platform_admin("' + email + '", "' + name + '")'), server.url, password));
  terms(server, email);
  return page;
};
const resellerAdmin = async (name, id) => {
  const email = "dp-" + name + "-" + run + "@r.test";
  dir.rpc('{:ok, _} = QPBX.Core.create_reseller_admin(QPBX.Core.get_reseller!("' + id + '"), %{name: "' + name + '", email: "' + email + '"}, ' + actor + ");" + json("1"));
  return watch(await setUpAccount(browser, link(dir, 'setup_link("' + email + '")'), dir.url, password));
};
// A page of the directory once the cells have answered, and how long that took.
const page = async (p, path) => {
  const start = Date.now();
  await p.bringToFront();
  await p.goto(dir.url + path, { waitUntil: "domcontentloaded" });
  const shown = Date.now() - start;
  await p.waitForFunction(() => document.querySelector("[data-phx-main].phx-connected") && !document.querySelector("#asking-cells"), { timeout: 20000 });
  await sleep(300);
  return { shown, answered: Date.now() - start };
};
// A table's cells as text, without the column of buttons.
const rows = (p, table) => p.$$eval("#" + table + " tr:has(td)", (l) => l.map((r) => [...r.cells].slice(0, -1).map((c) => c.innerText.replace(/\s+/g, " ").trim())));
const search = async (p, id, q) => {
  await p.bringToFront();
  await p.$eval("#" + id + "-search input", (e, v) => { e.value = v; e.dispatchEvent(new Event("input", { bubbles: true })); }, q);
  await sleep(1500);
};
// A button of a page that leads into a cell, followed to the end in a tab of its own.
const follow = async (p, path, sel, q) => {
  const tab = await beside(p);
  await page(tab, path);
  if (q) await search(tab, path.endsWith("calls") ? "cell-calls" : "companies", q);
  await press(tab, sel);
  await tab.waitForSelector("#enter-form", { timeout: 20000 });
  await sleep(500);
  await goOn(tab);
  return tab;
};
// The terms are accepted once in each cell.
const agree = async (p) => {
  if (at(p) !== "/platform/welcome") return;
  await press(p, "#terms-form input[type=checkbox]");
  await press(p, "#accept-terms");
  await sleep(2500);
};
const shotAll = async (p, name, path) => {
  const over = [];
  for (const locale of ["en", "ar"]) {
    await p.goto(dir.url + "/locale/" + locale, { waitUntil: "networkidle0" });
    for (const [size, viewport] of [["wide", { width: 1280, height: 900 }], ["phone", { width: 390, height: 844, isMobile: true, hasTouch: true }]]) {
      await p.setViewport(viewport);
      await page(p, path);
      const by = await p.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
      if (by > 1) over.push(locale + " " + size + " by " + by);
      await shot(p, shots + "/" + name + "-" + locale + "-" + size + ".png", viewport, "light", true);
    }
  }
  await p.setViewport({ width: 1280, height: 900 });
  await p.goto(dir.url + "/locale/en", { waitUntil: "networkidle0" });
  check("the " + name + " page fits its window, both languages, wide and phone", over.length === 0, over.join(", "));
};
const key = (server, scope) => server.rpc("{:ok, _, k} = QPBX.Core.create_api_key(" + scope + ', %{name: "dp-' + run + '", scopes: ["read", "write", "admin"]}, ' + actor + ");" + json("k"));
const v1 = (server, k, method, path, body, tenant) => curl(server, "-X " + method + " -H 'Authorization: Bearer " + k + "' " + (tenant ? "-H 'X-Tenant: " + tenant + "' " : "") + "-H 'Content-Type: application/json' -d '" + JSON.stringify(body) + "' " + server.url + "/v1" + path);
const status = (answer) => answer.slice(-3);
const idOf = (answer) => JSON.parse(answer.slice(0, -4)).data.id;
const elsewhere = (cell, id) => cell.rpc(json('(case QPBX.Core.get_reseller("' + id + '") do nil -> nil; r -> [r.elsewhere_tenants, r.elsewhere_extensions, r.elsewhere_numbers] end)'));
// A cell's counts go with its heartbeat, and come to the other cell with its own next one.
const BOTH = 140;
const running = (server) => { try { return server.rpc(json("true")); } catch { return false; } };

try {
  const planId = await join();
  const one = company(a, "dp-one-" + run, planId), two = company(b, "dp-two-" + run, planId);
  await sleep(9000); // Kamailio takes the new domains and logins
  await keepCalling(a, "a", one);
  await keepCalling(b, "b", two);
  carrier(a);
  carrier(b);
  mayTry();

  // ---- The menu and the companies
  const boss = await platformAdmin(dir, "boss");
  await open(boss, dir, "/platform");
  const menu = await boss.$$eval("#nav-tenants, #nav-calls, #nav-cells", (l) => l.map((e) => e.getAttribute("href")));
  check("the directory's menu leads to the pages over all cells", eq(menu.sort(), ["/platform/cells", "/platform/cells/calls", "/platform/cells/companies"]), menu.join(" "));
  const pages = newReseller("Pages", planId, ""), limits = newReseller("Limits", planId, ", max_tenants: 2, max_extensions: 5, max_numbers: 2");
  const has = (cell, id) => cell.rpc(json('QPBX.Core.get_reseller("' + id + '") != nil'));
  await until(() => [a, b].every((c) => has(c, pages) && has(c, limits)), MINUTE);
  const pa = company(a, "dp-pa-" + run, planId, pages), pb = company(b, "dp-pb-" + run, planId, pages);
  const la = company(a, "dp-la-" + run, planId, limits);
  // A long name, an Arabic one, and enough companies for a second page.
  const arabic = "شركة الاختبار " + run;
  const long = "Dp " + run + " International Association of Very Long Organization Names and Partners Limited";
  a.rpc("for {n, i} <- Enum.with_index(" + list([long, arabic, ...Array.from({ length: 12 }, (_, i) => "Dp many " + run + " " + i)]) + '), do: {:ok, _} = QPBX.Core.create_tenant(%{name: n, slug: "dp-m#{i}-' + run + '", timezone: "Asia/Jerusalem", locale: "en", plan_id: "' + planId + '"}, ' + actor + ");" + json("1"));

  const first = await page(boss, "/platform/cells/companies");
  const real = [...truth(a).map((t) => ["a", t]), ...truth(b).map((t) => ["b", t])];
  const seen = await rows(boss, "companies");
  const next = "#companies-pages button[aria-label='Next page']:not([disabled])";
  while (await boss.$(next)) { await boss.click(next); await sleep(800); seen.push(...await rows(boss, "companies")); }
  const missing = real.filter(([c, t]) => !seen.some((r) => r[0].startsWith(t.name) && r[1] === c && r[4] === String(t.ext)));
  check("Organizations lists every company of both cells once, with its cell and extensions, over its pages", real.length > 25 && seen.length === real.length && missing.length === 0, seen.length + " rows of " + real.length + ", there in " + first.answered + " ms" + (missing.length ? "; missing " + JSON.stringify(missing.slice(0, 3)) : ""));
  await page(boss, "/platform/cells/companies");
  await search(boss, "companies", "dp-pb-" + run);
  const found = await rows(boss, "companies");
  check("search finds one, with its reseller and plan", found.length === 1 && eq(found[0].slice(1, 4), ["b", "Dp Pages", "dp " + run]), JSON.stringify(found));
  await search(boss, "companies", arabic);
  check("and an Arabic name", (await rows(boss, "companies")).length === 1);

  // ---- Into the cells
  const over = "/platform/cells/companies";
  const into = await follow(boss, over, "#open-a-" + pa.id, "dp-pa-" + run);
  const landed = at(into);
  await agree(into);
  const intoB = await follow(boss, over, "#open-b-" + pb.id, "dp-pb-" + run);
  await agree(intoB);
  check("the first time in a cell its terms come first", landed === "/platform/welcome" && [into, intoB].every((p) => /\/platform/.test(at(p)) && !/login/.test(at(p))), "after them " + into.url() + " and " + intoB.url());
  const again = await follow(boss, over, "#open-a-" + pa.id, "dp-pa-" + run);
  check("then a company opens its own page in its cell", again.url() === a.url + "/platform/tenants/" + pa.id && (await text(again, "main")).includes("dp-pa-" + run), again.url());
  const other = await follow(boss, over, "#open-b-" + pb.id, "dp-pb-" + run);
  check("and one in the other cell", other.url() === b.url + "/platform/tenants/" + pb.id, other.url());
  const health = await follow(boss, "/platform/cells", "#open-health-a");
  check("Server health opens the cell's own", health.url() === a.url + "/platform/health", health.url());

  // ---- A new company
  await page(boss, over);
  await press(boss, "#new-tenant");
  await boss.waitForSelector("#choose-cell", { timeout: 10000 });
  const choose = await rows(boss, "choose-cell");
  const size = (n) => real.filter(([c]) => c === n).reduce((sum, [, t]) => sum + t.ext, 0);
  check("a new company starts with the cell, the emptiest first", choose.length === 2 && choose[0][0] === (size("a") < size("b") ? "a" : "b") + " Most room", JSON.stringify(choose));
  await shotAll(boss, "new", over + "/new");
  const maker = await follow(boss, over + "/new", "#new-in-b");
  const form = maker.url();
  const request = (slug) => ({ "tenant[name]": slug, "tenant[slug]": slug, "tenant[plan_id]": planId, "tenant[admin_name]": "Dana", "tenant[admin_email]": slug + "@x.test" });
  await fill(maker, request("dp-made-" + run));
  await submit(maker, "#tenant-form");
  await sleep(2500);
  await page(boss, over);
  await search(boss, "companies", "dp-made-" + run);
  const made = await rows(boss, "companies");
  check("and is made there, and then on the list", form === b.url + "/platform/tenants/new" && made.length === 1 && made[0][1] === "b", form + " " + JSON.stringify(made));

  // ---- Calls
  const ua = { a: sipuaOn(a.ip), b: sipuaOn(b.ip) };
  for (const [n, c] of [["a", pa], ["b", pb]]) {
    phones.push(ua[n]);
    for (const [e, ip] of [["101", "127.0.0.91"], ["102", "127.0.0.92"]])
      await ua[n].send({ cmd: "phone", name: "r" + e, ip, user: e + "-desk", domain: c.domain, password: c.pw[e] });
  }
  const held = {};
  const ring = async () => { for (const n of ["a", "b"]) held[n] = await ua[n].send({ cmd: "call", from: "r101", to: "102", hold: true, wait: 12 }); };
  const hangUp = async () => { for (const n of ["a", "b"]) await ua[n].send({ cmd: "bye", dialog: held[n].dialog }); };
  const mine = async (p) => (await rows(p, "cell-calls")).filter((r) => /^dp-p[ab]-/.test(r[0]));
  const cellsOf = async (p) => (await mine(p)).map((r) => r[1]).sort().join();
  await page(boss, "/platform/cells/calls");
  await ring();
  const shown = await until(async () => (await cellsOf(boss)) === "a,b", 15);
  const live = await mine(boss);
  check("calls in both cells appear by themselves, answered, with who calls whom", shown && live.every((r) => /101 → 102/.test(r[2]) && /Talking/.test(r[4])), shown + " s, " + JSON.stringify(live));
  await search(boss, "cell-calls", "dp-pb-" + run);
  const filtered = [await cellsOf(boss)];
  await sleep(7000);
  filtered.push(await cellsOf(boss));
  check("search shows the other cell's alone, also after the next answers", eq(filtered, ["b", "b"]), filtered.join(" "));
  const inCalls = await follow(boss, "/platform/cells/calls", "#cell-calls [data-to]", "dp-pb-" + run);
  check("a call's button opens the calls of its cell", inCalls.url() === b.url + "/platform/calls", inCalls.url());
  await page(boss, "/platform/cells");
  await until(async () => /now/.test(await text(boss, "#health-b")), 15);
  const own = [a, b].map((c) => ({ ok: "Healthy", degraded: "Degraded", down: "Down" })[c.rpc(json("QPBX.Web.Health.current().status"))]);
  const states = await rows(boss, "cells");
  check("Cells shows each cell's health as the cell has it, with its calls", states.length === 2 && states.every((r, i) => r[3].startsWith(own[i]) && /[1-9]\d* calls? now/.test(r[3])), JSON.stringify(states.map((r) => r[3])) + ", really " + own);
  await shotAll(boss, "calls", "/platform/cells/calls");
  await shotAll(boss, "cells", "/platform/cells");
  await shotAll(boss, "companies", over);

  // ---- A reseller's admin
  const rob = await resellerAdmin("rob", pages);
  await open(rob, dir, "/reseller");
  const rMenu = await rob.$$eval("aside a[id^=nav-]", (l) => l.map((e) => e.getAttribute("href")));
  check("a reseller's menu leads to its pages over the cells, and to no numbers", rMenu.includes("/reseller/cells/companies") && rMenu.includes("/reseller/cells/calls") && !rMenu.includes("/reseller/numbers"), rMenu.join(" "));
  const rOver = "/reseller/cells/companies";
  await page(rob, rOver);
  const its = (await rows(rob, "companies")).map((r) => r[0].split(" ")[0] + " " + r[1]).sort();
  check("it sees its own companies only, of both cells", eq(its, ["dp-pa-" + run + " a", "dp-pb-" + run + " b"]), its.join(", "));
  await page(rob, "/reseller/cells/calls");
  const itsCalls = await rows(rob, "cell-calls");
  check("and its own calls only, while others go on", itsCalls.length === 2 && itsCalls.every((r) => /^dp-p[ab]-/.test(r[0])), JSON.stringify(itsCalls.map((r) => r.slice(0, 3))));
  const denied = [];
  for (const path of ["/platform/cells", over, "/platform/cells/calls"]) { await open(rob, dir, path); denied.push(at(rob)); }
  check("the platform's pages are not for it", denied.every((x) => !x.startsWith("/platform/cells")), denied.join(" "));
  const inA = [];
  for (let i = 0; i < 2; i++) inA.push((await follow(rob, rOver, "#open-a-" + pa.id)).url());
  check("its company opens in its cell, also the second time", inA.every((u) => u === a.url + "/reseller/tenants/" + pa.id), inA.join(" "));
  await page(rob, rOver);
  const forged = await rob.evaluate(async (path) => {
    const l = document.querySelector("#companies [data-to]");
    const res = await fetch(path, { method: "POST", body: new URLSearchParams({ _csrf_token: l.dataset.csrf }) });
    return new DOMParser().parseFromString(await res.text(), "text/html").querySelector("a[data-continue]")?.getAttribute("href") ?? res.url;
  }, "/reseller/cells/a/open?page=company&id=" + one.id);
  const stray = await beside(rob);
  await stray.goto(forged, { waitUntil: "networkidle0" });
  if (await stray.$("#enter-form")) await goOn(stray);
  check("another's company asked for by hand is not shown there", !(await text(stray)).includes("dp-one-" + run), stray.url() + " " + (await text(stray)).slice(0, 80));
  const inNew = await follow(rob, rOver + "/new", "#new-in-b");
  check("its new company starts with the cell too", inNew.url() === b.url + "/reseller/tenants/new", inNew.url());
  await shotAll(rob, "reseller-companies", rOver);

  // ---- A cell that does not answer, with the calls and cells pages open
  const calling = await beside(boss), looking = await beside(boss);
  const trouble = async (name, stop, start) => {
    await page(calling, "/platform/cells/calls");
    await page(looking, "/platform/cells");
    b.mayFail = "expected";
    b.ssh(stop);
    await sleep(3000);
    const t = await page(boss, over);
    const said = await text(boss, "#silent-cells li");
    const kept = await rows(boss, "companies");
    check(name + ": the page is there at once and names cell b, cell a's companies shown", t.shown < 1500 && t.answered < 8000 && /^b /.test(said) && kept.length > 0 && kept.every((r) => r[1] === "a"), t.shown + " ms, the cells after " + t.answered + " ms: " + said);
    await calling.bringToFront();
    const byItself = await until(async () => !!(await calling.$("#silent-b")) && (await cellsOf(calling)) === "a", 25);
    await looking.bringToFront();
    const inHealth = await until(async () => /No answer/.test(await text(looking, "#health-b")) && !/No answer/.test(await text(looking, "#health-a")), 30);
    check(name + ": the open calls and cells pages say so by themselves", byItself && inHealth, byItself + " s, " + inHealth + " s: " + await text(looking, "#health-b"));
    if (name === "nginx stopped") { await shotAll(boss, "silent", over); await shotAll(boss, "silent-cells", "/platform/cells"); }
    if (name === "nginx frozen") {
      const t2 = await page(rob, rOver);
      const told = await text(rob, "#silent-cells li");
      check(name + ": the reseller is told which cell, not why", told === "b", t2.answered + " ms: " + told);
    }
    b.ssh(start);
    if (name === "app stopped") await until(() => running(b), 60);
    await calling.bringToFront();
    const back = await until(async () => !(await calling.$("#silent-b")), 40);
    await looking.bringToFront();
    const well = await until(async () => /now/.test(await text(looking, "#health-b")), 40);
    check(name + ": back by itself on both", back && well, back + " s, " + well + " s");
    await sleep(4000);
    b.mayFail = "";
  };
  await trouble("nginx stopped", "sudo systemctl stop nginx", "sudo systemctl start nginx");
  await trouble("nginx frozen", "sudo pkill -STOP nginx", "sudo pkill -CONT nginx");
  await trouble("app stopped", "sudo systemctl stop qpbx", "sudo systemctl start qpbx");
  await hangUp();

  // ---- Pages kept open
  for (const n of ["a", "b"]) for (const e of ["r101", "r102"]) await ua[n].send({ cmd: "register", name: e });
  await page(rob, "/reseller/cells/calls");
  await ring();
  const both = await until(async () => (await cellsOf(rob)) === "a,b", 15);
  tick(pages, ["a"]);
  const less = await until(async () => (await cellsOf(rob)) === "a", 20);
  check("with cell b no more chosen, its call goes from the open page", both && less, less + " s");
  await page(rob, rOver);
  const left = (await rows(rob, "companies")).map((r) => r[1]);
  check("and its companies", eq(left, ["a"]), left.join());
  await page(rob, "/reseller/cells/calls");
  await hangUp();
  const ended = await until(async () => (await rows(rob, "cell-calls")).length === 0, 15);
  check("a call that ends goes from the page", ended, ended + " s, " + await text(rob, "#cell-calls-empty"));
  setReseller(pages, "suspend");
  const out = await until(() => /login/.test(at(rob)), 90);
  check("the reseller suspended: its admin's open page ends", out, out + " s, " + at(rob));
  setReseller(pages, "resume");
  const sue = await resellerAdmin("sue", pages);
  await page(sue, "/reseller/cells/calls");
  dir.rpc('{:ok, _} = QPBX.Core.delete_reseller_admin(QPBX.Repo.get_by!(QPBX.Core.ResellerAdmin, email: "dp-sue-' + run + '@r.test"), ' + actor + ");" + json("1"));
  const gone = await until(() => /login/.test(at(sue)), 90);
  check("the person removed: so does theirs", gone, gone + " s, " + at(sue));

  // ---- Limits: 2 companies, 5 extensions, 2 numbers, used in both cells (cell a has 1, 2 and none)
  mayTry();
  const lim = await resellerAdmin("lim", limits);
  const homes = (p) => Promise.all(["tenants", "extensions", "numbers"].map(async (k) => (await text(p, "#stat-" + k)).match(/\d+\D+\d+/)?.[0].replace(/\D+/, "/")));
  const rk = {}, pk = {};
  for (const n of ["a", "b"]) { rk[n] = key(cells[n], '%QPBX.Core.Scope{kind: :reseller, reseller_id: "' + limits + '"}'); pk[n] = key(cells[n], platform); }
  let count = 0;
  const attrs = (slug) => ({ name: slug, slug, timezone: "Asia/Jerusalem", locale: "en", plan_id: planId, admin: { name: "Dana", email: slug + "@x.test" } });
  const wantTenant = (n) => v1(cells[n], rk[n], "POST", "/tenants", attrs("dp-l" + ++count + "-" + run));
  const wantExt = (n, tenant, number) => v1(cells[n], rk[n], "POST", "/extensions", { number, name: "x" }, tenant);
  const lb = wantTenant("b");
  const tenantsHeld = await until(() => elsewhere(a, limits)[0] === 1, BOTH);
  const third = wantTenant("a");
  check("one company in each cell is made, a third refused in a through /v1", status(lb) === "201" && tenantsHeld && status(third) === "422" && /limit of 2 organizations/.test(third), tenantsHeld + " s: " + third.slice(0, 200));
  const lbId = idOf(lb);
  const portal = await follow(lim, rOver + "/new", "#new-in-a");
  await fill(portal, request("dp-over-" + run));
  await submit(portal, "#tenant-form");
  await sleep(1500);
  const why = (await text(portal, "#tenant-form")).match(/[^.]{0,60}limit of 2[^.]{0,30}/)?.[0];
  check("and in the portal, saying why", !!why, why ?? portal.url());
  const ext = ["101", "102", "103"].map((n) => status(wantExt("b", lbId, n)));
  const extHeld = await until(() => elsewhere(a, limits)[1] === 3, BOTH);
  const sixth = [wantExt("a", la.id, "103"), wantExt("b", lbId, "104")];
  check("three extensions in b beside the two in a, a sixth refused in both through /v1", eq(ext, ["201", "201", "201"]) && extHeld && sixth.every((x) => status(x) === "422" && /limit/.test(x)), extHeld + " s: " + sixth.join(" | ").slice(0, 300));
  await portal.goto(a.url + "/reseller/tenants/" + la.id, { waitUntil: "networkidle0" });
  await press(portal, "#open-portal");
  await sleep(3000);
  await portal.goto(new URL(portal.url()).origin + "/app/extensions", { waitUntil: "networkidle0" });
  await fill(portal, { "extension[number]": "104", "extension[name]": "Over" });
  await submit(portal, "#extension-form");
  await sleep(1500);
  const refused = (await text(portal, "main")).match(/[^.]{0,60}limit[^.]{0,50}/i)?.[0];
  check("and in the portal", !!refused && !/104/.test(await text(portal, "#extensions")), refused ?? portal.url());
  // Numbers: each cell's platform gives them.
  const tail = String(Date.now()).slice(-5);
  const trunk = (n) => cells[n].rpc(json("Enum.find(QPBX.Core.list_trunks(" + platform + '), &(&1.name == "dp-' + run + '")).id'));
  const did = (n, two) => idOf(v1(cells[n], pk[n], "POST", "/numbers", { number: "+9723" + two + tail, trunk_id: trunk(n) }));
  const give = (n, id) => v1(cells[n], pk[n], "PATCH", "/numbers/" + id, { reseller_id: limits });
  const given = [give("a", did("a", "61")), give("b", did("b", "62"))].map(status);
  const numHeld = await until(() => elsewhere(a, limits)[2] === 1 && elsewhere(b, limits)[2] === 1, BOTH);
  const more = [give("a", did("a", "63")), give("b", did("b", "64"))];
  check("a number in each cell is given, a third refused in both", eq(given, ["200", "200"]) && numHeld && more.every((g) => status(g) === "422" && /limit of 2 numbers/.test(g)), numHeld + " s: " + more[0].slice(0, 200));
  await open(lim, dir, "/reseller");
  const total = await homes(lim);
  check("the reseller's home page on the directory shows the totals", eq(total, ["2/2", "5/5", "2/2"]), total.join(" "));
  await shotAll(lim, "reseller-home", "/reseller");
  const inside = await follow(lim, rOver, "#open-a-" + la.id);
  await open(inside, a, "/reseller");
  const same = await homes(inside);
  check("and the same in the cell", eq(same, total), same.join(" "));
  await open(boss, dir, "/platform/resellers");
  const counted = await boss.$$eval("#resellers tr:has(td)", (l) => l.map((r) => r.innerText.replace(/\s+/g, " ")).filter((t) => /Dp Limits/.test(t)));
  check("the platform's list counts its companies over the cells", counted.length === 1 && /\b2\b/.test(counted[0]), counted.join());

  // ---- Something deleted in one cell makes room in the other
  const dropExt = (n, tenant, number) => cells[n].rpc('s = %QPBX.Core.Scope{kind: :tenant, tenant_id: "' + tenant + '"}; e = Enum.find(QPBX.Core.list_extensions(s), &(&1.number == "' + number + '")); {:ok, _} = QPBX.Core.delete_extension(s, e, ' + actor + ");" + json("1"));
  dropExt("b", lbId, "103");
  const room = await until(() => status(wantExt("a", la.id, "103")) === "201", BOTH);
  check("an extension deleted in b makes room in a", room, room + " s");
  await until(() => elsewhere(b, limits)[1] === 3, BOTH);

  // ---- The directory down: the last totals hold
  dir.ssh("sudo systemctl stop qpbx");
  dropExt("a", la.id, "103");
  await sleep(75000);
  const alone = [wantExt("b", lbId, "105"), wantExt("a", la.id, "105"), wantExt("a", la.id, "106")].map(status);
  check("with the directory down the last totals hold: refused in b, one more in a and no second", eq(alone, ["422", "201", "422"]), alone.join(" "));
  dir.ssh("sudo systemctl start qpbx");
  await until(() => running(dir), 60);
  dropExt("a", la.id, "105");
  const after = await until(() => status(wantExt("b", lbId, "105")) === "201", BOTH);
  check("once it is back, room made in a is there in b", after, after + " s");

  // ---- A cell taken off, then on again
  const before = [elsewhere(a, limits), elsewhere(b, limits)];
  tick(limits, ["a"]);
  const off = await until(() => [a, b].every((c) => eq(elsewhere(c, limits), [0, 0, 0])), BOTH);
  await open(lim, dir, "/reseller");
  const single = await homes(lim);
  check("cell b taken off counts no more in a, nor a in b, nor on the home page", off && single[0] === "1/2", JSON.stringify(before) + ", zero after " + off + " s; " + single.join(" "));
  tick(limits, ["a", "b"]);
  const on = await until(() => elsewhere(a, limits)[0] === 1, BOTH);
  check("on again it counts again", on, on + " s");

  // ---- Nothing is made on the directory
  const dk = key(dir, platform), drk = key(dir, '%QPBX.Core.Scope{kind: :reseller, reseller_id: "' + limits + '"}');
  carrier(dir);
  const dirTrunk = dir.rpc(json("Enum.find(QPBX.Core.list_trunks(" + platform + '), &(&1.name == "dp-' + run + '")).id'));
  const none = [v1(dir, dk, "POST", "/tenants", attrs("dp-d1-" + run)), v1(dir, drk, "POST", "/tenants", attrs("dp-d2-" + run)), v1(dir, dk, "POST", "/numbers", { number: "+972365" + tail, trunk_id: dirTrunk })];
  check("a company or a number through /v1 on the directory is refused, saying where", none.every((x) => status(x) === "422" && /in a cell, not on the directory/.test(x)), none.map((x) => x.slice(0, 170)).join(" | "));
  const sheet = "number,trunk\n+972366" + tail + ",dp-" + run + "\n";
  writeFileSync(shots + "/numbers.csv", sheet);
  dir.ssh("cat > /tmp/dp.csv <<'END'\n" + sheet + "END");
  const csv = curl(dir, "-X POST -H 'Authorization: Bearer " + dk + "' -H 'Content-Type: text/csv' --data-binary @/tmp/dp.csv '" + dir.url + "/v1/numbers/import?apply=true'");
  dir.ssh("rm /tmp/dp.csv");
  await open(boss, dir, "/platform/tenants/new");
  await sleep(1500);
  const sent = at(boss);
  await open(boss, dir, "/platform/numbers");
  const forms = await boss.$$("#did-form, #csv-import");
  await open(boss, dir, "/platform/numbers/import");
  const chooser = await boss.$("#upload-form input[type=file]");
  let report = "no form";
  if (chooser) {
    await chooser.uploadFile(shots + "/numbers.csv");
    await sleep(1500);
    await press(boss, "#upload-form button");
    await sleep(2000);
    if (await boss.$("#do-import:not([disabled])")) { await press(boss, "#do-import"); await sleep(2000); }
    report = await text(boss, "#report") || await text(boss, "#import-error");
  }
  const there = dir.rpc(json("[length(QPBX.Core.list_tenants()), length(QPBX.Core.list_dids(" + platform + "))]"));
  check("nor by page or CSV file", sent === over + "/new" && forms.length === 0 && eq(there, [0, 0]), sent + "; import page: " + report.slice(0, 200) + "; /v1 import: " + csv.replace(/\s+/g, " ").slice(0, 250) + "; on it " + there);

  // ---- In no directory
  cli(b, "directory_leave()");
  const kept = b.rpc(json('(r = QPBX.Core.get_reseller("' + limits + '"); [r.from_directory, r.elsewhere_tenants, r.elsewhere_extensions, r.elsewhere_numbers])'));
  check("a cell that leaves keeps no totals of the others", eq(kept, [false, 0, 0, 0]), JSON.stringify(kept));
  await sleep(65000);
  const still = elsewhere(a, limits);
  cli(dir, 'directory_remove("b")');
  const removed = await until(() => eq(elsewhere(a, limits), [0, 0, 0]), MINUTE);
  check("removed on the directory it counts no more in the other", removed, "a minute after leaving " + JSON.stringify(still) + ", zero " + removed + " s after its removal");
  const solo = [wantTenant("b"), wantTenant("b")];
  check("in no directory a reseller's limits are the installation's own", eq(solo.map(status), ["201", "422"]), solo.map(status).join(" "));
  const local = await platformAdmin(b, "local");
  await open(local, b, "/platform/tenants");
  const usual = await local.$$eval("aside a[id^=nav-]", (l) => l.map((e) => e.getAttribute("href")));
  const codes = [];
  for (const path of ["/platform/cells", over, "/platform/cells/calls"]) codes.push((await local.goto(b.url + path)).status());
  await open(local, b, "/platform/numbers");
  check("its menu and pages are as before, and there is none over cells", usual.includes("/platform/tenants") && usual.includes("/platform/calls") && !usual.some((h) => h.includes("cells")) && codes.every((c) => c === 404) && (await local.$$("#did-form, #csv-import")).length === 2, codes.join(" "));
  for (const s of [a, b, dir])
    s.rpc("for k <- QPBX.Core.list_api_keys(" + platform + '), String.starts_with?(k.name, "dp-"), do: QPBX.Core.revoke_api_key(' + platform + ", k.id, " + actor + ");" + json("1"));
  check("no CSP violations", csp.length === 0, csp.slice(0, 2).join(" | "));
} finally {
  await quiet();
  const bad = calls.failed.filter((f) => !f.endsWith("expected"));
  check("phones in both cells called each other throughout", calls.made > 100 && bad.length === 0, calls.made + " calls, not answered: " + (calls.failed.join(", ") || "none"));
  for (const p of phones) p.kill();
  dir.ssh("sudo systemctl start qpbx nginx");
  b.ssh("sudo pkill -CONT nginx; sudo systemctl start nginx qpbx");
  await browser.close();
}
process.exit(done(shots));

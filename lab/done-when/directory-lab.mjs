// What the lab checks of a directory and its two cells share (directory-*.mjs): the
// servers <directory-ip> <cell-a-ip> <cell-b-ip> of the command line, a browser that finds their names, passes, the pages
// over all cells, and phones that call each other all the time.
import puppeteer from "puppeteer-core";
import { reporter, rpcVia, setUpAccount, shot, sipuaOn, sleep, sshTo, submit } from "./lib.mjs";

export const [dir, a, b] = process.argv.slice(2).map((ip) => {
  const ssh = sshTo(ip);
  const host = ssh("sudo grep -h ^PHX_HOST= /etc/qpbx/*.env").trim().split("=")[1];
  return { ip, ssh, rpc: rpcVia(ssh), host, url: "https://" + host };
});
export const run = Date.now().toString(36);
export const password = "dp-password-" + run;
export const { check, done } = reporter();
export const actor = '{:system, "lab"}';
export const json = (value) => "IO.puts(\"JSON\" <> Jason.encode!(" + value + "))";
export const cli = (server, code) => server.ssh("sudo /usr/local/sbin/qpbx rpc 'QPBX.Release." + code + "'").trim();
export const link = (server, code) => server.ssh("sudo /usr/local/sbin/qpbx eval 'QPBX.Release." + code + "'").trim().split("\n").pop();
export const until = async (what, seconds = 90) => {
  const start = Date.now();
  while (Date.now() - start < seconds * 1000) {
    if (await what()) return Math.max(1, Math.round((Date.now() - start) / 1000));
    await sleep(3000);
  }
  return false;
};
export const MINUTE = 80; // a heartbeat a minute, and the look at its result

export const cleanUp = (server) => server.rpc(`
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "dp-"), do: QPBX.Telephony.delete_tenant(t, ${actor})
for {r, _} <- QPBX.Core.list_resellers(), String.starts_with?(r.slug, "dp-"), do: QPBX.Notify.delete_reseller(r, ${actor})
p = %QPBX.Core.Scope{kind: :platform}
for old <- QPBX.Core.list_trunks(p), String.starts_with?(old.name, "dp-") do
  for e <- QPBX.Core.list_emergency_routes(), e.trunk_id == old.id, do: QPBX.Core.delete_emergency_route(p, e.id, ${actor})
  for d <- QPBX.Core.list_dids(p), d.trunk_id == old.id, do: QPBX.Core.delete_did(p, d, ${actor})
  QPBX.Core.delete_trunk(p, old, ${actor})
end
for m <- [QPBX.Core.PlatformAdmin, QPBX.Core.ResellerAdmin], x <- QPBX.Repo.all(m), String.starts_with?(x.email, "dp-"), do: QPBX.Repo.delete!(x)
${json("1")}`);
export const plan = () => dir.rpc(`
{:ok, p} = QPBX.Core.create_plan(%{name: "dp ${run}", allowed_destination_classes: ["local", "mobile"]}, ${actor})
${json("p.id")}`);
// A company with two phones; its emergency calls go to the carrier on 127.0.0.30.
export const company = (cell, slug, planId, reseller) => cell.rpc(`
{:ok, t} = QPBX.Core.create_tenant(%{name: "${slug}", slug: "${slug}", timezone: "Asia/Jerusalem", locale: "en", plan_id: "${planId}"${reseller ? `, reseller_id: "${reseller}"` : ""}}, ${actor})
s = %QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}
pw = for n <- ["101", "102"], into: %{} do
  {:ok, e} = QPBX.Core.create_extension(s, %{number: n, name: n}, ${actor})
  {:ok, _, pw} = QPBX.Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, ${actor})
  {n, pw}
end
${json("%{id: t.id, domain: t.sip_domain, pw: pw}")}`);
export const carrier = (cell) => cell.rpc(`
p = %QPBX.Core.Scope{kind: :platform}
{:ok, tr} = QPBX.Core.create_trunk(p, %{name: "dp-${run}", auth_mode: "ip", addresses: [%{host: "127.0.0.30", port: 5090}]}, ${actor})
r = QPBX.Core.create_emergency_route(p, %{number: "100", trunk_id: tr.id}, ${actor})
${json("elem(r, 0)")}`);
export const reseller = (cell, id) => cell.rpc(`
r = QPBX.Core.get_reseller("${id}")
logo = r && r.logo_light && (case QPBX.Notify.brand_logo(r, "light") do {:ok, _, bin} -> byte_size(bin); e -> inspect(e) end)
${json("r && %{name: r.name, copy: r.from_directory, suspended: r.suspended_at != nil, mail: r.smtp_password, host: r.smtp_host, logo: logo, brand: r.product_name}")}`);
export const accounts = (cell) => cell.rpc(`
import Ecto.Query
n = fn m -> QPBX.Repo.all(from x in m, where: x.from_directory, select: x.email) end
${json('%{admins: n.(QPBX.Core.PlatformAdmin) ++ n.(QPBX.Core.ResellerAdmin), sessions: QPBX.Repo.aggregate(from(s in QPBX.Core.UserSession, where: not is_nil(s.directory_pass_id)), :count), resellers: length(QPBX.Core.list_resellers())}')}`);
export const audited = (server, action) => server.rpc(json(`Enum.count(QPBX.Core.list_audit_logs(limit: 500), &(&1.action == "${action}"))`));
export const asked = (question) => dir.rpc(`
{us, answers} = :timer.tc(fn -> QPBX.Directory.ask_cells("${question}") end)
${json(`%{ms: div(us, 1000), cells: Map.new(answers, fn {c, {:ok, r}} when is_list(r) -> {c.name, %{${question}: r}}; {c, {:ok, r}} -> {c.name, r}; {c, {:error, e}} -> {c.name, %{error: e}} end)}`)}`);

export const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: ["--host-resolver-rules=" + [dir, a, b].map((s) => "MAP " + s.host + " " + s.ip).join(","), "--ignore-certificate-errors"],
});
export const csp = [];
export const watch = (page) => {
  page.setViewport({ width: 1280, height: 900 });
  page.on("console", (m) => /Content Security Policy|Refused to/.test(m.text()) && csp.push(m.text()));
  page.on("dialog", (d) => d.accept());
  return page;
};
export const fresh = async () => watch(await (await browser.createBrowserContext()).newPage());
export const beside = async (page) => watch(await page.browserContext().newPage());
export const text = (page, sel = "body") => page.$eval(sel, (e) => e.textContent.replace(/\s+/g, " ").trim()).catch(() => "");
export const at = (page) => new URL(page.url()).pathname;
export const press = async (page, sel) => { await page.bringToFront(); await page.waitForSelector(sel, { timeout: 15000 }); await page.click(sel); };
export const open = (page, server, path) => page.goto(server.url + path, { waitUntil: "networkidle0" });
export const passes = [];
// "Open" beside a cell, as far as the cell's page that asks to continue.
export const openCell = async (page, home, name) => {
  await open(page, dir, home);
  await press(page, "#open-" + name);
  await page.waitForSelector("#enter-form", { timeout: 20000 });
  await sleep(500);
};
export const goOn = async (page) => { await page.bringToFront(); await submit(page, "#enter-form"); };
// A pass given by the directory, not followed: what a thief of it would hold.
export const pass = async (page, home, name) => {
  await open(page, dir, home);
  const url = await page.evaluate(async (id) => {
    const l = document.querySelector("#open-" + id);
    const body = new URLSearchParams({ _csrf_token: l.dataset.csrf, _method: "post" });
    const html = await (await fetch(l.dataset.to, { method: "POST", body })).text();
    return new DOMParser().parseFromString(html, "text/html").querySelector("a[data-continue]")?.getAttribute("href");
  }, name);
  passes.push(url.split("#pass=")[1]);
  return passes.at(-1);
};
export const use = async (cell, token) => {
  const page = await fresh();
  await open(page, cell, "/enter#pass=" + token);
  await goOn(page);
  return { page, at: at(page), said: await text(page, "[role=alert]") };
};
export const signedIn = async (page) => { await page.reload({ waitUntil: "networkidle0" }); return !/login/.test(at(page)); };

// Two phones of a company call each other over and over; what is not answered is kept with its time.
export const calls = { made: 0, failed: [] };
export const phones = [];
export const loops = [];
// Refused passes count as failed sign-ins: five and this address waits an hour.
export const mayTry = () => {
  for (const s of [dir, a, b])
    s.rpc('{:ok, ip} = :inet.parse_address(~c"' + s.ssh("echo $SSH_CONNECTION").split(" ")[0] + '"); QPBX.Core.login_unblock(ip); QPBX.Core.login_succeeded(ip);' + json("1"));
};
let ringing = true;
export const keepCalling = async (cell, name, c) => {
  const ua = sipuaOn(cell.ip);
  phones.push(ua);
  for (const [n, ip] of [["101", "127.0.0.81"], ["102", "127.0.0.82"]])
    await ua.send({ cmd: "phone", name: "p" + n, ip, user: n + "-desk", domain: c.domain, password: c.pw[n] });
  loops.push((async () => {
    for (let n = 1; ringing; n++) {
      const call = await ua.send({ cmd: "call", from: "p101", to: "102", hold: true, wait: 10 });
      calls.made++;
      if (call.status === "200") { await sleep(1500); await ua.send({ cmd: "bye", dialog: call.dialog }); }
      else calls.failed.push(name + " " + call.status + " " + new Date().toISOString().slice(11, 19) + " " + cell.mayFail);
      // Their registrations last ten minutes.
      if (n % 30 === 0) for (const name of ["p101", "p102"]) await ua.send({ cmd: "register", name });
      await sleep(4000);
    }
  })());
};
export const curl = (from, args) => from.ssh("curl -sk -m 15 -w ' %{http_code}' " + args + " || true").trim();
export const quiet = async () => { ringing = false; await Promise.all(loops); };

// Both cells taken out and what earlier runs left removed, then joined again: the id of a new plan, in both.
export const join = async () => {
  for (const cell of [a, b]) { if (cli(cell, "directory_status()") !== "in no directory") cli(cell, "directory_leave()"); cleanUp(cell); }
  cleanUp(dir);
  const listed = cli(dir, "directory_cells()");
  for (const [, n] of listed.matchAll(/^([a-z0-9-]+)\t/gm)) { if (!new RegExp("^" + n + "\\t.*removed", "m").test(listed)) cli(dir, 'directory_remove("' + n + '")'); cli(dir, 'directory_release("' + n + '")'); }
  const planId = plan();
  for (const [n, cell] of [["a", a], ["b", b]]) {
    const token = cli(dir, 'directory_invite("' + n + '", "' + cell.url + '")').split("\n").pop();
    cell.ssh("echo '" + token + "' | sudo /usr/local/sbin/qpbx rpc 'QPBX.Release.directory_join(\"" + dir.url + "\")'");
  }
  const has = (cell) => cell.rpc(json('QPBX.Repo.get(QPBX.Core.Plan, "' + planId + '") != nil'));
  check("both cells joined and have the directory's plan", await until(() => has(a) && has(b)), [a, b].map((c) => cli(c, "directory_status()").match(/settings error\t.*/)?.[0]).join(" | "));
  return planId;
};

export const platform = "%QPBX.Core.Scope{kind: :platform}";
export const eq = (x, y) => JSON.stringify(x) === JSON.stringify(y);
export const list = (names) => "[" + names.map((n) => '"' + n + '"').join() + "]";
export const newReseller = (name, planId, limits) => dir.rpc(
  '{:ok, r} = QPBX.Core.create_reseller(%{name: "Dp ' + name + '", slug: "dp-' + name.toLowerCase() + "-" + run + '", plan_ids: ["' + planId + '"]' + limits + "}, " + actor + ")\n" +
  ':ok = QPBX.Directory.put_reseller_cells(r, ["a", "b"], ' + actor + ")\n{:ok, _} = QPBX.Core.finish_reseller_onboarding(r, " + actor + ")\n" + json("r.id"));
export const tick = (id, names) => dir.rpc(':ok = QPBX.Directory.put_reseller_cells(QPBX.Core.get_reseller!("' + id + '"), ' + list(names) + ", " + actor + ");" + json("1"));
export const terms = (server, email) => server.rpc('{:ok, _} = QPBX.Core.accept_terms(QPBX.Repo.get_by!(QPBX.Core.PlatformAdmin, email: "' + email + '"));' + json("1"));
export const platformAdmin = async (server, name) => {
  const email = "dp-" + name + "-" + run + "@dir.test";
  const page = watch(await setUpAccount(browser, link(server, 'create_platform_admin("' + email + '", "' + name + '")'), server.url, password));
  terms(server, email);
  return page;
};
export const resellerAdmin = async (name, id) => {
  const email = "dp-" + name + "-" + run + "@r.test";
  dir.rpc('{:ok, _} = QPBX.Core.create_reseller_admin(QPBX.Core.get_reseller!("' + id + '"), %{name: "' + name + '", email: "' + email + '"}, ' + actor + ");" + json("1"));
  return watch(await setUpAccount(browser, link(dir, 'setup_link("' + email + '")'), dir.url, password));
};
// A page of the directory once the cells have answered, and how long that took.
export const page = async (p, path) => {
  const start = Date.now();
  await p.bringToFront();
  await p.goto(dir.url + path, { waitUntil: "domcontentloaded" });
  const shown = Date.now() - start;
  await p.waitForFunction(() => document.querySelector("[data-phx-main].phx-connected") && !document.querySelector("#asking-cells"), { timeout: 20000 });
  await sleep(300);
  return { shown, answered: Date.now() - start };
};
// A table's cells as text, without the column of buttons.
export const rows = (p, table) => p.$$eval("#" + table + " tr:has(td)", (l) => l.map((r) => [...r.cells].slice(0, -1).map((c) => c.innerText.replace(/\s+/g, " ").trim())));
export const key = (server, scope) => server.rpc("{:ok, _, k} = QPBX.Core.create_api_key(" + scope + ', %{name: "dp-' + run + '", scopes: ["read", "write", "admin"]}, ' + actor + ");" + json("k"));
export const v1 = (server, k, method, path, body, tenant) => curl(server, "-X " + method + " -H 'Authorization: Bearer " + k + "' " + (tenant ? "-H 'X-Tenant: " + tenant + "' " : "") + "-H 'Content-Type: application/json' -d '" + JSON.stringify(body) + "' " + server.url + "/v1" + path);
export const status = (answer) => answer.slice(-3);
export const idOf = (answer) => JSON.parse(answer.slice(0, -4)).data.id;
export const search = async (p, id, q) => {
  await p.bringToFront();
  await p.$eval("#" + id + "-search input", (e, v) => { e.value = v; e.dispatchEvent(new Event("input", { bubbles: true })); }, q);
  await sleep(1500);
};
// A button of a page that leads into a cell, followed to the end in a tab of its own.
export const follow = async (p, path, sel, q) => {
  const tab = await beside(p);
  await page(tab, path);
  if (q) await search(tab, path.endsWith("calls") ? "cell-calls" : "companies", q);
  await press(tab, sel);
  await tab.waitForSelector("#enter-form", { timeout: 20000 });
  await sleep(500);
  await goOn(tab);
  return tab;
};
// Full pictures of a page into `shots`: both languages, a wide window and a phone's.
export const shooter = (shots) => async (p, name, path) => {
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
// A cell's counts go with its heartbeat, and come to the other cell with its own next one.
export const BOTH = 140;
export const running = (server) => { try { return server.rpc(json("true")); } catch { return false; } };

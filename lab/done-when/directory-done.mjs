// Lab check (#9, the done-when): one portal for two cells, and calls that never depend on it, with a real browser and
// real calls. The directory's machine is switched off for ten minutes.
//   DIRECTORY_VM=<name> node lab/done-when/directory-done.mjs <directory-ip> <cell-a-ip> <cell-b-ip>
// The three servers of lab/done-when/directory.mjs; cell a in the directory already (directory-first-cell.mjs leaves it
// so), cell b joins here. In each cell a company with phones, a number from a test carrier, a route out and a company
// admin. Run on the machine that has the directory's VM (virsh). About 16 minutes.
import { execFileSync } from "node:child_process";
import {
  dir, a, b, run, password, check, done, actor, json, cli, link, until, MINUTE, company, carrier, browser, csp, fresh,
  beside, text, press, open, calls, phones, mayTry, keepCalling, quiet, platform, platformAdmin, openCell, goOn, cleanUp,
} from "./directory-lab.mjs";
import { fill, submit, totp, nextWindow, setUpAccount, sipuaOn, sleep } from "./lib.mjs";

const vm = process.env.DIRECTORY_VM;
const virsh = (...args) => execFileSync("virsh", ["-c", "qemu:///system", ...args], { encoding: "utf8" });
const cells = { a, b };
const co = {}, ua = {}, did = {}, person = {}, boss = {};
const status_ = (cell) => cli(cell, "directory_status()");
const vmails = (n) => cells[n].rpc(json(`length(QPBX.Telephony.list_voicemails(%QPBX.Core.Scope{kind: :tenant, tenant_id: "${co[n].id}"}))`));

// One call of each kind: in from the carrier, out to it, and to a busy phone's voicemail with *97.
const round = async (n) => {
  const u = ua[n];
  const answer = async (c, secs = 1) => { if (c.status === "200") { await sleep(secs * 1000); await u.send({ cmd: "bye", dialog: c.dialog }); } return c.status; };
  const registered = [];
  for (const p of ["p101", "p102", "p103"]) registered.push((await u.send({ cmd: "register", name: p })).status);
  const inward = await answer(await u.send({ cmd: "call", from: "c", to: did[n], hold: true, wait: 12 }));
  const out = await answer(await u.send({ cmd: "call", from: "p102", to: "0521234567", hold: true, wait: 12 }));
  const before = vmails(n);
  const left = await u.send({ cmd: "call", from: "p102", to: "103", hold: true, wait: 20 });
  if (left.status === "200") { await sleep(9000); await u.send({ cmd: "audio", dialog: left.dialog, seconds: 5 }); await u.send({ cmd: "bye", dialog: left.dialog }); }
  const kept = await until(() => vmails(n) > before, 20);
  const listen = await answer(await u.send({ cmd: "call", from: "p103", to: "*97", hold: true, wait: 12 }), 3);
  const ok = registered.every((s) => s === "200") && inward === "200" && out === "200" && !!kept && listen === "200";
  return { ok, said: n + ": registered " + registered + ", in " + inward + ", out " + out + ", message " + (kept ? "kept" : "NOT kept (" + left.status + ")") + ", *97 " + listen };
};
const rounds = async () => { const r = []; for (const n of ["a", "b"]) r.push(await round(n)); return { ok: r.every((x) => x.ok), said: r.map((x) => x.said).join("; ") }; };
const signIn = async (page, n) => {
  await page.$eval('[name="login[email]"]', (e) => (e.value = "")); // the directory's page filled it already
  await fill(page, { "login[email]": person[n].email });
  await page.type('[name="login[password]"]', password);
  await page.waitForFunction(() => !/Checking security/.test(document.body.innerText), { timeout: 60000 });
  await submit(page, "#login-form");
  if (!(await page.waitForSelector("#totp-form", { timeout: 15000 }).catch(() => null))) throw new Error("no code asked: " + page.url() + " " + (await text(page, "body")));
  await nextWindow();
  await fill(page, { "totp[code]": totp(person[n].secret) });
  await submit(page, "#totp-form");
  return page.url();
};
const inside = (url, cell) => url.startsWith(cell.url) && !/login|2fa/.test(new URL(url).pathname);

try {
  // ---- Cell b joins
  if (status_(b) !== "in no directory") cli(b, "directory_leave()");
  if (/^b\t(?!.*removed)/m.test(cli(dir, "directory_cells()"))) cli(dir, 'directory_remove("b")');
  if (/^b\t/m.test(cli(dir, "directory_cells()"))) cli(dir, 'directory_release("b")');
  cleanUp(a); cleanUp(b);
  const planId = dir.rpc(`{:ok, p} = QPBX.Core.create_plan(%{name: "dp done ${run}", allowed_destination_classes: ["local", "mobile"]}, ${actor})
${json("p.id")}`);
  const token = cli(dir, 'directory_invite("b", "' + b.url + '")').split("\n").pop();
  b.ssh("echo '" + token + "' | sudo /usr/local/sbin/qpbx rpc 'QPBX.Release.directory_join(\"" + dir.url + "\")'");
  const has = (c) => c.rpc(json('QPBX.Repo.get(QPBX.Core.Plan, "' + planId + '") != nil'));
  const joined = await until(() => has(a) && has(b), 2 * MINUTE);
  check("cell b joins as a second cell; a plan made on the directory is in both", joined, joined + " s; " + status_(b).match(/settings error.*/)?.[0]);

  for (const [n, cell] of Object.entries(cells)) {
    co[n] = company(cell, "dp-done-" + n + "-" + run, planId);
    carrier(cell);
    did[n] = "+9723" + String(Date.now()).slice(-6) + (n === "a" ? "1" : "2");
    person[n] = { email: "dp-" + n + "-" + run + "@co.test" };
    cell.rpc(`
s = %QPBX.Core.Scope{kind: :tenant, tenant_id: "${co[n].id}"}
p = ${platform}
tr = Enum.find(QPBX.Core.list_trunks(p), &(&1.name == "dp-${run}"))
{:ok, _} = QPBX.Core.create_dial_rule(s, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All"}, ${actor})
{:ok, _} = QPBX.Core.create_route(s, %{name: "out", prefixes: [], destination_class: "local", trunk_ids: [tr.id]}, ${actor})
{:ok, d} = QPBX.Core.create_did(p, %{number: "${did[n]}", trunk_id: tr.id, tenant_id: s.tenant_id}, ${actor})
e = Enum.find(QPBX.Core.list_extensions(s), &(&1.number == "101"))
{:ok, _} = QPBX.Core.set_did_destination(s, QPBX.Core.get_did!(s, d.id), %{destination_type: "extension", destination_id: e.id}, ${actor})
{:ok, _} = QPBX.Core.create_user(QPBX.Core.get_tenant!("${co[n].id}"), %{email: "${person[n].email}", name: "Dana"}, "tenant_admin", ${actor})
${json("1")}`);
    co[n].pw103 = cell.rpc(`s = %QPBX.Core.Scope{kind: :tenant, tenant_id: "${co[n].id}"}
{:ok, e} = QPBX.Core.create_extension(s, %{number: "103", name: "103", no_answer_seconds: 5}, ${actor})
{:ok, _, pw} = QPBX.Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, ${actor})
{:ok, _} = QPBX.Telephony.save_mailbox(s, e.id, %{pin: "4831"}, ${actor})
${json("pw")}`);
    person[n].secret = (await setUpAccount(browser, link(cell, 'setup_link("' + person[n].email + '")'), cell.url, password)).totpSecret;
  }
  await sleep(9000); // Kamailio takes the new domains and logins
  for (const [n, cell] of Object.entries(cells)) {
    cell.ssh("pkill -f '[q]pbx-sipua' || true");
    cell.rpc('QPBX.Telephony.ESL.Connection.api("127.0.0.1", "hupall");' + json("1"));
    await keepCalling(cell, n, co[n]);
    ua[n] = phones.at(-1);
    await ua[n].send({ cmd: "phone", name: "p103", ip: "127.0.0.83", user: "103-desk", domain: co[n].domain, password: co[n].pw103, mode: "ring" });
    await ua[n].send({ cmd: "carrier", name: "c", ip: "127.0.0.30", port: 5090, mode: "answer" });
  }
  let r = await rounds();
  check("with the directory on: register, in, out, voicemail and *97 in both cells", r.ok, r.said);

  // ---- One portal
  mayTry();
  for (const [n, cell] of Object.entries(cells)) {
    const page = await fresh();
    await open(page, dir, "/login");
    await fill(page, { "login[email]": person[n].email });
    await submit(page, "#find-cell-form");
    await page.waitForSelector("#login-form", { timeout: 20000 });
    const led = page.url().startsWith(cell.url + "/login");
    await nextWindow();
    const at = await signIn(page, n);
    check("a person of cell " + n + " signs in from the directory's page and lands in their own cell", led && inside(at, cell), at.replace(cell.url, "cell " + n));
  }
  const admin = await platformAdmin(dir, "chief");
  for (const [n, cell] of Object.entries(cells)) {
    const tab = await beside(admin);
    await openCell(tab, "/platform/cells", n);
    await goOn(tab);
    check("a platform admin opens cell " + n + " from the directory", tab.url().startsWith(cell.url) && !/login|enter/.test(tab.url()), tab.url().replace(cell.url, "cell " + n) + " " + (await text(tab, "h1")));
    boss[n] = await platformAdmin(cell, "local" + n);
  }

  // ---- The directory off
  const made = calls.made, failedBefore = calls.failed.length;
  virsh("destroy", vm);
  const off = Date.now();
  console.log("---- directory off " + new Date().toISOString());
  const outage = [];
  for (const at of [30, 300, 540]) {
    await sleep(Math.max(0, off + at * 1000 - Date.now()));
    r = await rounds();
    outage.push(r.ok);
    check("off for " + Math.round((Date.now() - off) / 1000) + " s: phones register anew, calls in and out, voicemail and *97", r.ok, r.said);
    if (at !== 30) continue;
    mayTry_cells();
    for (const [n, cell] of Object.entries(cells)) {
      const page = await fresh();
      await open(page, cell, "/login");
      await nextWindow();
      const where = await signIn(page, n);
      check("a company signs in at its own address (cell " + n + ")", inside(where, cell), where.replace(cell.url, ""));
      const tries = cell.rpc(json(`[
  inspect(QPBX.Core.update_platform_limits(%{session_hours: 3}, ${actor})),
  inspect(QPBX.Core.create_plan(%{name: "dp off ${run}", allowed_destination_classes: ["local"]}, ${actor})),
  inspect(QPBX.Core.update_plan(QPBX.Core.get_plan!("${planId}"), %{max_extensions: 5}, ${actor})),
  inspect(QPBX.Core.create_reseller(%{name: "Off", slug: "dp-off-${run}"}, ${actor})),
  inspect(QPBX.Core.create_number_class(${platform}, %{prefix: "+97277", class: "premium"}, ${actor}))]`));
      check("cell " + n + ": the directory's settings cannot be changed", tries.every((t) => t.includes(":directory")), tries.map((t) => t.slice(0, 40)).join(" | "));
      await open(boss[n], cell, "/platform/limits");
      const locked = await boss[n].evaluate(() => !!document.querySelector("#limits-form fieldset")?.disabled);
      check("cell " + n + ": and the page says so", locked && /directory/i.test(await text(boss[n], "main")), (await text(boss[n], "main")).slice(0, 170));
      const late = cell.rpc(`r = QPBX.Core.create_tenant(%{name: "dp-late-${n}", slug: "dp-late-${n}-${run}", timezone: "Asia/Jerusalem", locale: "en", plan_id: "${planId}"}, ${actor})
${json("inspect(r, limit: 5) |> String.slice(0, 300)")}`);
      check("cell " + n + ": a new company waits, and is told why", /does not answer/.test(late), late.slice(-140));
    }
  }
  await sleep(Math.max(0, off + 600_000 - Date.now()));
  const during = calls.failed.slice(failedBefore);
  check("calls inside went on all the ten minutes", calls.made - made > 80 && during.length === 0, (calls.made - made) + " calls, " + during.length + " failed " + during.slice(0, 4).join(", "));

  // ---- On again
  console.log("---- directory on " + new Date().toISOString());
  virsh("start", vm);
  const on = Date.now();
  const stamp = () => Object.values(cells).map((c) => new Date(status_(c).match(/last success\t(.*)Z/)[1].replace(" ", "T") + "Z").getTime());
  const back = await until(() => stamp().every((t) => t > on - 2000), 4 * MINUTE);
  check("on again: both cells heard again by themselves", back, back + " s after the start");
  for (const n of ["a", "b"]) {
    const late = await until(() => cells[n].rpc(`r = QPBX.Core.create_tenant(%{name: "dp-late-${n}", slug: "dp-late-${n}-${run}", timezone: "Asia/Jerusalem", locale: "en", plan_id: "${planId}"}, ${actor})
${json("elem(r, 0)")}`) === "ok", 2 * MINUTE);
    check("cell " + n + ": the waiting company is made", late, late + " s");
  }
  const page = await fresh();
  await open(page, dir, "/login");
  await fill(page, { "login[email]": person.b.email });
  await submit(page, "#find-cell-form");
  await page.waitForSelector("#login-form", { timeout: 20000 });
  check("and the directory's page leads to the cell again", page.url().startsWith(b.url), page.url().replace(b.url, "cell b"));
  r = await rounds();
  check("calls and voicemail as before", r.ok, r.said);
  await quiet();
  check("no call failed from the first to the last", calls.failed.length === 0, calls.made + " calls, " + calls.failed.length + " failed " + calls.failed.slice(0, 5).join(", "));
  check("no page broke its content security policy", csp.length === 0, csp.slice(0, 2).join(" | "));
} finally {
  if (!/running/.test(virsh("domstate", vm))) virsh("start", vm);
  await quiet();
  for (const p of phones) p.kill();
  await browser.close();
}
process.exit(done());

// As mayTry, without the directory.
function mayTry_cells() {
  for (const s of [a, b])
    s.rpc('{:ok, ip} = :inet.parse_address(~c"' + s.ssh("echo $SSH_CONNECTION").split(" ")[0] + '"); QPBX.Core.login_unblock(ip); QPBX.Core.login_succeeded(ip);' + json("1"));
}

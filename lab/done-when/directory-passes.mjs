// Lab check (#9, G-5 part 2 and G-6's questions): one-time passes into the cells, resellers kept on the
// directory, and what it asks its cells, with a real browser and real calls.
//   node lab/done-when/directory-passes.mjs <directory-ip> <cell-a-ip> <cell-b-ip>
// The three servers of lab/done-when/directory.mjs (what they need is at its top). What an earlier run left is
// taken back first. Phones in a company of each cell call each other every few seconds from the first to the last
// check. At the end both cells are in no directory. About 15 minutes.
import { readFileSync } from "node:fs";
import {
  dir, a, b, run, password, check, done, actor, json, cli, link, until, MINUTE, company, carrier,
  reseller, accounts, audited, asked, browser, csp, watch, fresh, beside, text, at, press, open, passes,
  openCell, goOn, pass, use, signedIn, calls, phones, mayTry, keepCalling, quiet, join, curl,
} from "./directory-lab.mjs";
import { fill, sipuaOn, sleep, setUpAccount } from "./lib.mjs";

const mailSecret = "dp-mail-secret-" + run;

try {
  // ---- As it was before, and joined
  const planId = await join();
  const [ca, cb] = [company(a, "dp-one-" + run, planId), company(b, "dp-two-" + run, planId)];
  await sleep(9000); // Kamailio takes the new domains and logins
  await keepCalling(a, "a", ca);
  await keepCalling(b, "b", cb);

  // ---- A platform admin
  mayTry();
  const boss = "dp-boss-" + run + "@dir.test";
  const admin = watch(await setUpAccount(browser, link(dir, 'create_platform_admin("' + boss + '", "Boss")'), dir.url, password));
  dir.rpc('{:ok, _} = QPBX.Core.accept_terms(QPBX.Repo.get_by!(QPBX.Core.PlatformAdmin, email: "' + boss + '"));' + json("1"));
  const inA = await beside(admin);
  await openCell(inA, "/platform/cells", "a");
  check("Open on the Cells page leads to the cell's own address, the pass not left in it", inA.url() === a.url + "/enter", inA.url());
  await goOn(inA);
  check("a click there and the platform admin is in cell a, without a password", inA.url().startsWith(a.url + "/platform") && !/login/.test(at(inA)), inA.url());
  // The terms are accepted once in each cell too.
  if (at(inA) === "/platform/welcome") {
    await press(inA, '#terms-form input[type="checkbox"]');
    await press(inA, "#accept-terms");
    await sleep(2000);
  }
  await open(inA, a, "/platform/tenants");
  check("and sees its companies", (await text(inA, "main")).includes("dp-one-" + run), at(inA));

  const one = await pass(admin, "/platform/cells", "a");
  const first = await use(a, one);
  const second = await use(a, one);
  check("a pass works once", first.at.startsWith("/platform") && second.at === "/enter" && second.said, first.at + "; " + second.said);
  const wrong = await use(b, await pass(admin, "/platform/cells", "a"));
  check("a pass for cell a is refused in cell b", wrong.at === "/enter" && wrong.said, wrong.said);
  const burnt = await use(a, passes.at(-1));
  check("and still good in its own", burnt.at.startsWith("/platform"), burnt.at);
  const raced = await pass(admin, "/platform/cells", "a");
  const racers = [await fresh(), await fresh()];
  for (const p of racers) await open(p, a, "/enter#pass=" + raced);
  await Promise.all(racers.map((p) => Promise.all([p.waitForNavigation({ waitUntil: "networkidle0", timeout: 20000 }), p.$eval("#enter-form", (f) => f.requestSubmit())])));
  check("of two uses at the same moment one is refused", racers.filter((p) => at(p).startsWith("/platform")).length === 1, racers.map(at).join(" "));
  const late = await pass(admin, "/platform/cells", "a");
  await sleep(31000);
  const old = await use(a, late);
  check("a pass is refused after 30 seconds", old.at === "/enter" && old.said, old.said);
  check("each pass and each use is in the audit logs", audited(dir, "directory.pass_issued") >= 4 && a.rpc(json('Enum.count(QPBX.Core.list_audit_logs(limit: 500), &(&1.action == "account.login" and &1.changes["method"] == "directory"))')) >= 3);

  // ---- A reseller made on the directory's page
  await open(admin, dir, "/platform/resellers/new");
  await admin.bringToFront();
  await fill(admin, { "reseller[name]": "Dp Reseller", "reseller[slug]": "dp-r-" + run });
  await press(admin, "#plan-" + planId);
  await press(admin, "#save-reseller");
  await until(() => /resellers\/[0-9a-f-]{36}$/.test(at(admin)), 20);
  const id = at(admin).split("/").pop();
  const both = await until(() => reseller(a, id) && reseller(b, id), MINUTE);
  check("a reseller made on the directory is in both cells within a minute", both, both + " s");
  await open(inA, a, "/platform/resellers/" + id);
  const locked = await inA.evaluate(() => ({ off: document.querySelector("#reseller-form fieldset")?.disabled, buttons: !!document.querySelector("#save-reseller, #suspend-reseller, #delete-reseller, #reseller-cells, #admin-form"), note: document.querySelector("main")?.textContent.includes("portal.dir") }));
  check("its page there is read-only and names the directory", locked.off && !locked.buttons, JSON.stringify(locked));
  // The page's own events, sent without its buttons.
  await inA.evaluate(() => {
    const b = document.createElement("button");
    b.id = "forged"; b.type = "button"; b.setAttribute("phx-click", "suspend");
    document.querySelector("[data-phx-main]").append(b);
  });
  await inA.$eval("#forged", (e) => e.click());
  await sleep(2000);
  const told = await text(inA, "#flash-group");
  check("a forged suspend event is refused, and the page says who decides", reseller(a, id).suspended === false && /set for all cells/.test(told), told.slice(0, 60));
  const key = a.rpc('{:ok, _, k} = QPBX.Core.create_api_key(%QPBX.Core.Scope{kind: :platform}, %{name: "dp-' + run + '", scopes: ["read", "write", "admin"]}, ' + actor + ");" + json("k"));
  const v1 = (method, path, body = "{}") => curl(a, "-X " + method + " -H 'Authorization: Bearer " + key + "' -H 'Content-Type: application/json' -d '" + body + "' " + a.url + "/v1" + path);
  const refused = [v1("PATCH", "/resellers/" + id, '{"name":"X"}'), v1("POST", "/resellers/" + id + "/suspend"), v1("PATCH", "/resellers/" + id + "/brand", '{"product_name":"X"}'), v1("DELETE", "/resellers/" + id),
    v1("POST", "/resellers", '{"name":"X","slug":"dp-x"}'), v1("POST", "/resellers/" + id + "/admins", '{"name":"X","email":"dp-x@x.test"}')];
  check("and /v1 refuses every change of it", refused.every((r) => / 409$/.test(r) && /set_by_directory/.test(r)), refused.map((r) => r.slice(-4)).join(""));
  check("/v1 shows it, and no list of cells there", / 200$/.test(v1("GET", "/resellers/" + id)) && / 404$/.test(v1("GET", "/resellers/" + id + "/cells")));

  // ---- Its admins and its cells
  const robin = "dp-robin-" + run + "@r.test";
  dir.rpc('{:ok, _} = QPBX.Core.create_reseller_admin(QPBX.Core.get_reseller!("' + id + '"), %{name: "Robin", email: "' + robin + '"}, ' + actor + '); {:ok, _} = QPBX.Core.finish_reseller_onboarding(QPBX.Core.get_reseller!("' + id + '"), ' + actor + ");" + json("1"));
  const rs = watch(await setUpAccount(browser, link(dir, 'setup_link("' + robin + '")'), dir.url, password));
  await open(rs, dir, "/reseller");
  check("its admin signs in on the directory and is offered no cell yet", at(rs) === "/reseller" && !(await rs.$("[id^=open-]")), at(rs));
  await open(admin, dir, "/platform/resellers/" + id);
  await press(admin, "#in-a");
  await press(admin, "#save-cells");
  await sleep(1500);
  await open(rs, dir, "/reseller");
  const offered = await rs.$$eval("[id^=open-]", (l) => l.map((e) => e.id));
  check("with cell a chosen on its page, that one only", offered.join() === "open-a", offered.join());
  const inR = await beside(rs);
  await openCell(inR, "/reseller", "a");
  await goOn(inR);
  check("it opens cell a", inR.url().startsWith(a.url + "/reseller") && !/login|welcome/.test(at(inR)), inR.url());
  const forced = await rs.evaluate(async (names) => {
    const csrf = document.querySelector("#open-a").dataset.csrf;
    const go = async (path) => { const r = await fetch(path, { method: "POST", body: new URLSearchParams({ _csrf_token: csrf }) }); return r.url + " " + (await r.text()).includes("#pass="); };
    return Promise.all(names.map(go));
  }, ["/reseller/cells/b/open", "/platform/cells/a/open"]);
  check("neither cell b nor the platform's way in, asked for by hand", forced.every((f) => f.endsWith(" false")), forced.join(" "));

  // ---- Its mail password and logo
  const png = readFileSync(new URL("../../priv/static/images/email-logo.png", import.meta.url), "base64");
  dir.rpc(`
r = QPBX.Core.get_reseller!("${id}")
{:ok, r} = QPBX.Core.update_reseller_brand(r, %{product_name: "Dp Phone", smtp_host: "mail.dp.test", smtp_port: 587, smtp_username: "dp", smtp_password: "${mailSecret}", mail_from: "dp@dp.test"}, ${actor})
{:ok, _} = QPBX.Notify.put_brand_logo(r, "light", Base.decode64!("${png}"), ${actor})
${json("1")}`);
  await until(() => reseller(a, id).brand === "Dp Phone" && reseller(b, id).brand === "Dp Phone", MINUTE);
  const before = [reseller(a, id), reseller(b, id)];
  check("its brand is copied, its password and logo to neither cell without a company there", before.every((r) => r.brand === "Dp Phone" && !r.mail && !r.logo), JSON.stringify(before.map((r) => [r.mail, r.logo])));
  const rc = company(a, "dp-ra-" + run, planId, id);
  company(b, "dp-rb-" + run, planId, id);
  carrier(a);
  const took = await until(() => reseller(a, id).mail === mailSecret && reseller(a, id).logo > 0, MINUTE);
  check("with a company in each, cell a gets both within a minute", took, took + " s, logo " + reseller(a, id).logo + " bytes");
  await sleep(65000);
  const without = reseller(b, id);
  check("cell b, not chosen, has neither", !without.mail && !without.logo, JSON.stringify([without.mail, without.logo]));
  const askPart = (cell) => cell.rpc(json('(case QPBX.Directory.Membership.ask("/directory/reseller", %{id: "' + id + '", part: "password"}) do {:ok, r} -> %{value: r["value"]}; {:error, e} -> %{error: inspect(e)} end)'));
  const [mine, theirs] = [askPart(a), askPart(b)];
  check("asked with its own certificate, cell b is refused and cell a is not", theirs.error && !theirs.value && mine.value, theirs.error);
  const given = dir.rpc(json('for e <- QPBX.Core.list_audit_logs(limit: 500), e.action == "directory.reseller_password", do: e.changes["cell"]'));
  check("each password given is audited, only to cell a", given.length >= 2 && given.every((c) => c === "a"), given.join());

  // ---- Suspended on the directory: real calls
  await sleep(6000);
  const ua = sipuaOn(a.ip), callee = sipuaOn(a.ip);
  phones.push(ua, callee);
  await callee.send({ cmd: "phone", name: "r102", ip: "127.0.0.92", user: "102-desk", domain: rc.domain, password: rc.pw["102"] });
  await ua.send({ cmd: "phone", name: "r101", ip: "127.0.0.91", user: "101-desk", domain: rc.domain, password: rc.pw["101"] });
  await ua.send({ cmd: "carrier", name: "C", ip: "127.0.0.30", port: 5090, mode: "answer" });
  const call = async (to) => { const c = await ua.send({ cmd: "call", from: "r101", to, hold: true, wait: 12 }); if (c.status === "200") { await sleep(500); await ua.send({ cmd: "bye", dialog: c.dialog }); } return c.status; };
  const usual = await call("102");
  check("its company's phones call each other", usual === "200", usual);
  await open(admin, dir, "/platform/resellers/" + id);
  await press(admin, "#suspend-reseller");
  const stopped = await until(() => reseller(a, id).suspended && reseller(b, id).suspended, MINUTE);
  await sleep(2000);
  const shut = await call("102");
  await ua.send({ cmd: "seen", name: "C" });
  const help = await call("100");
  const reached = (await ua.send({ cmd: "seen", name: "C" })).seen.length;
  check("suspended on the directory: a call is refused, an emergency call answered by the carrier", stopped && shut !== "200" && help === "200" && reached === 1, stopped + " s, " + shut + ", 100: " + help);
  check("and its admin is out of the cell", !(await signedIn(inR)), at(inR));
  await open(admin, dir, "/platform/resellers/" + id);
  await press(admin, "#suspend-reseller");
  const resumed = await until(() => !reseller(a, id).suspended, MINUTE);
  await sleep(2000);
  const again = await call("102");
  check("resumed: calls go through", resumed && again === "200", resumed + " s, " + again);

  // ---- An admin removed on the directory
  mayTry();
  // A new admin of the reseller, signed in on the directory and in cell a.
  const joins = async (name) => {
    const email = "dp-" + name + "-" + run + "@r.test";
    dir.rpc('{:ok, _} = QPBX.Core.create_reseller_admin(QPBX.Core.get_reseller!("' + id + '"), %{name: "' + name + '", email: "' + email + '"}, ' + actor + ");" + json("1"));
    const there = watch(await setUpAccount(browser, link(dir, 'setup_link("' + email + '")'), dir.url, password));
    const here = await beside(there);
    await openCell(here, "/reseller", "a");
    await goOn(here);
    return [email, there, here];
  };
  const [quinn, q, inQ] = await joins("quinn");
  check("a second admin of it opens cell a", inQ.url().startsWith(a.url + "/reseller") && accounts(a).admins.includes(quinn), inQ.url());
  const unused = await pass(q, "/reseller", "a");
  dir.rpc('import Ecto.Query; {:ok, _} = QPBX.Core.delete_reseller_admin(QPBX.Repo.one!(from x in QPBX.Core.ResellerAdmin, where: x.email == "' + quinn + '"), ' + actor + ");" + json("1"));
  const removed = await use(a, unused);
  check("a pass given just before an admin is removed is refused", removed.at === "/enter" && removed.said, removed.said);
  const gone = await until(() => !accounts(a).admins.includes(quinn), MINUTE);
  check("removed on the directory, the account and its session leave the cell within a minute", gone && !(await signedIn(inQ)), gone + " s, " + at(inQ));

  // ---- Cell a taken off its page again
  const [sam, , inS] = await joins("sam");
  const inside = inS.url();
  const tickA = async () => { await open(admin, dir, "/platform/resellers/" + id); await press(admin, "#in-a"); await press(admin, "#save-cells"); await sleep(1500); };
  await tickA();
  const away = await until(() => !accounts(a).admins.includes(sam), MINUTE);
  check("with cell a no more chosen, its admin is out of it within a minute", inside.startsWith(a.url + "/reseller") && away && !(await signedIn(inS)), away + " s, " + at(inS));
  await tickA();

  // ---- The directory asks its cells, during a call
  const held = await ua.send({ cmd: "call", from: "r101", to: "102", hold: true, wait: 12 });
  const [companies, live, health] = [asked("companies"), asked("calls"), asked("health")];
  await ua.send({ cmd: "bye", dialog: held.dialog });
  const names = (n) => companies.cells[n].companies?.map((c) => c.name) ?? [];
  check("ask_cells gets both cells' companies", names("a").includes("dp-one-" + run) && names("b").includes("dp-two-" + run), companies.ms + " ms, " + names("a").length + " and " + names("b").length);
  check("their calls, with the one in progress", live.cells.a.calls?.some((c) => c.company === "dp-ra-" + run && c.answered) && Array.isArray(live.cells.b.calls), live.ms + " ms, " + JSON.stringify(live.cells.a.calls?.map((c) => [c.company, c.from, c.to])));
  // What it names as failing is what the cell's own health does not call ok.
  const failing = [a, b].map((c) => c.rpc(json('for({n, %{status: s}} <- QPBX.Web.Health.current().components, s not in [:ok, :not_configured], do: n)')));
  check("and their health, naming only what is failing", ["a", "b"].every((n, i) => health.cells[n].release && [...health.cells[n].failing].sort().join() === [...failing[i]].sort().join()), JSON.stringify(health.cells) + "; really: " + JSON.stringify(failing));

  // ---- Asked by someone else
  dir.rpc(`
alias QPBX.Directory.{Authority, X509}
key = X509.new_key()
pem = :public_key.pem_encode([{:Certificate, X509.issue("Q-PBX directory questions", X509.public(key), Authority.get().private_key), :not_encrypted}])
File.write!("/var/lib/qpbx/dp-questions", URI.encode(pem, &URI.char_unreserved?/1))
${json("1")}`);
  const stolen = dir.ssh("sudo cat /var/lib/qpbx/dp-questions; sudo rm /var/lib/qpbx/dp-questions").trim();
  b.rpc(`
m = QPBX.Directory.membership()
pem = fn type, der -> :public_key.pem_encode([{type, der, :not_encrypted}]) end
File.write!("/var/lib/qpbx/dp-cell.pem", [pem.(:Certificate, m.certificate), pem.(:ECPrivateKey, m.private_key)])
${json("1")}`);
  const post = "-X POST -H 'Content-Type: application/json' -d '{}' ";
  b.ssh("sudo install -m 600 -o debian /var/lib/qpbx/dp-cell.pem /tmp/dp-cell.pem; sudo rm /var/lib/qpbx/dp-cell.pem");
  const others = ["companies", "calls", "health"].flatMap((w) => [
    curl(b, post + a.url + "/cell/" + w),
    curl(b, post + "--cert /tmp/dp-cell.pem " + a.url + "/cell/" + w),
    curl(b, post + "-H 'X-Cell-Certificate: " + stolen + "' " + a.url + "/cell/" + w),
    curl(b, post + "--cert /tmp/dp-cell.pem -H 'X-Cell-Certificate: " + stolen + "' " + a.url + "/cell/" + w),
  ]);
  check("a cell answers nobody without a certificate, with the other cell's, or naming the directory's in a header", others.every((o) => / 404$/.test(o) && !/dp-/.test(o)), [...new Set(others)].join(" "));
  // The cell's certificate does open what is the cell's, so the refusals above are about whose it is.
  const known = curl(b, post + "--cert /tmp/dp-cell.pem " + dir.url + "/directory/heartbeat");
  b.ssh("rm /tmp/dp-cell.pem");
  check("while the same certificate is known on the directory", / 200$/.test(known), known.slice(-4));

  b.mayFail = "expected";
  b.ssh("sudo pkill -STOP nginx");
  const hung = asked("companies");
  b.ssh("sudo pkill -CONT nginx; sudo systemctl stop nginx");
  const off = asked("companies");
  b.ssh("sudo systemctl start nginx");
  check("a cell that hangs or is stopped is named, the other's answer there in time", [hung, off].every((r) => r.cells.b.error && r.cells.a.companies && r.ms < 7000), hung.ms + " ms " + hung.cells.b.error + "; " + off.ms + " ms " + off.cells.b.error);
  b.mayFail = "";

  // ---- The directory's app stopped, then signed out there
  const steady = accounts(a);
  dir.ssh("sudo systemctl stop qpbx");
  await sleep(150000);
  const during = accounts(a);
  check("with the directory's app stopped for 2.5 minutes the session goes on and nothing is deleted", (await signedIn(inA)) && JSON.stringify(during) === JSON.stringify(steady), JSON.stringify(during));
  dir.ssh("sudo systemctl start qpbx");
  await until(() => { try { return dir.rpc(json("true")); } catch { return false; } }, 60);
  await sleep(65000);
  check("nor once it is back", JSON.stringify(accounts(a).admins) === JSON.stringify(steady.admins) && (await signedIn(inA)));
  await open(inA, a, "/platform/tenants");
  await open(admin, dir, "/platform/cells");
  await press(admin, "#logout");
  const out = await until(() => /login/.test(at(inA)), MINUTE);
  check("signed out on the directory, an open live page in the cell ends by itself within a minute", out, out + " s, " + inA.url());
  check("and the session with it", !(await signedIn(inA)), at(inA));

  // ---- A cell removed, a cell leaving
  const boss2 = "dp-boss2-" + run + "@dir.test";
  const admin2 = watch(await setUpAccount(browser, link(dir, 'create_platform_admin("' + boss2 + '", "Boss2")'), dir.url, password));
  dir.rpc('{:ok, _} = QPBX.Core.accept_terms(QPBX.Repo.get_by!(QPBX.Core.PlatformAdmin, email: "' + boss2 + '"));' + json("1"));
  const inB = await beside(admin2);
  await openCell(inB, "/platform/cells", "b");
  await goOn(inB);
  const entered = inB.url();
  await open(inB, b, "/platform/tenants");
  cli(dir, 'directory_remove("b")');
  const ended = await until(() => accounts(b).sessions === 0 && /login/.test(at(inB)), MINUTE);
  check("a cell removed on the directory: a session begun with a pass ends there", entered.startsWith(b.url + "/platform") && ended, ended + " s, " + at(inB));
  await open(admin2, dir, "/platform/cells");
  check("and it is offered no more", !(await admin2.$("#open-b")) && !!(await admin2.$("#open-a")));

  cli(a, "directory_leave()");
  const kept = reseller(a, id);
  check("a cell that leaves keeps its reseller as its own, with its password and logo", !kept.copy && kept.mail === mailSecret && kept.logo > 0, JSON.stringify({ ...kept, mail: "" }));
  check("and can change it", / 200$/.test(v1("PATCH", "/resellers/" + id, '{"name":"Dp Own"}')) && reseller(a, id).name === "Dp Own");
  check("the directory's accounts and sessions are gone from it", accounts(a).admins.length === 0 && accounts(a).sessions === 0, JSON.stringify(accounts(a)));
  // Their registrations last ten minutes.
  await callee.send({ cmd: "register", name: "r102" });
  const own = await call("102");
  check("its company calls as before", own === "200", own);

  // ---- What was written down, everywhere
  // (Without sudo's own lines: this script gives the password to the directory in a command.)
  const secrets = [...new Set(passes), mailSecret, Buffer.from(mailSecret).toString("base64")];
  const found = [dir, a, b].map((s) => s.ssh("sudo journalctl --since -40min --no-pager -o short | grep -v ' sudo\\[' > /tmp/dp-log; sudo sh -c 'cat /var/log/nginx/*.log* /var/log/postgresql/* 2>/dev/null' >> /tmp/dp-log; wc -l < /tmp/dp-log; grep -cF " + secrets.map((x) => "-e '" + x + "'").join(" ") + " /tmp/dp-log || true; grep -c '/enter' /tmp/dp-log || true; rm /tmp/dp-log").trim().split("\n"));
  check("no pass and no mail password in any log of the three servers", passes.length >= 3 && found.every((f) => f[1] === "0"), found.map((f) => f[0] + " lines, " + f[1] + " with one, " + f[2] + " of /enter").join("; "));
  check("no CSP violations", csp.length === 0, csp.slice(0, 2).join(" | "));

  // ---- Last, since it uses up this address's attempts
  const codes = dir.ssh("for i in $(seq 25); do curl -sk -o /dev/null -w '%{http_code} ' -X POST -d x=1 " + a.url + "/enter; done").trim().split(" ");
  check("nginx's sign-in limit covers /enter", codes.filter((c) => c === "429").length >= 10 && codes[0] !== "429", codes.join(" "));
} finally {
  await quiet();
  const bad = calls.failed.filter((f) => !f.endsWith("expected"));
  check("phones in both cells called each other throughout", calls.made > 60 && bad.length === 0, calls.made + " calls, not answered: " + (calls.failed.join(", ") || "none"));
  for (const p of phones) p.kill();
  dir.ssh("sudo systemctl start qpbx nginx");
  b.ssh("sudo pkill -CONT nginx; sudo systemctl start nginx");
  await browser.close();
}
process.exit(done());

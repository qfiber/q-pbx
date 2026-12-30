// Lab check (#9, G-7): alerts about a directory's cells and their servers, by email, and the pages of all cells' alerts
// and audit log, with a real browser.
//   node lab/done-when/directory-alerts.mjs <directory-ip> <cell-a-ip> <cell-b-ip>
// The three servers of lab/done-when/directory.mjs (what they need is at its top). What an earlier run left is
// taken back first. Each server's email goes to a mail catcher on itself. Services are stopped and started for real, a
// disk is filled with an empty file; 25 blocked addresses are made in the app. Screenshots, the Arabic emails among them, into
// ~/.local/share/qpbx-lab/work/directory-alerts. About 35 minutes, most of it waiting to see that nothing more comes.
import { spawn } from "node:child_process";
import { mkdirSync, readFileSync } from "node:fs";
import {
  dir, a, b, run, check, done, actor, json, until, MINUTE, company, browser, csp, eq, text, at, press, open, goOn, beside, fresh,
  mayTry, join, newReseller, platformAdmin, resellerAdmin, page, rows, shooter, running,
} from "./directory-lab.mjs";
import { lab, sleep, sshArgs } from "./lib.mjs";

const shots = lab + "/work/directory-alerts";
mkdirSync(shots, { recursive: true });
const shotAll = shooter(shots);
const cells = { a, b };
const box = "/tmp/qpbx-mail-dp";
const sinks = [];
const servers = [dir, a, b];
const had = new Map();
const settings = (s, attrs) => s.rpc("{:ok, _} = QPBX.Core.update_platform_settings(" + attrs + ", " + actor + ");" + json("1"));
const catchMail = (s) => {
  had.set(s, s.rpc("s = QPBX.Core.platform_settings();" + json("[s.smtp_host, s.smtp_port, s.mail_from]")));
  s.ssh("cat > /tmp/qpbx-smtp-sink.py <<'END'\n" + readFileSync(new URL("../tools/smtp_sink.py", import.meta.url), "utf8") + "\nEND");
  s.ssh("pkill -f 'qpbx-smtp-sink.py [2]526' || true; rm -rf " + box);
  sinks.push(spawn("ssh", [...sshArgs, "debian@" + s.ip, "exec python3 -u /tmp/qpbx-smtp-sink.py 2526 " + box]));
  settings(s, '%{smtp_host: "127.0.0.1", smtp_port: 2526, mail_from: "pbx@lab.test"}');
};
const READ = `
import email, email.policy, glob, json, os
out = []
for f in sorted(glob.glob("${box}/*.eml")):
    m = email.message_from_bytes(open(f, "rb").read(), policy=email.policy.default)
    text, html = m.get_body(("plain",)), m.get_body(("html",))
    out.append({"to": m["X-Rcpt-To"], "at": float(os.path.basename(f)[:-4]) * 1000, "subject": m["Subject"], "text": text and text.get_content(), "html": html and html.get_content()})
print(json.dumps(out))`;
const mails = (s) => JSON.parse(s.ssh("python3 - <<'END'" + READ + "\nEND"));
const who = (name) => "dp-" + name + "-" + run + "@dir.test";
// The emails a person got from a server since a moment whose subject has this.
const got = (s, name, since, subject) => mails(s).filter((m) => m.to === who(name) && m.at >= since && subject.test(m.subject));
const brief = (l) => l.map((m) => new Date(m.at).toISOString().slice(11, 19) + " " + m.subject).join("; ") || "none";
const alerts = (s, where) => s.rpc("import Ecto.Query\n" + json("QPBX.Repo.all(from a in QPBX.Notify.Alerts.Alert, where: " + where + ", order_by: [desc: a.inserted_at], limit: 60, select: map(a, [:id, :kind, :key, :title, :severity, :state, :count, :inserted_at]))"));
const limits = (attrs) => dir.rpc("{:ok, _} = QPBX.Core.update_platform_limits(" + attrs + ", " + actor + ");" + json("1"));
const stopFs = (s) => s.ssh("sudo systemctl stop freeswitch"), startFs = (s) => s.ssh("sudo systemctl start freeswitch");
const intoCell = async (tab) => { await tab.waitForSelector("#enter-form", { timeout: 20000 }); await sleep(500); await goOn(tab); };
const FS = /FreeSWITCH is not answering/;

let keep;
try {
  const planId = await join();
  mayTry();
  for (const s of servers) catchMail(s);
  limits("%{directory_silent_minutes: 3, alert_repeat_minutes: 60}");
  const boss = await platformAdmin(dir, "boss");
  // Sessions end after 15 minutes without a request.
  const awake = [boss];
  keep = setInterval(() => awake.forEach((p) => p.evaluate(() => fetch(location.href).then(() => 1)).catch(() => {})), MINUTE * 1000);
  await platformAdmin(dir, "eve"); // opens no cell, ever
  const amal = await platformAdmin(dir, "amal");
  dir.rpc('import Ecto.Query; QPBX.Repo.update_all(from(x in QPBX.Core.PlatformAdmin, where: x.email == "' + who("amal") + '"), set: [locale: "ar"]);' + json("1"));
  await page(amal, "/platform/cells");
  await press(amal, "#open-a");
  await intoCell(amal); // now cell a has her account too
  const id = newReseller("Alerts", planId, "");
  await until(() => [a, b].every((s) => s.rpc(json('QPBX.Core.get_reseller("' + id + '") != nil'))), 2 * MINUTE);
  const co = { a: company(a, "dp-al-a-" + run, planId, id), b: company(b, "dp-al-b-" + run, planId, id) };
  await sleep(MINUTE * 1000);

  // ---- Restarts are no alert
  let start = Date.now();
  for (const s of [b, dir, a]) { s.ssh("sudo systemctl restart qpbx"); await until(() => running(s), 60); }
  await sleep(240000);
  const quiet = [alerts(dir, 'a.kind == "cell_silent" and a.inserted_at > ago(6, "minute")').length, got(dir, "eve", start, /./)];
  check("all three apps restarted, 3 minutes of silence allowed: nobody is told anything", quiet[0] === 0 && quiet[1].length === 0, brief(quiet[1]));

  // ---- A cell's nginx
  start = Date.now();
  b.ssh("sudo systemctl stop nginx");
  const nginx = await until(() => got(dir, "eve", start, /nginx/).length > 0, 200);
  await sleep(100000);
  const silent = alerts(dir, 'a.kind == "cell_silent" and a.state != "resolved"').length;
  b.ssh("sudo systemctl start nginx");
  const nginxOver = await until(() => got(dir, "eve", start, /Back to normal.*nginx/).length > 0, 200);
  const nginxMails = got(dir, "eve", start, /./);
  check("a cell's nginx stopped: told once as that cell's service, the cell itself goes on reporting; over when it is back", nginx && silent === 0 && nginxOver && nginxMails.length === 2, nginx + " s, over after " + nginxOver + " s: " + brief(nginxMails));

  // ---- A cell's app, longer than the minutes; the pages meanwhile
  start = Date.now();
  b.ssh("sudo systemctl stop qpbx");
  const gone = await until(() => got(dir, "eve", start, /not heard of/).length > 0, 300);
  check("a cell's app stopped: an email that it is not heard of", gone && gone >= 170 && gone < 260, gone + " s: " + brief(got(dir, "eve", start, /./)));
  const rob = await resellerAdmin("rob", id);
  awake.push(rob);
  const named = [];
  for (const [p, base] of [[boss, "/platform"], [rob, "/reseller"]]) for (const what of ["alerts", "audit"]) { await page(p, base + "/cells/" + what); named.push((await text(p, "#silent-cells li")) || "none"); }
  check("both pages name the silent cell, to the reseller without the reason", named.slice(0, 2).every((t) => /^b ./.test(t)) && named.slice(2).every((t) => t === "b"), JSON.stringify(named));
  await shotAll(boss, "silent", "/platform/cells/alerts");
  await sleep(150000);
  b.ssh("sudo systemctl start qpbx");
  const heard = await until(() => got(dir, "eve", start, /Back to normal.*not heard of/).length > 0, 200);
  const about = got(dir, "eve", start, /not heard of/);
  check("told once, and that it is over once it is back", heard && about.length === 2, heard + " s after the start: " + brief(got(dir, "eve", start, /./)));

  // ---- A service in a cell: someone who never opened it
  start = Date.now();
  stopFs(a);
  const fs = await until(() => got(dir, "eve", start, FS).length > 0, 200);
  await sleep(130000);
  const once = [got(dir, "eve", start, FS), got(a, "amal", start, /./)];
  check("a service stopped in cell a: an admin who never opened it is told once, by the directory alone", fs && once[0].length === 1 && /Cell a/.test(once[0][0].subject) && once[1].length === 0, fs + " s: " + brief(once[0]) + "; from the cell: " + brief(once[1]));
  const link = once[0][0]?.text.match(/https:\/\/\S+\/platform\/alerts\/\S+/)?.[0];

  // ---- Acknowledged in the cell, from the email
  const tab = await beside(boss);
  await tab.goto(link, { waitUntil: "networkidle0" });
  const here = [await tab.$("#acknowledge"), await tab.$("#open-cell")].map(Boolean);
  await press(tab, "#open-cell");
  await intoCell(tab);
  const there = tab.url();
  await press(tab, "#acknowledge");
  await sleep(1500);
  const inCell = alerts(a, 'a.key == "health:freeswitch"')[0];
  check("the email's link leads to the alert, acknowledged in its cell", eq(here, [false, true]) && there === a.url + "/platform/alerts/" + inCell.id && inCell.state === "acknowledged", there + " " + inCell.state);
  await page(boss, "/platform/cells/alerts?cell=a&category=health");
  const row = (await rows(boss, "cell-alerts")).find((r) => FS.test(r[0]));
  check("the page of all cells then says so", row?.[2] === "a" && /Acknowledged/.test(row?.[4]), JSON.stringify(row));
  startFs(a);
  const fsOver = await until(() => got(dir, "eve", start, /Back to normal.*FreeSWITCH/).length > 0, 200);
  check("over when it runs again", fsOver, fsOver + " s: " + brief(got(dir, "eve", start, /./)));

  // ---- The same with the directory down
  await sleep(330000); // a critical one that comes back within 5 minutes is not told again
  start = Date.now();
  dir.ssh("sudo systemctl stop qpbx");
  await sleep(5000);
  stopFs(a);
  const byCell = await until(() => got(a, "amal", start, /FreeSWITCH/).length > 0, 420);
  const arabic = got(a, "amal", start, /FreeSWITCH/)[0];
  check("the directory down: the cell writes itself to the one it knows", byCell && got(a, "amal", start, /FreeSWITCH/).length === 1, byCell + " s: " + brief(got(a, "amal", start, /./)));
  dir.ssh("sudo systemctl start qpbx");
  await until(() => running(dir), 60);
  const later = await until(() => got(dir, "eve", start, FS).length > 0, 240);
  check("and once it is back it tells the one who never opened the cell", later && got(dir, "eve", start, FS).length === 1, later + " s: " + brief(got(dir, "eve", start, /./)));
  startFs(a);
  const bothOver = await until(() => got(dir, "eve", start, /Back to normal.*FreeSWITCH/).length > 0 && got(a, "amal", start, /./).length > 1, 240);
  check("over: told by both that had told", bothOver, bothOver + " s, directory: " + brief(got(dir, "eve", start, /./)) + "; cell: " + brief(got(a, "amal", start, /./)));

  // ---- 25 blocked addresses, then a service
  await sleep(330000);
  start = Date.now();
  a.rpc('for n <- 1..25, _ <- 1..5, do: QPBX.Core.login_failed({198, 51, 100, n});' + json("1"));
  await until(() => got(dir, "eve", start, /blocked/).length >= 20, 200);
  await sleep(70000);
  const blocked = got(dir, "eve", start, /Address blocked/), more = got(dir, "eve", start, /More open/);
  stopFs(a);
  const serious = await until(() => got(dir, "eve", start, FS).length > 0, 200);
  check("25 addresses blocked in cell a, then its FreeSWITCH: the serious one is told", blocked.length > 0 && blocked.length <= 20 && serious, blocked.length + " emails of blocked addresses, " + more.length + " of more, then " + serious + " s: " + brief(got(dir, "eve", start, FS)));
  startFs(a);
  a.rpc("for n <- 1..25, do: QPBX.Core.login_unblock({198, 51, 100, n});" + json("1"));

  // ---- A warning that turns critical, acknowledged in between from the row
  start = Date.now();
  const kb = () => b.ssh("df -Pk / | tail -1").trim().split(/\s+/).slice(1, 4).map(Number);
  const leave = (percent) => { const [all, , free] = kb(); return Math.floor(free - (all * percent) / 100); };
  b.ssh("sudo fallocate -l " + leave(10) + "K /var/tmp/dp-fill");
  const warning = await until(() => got(dir, "eve", start, /Disk/).length > 0, 200);
  await page(boss, "/platform/cells/alerts?cell=b&state=open");
  const disk = "#cell-alerts tr:has(td)";
  const opened = await beside(boss);
  await page(opened, "/platform/cells/alerts?cell=b&state=open");
  const index = await opened.$$eval(disk, (l) => l.findIndex((r) => /Disk space low/.test(r.innerText)));
  await (await (await opened.$$(disk))[index].$("[data-to]")).click();
  await intoCell(opened);
  const its = at(opened);
  await press(opened, "#acknowledge");
  await sleep(1000);
  const state = alerts(b, 'a.key == "health:disk"')[0];
  check("a disk that fills up is told as a warning; its row opens it in the cell, acknowledged there", warning && its === "/platform/alerts/" + state.id && state.state === "acknowledged" && state.severity === "warning", warning + " s: " + brief(got(dir, "eve", start, /Disk/)) + "; " + its);
  await sleep(MINUTE * 1000);
  b.ssh("sudo fallocate -l " + leave(3) + "K /var/tmp/dp-fill2");
  const critical = await until(() => got(dir, "eve", start, /Critical.*Disk/).length > 0, 200);
  await sleep(130000);
  const told = got(dir, "eve", start, /Disk/);
  check("fuller, it is critical and told again, once", critical && told.length === 2 && /Warning/.test(told[0].subject), critical + " s: " + brief(told));
  b.ssh("sudo rm -f /var/tmp/dp-fill /var/tmp/dp-fill2");
  const diskOver = await until(() => got(dir, "eve", start, /Back to normal.*Disk/).length > 0, 200);
  check("room again: over", diskOver, diskOver + " s");

  // ---- Arabic emails
  const hers = mails(dir).filter((m) => m.to === who("amal"));
  const last = (re) => hers.filter((m) => re.test(m.subject + m.text)).at(-1);
  const kinds = { service: hers.find((m) => /FreeSWITCH/.test(m.subject)), silent: hers.find((m) => m.subject.includes("b") && !/nginx|FreeSWITCH/.test(m.subject)), disk: last(/%/), cell: arabic };
  const reader = await fresh();
  for (const [name, m] of Object.entries(kinds)) if (m) { await reader.setViewport({ width: 700, height: 760 }); await reader.setContent(m.html); await reader.screenshot({ path: shots + "/mail-" + name + ".png" }); }
  check("Arabic emails came for each", Object.values(kinds).every((m) => m && /[\u{0600}-\u{06ff}]/u.test(m.subject) && /dir="rtl"/.test(m.html)), Object.values(kinds).map((m) => m?.subject).join(" | "));

  // ---- The pages: alerts
  for (const n of ["a", "b"]) cells[n].rpc('{:ok, _} = QPBX.Notify.raise_alert(%{kind: "limit_reached", key: "dp-' + run + '", tenant_id: "' + co[n].id + '", title: "Dp limit in ' + n + '", message: "Lab", data: %{}});' + json("1"));
  await page(boss, "/platform/cells/alerts");
  const list = await rows(boss, "cell-alerts");
  const order = list.map((r) => /Resolved/.test(r[4]) ? 1 : 0);
  check("Alerts: those of both cells and the directory's, the open ones first", ["a", "b"].every((n) => list.some((r) => r[2] === n)) && eq(order, [...order].sort()), list.length + " rows, " + order.filter((x) => !x).length + " open");
  const by = async (q) => { await page(boss, "/platform/cells/alerts?" + q); return rows(boss, "cell-alerts"); };
  const f = { cell: await by("cell=b"), own: await by("cell=-"), state: await by("state=resolved"), category: await by("category=security"), severity: await by("severity=critical") };
  check("its filters", f.cell.length > 0 && f.cell.every((r) => r[2] === "b") && f.own.length > 0 && f.own.every((r) => r[2] === "Directory") && f.state.every((r) => r[4] === "Resolved") && f.category.length > 0 && f.category.every((r) => /blocked|login|updates/i.test(r[0])) && f.severity.every((r) => r[3] === "Critical"), Object.entries(f).map(([k, l]) => k + " " + l.length).join(", "));
  await boss.select("#alert-filter select[name='f[cell]']", "a");
  await sleep(2500);
  check("chosen on the page too", /cell=a/.test(boss.url()) && (await rows(boss, "cell-alerts")).every((r) => r[2] === "a"), boss.url());
  await page(rob, "/reseller/cells/alerts");
  const his = await rows(rob, "cell-alerts");
  check("the reseller sees its own companies' alerts of both cells only", eq(his.map((r) => r[1]).sort(), ["dp-al-a-" + run, "dp-al-b-" + run]), JSON.stringify(his));
  const rtab = await beside(rob);
  await page(rtab, "/reseller/cells/alerts?cell=b");
  await press(rtab, "#cell-alerts [data-to]");
  await intoCell(rtab);
  check("his row opens that alert in its cell", rtab.url().startsWith(b.url + "/reseller/alerts/") && /Dp limit in b/.test(await text(rtab, "#alert")), rtab.url());
  await shotAll(boss, "alerts", "/platform/cells/alerts");
  await shotAll(rob, "reseller-alerts", "/reseller/cells/alerts");

  // ---- The pages: audit, back to its beginning
  const all = async (p, path, table) => {
    const seen = [], times = [];
    await page(p, path);
    for (let n = 1; n < 80; n++) {
      for (;;) {
        seen.push(...(await rows(p, table)));
        const next = await p.$("#" + table + "-pages button[aria-label='Next page']:not([disabled])");
        if (!next) break;
        await next.click();
        await sleep(250);
      }
      const older = await p.$eval("#older", (e) => e.getAttribute("href")).catch(() => null);
      times.push(n);
      if (!older) break;
      await page(p, older);
    }
    return { seen, pages: times.length };
  };
  const held = (s) => s.rpc("import Ecto.Query\n" + json("QPBX.Repo.aggregate(QPBX.Core.AuditLog, :count)"));
  const before = servers.map(held);
  const log = await all(boss, "/platform/cells/audit", "cell-audit");
  const after = servers.map(held);
  const cellAt = log.seen[0]?.findIndex((c) => ["a", "b", "Directory"].includes(c));
  const count = ["Directory", "a", "b"].map((n) => log.seen.filter((r) => r[cellAt] === n).length);
  check("the audit log paged back to its beginning has every entry of the three servers once", count.every((n, i) => n >= before[i] && n <= after[i]), count + " of " + before + " to " + after + ", " + log.pages + " pages");
  const time = (r) => { const m = r[0].match(/(\d+):(\d+):(\d+)/); return m && +m[1] * 3600 + +m[2] * 60 + +m[3]; };
  const times = log.seen.map(time);
  const up = times.filter((t, i) => i && t > times[i - 1]).length;
  check("newest first throughout", times.every(Number.isInteger) && up <= 5, up + " times later than the row before (midnights)");
  await page(boss, "/platform/cells/audit?cell=b");
  const onlyB = await rows(boss, "cell-audit");
  await page(boss, "/platform/cells/audit?tenant=" + co.a.id);
  const onlyCo = await rows(boss, "cell-audit");
  check("by cell and by organization", onlyB.length > 0 && onlyB.every((r) => r[cellAt] === "b") && onlyCo.length > 0 && onlyCo.every((r) => r.join().includes("dp-al-a-" + run) && r[cellAt] === "a"), onlyB.length + ", " + onlyCo.length);
  const audit = await beside(boss);
  await page(audit, "/platform/cells/audit?cell=b");
  await press(audit, "#cell-audit [data-to]");
  await intoCell(audit);
  check("a row opens the audit log of its cell", audit.url() === b.url + "/platform/audit", audit.url());
  const rlog = await all(rob, "/reseller/cells/audit", "cell-audit");
  check("the reseller's has its own and its companies' entries of both cells and the directory, and no other company's", rlog.seen.length > 3 && ["a", "b", "Directory"].every((n) => rlog.seen.some((r) => r.includes(n))) && !/up-|old-/.test(JSON.stringify(rlog.seen)), rlog.seen.length + " rows");
  await shotAll(boss, "audit", "/platform/cells/audit");
  await shotAll(rob, "reseller-audit", "/reseller/cells/audit");
  check("no CSP violations", csp.length === 0, csp.slice(0, 2).join(" | "));
} finally {
  clearInterval(keep);
  for (const s of [a, b]) s.ssh("sudo rm -f /var/tmp/dp-fill /var/tmp/dp-fill2; sudo systemctl start freeswitch nginx qpbx");
  dir.ssh("sudo systemctl start qpbx nginx");
  for (const s of servers) await until(() => running(s), 60);
  for (const [s, [host, port, from]] of had) settings(s, "%{smtp_host: " + JSON.stringify(host).replace("null", "nil") + ", smtp_port: " + (port ?? "nil") + ", mail_from: " + JSON.stringify(from).replace("null", "nil") + "}");
  limits("%{directory_silent_minutes: 10}");
  for (const s of sinks) s.kill();
  for (const s of servers) s.ssh("pkill -f 'qpbx-smtp-sink.py [2]526' || true; rm -f /tmp/qpbx-smtp-sink.py");
  await browser.close();
}
process.exit(done(shots));

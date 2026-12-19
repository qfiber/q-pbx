// #89 lab check: the welcome page in Chrome on a server whose welcome is not finished (a fresh
// install, or a template clone repaired with a new bundle).
//   node lab/done-when/welcome.mjs <vm-ip> <backup-ip> <domain>
// A new platform admin is sent to the terms, cannot pass without ticking them, then goes through
// region, emergency calls (recording off), email (a test email caught on the backup VM), backups (SFTP to the backup VM: refused
// until the server's key shown on the page is authorized there, then the first backups run),
// updates and security, and finishes: the dashboard opens. Screenshots of each step into
// ~/.local/share/qpbx-lab/work/welcome; no CSP violations. Leaves backups on and the key
// authorized (a throwaway server).
// QPBX_WELCOME_BACKUP=s3: backups to the lab's S3 store instead (lab/tools/s3-store.sh, its
// settings in s3.env): refused while the folder holds another installation's backups, then the
// folder is emptied and the first backups land in the bucket.
import { execFileSync, spawn } from "node:child_process";
import { mkdirSync, readFileSync } from "node:fs";
import puppeteer from "puppeteer-core";
import { lab, reporter, setUpAccount, shot, sleep, sshArgs, sshTo } from "./lib.mjs";

const [vm = "192.168.10.240", backup = "192.168.10.85", domain = "tpl.lab.test"] = process.argv.slice(2);
const run = Date.now().toString(36);
const ssh = sshTo(vm);
const rx = sshTo(backup);
const { check, done } = reporter();
const out = `${lab}/work/welcome`;
mkdirSync(out, { recursive: true });
const base = `https://portal.${domain}`;
const desktop = { width: 1280, height: 900 };
const viaS3 = process.env.QPBX_WELCOME_BACKUP === "s3";
const s3 = viaS3
  ? Object.fromEntries(readFileSync(`${lab}/s3.env`, "utf8").trim().split("\n").map((l) => l.split(/=(.*)/s).slice(0, 2)))
  : {};
const s3curl = (query, method = "GET") =>
  execFileSync("curl", ["-s", "-X", method, "--cacert", `${lab}/lab-ca/ca.pem`, "--aws-sigv4", `aws:amz:${s3.QPBX_BACKUP_S3_REGION}:s3`,
    "--user", `${s3.QPBX_BACKUP_S3_ACCESS_KEY}:${s3.QPBX_BACKUP_S3_SECRET_KEY}`, `https://${s3.QPBX_BACKUP_S3_ENDPOINT}/${s3.QPBX_BACKUP_S3_BUCKET}${query}`]).toString();
const s3keys = (prefix) => [...s3curl(`?list-type=2&max-keys=1000&prefix=${encodeURIComponent(prefix)}`).matchAll(/<Key>([^<]*)<\/Key>/g)].map((m) => m[1]);
const s3empty = (prefix) => {
  for (let keys = s3keys(prefix); keys.length; keys = s3keys(prefix)) keys.forEach((k) => s3curl(`/${k.split("/").map(encodeURIComponent).join("/")}`, "DELETE"));
};

execFileSync("ssh", [...sshArgs, `debian@${backup}`, "cat > /tmp/qpbx-smtp-sink.py"], { input: readFileSync(new URL("../tools/smtp_sink.py", import.meta.url)) });
try { rx("pkill -f qpbx-smtp-sink.py"); } catch { /* none running */ }
const sink = spawn("ssh", [...sshArgs, `debian@${backup}`, "rm -rf /tmp/welcome-mail; exec python3 -u /tmp/qpbx-smtp-sink.py 2525 /tmp/welcome-mail"]);
const link = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.create_platform_admin("wel-${run}@${domain}", "Lab")'`).trim().split("\n").pop();

const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});
const csp = [];

const step = async (page, name) => {
  await page.goto(`${base}/platform/welcome?step=${name}`, { waitUntil: "networkidle0" });
  await page.waitForSelector("[data-phx-main].phx-connected");
  await shot(page, `${out}/${name}.png`, desktop, "light", true);
};
const text = (page, sel) => page.$eval(sel, (e) => e.innerText.trim()).catch(() => null);
const waitFor = async (page, sel, ms) => page.waitForSelector(sel, { timeout: ms }).then(() => true, () => false);

try {
  const page = await setUpAccount(browser, link, base, `wel-password-${run}`);
  page.on("console", (m) => /Content.Security.Policy/i.test(m.text()) && csp.push(m.text()));

  await page.goto(`${base}/platform`, { waitUntil: "networkidle0" });
  check("a new platform admin is sent to the terms", page.url().startsWith(`${base}/platform/welcome`) && (await page.$("#terms-form")) !== null, page.url());
  await page.waitForSelector("[data-phx-main].phx-connected");
  await shot(page, `${out}/terms.png`, desktop, "light", true);

  await page.goto(`${base}/platform/welcome?step=backups`, { waitUntil: "networkidle0" });
  check("another step shows the terms until they are accepted", (await page.$("#terms-form")) !== null && (await page.$("#backup-form")) === null);

  await page.waitForSelector("[data-phx-main].phx-connected");
  await page.click("#accept-terms");
  await sleep(800);
  check("accepting without the tick is refused", page.url().includes("/welcome") && (await page.$("#terms-form")) !== null);
  await page.click('#terms-form input[name="agree"]');
  await page.click("#accept-terms");
  await page.waitForFunction(() => location.search === "?step=region", { timeout: 10000 }).catch(() => null);
  check("ticked, the terms lead to the region step", page.url().endsWith("step=region"), page.url());

  await step(page, "region");
  check("region: the number format and the defaults", (await page.$("#rule-form")) !== null);

  await step(page, "email");
  await page.$eval('#test-email-form input[name="test[to]"]', (e, v) => { e.value = v; }, `wel-${run}@example.test`);
  await page.click("#send-test-email");
  const sent = await waitFor(page, "#test-email-ok, #test-email-error", 30000);
  await sleep(1500);
  const mail = rx("cat /tmp/welcome-mail/*.eml 2>/dev/null | head -c 4000 || true");
  check("email: the test email reaches the mail server", sent && (await page.$("#test-email-ok")) !== null && mail.includes(`wel-${run}@example.test`), await text(page, "#test-email-error"));
  await shot(page, `${out}/email.png`, desktop, "light", true);

  await step(page, "emergency");
  const recording = '#recording-form input[type="checkbox"]';
  const off = (await page.$(recording)) && !(await page.$eval(recording, (e) => e.checked));
  check("emergency calls: not recorded at first, the warning shown", off && (await text(page, "#recording-warning"))?.includes("law"));

  await step(page, "backups");
  check("backups: the form, a password and the tick", (await page.$("#backup-form")) !== null && (await text(page, "#backup-password"))?.length >= 30);
  if (viaS3) {
    const [host, port] = s3.QPBX_BACKUP_S3_ENDPOINT.split(":");
    await page.select('#backup-form select[name="backup[type]"]', "s3");
    const fill = (name, v) => page.$eval(`#backup-form [name="backup[${name}]"]`, (e, v) => { e.value = v; e.dispatchEvent(new Event("input", { bubbles: true })); }, v);
    for (const [k, v] of [["s3_endpoint", host], ["s3_port", port], ["s3_bucket", s3.QPBX_BACKUP_S3_BUCKET], ["s3_region", s3.QPBX_BACKUP_S3_REGION],
      ["s3_access_key", s3.QPBX_BACKUP_S3_ACCESS_KEY], ["s3_secret_key", s3.QPBX_BACKUP_S3_SECRET_KEY], ["s3_ca_pem", readFileSync(`${lab}/lab-ca/ca.pem`, "utf8")]]) await fill(k, v);
    await page.select('#backup-form select[name="backup[s3_uri_style]"]', "path");
    await sleep(500);
    check("backups: no tick, no button", await page.$eval("#backup-form button", (b) => b.disabled));
    await page.click('#backup-form input[name="backup[stored]"][type=checkbox]');
    await sleep(500);
    await shot(page, `${out}/backups-s3-form.png`, desktop, "light", true);
    const used = s3keys(`${domain}/`).length > 0;
    if (used) {
      await page.click("#backup-form button");
      const refused = await waitFor(page, "#backups-failed", 240000);
      check("backups: refused while the folder holds another installation's backups, and says so", refused && (await text(page, "#backups-failed")).includes("already holds backups"), await text(page, "#backups-failed"));
      await shot(page, `${out}/backups-s3-refused.png`, desktop, "light", true);
      s3empty(`${domain}/`);
      if (!(await page.$eval('#backup-form input[name="backup[stored]"][type=checkbox]', (e) => e.checked))) {
        await page.click('#backup-form input[name="backup[stored]"][type=checkbox]');
        await sleep(500);
      }
    }
  } else {
    await page.select('#backup-form select[name="backup[type]"]', "sftp");
    await page.waitForSelector("#backup-ssh-key");
    const key = await text(page, "#backup-ssh-key");
    check("backups: SFTP shows the server's SSH key", /^ssh-ed25519 \S+ qpbx-backup@/.test(key ?? ""), key);
    await page.$eval('#backup-form input[name="backup[sftp_host]"]', (e, v) => { e.value = v; e.dispatchEvent(new Event("input", { bubbles: true })); }, backup);
    await sleep(500);
    check("backups: no tick, no button", await page.$eval("#backup-form button[type=submit], #backup-form button", (b) => b.disabled));
    await page.click('#backup-form input[name="backup[stored]"][type=checkbox]');
    await sleep(500);
    await shot(page, `${out}/backups-form.png`, desktop, "light", true);
    await shot(page, `${out}/backups-phone.png`, { width: 390, height: 844 }, "dark", true);
    await page.click("#backup-form button");
    const refused = await waitFor(page, "#backups-failed", 60000);
    check("backups: refused while the key is not authorized, and says what to do", refused && (await text(page, "#backups-failed")).includes("authorized keys"), await text(page, "#backups-failed"));
    await shot(page, `${out}/backups-refused.png`, desktop, "light", true);

    rx(`echo '${key}' | sudo tee -a /etc/ssh/qpbx-backup.authorized_keys >/dev/null`);
    if (!(await page.$eval('#backup-form input[name="backup[stored]"][type=checkbox]', (e) => e.checked))) {
      await page.click('#backup-form input[name="backup[stored]"][type=checkbox]');
      await sleep(500);
    }
  }
  const password = await text(page, "#backup-password");
  await page.click("#backup-form button");
  check("backups: applying shows while the server works", await waitFor(page, "#backups-applying", 15000));
  const on = await waitFor(page, "#backups-on", 240000);
  check("backups: on, without reloading, once the first backups ran", on, await text(page, "#backup-setup"));
  await shot(page, `${out}/backups-on.png`, desktop, "light", true);
  const status = ssh("sudo cat /var/lib/qpbx/backup-status/db.json /var/lib/qpbx/backup-status/files.json");
  check("backups: the first database and files backups succeeded", (status.match(/"ok": true/g) ?? []).length === 2, status);
  check("backups: the password kept is the one shown", ssh("sudo cat /etc/qpbx-backup/restic-password").trim() === password);
  if (viaS3) {
    const sets = s3keys(`${domain}/pgbackrest/backup/qpbx/`).filter((k) => k.endsWith("/backup.manifest"));
    const snaps = s3keys(`${domain}/restic/snapshots/`);
    check("backups: the database and files backups are in the bucket", sets.length > 0 && snaps.length > 0, `${sets.length} database, ${snaps.length} files`);
  }

  await step(page, "updates");
  await step(page, "security");
  check("security: links to admins and the firewall", (await page.$("#welcome-admins")) !== null && (await page.$("#welcome-firewall")) !== null);
  await page.click("#welcome-finish");
  await page.waitForFunction(() => location.pathname === "/platform", { timeout: 10000 }).catch(() => null);
  check("finish opens the dashboard", page.url() === `${base}/platform`, page.url());
  await page.goto(`${base}/platform`, { waitUntil: "networkidle0" });
  check("the dashboard no longer sends to the welcome page", page.url() === `${base}/platform`, page.url());
  check("no CSP violations", csp.length === 0, csp);
} finally {
  await browser.close();
  sink.kill();
  try { rx("pkill -f qpbx-smtp-sink.py"); } catch { /* gone */ }
}
done();

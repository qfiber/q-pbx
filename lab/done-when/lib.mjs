// Helpers shared by the lab Done-when scripts.
import { execFileSync, spawn } from "node:child_process";
import { createHmac } from "node:crypto";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { createInterface } from "node:readline";

export const lab = `${homedir()}/.local/share/qpbx-lab`;
export const sshArgs = ["-o", "IdentitiesOnly=yes", "-i", `${lab}/id_ed25519`, "-o", `UserKnownHostsFile=${lab}/known_hosts`];

export const sshTo = (vm) => (cmd) => execFileSync("ssh", [...sshArgs, `debian@${vm}`, cmd], { encoding: "utf8" });

// The lab SIP agent (lab/tools/sipua_daemon.py) on the server: `send(cmd)` resolves to its reply;
// `kill()` stops it. One command at a time per agent; start two for calls that wait on each other.
export function sipuaOn(vm) {
  execFileSync("ssh", [...sshArgs, `debian@${vm}`, "cat > /tmp/qpbx-sipua.py"], { input: readFileSync(new URL("../tools/sipua_daemon.py", import.meta.url)) });
  const ua = spawn("ssh", [...sshArgs, `debian@${vm}`, "python3 -u /tmp/qpbx-sipua.py"]);
  const replies = [];
  createInterface({ input: ua.stdout }).on("line", (l) => replies.push(JSON.parse(l)));
  let queue = Promise.resolve();
  const send = (cmd) =>
    (queue = queue.then(async () => {
      const n = replies.length;
      ua.stdin.write(JSON.stringify(cmd) + "\n");
      while (replies.length === n) await sleep(50);
      return replies[n];
    }));
  return { send, kill: () => ua.kill() };
}

// TOTP (RFC 6238, SHA-1, 30 s, 6 digits) from a base32 secret.
export function totp(secret32, t = Date.now()) {
  const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
  let bits = "";
  for (const c of secret32.replace(/=+$/, "")) bits += alphabet.indexOf(c).toString(2).padStart(5, "0");
  const key = Buffer.from(bits.match(/.{8}/g).map((b) => parseInt(b, 2)));
  const counter = Buffer.alloc(8);
  counter.writeBigUInt64BE(BigInt(Math.floor(t / 30000)));
  const h = createHmac("sha1", key).update(counter).digest();
  const o = h[h.length - 1] & 0xf;
  return ((h.readUInt32BE(o) & 0x7fffffff) % 1_000_000).toString().padStart(6, "0");
}

// Each code is accepted once; wait for a fresh 30 s window before the next one.
export const nextWindow = () => new Promise((r) => setTimeout(r, 30000 - (Date.now() % 30000) + 1000));
export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

export async function submit(page, form) {
  await Promise.all([page.waitForNavigation({ waitUntil: "networkidle0", timeout: 60000 }).catch(() => {}), page.click(`${form} button[type=submit], ${form} button`)]);
}

// After 2FA setup the recovery codes are shown once: confirm they are saved and go on.
// The recovery codes shown once, saved; returns them (for a check that needs a current code).
export async function savedRecoveryCodes(page) {
  if (!(await page.$("#recovery-form"))) return [];
  const codes = await page.$$eval("li", (lis) =>
    lis.map((li) => li.textContent.trim()).filter((t) => /^[a-z2-9]{5}-[a-z2-9]{5}$/.test(t)));
  await page.click('#recovery-form input[name="recovery[saved]"]');
  await submit(page, "#recovery-form");
  return codes;
}

export async function fill(page, values) {
  for (const [name, value] of Object.entries(values)) {
    const el = await page.$(`[name="${name}"]`);
    const tag = await el.evaluate((e) => e.tagName);
    if (tag === "SELECT") await page.select(`[name="${name}"]`, value);
    else { await el.click({ clickCount: 3 }); await el.type(value); }
  }
}

export function reporter() {
  const results = [];
  const check = (name, ok, detail = "") => {
    results.push({ name, ok, detail });
    console.log(`${ok ? "PASS" : "FAIL"}  ${name}${detail ? "  (" + detail + ")" : ""}`);
  };
  const done = (shots) => {
    const failed = results.filter((r) => !r.ok).length;
    console.log(`\n${results.length - failed} passed, ${failed} failed.${shots ? " Screenshots: " + shots : ""}`);
    return failed ? 1 : 0;
  };
  return { check, done };
}

// Removes the platform admins a check created (their emails start with `prefix`), so lab runs do
// not pile up admins that every platform alert then goes to.
export function dropPlatformAdmins(ssh, prefix) {
  const code = `for a <- QPBX.Repo.all(QPBX.Core.PlatformAdmin), String.starts_with?(a.email, "${prefix}"), do: QPBX.Repo.delete!(a)`;
  ssh(`sudo /usr/local/sbin/qpbx rpc '${code}'`);
}

// Elixir `code` in the running app over `ssh` (a `sshTo(vm)`); the value it prints after `JSON`.
export const rpcVia = (ssh) => (code) =>
  JSON.parse(ssh(`sudo /usr/local/sbin/qpbx rpc '${code.replace(/'/g, "'\\''")}'`).match(/JSON(.*)$/m)[1]);

// A screenshot in `theme` at `viewport`; full page when asked, except right-to-left pages
// (headless Chrome shifts those): the window only.
export async function shot(page, path, viewport, theme, full) {
  await page.setViewport(viewport);
  await page.evaluate((t) => document.documentElement.setAttribute("data-theme", t), theme);
  await sleep(300);
  const rtl = await page.evaluate(() => document.documentElement.dir === "rtl");
  await page.screenshot({ path, fullPage: full && !rtl });
}

// A new account's setup link opened in its own browser context: password, two-factor set up,
// recovery codes saved. The signed-in page, with its `totpSecret`.
export async function setUpAccount(browser, link, base, password) {
  const page = await (await browser.createBrowserContext()).newPage();
  await page.goto(link.replace(/^https?:\/\/[^/]+/, base), { waitUntil: "networkidle0" });
  await fill(page, { "account[password]": password, "account[password_confirmation]": password });
  await submit(page, "#setup-form");
  const secret = await page.$eval("#totp-secret", (e) => e.textContent.trim());
  await fill(page, { "totp[code]": totp(secret) });
  await submit(page, "#totp-setup-form");
  await savedRecoveryCodes(page);
  page.totpSecret = secret;
  return page;
}

// An own domain's certificate on a lab server: issued by the timer's job where the server has it
// (per_host or wildcard mode with a test ACME server, lab/acme/pebble.sh), else a self-signed one
// put in its place. `issue` answers whether it was the job; `served(port)` whether it is the one
// served for the name; `drop` once the domain is taken off.
export function ownDomain(ssh, vm, own) {
  const dir = `/etc/qpbx/tls/tenants/${own}`;
  const acme = ssh("systemctl cat qpbx-acme-tenants.service >/dev/null 2>&1 && echo yes || true").trim() === "yes";
  const job = "sudo systemctl start qpbx-acme-tenants.service";
  return {
    issue() {
      ssh(acme
        ? `echo "${vm} ${own}" | sudo tee -a /etc/hosts >/dev/null; ${job}`
        : `sudo mkdir -p ${dir} && sudo openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 -subj "/CN=${own}" -addext "subjectAltName=DNS:${own}" -keyout ${dir}/privkey.pem -out ${dir}/fullchain.pem 2>/dev/null; sudo chown -R qpbx-acme:qpbx-tls ${dir}; sudo chmod 2750 ${dir}; sudo /usr/local/sbin/qpbx-tls-reload`);
      return acme;
    },
    served: (port) =>
      ssh(`openssl s_client -connect ${vm}:${port} -servername ${own} </dev/null 2>/dev/null | openssl x509 -noout -ext subjectAltName 2>/dev/null || true`).includes(own),
    drop: () => ssh(`${acme ? job : `sudo rm -rf ${dir}; sudo /usr/local/sbin/qpbx-tls-reload`}; sudo sed -i "/ ${own}$/d" /etc/hosts`),
  };
}

// R-6 lab check: a company's own domain. Set on its page in Chrome; its certificate (`ownDomain` in
// lib.mjs) served by nginx and Kamailio; the portal signed in to there, links to it, and a phone
// registered there calling and watching one on the default domain; the domain taken off again.
// The throwaway company is removed after.
// usage: node lab/done-when/domains.mjs <vm-ip>   (screenshots into <lab>/work/domains)
import { mkdirSync } from "node:fs";
import puppeteer from "puppeteer-core";
import { fill, lab, ownDomain, reporter, rpcVia, setUpAccount, shot, sipuaOn, sleep, sshTo } from "./lib.mjs";

const vm = process.argv[2];
const base = "https://portal.pbx.lab.test";
const run = Date.now().toString(36);
const own = `pbx-${run}.dental.example`;
const shots = `${lab}/work/domains`;
mkdirSync(shots, { recursive: true });
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);
const cleanup = `for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "dom-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})`;

const S = rpc(`${cleanup}
alias QPBX.Core
a = {:system, "lab"}
{:ok, t} = Core.create_tenant(%{name: "Dental", slug: "dom-${run}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}, a)
[u, u2] = for n <- 1..2 do
  {:ok, u} = Core.create_user(t, %{email: "dom-#{n}-${run}@x.test", name: "Dana"}, "tenant_admin", a)
  u
end
s = Core.scope_for(u)
pw = for n <- ~w(101 102), into: %{} do
  {:ok, e} = Core.create_extension(s, %{number: n, name: "E" <> n}, a)
  {:ok, _, pw} = Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, a)
  {n, pw}
end
IO.puts("JSON" <> Jason.encode!(%{id: t.id, domain: t.sip_domain, email: u.email, email2: u2.email, pw: pw}))`);
const link = (email) => ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${email}")'`).trim().split("\n").pop();
const cert = ownDomain(ssh, vm, own);

const { check, done } = reporter();
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.pbx.lab.test ${vm}, MAP *.dental.example ${vm}`, "--ignore-certificate-errors"],
});
const caller = sipuaOn(vm);
const callee = sipuaOn(vm);
const csp = [];
const text = (page) => page.$eval("main", (e) => e.textContent.replace(/\s+/g, " ").trim());
const setDomain = async (page, value) => {
  await page.goto(`${base}/app/domain`, { waitUntil: "networkidle0" });
  await page.$eval("[name='domain[custom_domain]']", (e) => (e.value = ""));
  if (value) await fill(page, { "domain[custom_domain]": value });
  await page.click("#domain-form button:not([type=button])");
  await sleep(1500);
};

try {
  const page = await setUpAccount(browser, link(S.email), base, "dom-password-" + run);
  await setDomain(page, "x.pbx.lab.test");
  check("a name under the platform's domain is refused", /platform's own domain/.test(await text(page)));
  await setDomain(page, own);
  check("the own domain saved, with its CNAME", (await text(page)).includes(`CNAME record for ${own} pointing to ${S.domain}`));
  await shot(page, `${shots}/domain.png`, { width: 1280, height: 800 }, "light");

  const issued = cert.issue();
  await sleep(4000);
  check(`its certificate (${issued ? "issued by the timer's job" : "self-signed"}) served by nginx and Kamailio`, cert.served(443) && cert.served(5061));

  const url = link(S.email2);
  check("a setup link goes to the own domain", url.startsWith(`https://${own}/setup/`), url.replace(/setup.*/, ""));
  const there = await setUpAccount(browser, url, `https://${own}`, "dom-password-" + run);
  there.on("console", (m) => /Content Security Policy|Refused to/.test(m.text()) && csp.push(m.text()));
  await there.goto(`https://${own}/app/account`, { waitUntil: "networkidle0" });
  check("the portal works there, its live page connected, no passkey offered", (await there.$(".phx-connected")) !== null && !(await there.$("#add-passkey-button")), there.url());
  await shot(there, `${shots}/there.png`, { width: 1280, height: 800 }, "light");
  const status = async (path) => (await there.goto(`https://${own}${path}`)).status();
  check("no platform or reseller sign-in there", (await status("/platform/login")) === 404 && (await status("/reseller/login")) === 404);

  await callee.send({ cmd: "phone", name: "p102", ip: "127.0.0.72", user: "102-desk", domain: S.domain, password: S.pw["102"] });
  await caller.send({ cmd: "phone", name: "p101", ip: "127.0.0.71", user: "101-desk", domain: own, password: S.pw["101"] });
  await sleep(1500);
  const online = rpc(`IO.puts("JSON" <> Jason.encode!(for {u, d} <- QPBX.Edge.registered_devices(), d in ["${S.domain}", "${own}"], do: u <> "@" <> d))`);
  check("a phone on the own domain is registered under the default", online.sort().join() === `101-desk@${S.domain},102-desk@${S.domain}`, online.join(" "));

  const sub = await caller.send({ cmd: "subscribe", from: "p101", target: "102", event: "dialog" });
  await caller.send({ cmd: "notifies", name: "p101" });
  const out = await caller.send({ cmd: "call", from: "p101", to: "102", hold: true, wait: 15 });
  await sleep(1500);
  const lamp = (await caller.send({ cmd: "notifies", name: "p101" })).notifies;
  check("it calls a phone on the default domain", out.status === "200", out.status);
  check("and sees its lamp", String(sub.status).startsWith("2") && /confirmed/.test(JSON.stringify(lamp)), `${sub.status} ${JSON.stringify(lamp).slice(0, 160)}`);
  await caller.send({ cmd: "bye", dialog: out.dialog });
  const back = await callee.send({ cmd: "call", from: "p102", to: "101", wait: 15 });
  check("and is called from there", back.status === "200", back.status);

  await setDomain(page, "");
  await sleep(6000);
  cert.drop();
  await sleep(4000);
  check("taken off: its certificate is gone", !cert.served(443));
  const refused = await caller.send({ cmd: "register", name: "p101" });
  check("and a phone may no longer register there", String(refused.status) === "403", JSON.stringify(refused));
  check("no CSP violations", csp.length === 0, csp.slice(0, 2).join(" | "));
} finally {
  caller.kill();
  callee.kill();
  await browser.close();
  rpc(`${cleanup}\nIO.puts("JSON1")`);
  cert.drop();
}
process.exit(done(shots));

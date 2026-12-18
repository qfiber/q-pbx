// #30 lab check: a real call on the dashboard (/app) and the call history (/app/calls), both
// open in Chrome and never reloaded: ringing, then answered with its talk time counting, then
// its record once it ends. Two SIP agents on the server: 101 calls 102, which rings until told
// to answer. The throwaway tenant is removed after.
// usage: node lab/done-when/live-calls.mjs <vm-ip>
import puppeteer from "puppeteer-core";
import { reporter, rpcVia, setUpAccount, sipuaOn, sleep, sshTo } from "./lib.mjs";

const vm = process.argv[2];
const domain = "pbx.lab.test";
const base = `https://portal.${domain}`;
const run = Date.now().toString(36);
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);
const cleanup = `for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "lc-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})`;

const S = rpc(`${cleanup}
alias QPBX.Core
a = {:system, "lab"}
{:ok, t} = Core.create_tenant(%{name: "Live calls", slug: "lc-${run}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}, a)
{:ok, _} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}, {:system, "lab"})
{:ok, u} = Core.create_user(t, %{email: "lc-${run}@x.test", name: "Dana"}, "tenant_admin", a)
s = Core.scope_for(u)
pw = for n <- ~w(101 102), into: %{} do
  {:ok, e} = Core.create_extension(s, %{number: n, name: "E" <> n}, a)
  {:ok, _, pw} = Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, a)
  {n, pw}
end
IO.puts("JSON" <> Jason.encode!(%{email: u.email, domain: t.sip_domain, pw: pw}))`);
const link = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${S.email}")'`).trim().split("\n").pop();

const { check, done } = reporter();
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});
const caller = sipuaOn(vm);
const callee = sipuaOn(vm);

// The text of the page's first live row (id live-<call id>), polled until `ok` or `seconds` pass.
const liveRow = async (page, ok, seconds = 10) => {
  for (let i = 0; i < seconds * 4; i++) {
    const row = await page.$eval("[id^=live-]", (e) => ({ id: e.id, text: e.textContent.replace(/\s+/g, " ").trim() })).catch(() => null);
    if (ok(row)) return row;
    await sleep(250);
  }
  return null;
};

try {
  const home = await setUpAccount(browser, link, base, "lc-password-" + run);
  const calls = await home.browserContext().newPage();
  await home.goto(`${base}/app`, { waitUntil: "networkidle0" });
  await calls.goto(`${base}/app/calls`, { waitUntil: "networkidle0" });
  const loads = { home: 0, calls: 0 };
  home.on("load", () => loads.home++);
  calls.on("load", () => loads.calls++);

  await callee.send({ cmd: "phone", name: "p102", ip: "127.0.0.71", user: "102-desk", domain: S.domain, password: S.pw["102"], mode: "ring" });
  await caller.send({ cmd: "phone", name: "p101", ip: "127.0.0.70", user: "101-desk", domain: S.domain, password: S.pw["101"] });
  await sleep(2000);
  const answered = caller.send({ cmd: "call", from: "p101", to: "102", hold: true, wait: 30 });

  for (const [name, page] of [["dashboard", home], ["call history", calls]]) {
    const row = await liveRow(page, (r) => r && /Ringing/.test(r.text));
    check(`${name}: the call shows as ringing`, row !== null, row?.text);
  }

  await callee.send({ cmd: "answer", name: "p102" });
  const call = await answered;
  check("102 answers", call.status === "200", call.status);
  for (const [name, page] of [["dashboard", home], ["call history", calls]]) {
    const first = await liveRow(page, (r) => r && /Call in progress/.test(r.text));
    await sleep(2500);
    const later = await liveRow(page, (r) => r && /Call in progress/.test(r.text));
    const time = (r) => r?.text.match(/(\d+):(\d\d)$/)?.slice(1).reduce((m, s) => m * 60 + +s);
    check(`${name}: in progress, its talk time counting`, first && later && time(later) > time(first), `${first?.text} / ${later?.text}`);
  }

  await caller.send({ cmd: "bye", dialog: call.dialog });
  for (const [name, page, records] of [["dashboard", home, "#recent-calls"], ["call history", calls, "#calls"]]) {
    let gone = false;
    for (let i = 0; i < 140 && !gone; i++) gone = !(await page.$("[id^=live-]")) || (await sleep(250));
    const record = await page.$eval(records, (e) => e.textContent.replace(/\s+/g, " ")).catch(() => "");
    check(`${name}: the live row gives way to the call's record`, gone && /101 → 102/.test(record), record.slice(0, 120));
  }
  check("neither page was reloaded", loads.home === 0 && loads.calls === 0, JSON.stringify(loads));
} finally {
  caller.kill();
  callee.kill();
  await browser.close();
  rpc(`${cleanup}\nIO.puts("JSON1")`);
}
process.exit(done());

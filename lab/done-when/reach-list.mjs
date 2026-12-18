// #45 lab check: a company's Reach calls in the portal, in Chrome and never reloaded, with real
// calls. One asked for through the API appears on the page, rings, is answered, a key is pressed
// and its result shows, then its details lead to the call record; a busy number is tried again; a
// waiting call is cancelled; a test call from the page rings an extension, whatever the calling
// hours. The person called is a test carrier on the server. The throwaway company is removed after.
// usage: node lab/done-when/reach-list.mjs <vm-ip>
import puppeteer from "puppeteer-core";
import { fill, lab, reporter, rpcVia, setUpAccount, shot, sipuaOn, sleep, sshTo } from "./lib.mjs";
import { mkdirSync } from "node:fs";

const vm = process.argv[2];
const domain = "pbx.lab.test";
const base = `https://portal.${domain}`;
const run = Date.now().toString(36);
const slug = `rl-${run}`;
const did = "+9723996" + run.replace(/\D/g, "").padEnd(4, "7").slice(0, 4);
const out = `${lab}/work/reach`;
mkdirSync(out, { recursive: true });
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);
const cleanup = `import Ecto.Query
alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for t <- Core.list_tenants(), String.starts_with?(t.slug, "rl-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "rl-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
QPBX.Repo.delete_all(from x in "plans", where: like(x.name, "rl-%"))
`;

const S = rpc(`${cleanup}
{:ok, plan} = Core.create_plan(%{name: "${slug}", features: %{"reach" => true}}, a)
{:ok, t} = Core.create_tenant(%{name: "Reach list", slug: "${slug}", timezone: "Etc/UTC", locale: "en", plan_id: plan.id}, a)
{:ok, _} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}, {:system, "lab"})
{:ok, u} = Core.create_user(t, %{email: "${slug}@x.test", name: "Dana"}, "tenant_admin", a)
s = Core.scope_for(u)
{:ok, e} = Core.create_extension(s, %{number: "101", name: "Desk"}, a)
{:ok, _, pw} = Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, a)
{:ok, ivr} = Core.create_ivr(s, %{name: "Orders", timeout_seconds: 10, options: [%{key: "1", type: "extension", id: e.id}]}, a)
{:ok, _} = QPBX.Reach.put_settings(s, %{rules: [], retries: 1, retry_minutes: 1}, a)
{:ok, trunk} = Core.create_trunk(p, %{name: "${slug}", auth_mode: "ip", addresses: [%{host: "127.0.0.37", port: 5097}]}, a)
{:ok, _} = Core.create_did(p, %{number: "${did}", trunk_id: trunk.id, tenant_id: t.id}, a)
{:ok, _} = Core.create_route(s, %{name: "out", prefixes: [], destination_class: "local", trunk_ids: [trunk.id]}, a)
{:ok, _, key} = Core.create_api_key(s, %{name: "reach", scopes: ["read", "write", "calls"]}, a)
IO.puts("JSON" <> Jason.encode!(%{email: u.email, domain: t.sip_domain, pw: pw, ivr: ivr.id, key: key}))`);
const link = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${S.email}")'`).trim().split("\n").pop();

const { check, done } = reporter();
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});
const ua = sipuaOn(vm);

// The API from the server itself, through nginx.
const api = (method, path, body) =>
  JSON.parse(
    ssh(
      `curl -sk --resolve portal.${domain}:443:127.0.0.1 -X ${method} -H 'authorization: Bearer ${S.key}' ` +
        `-H 'content-type: application/json' ${body ? `-d '${JSON.stringify(body)}'` : ""} '${base}${path}'`,
    ),
  );
const ask = (number, external_id) => api("POST", "/v1/reach/calls", { number, ivr_id: S.ivr, external_id }).data;
const text = (page, sel) => page.$eval(sel, (e) => e.textContent.replace(/\s+/g, " ").trim()).catch(() => null);

// The text of `sel`, polled until it matches or `seconds` pass.
const until = async (page, sel, re, seconds = 10) => {
  let t;
  for (let i = 0; i < seconds * 4; i++) {
    t = await text(page, sel);
    if (t && re.test(t)) return t;
    await sleep(250);
  }
  return null;
};

try {
  await ua.send({ cmd: "carrier", name: "c", ip: "127.0.0.37", port: 5097, mode: "ring" });
  const page = await setUpAccount(browser, link, base, `${slug}-password`);
  const errors = [];
  page.on("console", (m) => /Content Security|error/i.test(m.text()) && errors.push(m.text()));
  await page.goto(`${base}/app/reach`, { waitUntil: "networkidle0" });
  let loads = 0;
  page.on("load", () => loads++);

  // 1. Through the API: appears, rings, answered, a key, its result.
  const one = ask("0521234567", "order 1");
  const row = `#reach-${one.id}`;
  check("a call asked for through the API appears", await until(page, row, /\+972521234567.*order 1/), await text(page, row));
  check("it shows as ringing", await until(page, row, /Ringing/), await text(page, row));
  await ua.send({ cmd: "answer", name: "c" });
  check("then as in progress", await until(page, row, /Call in progress/), await text(page, row));
  check("the summary counts it", (await until(page, "#reach-in-progress", /1$/)) !== null, await text(page, "#reach-in-progress"));
  await sleep(2000);
  await ua.send({ cmd: "dtmf", dialog: "c", digits: "5" });
  check("the key pressed shows", await until(page, row, /in progress 5 /), await text(page, row));
  await ua.send({ cmd: "bye", dialog: "c" });
  check("then its result", await until(page, row, /Answered 5 1/), await text(page, row));
  check("none of it needed a reload", loads === 0, `${loads} loads`);

  // 2. Busy, tried again; given up between the two tries.
  await ua.send({ cmd: "mode", name: "c", mode: "busy" });
  const two = ask("0521234568", "order 2");
  const second = `#reach-${two.id}`;
  check("busy: it waits for its next try, with when", await until(page, second, /Waiting From \S+ \S+ — 1 /), await text(page, second));
  page.on("dialog", (d) => d.accept());
  await page.click(`#cancel-${two.id}`);
  check("cancelled from the page", await until(page, second, /Cancelled/), await text(page, second));
  const got = api("GET", `/v1/reach/calls/${two.id}`).data;
  check("the API says so too, with the try and how it ended", got.outcome === "cancelled" && got.tried_outcomes.join() === "busy", JSON.stringify(got));
  await shot(page, `${out}/list.png`, { width: 1280, height: 900 }, "light", true);
  await shot(page, `${out}/list-phone.png`, { width: 390, height: 844 }, "dark", true);
  await page.setViewport({ width: 1280, height: 900 });

  // 3. A test call to an extension while the calling hours are closed.
  api("PATCH", "/v1/reach/settings", { max_wait_hours: 168, rules: [{ days: [((new Date().getUTCDay() + 2) % 7) + 1], from: "09:00", to: "10:00" }] });
  const reg = await ua.send({ cmd: "phone", name: "p101", ip: "127.0.0.70", user: "101-desk", domain: S.domain, password: S.pw, mode: "ring" });
  check("extension 101 registers", reg.status === "200", reg.status);
  await page.click("#test-call");
  await page.waitForSelector("#test-form");
  await fill(page, { "test[number]": "101" });
  await shot(page, `${out}/test.png`, { width: 1280, height: 900 }, "light", false);
  await page.click("#test-form button:not([type=button])");
  const test = "#reach-calls tr[id^=reach-]";
  check("a test call from the page rings 101 now", await until(page, test, /101 Test.*Ringing/), await text(page, test));
  await ua.send({ cmd: "answer", name: "p101" });
  check("101 gets the menu", await until(page, test, /Call in progress/), await text(page, test));
  await sleep(2000);
  await ua.send({ cmd: "bye", dialog: "p101" });
  check("and its result", await until(page, test, /Answered/), await text(page, test));
  const held = ask("0521234569", "order 3");
  check("a real call still waits for the hours", held.status === "waiting" && new Date(held.due_at) - Date.now() > 3600e3, held.due_at);

  // 4. The details, and the call record.
  await page.goto(`${base}/app/reach/calls/${one.id}`, { waitUntil: "networkidle0" });
  const details = [await text(page, "#reach-tries"), await text(page, "#reach-keys")];
  check("the details: the try and the key", /Answered/.test(details[0]) && /Orders 5 Not in the menu/.test(details[1]), JSON.stringify(details));
  await shot(page, `${out}/call.png`, { width: 1280, height: 900 }, "light", true);
  let record = null;
  for (let i = 0; i < 20 && !record; i++) {
    await page.goto(`${base}/app/reach/calls/${one.id}`, { waitUntil: "networkidle0" });
    await page.click("#call-record");
    await sleep(1500);
    const body = await text(page, "main");
    record = new URL(page.url()).pathname.startsWith("/app/calls/") && /521234567/.test(body) ? body : null;
  }
  check("its link opens the call record", record, record?.slice(0, 120));
  const calls = api("GET", "/v1/calls").data.filter((c) => c.destination === "101");
  check("the test call's record is internal", calls.length === 1 && calls[0].direction === "internal", JSON.stringify(calls.map((c) => c.direction)));

  await page.goto(`${base}/locale/ar`);
  await page.goto(`${base}/app/reach`, { waitUntil: "networkidle0" });
  await shot(page, `${out}/list-ar.png`, { width: 1280, height: 900 }, "light", false);
  check("no browser errors", errors.length === 0, errors.join(" | "));
} finally {
  ua.kill();
  await browser.close();
  rpc(`${cleanup}\nIO.puts("JSON1")`);
}
process.exit(done());

// R-2 to R-4 lab check: a reseller in Chrome and on real calls. Its admin makes an organization,
// gives it a number of the pool and opens its portal; a carrier's call to the number rings a
// phone there and shows on the reseller's live calls and usage; the reseller's limit of calls at
// once and a suspension refuse calls but never an emergency call; another reseller sees nothing;
// deleting the organization brings the number back. Everything made is removed after.
// usage: node lab/done-when/resellers.mjs <vm-ip>   (screenshots into <lab>/work/resellers)
import { mkdirSync } from "node:fs";
import puppeteer from "puppeteer-core";
import { fill, lab, reporter, rpcVia, setUpAccount, shot, sipuaOn, sleep, sshTo } from "./lib.mjs";

const vm = process.argv[2];
const domain = "pbx.lab.test";
const base = `https://portal.${domain}`;
const run = Date.now().toString(36);
const did = "+9724" + String(Date.now()).slice(-7);
const local = "0" + did.slice(4);
const shots = `${lab}/work/resellers`;
mkdirSync(shots, { recursive: true });
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);

const cleanup = `alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for {r, _} <- Core.list_resellers(), String.starts_with?(r.slug, "rs-") do
  for t <- Core.reseller_tenants(r), do: QPBX.Telephony.delete_tenant(t, a)
  {:ok, _} = QPBX.Notify.delete_reseller(r, a)
end
for old <- Core.list_trunks(p), String.starts_with?(old.name, "rs-") do
  for e <- Core.list_emergency_routes(), e.trunk_id == old.id, do: Core.delete_emergency_route(p, e.id, a)
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end`;

const S = rpc(`${cleanup}
plan = hd(Core.list_plans())
{:ok, tr} = Core.create_trunk(p, %{name: "rs-${run}", auth_mode: "ip", addresses: [%{host: "127.0.0.30", port: 5090}]}, a)
{:ok, _} = Core.create_emergency_route(p, %{number: "100", trunk_id: tr.id}, a)
[one, two] = for n <- ~w(one two) do
  {:ok, r} = Core.create_reseller(%{name: "Reseller " <> n, slug: "rs-" <> n <> "-${run}", plan_ids: [plan.id], max_tenants: 2, max_numbers: 1}, a)
  {:ok, adm} = Core.create_reseller_admin(r, %{name: "Robin", email: "rs-" <> n <> "-${run}@x.test"}, a)
  {:ok, r} = Core.finish_reseller_onboarding(r, adm)
  %{id: r.id, email: adm.email}
end
{:ok, d} = Core.create_did(p, %{number: "${did}", trunk_id: tr.id, reseller_id: one.id}, a)
IO.puts("JSON" <> Jason.encode!(%{one: one, two: two, plan: plan.id, did: d.id}))`);
const link = (email) => ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${email}")'`).trim().split("\n").pop();

const { check, done } = reporter();
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});
const caller = sipuaOn(vm);
const callee = sipuaOn(vm);
const csp = [];

const open = (page, path) => page.goto(base + path, { waitUntil: "networkidle0" });
const text = (page, sel = "main") => page.$eval(sel, (e) => e.textContent.replace(/\s+/g, " ").trim()).catch(() => "");
const path = (page) => new URL(page.url()).pathname;
const until = async (fun, seconds = 10) => {
  for (let i = 0; i < seconds * 4; i++) {
    const v = await fun();
    if (v) return v;
    await sleep(250);
  }
  return false;
};
// A tab in the background never finishes a click.
const press = async (page, sel) => {
  await page.bringToFront();
  await page.click(sel);
};
const click = async (page, sel, to) => {
  await press(page, sel);
  return until(() => to.test(path(page)));
};
const watch = (page) => {
  page.on("console", (m) => /Content Security Policy|Refused to/.test(m.text()) && csp.push(m.text()));
  page.on("dialog", (d) => d.accept());
  return page;
};

try {
  const page = watch(await setUpAccount(browser, link(S.one.email), base, "rs-password-" + run));
  await open(page, "/reseller/tenants/new");
  await fill(page, {
    "tenant[name]": "Dental", "tenant[slug]": "rs-d-" + run, "tenant[plan_id]": S.plan,
    "tenant[admin_name]": "Dana", "tenant[admin_email]": `rs-d-${run}@x.test`,
  });
  await press(page, "#tenant-form button");
  check("the reseller makes an organization", await until(async () => path(page) === "/reseller/tenants" && /Dental/.test(await text(page))), await text(page, "#flash-group"));
  const T = rpc(`[t] = QPBX.Core.reseller_tenants(QPBX.Core.get_reseller!("${S.one.id}"))
IO.puts("JSON" <> Jason.encode!(%{id: t.id, domain: t.sip_domain, slug: t.slug}))`);

  await open(page, "/reseller/numbers");
  await shot(page, `${shots}/numbers.png`, { width: 1280, height: 800 }, "light");
  await page.select(`#assign-${S.did} select`, T.id);
  await sleep(1000);
  const owner = () => rpc(`d = QPBX.Core.get_did!(%QPBX.Core.Scope{kind: :platform}, "${S.did}"); IO.puts("JSON" <> Jason.encode!([d.tenant_id, d.reseller_id]))`);
  check("gives it the number of its pool", owner()[0] === T.id);

  // Inside the organization, with a second tab open there too.
  await open(page, "/reseller/tenants/" + T.id);
  await shot(page, `${shots}/organization.png`, { width: 1280, height: 800 }, "light", true);
  check("opens the organization's portal", (await click(page, "#open-portal", /^\/app$/)) && /Dental/.test(await text(page, "#acting-bar")), await text(page, "#acting-bar"));
  const tab = watch(await page.browserContext().newPage());
  await open(tab, "/app/extensions");
  await tab.bringToFront();
  for (const [n, name] of [["101", "Ann"], ["102", "Ben"]]) {
    await fill(tab, { "extension[number]": n, "extension[name]": name });
    await press(tab, "#extension-form button");
    await until(async () => (await text(tab)).includes(name));
    await open(tab, "/app/extensions");
  }
  const list = await text(tab);
  check("adds extensions there", /Ann/.test(list) && /Ben/.test(list));
  for (const [name, view, theme] of [["inside-light", { width: 1280, height: 800 }, "light"], ["inside-dark", { width: 1280, height: 800 }, "dark"], ["inside-phone", { width: 390, height: 800 }, "light"]])
    await shot(tab, `${shots}/${name}.png`, view, theme);

  const pw = rpc(`alias QPBX.Core
a = {:system, "lab"}
s = %Core.Scope{kind: :tenant, tenant_id: "${T.id}"}
pw = for e <- Core.list_extensions(s), into: %{} do
  {:ok, _, pw} = Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, a)
  if e.number == "101", do: {:ok, _} = Core.set_did_destination(s, Core.get_did!(s, "${S.did}"), %{destination_type: "extension", destination_id: e.id}, a)
  {e.number, pw}
end
IO.puts("JSON" <> Jason.encode!(pw))`);
  await sleep(8000); // Kamailio takes the new domain, logins and trunk (one reload per 5 s at most)

  const tabs = await page.browserContext().newPage();
  watch(tabs);
  await callee.send({ cmd: "phone", name: "p101", ip: "127.0.0.71", user: "101-desk", domain: T.domain, password: pw["101"] });
  await caller.send({ cmd: "phone", name: "p102", ip: "127.0.0.72", user: "102-desk", domain: T.domain, password: pw["102"] });
  await caller.send({ cmd: "carrier", name: "A", ip: "127.0.0.30", port: 5090, mode: "answer" });
  await sleep(1500);
  const call = (from, to, hold = false) => caller.send({ cmd: "call", from, to, hold, wait: 12 });

  const inbound = await call("A", local, true);
  check("a carrier's call to the number is answered by 101", inbound.status === "200", inbound.status);
  await open(tabs, "/reseller/calls");
  const live = await text(tabs);
  check("the reseller sees it live, with no way to end it there", /Dental/.test(live) && live.includes("Talking") && !(await tabs.$("[phx-click=hangup]")), live.slice(0, 220));
  await shot(tabs, `${shots}/calls.png`, { width: 1280, height: 800 }, "light");

  // The reseller's own limit: one call at once, reached by the call above.
  const limit = (n) => rpc(`{:ok, _} = QPBX.Core.update_reseller(QPBX.Core.get_reseller!("${S.one.id}"), %{max_concurrent_calls: ${n}}, {:system, "lab"}); Process.sleep(1500); IO.puts("JSON1")`);
  limit(1);
  const over = await call("p102", "101");
  check("over the reseller's limit of calls: refused", over.status !== "200", over.status);
  await caller.send({ cmd: "seen", name: "A" });
  const em = await call("p102", "100");
  check("an emergency call still goes out", em.status === "200" && (await caller.send({ cmd: "seen", name: "A" })).seen.length === 1, em.status);
  await caller.send({ cmd: "bye", dialog: inbound.dialog });
  limit("nil");
  await sleep(1000);
  const again = await call("p102", "101");
  check("under it again: 102 calls 101", again.status === "200", again.status);

  // Leaving from one tab takes the other out too.
  await open(page, "/app/users");
  await click(tab, "#leave-tenant", /^\/reseller\/tenants\//);
  check("leaving in one tab takes the other out of the organization", await until(() => path(page) === "/reseller"), path(page));

  const usage = await until(async () => {
    await open(tabs, "/reseller/usage");
    const row = await text(tabs, `#usage-${T.id}`);
    return /Dental 1 call,/.test(row) && row;
  }, 40);
  check("the month's usage counts the inbound call", usage, usage || (await text(tabs, `#usage-${T.id}`)));
  await shot(tabs, `${shots}/usage.png`, { width: 1280, height: 800 }, "light");

  // Suspended by its reseller.
  await open(page, "/reseller/tenants/" + T.id);
  await press(page, "#tenant-suspend");
  check("the reseller suspends it", await until(() => page.$("#tenant-suspended")));
  await sleep(2000);
  const inside = await call("p102", "101");
  const outside = await call("A", local);
  check("suspended: calls inside and to its number are refused", inside.status !== "200" && outside.status !== "200", `${inside.status} ${outside.status}`);
  await caller.send({ cmd: "seen", name: "A" });
  const em2 = await call("p102", "100");
  check("suspended: an emergency call still goes out", em2.status === "200" && (await caller.send({ cmd: "seen", name: "A" })).seen.length === 1, em2.status);
  await press(page, "#tenant-suspend");
  await until(async () => !(await page.$("#tenant-suspended")));
  await sleep(2000);
  const back = await call("A", local);
  check("resumed: its number answers again", back.status === "200", back.status);

  // Another reseller.
  const other = watch(await setUpAccount(browser, link(S.two.email), base, "rs-password-" + run));
  const seen = [];
  for (const p of ["/reseller/tenants", "/reseller/numbers", "/reseller/calls", "/reseller/usage", "/reseller/audit"]) {
    await open(other, p);
    if (/Dental/.test(await text(other)) || (await text(other)).includes(did)) seen.push(p);
  }
  check("another reseller sees none of it", seen.length === 0, seen.join(" "));
  const direct = await other.goto(`${base}/reseller/tenants/${T.id}`);
  const platform = await other.goto(`${base}/platform/tenants`);
  check("nor opens its page, nor the platform's", direct.status() === 404 && !/tenants/.test(path(other)), `${direct.status()} ${platform.url()}`);
  await open(other, "/app");
  check("nor its portal", path(other) === "/reseller", path(other));

  const log = rpc(`IO.puts("JSON" <> Jason.encode!(for e <- QPBX.Core.list_audit_logs(tenant_id: "${T.id}", limit: 200), e.actor_type == "reseller_admin", do: e.action))`);
  check("the organization's audit log has what the reseller did", ["tenant.open", "extension.create", "tenant.suspend", "did.update"].every((x) => log.includes(x)), [...new Set(log)].join(" "));

  await open(page, "/reseller/tenants/" + T.id);
  await page.bringToFront();
  await fill(page, { "delete[confirm]": T.slug });
  await press(page, "#tenant-delete");
  await until(() => path(page) === "/reseller/tenants");
  const left = owner();
  check("deleted: the number is back in the reseller's pool", left[0] === null && left[1] === S.one.id, JSON.stringify(left));

  await page.goto(`${base}/locale/ar`, { waitUntil: "networkidle0" });
  await open(page, "/reseller");
  await shot(page, `${shots}/dashboard-ar.png`, { width: 1280, height: 800 }, "light");
  check("no CSP violations", csp.length === 0, csp.slice(0, 2).join(" | "));
} finally {
  caller.kill();
  callee.kill();
  await browser.close();
  rpc(`${cleanup}\nIO.puts("JSON1")`);
}
process.exit(done(shots));

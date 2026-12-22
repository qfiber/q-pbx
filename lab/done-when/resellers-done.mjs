// R-8, resellers done-when: the five conditions of docs/RESELLERS.md in one story, in Chrome, by
// email and on real calls. The platform makes a reseller with limits and two plans; its admin
// signs in on its own address; it makes a company, whose admin's branded setup email arrives at the
// lab mail catcher (started here on the backup VM); a phone there is called from outside; a second
// reseller reaches nothing, in the portal or with an API key; limits and a suspension refuse; both
// audit logs name the reseller admin. Everything made is removed after.
// resellers.mjs, reseller-api.py, reseller-brand.mjs and domains.mjs cover each part in depth.
// usage: node lab/done-when/resellers-done.mjs <vm-ip> <backup-ip>
import { execFileSync, spawn } from "node:child_process";
import { mkdirSync, readFileSync } from "node:fs";
import puppeteer from "puppeteer-core";
import { dropPlatformAdmins, fill, lab, reporter, rpcVia, setUpAccount, shot, sipuaOn, sleep, sshArgs, sshTo, submit } from "./lib.mjs";

const [vm, rx] = process.argv.slice(2);
const domain = "pbx.lab.test";
const portal = `https://portal.${domain}`;
const run = Date.now().toString(36);
const slug = "rd-one-" + run;
const own = `https://${slug}.${domain}`;
const password = "rd-password-" + run;
const email = { robin: `rd-robin-${run}@x.test`, dana: `rd-dana-${run}@x.test`, two: `rd-two-${run}@x.test` };
const did = "+9724" + String(Date.now()).slice(-7);
const local = "0" + did.slice(4);
const shots = `${lab}/work/resellers-done`;
mkdirSync(shots, { recursive: true });
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);
const mailbox = sshTo(rx);

const cleanup = `alias QPBX.Core
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
for {r, _} <- Core.list_resellers(), String.starts_with?(r.slug, "rd-") do
  for t <- Core.reseller_tenants(r), do: QPBX.Telephony.delete_tenant(t, a)
  {:ok, _} = QPBX.Notify.delete_reseller(r, a)
end
for t <- Core.list_tenants(), String.starts_with?(t.slug, "rd-"), do: QPBX.Telephony.delete_tenant(t, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "rd-") do
  for e <- Core.list_emergency_routes(), e.trunk_id == old.id, do: Core.delete_emergency_route(p, e.id, a)
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
for pl <- Core.list_plans(), String.starts_with?(pl.name, "rd-"), do: QPBX.Repo.delete!(pl)`;

const S = rpc(`${cleanup}
[p1, p2] = for n <- ~w(small large), do: Core.create_plan(%{name: "rd-" <> n <> "-${run}"}, a) |> elem(1)
{:ok, tr} = Core.create_trunk(p, %{name: "rd-${run}", auth_mode: "ip", addresses: [%{host: "127.0.0.32", port: 5092}]}, a)
{:ok, _} = Core.create_emergency_route(p, %{number: "100", trunk_id: tr.id}, a)
{:ok, d} = Core.create_did(p, %{number: "${did}", trunk_id: tr.id}, a)
{:ok, r} = Core.create_reseller(%{name: "Second", slug: "rd-two-${run}", plan_ids: [p1.id]}, a)
{:ok, adm} = Core.create_reseller_admin(r, %{name: "Tom", email: "${email.two}"}, a)
{:ok, _} = Core.finish_reseller_onboarding(r, adm)
{:ok, _, key} = Core.create_api_key(Core.scope_for(adm), %{name: "lab", scopes: ~w(read write calls admin)}, a)
{:ok, mine} = Core.create_tenant(%{name: "Direct", slug: "rd-p-${run}", timezone: "Etc/UTC", locale: "en", plan_id: p1.id}, a)
IO.puts("JSON" <> Jason.encode!(%{plans: [p1.id, p2.id], did: d.id, key: key, direct: mine.id}))`);

const { check, done } = reporter();
const dir = "/tmp/qpbx-smtp-resellers";
execFileSync("ssh", [...sshArgs, `debian@${rx}`, "cat > /tmp/qpbx-smtp-sink.py"], { input: readFileSync(new URL("../tools/smtp_sink.py", import.meta.url)) });
mailbox("pkill -f 'qpbx-smtp-sink.py [2]525' || true");
const sink = spawn("ssh", [...sshArgs, `debian@${rx}`, `rm -rf ${dir}; exec python3 -u /tmp/qpbx-smtp-sink.py 2525 ${dir}`]);
const reader = `import email, glob, json
from email import policy
out = []
for f in sorted(glob.glob("${dir}/*.eml")):
    m = email.message_from_file(open(f), policy=policy.default)
    b = m.get_body(("plain", "html"))
    out.append({"to": m["To"], "from": m["From"], "subject": m["Subject"], "body": b.get_content()})
print(json.dumps(out))`;
const mailTo = (to) =>
  until(() => JSON.parse(execFileSync("ssh", [...sshArgs, `debian@${rx}`, "python3 -"], { input: reader, encoding: "utf8" })).findLast((m) => m.to.includes(to)), 30);

const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});
const phones = sipuaOn(vm);
const csp = [];
const watch = (page) => {
  page.on("console", (m) => /Content Security Policy|Refused to/.test(m.text()) && csp.push(m.text()));
  page.on("dialog", (d) => d.accept());
  return page;
};
const open = (page, url) => page.goto(url, { waitUntil: "networkidle0" });
const text = (page, sel = "body") => page.$eval(sel, (e) => e.textContent.replace(/\s+/g, " ").trim()).catch(() => "");
const path = (page) => new URL(page.url()).pathname;
async function until(fun, seconds = 10) {
  for (let i = 0; i < seconds * 4; i++) {
    const v = await fun();
    if (v) return v;
    await sleep(250);
  }
  return false;
}
// A tab in the background never finishes a click.
const press = async (page, sel) => {
  await page.bringToFront();
  await page.click(sel);
  await sleep(1200);
};
const says = (page, words) => until(async () => words.test(await text(page)));
const signIn = async (base, login, who) => {
  const page = await (await browser.createBrowserContext()).newPage();
  await open(page, base + login);
  const names = await page.$$eval("#login-form input[type=email], #login-form input[type=password]", (es) => es.map((e) => e.name));
  await fill(page, { [names[0]]: who, [names[1]]: password });
  await submit(page, "#login-form");
  return page;
};
const setupLink = (mail) => mail && mail.body.match(/https:\/\/[^\s"<>]+\/setup\/[^\s"<>]+/)?.[0];
const api = (method, url, tenant, body) => {
  const args = ["-sk", "-o", "/dev/null", "-w", "%{http_code}", "--resolve", `portal.${domain}:443:${vm}`, "-X", method, "-H", "authorization: Bearer " + S.key];
  if (tenant) args.push("-H", "x-tenant: " + tenant);
  if (body) args.push("-H", "content-type: application/json", "-d", JSON.stringify(body));
  return Number(execFileSync("curl", [...args, portal + url], { encoding: "utf8" }));
};

try {
  // 1. The platform makes the reseller; its admin signs in on its own address, with its brand.
  const adminLink = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.create_platform_admin("rd-${run}@${domain}", "Lab")'`).trim().split("\n").pop();
  const platform = watch(await setUpAccount(browser, adminLink, portal, password));
  rpc(`{:ok, _} = QPBX.Core.accept_terms(QPBX.Repo.get_by!(QPBX.Core.PlatformAdmin, email: "rd-${run}@${domain}")); IO.puts("JSON1")`);
  await open(platform, portal + "/platform/resellers/new");
  await fill(platform, { "reseller[name]": "Acme Telecom", "reseller[slug]": slug, "reseller[max_tenants]": "1", "reseller[max_extensions]": "2", "reseller[max_numbers]": "1" });
  for (const id of S.plans) await platform.click("#plan-" + id);
  await press(platform, "#save-reseller");
  const R = rpc(`r = Enum.find_value(QPBX.Core.list_resellers(), fn {r, _} -> r.slug == "${slug}" && r end)
IO.puts("JSON" <> Jason.encode!(r && %{id: r.id, plans: length(r.plan_ids), limits: [r.max_tenants, r.max_extensions, r.max_numbers]}))`);
  check("1. the platform makes a reseller with two plans and limits", R?.plans === 2 && R.limits.join() === "1,2,1", JSON.stringify(R));
  await open(platform, `${portal}/platform/resellers/${R.id}`);
  await fill(platform, { "admin[name]": "Robin", "admin[email]": email.robin });
  await press(platform, "#admin-form button");
  const invited = await mailTo(email.robin);
  await open(platform, portal + "/platform/numbers");
  await platform.select(`#assign-${S.did} select`, "reseller:" + R.id);
  await sleep(1000);
  const owner = rpc(`d = QPBX.Core.get_did!(%QPBX.Core.Scope{kind: :platform}, "${S.did}"); IO.puts("JSON" <> Jason.encode!(d.reseller_id))`);
  check("1. gives it a number and invites its admin by email", owner === R.id && !!setupLink(invited), invited && invited.subject);

  const robin = watch(await setUpAccount(browser, setupLink(invited), own, password));
  await open(robin, own + "/reseller/welcome?step=name");
  await fill(robin, { "brand[product_name]": "Acme Voice" });
  await press(robin, "#brand-form button:not([type=button])");
  await open(robin, own + "/reseller/welcome?step=email");
  await fill(robin, { "brand[smtp_host]": rx, "brand[smtp_port]": "2525", "brand[mail_from]": "pbx@acme.test" });
  await press(robin, "#brand-form button:not([type=button])");
  await press(robin, "#welcome-finish");
  const again = await signIn(own, "/reseller/login", email.robin);
  check("1. its admin signs in on its own address, with a code, under its brand", path(again) === "/2fa" && /Acme Voice/.test(await again.title()) && path(robin) === "/reseller", `${path(again)} ${await again.title()}`);

  // 2. A company, its admin's email, a phone, a call.
  await open(robin, own + "/reseller/tenants/new");
  await fill(robin, { "tenant[name]": "Dental", "tenant[slug]": "rd-d-" + run, "tenant[plan_id]": S.plans[0], "tenant[admin_name]": "Dana", "tenant[admin_email]": email.dana });
  await press(robin, "#tenant-form button");
  const T = rpc(`t = List.first(QPBX.Core.reseller_tenants(QPBX.Core.get_reseller!("${R.id}")))
IO.puts("JSON" <> Jason.encode!(t && %{id: t.id, domain: t.sip_domain}))`);
  check("2. the reseller makes a company", !!T);
  const welcome = await mailTo(email.dana);
  check("2. its admin's setup email comes from the reseller, under its name", !!setupLink(welcome) && /Acme Voice.*pbx@acme\.test/.test(welcome.from) && !/Q-PBX/.test(welcome.subject + welcome.body), welcome && `${welcome.from}: ${welcome.subject}`);
  await open(robin, own + "/reseller/numbers");
  await robin.select(`#assign-${S.did} select`, T.id);
  await sleep(1000);

  const home = `https://${T.domain}`;
  const dana = watch(await setUpAccount(browser, setupLink(welcome), home, password));
  const add = async (page, base, number, name) => {
    await open(page, base + "/app/extensions");
    await fill(page, { "extension[number]": number, "extension[name]": name });
    await press(page, "#extension-form button");
  };
  await add(dana, home, "101", "Ann");
  await add(dana, home, "102", "Ben");
  const pw = rpc(`alias QPBX.Core
s = %Core.Scope{kind: :tenant, tenant_id: "${T.id}"}
a = {:system, "lab"}
pw = for e <- Core.list_extensions(s), into: %{} do
  {:ok, _, pw} = Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, a)
  if e.number == "101", do: {:ok, _} = Core.set_did_destination(s, Core.get_did!(s, "${S.did}"), %{destination_type: "extension", destination_id: e.id}, a)
  {e.number, pw}
end
IO.puts("JSON" <> Jason.encode!(pw))`);
  await sleep(8000); // Kamailio takes the new domain, logins and trunk (one reload per 5 s at most)
  for (const [n, ip] of [["101", "127.0.0.73"], ["102", "127.0.0.74"]])
    await phones.send({ cmd: "phone", name: "p" + n, ip, user: n + "-desk", domain: T.domain, password: pw[n] });
  await phones.send({ cmd: "carrier", name: "A", ip: "127.0.0.32", port: 5092, mode: "answer" });
  await sleep(1500);
  const call = (from, to) => phones.send({ cmd: "call", from, to, wait: 12 });
  const inbound = await call("A", local);
  check("2. its phone registers and a call to the pool's number reaches it", inbound.status === "200", inbound.status);

  // 3. The second reseller, in the portal and with an API key.
  const link2 = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${email.two}")'`).trim().split("\n").pop();
  const tom = watch(await setUpAccount(browser, link2, portal, password));
  const seen = [];
  for (const p of ["", "/tenants", "/numbers", "/calls", "/usage", "/audit", "/notifications"]) {
    await open(tom, portal + "/reseller" + p);
    if (/Dental|Direct/.test(await text(tom)) || (await text(tom)).includes(did)) seen.push(p);
  }
  const direct = [];
  for (const id of [T.id, S.direct]) direct.push((await tom.goto(`${portal}/reseller/tenants/${id}`)).status());
  const kept = [];
  for (const p of ["/platform", "/platform/tenants", "/platform/resellers", "/platform/settings", "/platform/numbers"]) {
    await tom.goto(portal + p);
    if (path(tom).startsWith("/platform") && path(tom) !== "/platform/login") kept.push(p);
  }
  check("3. another reseller sees and opens nothing of it, nor the platform's, in the portal", !seen.length && direct.join() === "404,404" && !kept.length, `${seen} ${direct} ${kept}`);
  const there = await signIn(own, "/reseller/login", email.two);
  check("3. nor signs in on its address", path(there) === "/reseller/login", path(there));
  const codes = [T.id, S.direct].flatMap((id) => [
    api("GET", "/v1/tenants/" + id), api("PATCH", "/v1/tenants/" + id, null, { name: "Mine" }), api("POST", `/v1/tenants/${id}/suspend`),
    api("GET", "/v1/extensions", id), api("POST", "/v1/extensions", id, { number: "199", name: "X" }),
  ]);
  codes.push(api("PATCH", "/v1/numbers/" + S.did, null, { tenant_id: null }));
  const closed = ["/v1/resellers", "/v1/platform-limits", "/v1/trunks"].map((p) => api("GET", p));
  check("3. nor through the API", codes.every((c) => c === 404) && closed.every((c) => c === 403), `${codes} ${closed}`);

  // 4. Limits, the reseller's admin working inside the company.
  await open(robin, own + "/reseller/tenants/" + T.id);
  await press(robin, "#open-portal");
  await until(() => path(robin) === "/app");
  await add(robin, own, "103", "Carl");
  check("4. a third extension is refused, with the reason", await says(robin, /provider's limit of extensions is reached/));
  await open(robin, own + "/reseller/tenants/new");
  await fill(robin, { "tenant[name]": "Bakery", "tenant[slug]": "rd-b-" + run, "tenant[plan_id]": S.plans[1], "tenant[admin_name]": "Bo", "tenant[admin_email]": `rd-bo-${run}@x.test` });
  await press(robin, "#tenant-form button");
  check("4. a second company is refused, with the reason", await says(robin, /limit of 1 organizations is reached/));
  await shot(robin, `${shots}/limit.png`, { width: 1280, height: 800 }, "light");

  // 5. Who did what, in both logs (before the suspension closes the pages).
  await open(robin, own + "/reseller/audit");
  const log = await text(robin, "#audit");
  await open(dana, home + "/app/audit");
  const theirs = await text(dana);
  await shot(dana, `${shots}/company-audit.png`, { width: 1280, height: 800 }, "light");
  const stored = rpc(`f = fn es -> es |> Enum.filter(& &1.actor_type == "reseller_admin") |> Enum.map(& &1.action) |> Enum.uniq() end
r = %QPBX.Core.Scope{kind: :reseller, reseller_id: "${R.id}"}
IO.puts("JSON" <> Jason.encode!([f.(QPBX.Core.list_reseller_audit_logs(r)), f.(QPBX.Core.list_audit_logs(tenant_id: "${T.id}")), Enum.any?(QPBX.Core.list_audit_logs(tenant_id: "${T.id}"), &(&1.actor_label == "Robin (${email.robin})"))]))`);
  check("5. the reseller's log has each of its actions, naming its admin", log.includes(email.robin) && ["reseller.brand", "tenant.create", "did.update", "tenant.open"].every((x) => stored[0].includes(x)), stored[0].join(" "));
  check("5. so does the company's, whose page names the reseller", /Acme Telecom \(your provider\)/.test(theirs) && stored[2] && ["tenant.create", "did.update", "tenant.open"].every((x) => stored[1].includes(x)), stored[1].join(" "));

  // 4. The platform suspends the reseller.
  await open(platform, `${portal}/platform/resellers/${R.id}`);
  await press(platform, "#suspend-reseller");
  await sleep(2000);
  await open(robin, own + "/reseller");
  await open(dana, home + "/app");
  check("4. suspended: its admin and its company's are signed out", path(robin) === "/reseller/login" && path(dana) === "/login", `${path(robin)} ${path(dana)}`);
  const r2 = await signIn(own, "/reseller/login", email.robin);
  const d2 = await signIn(home, "/login", email.dana);
  check("4. and cannot sign in again", /reseller is suspended/.test(await text(r2)) && /organization is suspended/.test(await text(d2)));
  await shot(d2, `${shots}/suspended.png`, { width: 1280, height: 800 }, "light");
  const inside = await call("p102", "101");
  const outside = await call("A", local);
  check("4. calls in the company and to its number are refused", inside.status !== "200" && outside.status !== "200", `${inside.status} ${outside.status}`);
  await phones.send({ cmd: "seen", name: "A" });
  const em = await call("p102", "100");
  check("4. an emergency call from there goes through", em.status === "200" && (await phones.send({ cmd: "seen", name: "A" })).seen.length === 1, em.status);
  await open(platform, `${portal}/platform/resellers/${R.id}`);
  await press(platform, "#suspend-reseller");
  await sleep(2000);
  const back = await call("A", local);
  check("4. resumed, its number answers again", back.status === "200", back.status);
  check("no CSP violations", csp.length === 0, csp.slice(0, 2).join(" | "));
} finally {
  phones.kill();
  await browser.close();
  sink.kill();
  mailbox(`pkill -f 'qpbx-smtp-sink.py [2]525'; rm -rf ${dir}`);
  rpc(`${cleanup}\nIO.puts("JSON1")`);
  dropPlatformAdmins(ssh, "rd-");
}
process.exit(done(shots));

// B-4 lab check: a month's statement matches the call records of real calls exactly. A company of our
// own and one of a reseller call out (three classes at once, a ring group with a phone and a mobile,
// a call under way while the app restarts) and make calls that cost nothing (inside, incoming, not
// answered, emergency, a group's own phone answering). The expected charges are worked out here from the call
// records alone; the statements come from the API, the portal's page and its CSV. The calls' day is
// put into last month, as only a month that is over is worked out. Everything made is removed after.
// usage: node lab/done-when/billing.mjs <vm-ip>   (about 3 minutes; restarts the app)
import puppeteer from "puppeteer-core";
import { dropPlatformAdmins, reporter, rpcVia, setUpAccount, sipuaOn, sleep, sshTo } from "./lib.mjs";

const vm = process.argv[2];
const run = Date.now().toString(36);
const did = "+9724" + String(Date.now()).slice(-7);
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);
const portal = rpc(`IO.puts("JSON" <> Jason.encode!(Application.get_env(:qpbx, :portal_url)))`);
const domain = portal.replace("https://portal.", "");
const now = new Date();
const last = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() - 1, 1));
const month = last.toISOString().slice(0, 7);
const monthDays = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), 0)).getUTCDate();

const cleanup = `alias QPBX.{Billing, Core, Repo}
import Ecto.Query
a = {:system, "lab"}
p = %Core.Scope{kind: :platform}
Repo.delete_all(from s in "billing_statements", where: like(s.customer_name, "bl-%"))
Repo.delete_all(from d in "billing_days", where: like(d.tenant_name, "bl-%"))
for t <- Core.list_tenants(), String.starts_with?(t.slug, "bl-"), do: QPBX.Telephony.delete_tenant(t, a)
for {r, _} <- Core.list_resellers(), String.starts_with?(r.slug, "bl-"), do: {:ok, _} = QPBX.Notify.delete_reseller(r, a)
for old <- Core.list_trunks(p), String.starts_with?(old.name, "bl-") do
  for e <- Core.list_emergency_routes(), e.trunk_id == old.id, do: Core.delete_emergency_route(p, e.id, a)
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, a)
  Core.delete_trunk(p, old, a)
end
for pl <- Core.list_plans(), String.starts_with?(pl.name, "bl-"), do: (Billing.delete_prices(pl, a); Repo.delete!(pl))
Repo.delete_all(from k in "api_keys", where: like(k.name, "bl-%"))
for c <- Core.list_number_classes(), c.prefix in ~w(+972501 +972521), do: Core.delete_number_class(p, c.id, a)`;

const PRICE = { monthly: 44.9, included_extensions: 1, extension_price: 3.35, included_minutes: monthDays };
const MINUTE = { local: 0.02, mobile: 0.085, international: 0.5 };
const TICKED = ["local", "mobile"];
const DISCOUNT = 12.5;

const S = rpc(`${cleanup}
had = Core.platform_settings().billing_currency
{:ok, _} = Core.update_platform_settings(%{billing_currency: "EUR"}, a)
{:ok, plan} = Core.create_plan(%{name: "bl-${run}"}, a)
{:ok, _} = Billing.put_prices(plan, %{monthly: "${PRICE.monthly}", included_extensions: ${PRICE.included_extensions}, extension_price: "${PRICE.extension_price}", included_minutes: ${PRICE.included_minutes}, included_classes: ~w(${TICKED.join(" ")}), minute_prices: %{${Object.entries(MINUTE).map(([k, v]) => `"${k}" => "${v}"`).join(", ")}}}, a)
for x <- ~w(+972501 +972521), do: {:ok, _} = Core.create_number_class(p, %{prefix: x, class: "mobile"}, a)
{:ok, tr} = Core.create_trunk(p, %{name: "bl-${run}", auth_mode: "ip", addresses: [%{host: "127.0.0.33", port: 5093}]}, a)
{:ok, _} = Core.create_emergency_route(p, %{number: "100", trunk_id: tr.id}, a)
{:ok, r} = Core.create_reseller(%{name: "bl-reseller", slug: "bl-r-${run}", plan_ids: [plan.id]}, a)
{:ok, adm} = Core.create_reseller_admin(r, %{name: "Robin", email: "bl-${run}@x.test"}, a)
{:ok, r} = Core.finish_reseller_onboarding(r, adm)
{:ok, _} = Billing.put_discount(r, "${DISCOUNT}", a)
{:ok, _, key} = Core.create_api_key(p, %{name: "bl-${run}", scopes: ~w(read write admin)}, a)
{:ok, _, rkey} = Core.create_api_key(Core.scope_for(adm), %{name: "bl-r", scopes: ~w(read)}, a)
make = fn slug, extra ->
  {:ok, t} = Core.create_tenant(Map.merge(%{name: slug, slug: slug <> "-${run}", timezone: "Etc/UTC", locale: "en", plan_id: plan.id}, extra), a)
  s = %Core.Scope{kind: :tenant, tenant_id: t.id}
  {:ok, _} = Core.create_dial_rule(s, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All"}, a)
  {:ok, _} = Core.create_route(s, %{name: "out", prefixes: [], destination_class: "local", trunk_ids: [tr.id]}, a)
  exts = for n <- ~w(101 102 103) do
    {:ok, e} = Core.create_extension(s, %{number: n, name: n}, a)
    {:ok, _, pw} = Core.add_device(s, e, %{label: "", kind: "softphone"}, a)
    {e, pw}
  end
  {t, s, exts}
end
{t, s, [{e1, pw1}, {e2, pw2} | _]} = make.("bl-direct", %{})
{:ok, _} = Core.create_ring_group(s, %{name: "Desk", number: "600", strategy: "all", ring_seconds: 15, members: [%{type: "extension", extension_id: e2.id}, %{type: "external", number: "+972501111111"}]}, a)
{:ok, d} = Core.create_did(p, %{number: "${did}", trunk_id: tr.id, tenant_id: t.id}, a)
{:ok, _} = Core.set_did_destination(s, Core.get_did!(s, d.id), %{destination_type: "extension", destination_id: e1.id}, a)
{t2, _, [{_, pw3} | _]} = make.("bl-company", %{reseller_id: r.id})
IO.puts("JSON" <> Jason.encode!(%{had: had, key: key, rkey: rkey, reseller: r.id, direct: %{id: t.id, domain: t.sip_domain, pw: [pw1, pw2]}, company: %{id: t2.id, domain: t2.sip_domain, pw: pw3}}))`);

const { check, done } = reporter();
const phones = sipuaOn(vm);
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});
const call = (from, to, hold = false, wait = 12) => phones.send({ cmd: "call", from, to, hold, wait });
const bye = (c) => phones.send({ cmd: "bye", dialog: c.dialog });
const mode = (name, m) => phones.send({ cmd: "mode", name, mode: m });

// Requests from a page of the browser, which knows the lab's names.
const api = (page, method, path, key, body) =>
  page.evaluate(async (m, u, k, b) => {
    const r = await fetch(u, { method: m, credentials: "omit", headers: { authorization: "Bearer " + k, "content-type": "application/json" }, body: b && JSON.stringify(b) });
    const t = await r.text();
    return { status: r.status, body: t ? JSON.parse(t) : null };
  }, method, path, key, body);
const csv = async (page, path) => {
  const t = await page.evaluate(async (u) => (await fetch(u)).text(), path);
  const [head, ...rows] = t.trim().split(/\r?\n/).map((l) => l.split(","));
  return rows.map((r) => Object.fromEntries(head.map((h, i) => [h, r[i]])));
};

// What docs/BILLING.md says one day of three extensions and these calls costs, in cents.
const cents = (x) => Math.round(x * 100 + 1e-6);
function expected(records) {
  const seconds = {};
  for (const r of records) {
    const to = r.destination;
    const c = to.startsWith("+9725") ? "mobile" : to.startsWith("+972") ? "local" : "international";
    seconds[c] = (seconds[c] || 0) + r.billsec;
  }
  let free = Math.ceil(PRICE.included_minutes / monthDays);
  const lines = { plan: cents(PRICE.monthly / monthDays), extensions: cents((PRICE.extension_price * (3 - PRICE.included_extensions)) / monthDays) };
  for (const [c, price] of Object.entries(MINUTE).sort((x, y) => y[1] - x[1])) {
    const used = Math.ceil((seconds[c] || 0) / 60);
    const off = TICKED.includes(c) ? Math.min(used, free) : 0;
    free -= off;
    if (used > off) lines[c] = cents((used - off) * price);
  }
  return { seconds, lines, total: Object.values(lines).reduce((x, y) => x + y, 0) };
}
const same = (x, y) => JSON.stringify(Object.entries(x).sort()) === JSON.stringify(Object.entries(y).sort());
const linesOf = (s) => Object.fromEntries(s.sections.flatMap((c) => c.lines).map((l) => [l.class || l.kind, cents(Number(l.amount))]));

try {
  await sleep(8000); // Kamailio takes the new domains, logins and trunk
  await phones.send({ cmd: "carrier", name: "C", ip: "127.0.0.33", port: 5093, mode: "answer" });
  const reg = [];
  for (const [name, user, d, password, ip] of [["d1", "101", S.direct.domain, S.direct.pw[0], "127.0.0.75"], ["d2", "102", S.direct.domain, S.direct.pw[1], "127.0.0.76"], ["c1", "101", S.company.domain, S.company.pw, "127.0.0.77"]])
    reg.push((await phones.send({ cmd: "phone", name, ip, user, domain: d, password, mode: "answer" })).status);
  check("the phones register", reg.every((x) => x === "200"), reg.join());

  // Calls that cost: several at once, seconds that only add up to a minute together.
  const open = [];
  for (const [who, to] of [["d1", "021234567"], ["d1", "031234567"], ["d1", "041234567"], ["d1", "0501234567"], ["d1", "0521234567"], ["d1", "00442071234567"], ["c1", "0501234567"], ["c1", "021234567"]]) open.push(await call(who, to, true));
  check("eight outside calls at once", open.every((c) => c.status === "200"), open.map((c) => c.status).join());
  await sleep(17000);
  for (const c of open.slice(0, 7)) (await bye(c), await sleep(700));
  // A call under way while the app restarts.
  ssh("sudo systemctl restart qpbx");
  for (let i = 0; i < 60; i++) {
    if (ssh("sudo curl -s http://127.0.0.1:4000/health || true").includes('"ok"')) break;
    await sleep(1000);
  }
  await sleep(20000);
  await bye(open[7]);
  await sleep(3000);

  // A ring group of a phone and a mobile: the phone answers (free), then the mobile.
  await mode("C", "ring");
  const desk = await call("d1", "600", true);
  await sleep(6000);
  await bye(desk);
  await mode("C", "answer");
  await mode("d2", "ring");
  const mobile = await call("d1", "600", true);
  await sleep(6000);
  await bye(mobile);
  await mode("d2", "answer");
  check("a ring group's phone, then its mobile, answer", desk.status === "200" && mobile.status === "200", `${desk.status} ${mobile.status}`);

  // Calls that cost nothing.
  const free = [await call("d1", "102"), await call("C", "0" + did.slice(4)), await call("d1", "100")];
  await mode("C", "busy");
  const busy = await call("d1", "0501234567");
  check("inside, incoming and emergency calls; one busy", free.every((c) => c.status === "200") && busy.status !== "200", free.map((c) => c.status) + " " + busy.status);
  await sleep(8000); // the call records are stored

  const records = rpc(`import Ecto.Query
rows = QPBX.Repo.all(from c in QPBX.Telephony.Cdr, where: c.tenant_id in ^["${S.direct.id}", "${S.company.id}"] and c.leg == "b" and not is_nil(c.trunk_id) and c.billsec > 0 and c.destination != "100", select: map(c, [:tenant_id, :destination, :billsec]))
IO.puts("JSON" <> Jason.encode!(rows))`);
  const of = (t) => records.filter((r) => r.tenant_id === t.id);
  check("the records have the nine answered calls to the carrier", records.length === 9, records.map((r) => `${r.destination} ${r.billsec}s`).join(", "));

  const days = rpc(`import Ecto.Query
:ok = QPBX.Billing.Day.record()
mine = from d in "billing_days", where: like(d.tenant_name, "bl-%")
rows = QPBX.Repo.all(from d in mine, select: {d.tenant_name, d.seconds})
QPBX.Repo.update_all(mine, set: [day: ~D[${month}-10]])
IO.puts("JSON" <> Jason.encode!(Map.new(rows)))`);
  const want = { direct: expected(of(S.direct)), company: expected(of(S.company)) };
  check("a direct company's talk time is the records', to the second", same(days["bl-direct"], want.direct.seconds), `${JSON.stringify(days["bl-direct"])} records ${JSON.stringify(want.direct.seconds)}`);
  check("a reseller's company's too, a call through an app restart included", same(days["bl-company"], want.company.seconds), `${JSON.stringify(days["bl-company"])} records ${JSON.stringify(want.company.seconds)}`);

  const link = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.create_platform_admin("bl-${run}@${domain}", "Lab")'`).trim().split("\n").pop();
  const page = await setUpAccount(browser, link, portal, "bl-password-" + run);
  rpc(`{:ok, _} = QPBX.Core.accept_terms(QPBX.Repo.get_by!(QPBX.Core.PlatformAdmin, email: "bl-${run}@${domain}")); IO.puts("JSON1")`);

  const early = await api(page, "POST", "/v1/billing/statements/draft", S.key, { month: now.toISOString().slice(0, 10) });
  const made = await api(page, "POST", "/v1/billing/statements/draft", S.key, { month: month + "-01" });
  check("the API works out last month, not one still running", early.status === 422 && made.status === 204, `${early.status} ${made.status}`);
  const list = await api(page, "GET", `/v1/billing/statements?month=${month}-01&limit=100`, S.key);
  const direct = list.body.data.find((s) => s.tenant_id === S.direct.id);
  const reseller = list.body.data.find((s) => s.reseller_id === S.reseller);
  check("the direct company's lines and total", same(linesOf(direct), want.direct.lines) && cents(Number(direct.total)) === want.direct.total, `${JSON.stringify(linesOf(direct))} want ${JSON.stringify(want.direct.lines)}, ${direct.total}`);
  const off = Math.round((want.company.total * DISCOUNT) / 100 + 1e-6);
  check("the reseller's, its discount taken off", same(linesOf(reseller), want.company.lines) && cents(Number(reseller.total)) === want.company.total - off, `${JSON.stringify(linesOf(reseller))} want ${JSON.stringify(want.company.lines)}, -${reseller.discount}, ${reseller.total}`);

  const none = await api(page, "GET", "/v1/billing/statements", S.rkey);
  const ok = [];
  for (const s of [direct, reseller]) ok.push((await api(page, "POST", `/v1/billing/statements/${s.id}/approve`, S.key)).body?.data);
  check("approved through the API, one number after the other", ok[0]?.status === "approved" && ok[1]?.number === ok[0].number + 1, ok.map((s) => s?.number).join());
  const theirs = await api(page, "GET", "/v1/billing/statements", S.rkey);
  check("the reseller's key sees its own, once approved", none.body.data.length === 0 && theirs.body.data.map((s) => s.id).join() === reseller.id, `${none.body.data.length} ${theirs.body.data.length}`);

  const rows = await csv(page, "/platform/billing/statements/export?month=" + month);
  const sum = (n) => rows.filter((r) => Number(r.number) === n).reduce((x, r) => x + cents(Math.abs(Number(r.amount))) * Math.sign(Number(r.amount)), 0);
  check("the CSV's rows add up to each total", sum(ok[0].number) === want.direct.total && sum(ok[1].number) === want.company.total - off, `${sum(ok[0].number)} ${sum(ok[1].number)} cents`);
  await page.goto(`${portal}/platform/billing/statements/${direct.id}`, { waitUntil: "networkidle0" });
  check("the page shows the same total", (await page.$eval("main", (e) => e.textContent)).includes(`${direct.total} EUR`), direct.total);
} finally {
  phones.kill();
  await browser.close();
  rpc(`${cleanup}
{:ok, _} = Core.update_platform_settings(%{billing_currency: ${S.had ? `"${S.had}"` : "nil"}}, a)
IO.puts("JSON1")`);
  dropPlatformAdmins(ssh, "bl-");
}
process.exit(done());

// Lab check (#9, G-8): an existing installation becomes the first cell of a new directory, with a real browser and a
// call that goes on.
//   node lab/done-when/directory-first-cell.mjs <directory-ip> <cell-a-ip> <cell-b-ip>
// The three servers of lab/done-when/directory.mjs, the directory new and empty (a fresh installation), cell a in no
// directory (cell b only has to be up). Cell a gets a plan with prices, two resellers with companies (one reseller's
// admin with a password, a second factor and an API key) and a direct company. The directory is refused while it has a
// plan; "no" changes nothing; the move is cut mid-upload, then with its answer lost, while two phones are on a call;
// then what moved, the admin's account before and after they set up on the directory, and who bills the month.
// About 6 minutes.
import { execFile } from "node:child_process";
import {
  dir, a, run, password, check, done, actor, json, cli, link, until, MINUTE, company, browser, csp, eq, fresh, text,
  press, open, phones, mayTry, platformAdmin, openCell, goOn, key, v1, status, platform, cleanUp,
} from "./directory-lab.mjs";
import { fill, submit, totp, nextWindow, setUpAccount, sipuaOn, sleep, sshArgs } from "./lib.mjs";

const newPassword = password + "-dir";
const later = (server, command) => new Promise((resolve) => execFile("ssh", [...sshArgs, "debian@" + server.ip, command], { encoding: "utf8", timeout: 120000 }, (e, out, err) => resolve((out + err).trim())));
const join = (answer) => "sudo /usr/local/sbin/qpbx rpc 'QPBX.Release.directory_join(\"" + dir.url + "\"" + (answer ?? "") + ")'";
const invite = () => dir.ssh("sudo /usr/local/sbin/qpbx rpc 'QPBX.Release.directory_invite(\"a\", \"" + a.url + "\", :first_cell)'").trim();
const status_ = () => cli(a, "directory_status()");
const shown = () => status_().replace(/\s+/g, " ").slice(0, 160);
const counts = (s) => s.rpc(json("%{plans: length(QPBX.Core.list_plans()), resellers: length(QPBX.Core.list_resellers()), admins: QPBX.Repo.aggregate(QPBX.Core.ResellerAdmin, :count)}"));
const empty = () => Object.values(counts(dir)).every((n) => n === 0);
const ids = (s) => s.rpc(json(`%{plans: Enum.sort(Enum.map(QPBX.Core.list_plans(), & &1.id)), resellers: Enum.sort(for {r, _} <- QPBX.Core.list_resellers(), do: r.id), admins: Enum.sort(Enum.map(QPBX.Repo.all(QPBX.Core.ResellerAdmin), & &1.id)),
  prices: Enum.sort(for p <- QPBX.Core.list_plans(), x = QPBX.Billing.prices(p), x.monthly != nil, do: "#{p.id} #{x.monthly}")}`));
const changes = (s, planId) => s.rpc(json(`case QPBX.Core.update_plan(QPBX.Core.get_plan!("${planId}"), %{max_extensions: ${100 + Math.floor(Math.random() * 800)}}, ${actor}) do {:ok, _} -> "ok"; {:error, e} -> inspect(e) end`));
const channels = () => a.rpc(json('elem(QPBX.Telephony.ESL.Connection.api("127.0.0.1", "show channels count"), 1)')).trim();
const table = (chains) => dir.ssh("sudo nft add table inet labcut; " + chains.map(([hook, rule]) => "sudo nft 'add chain inet labcut " + hook + " { type filter hook " + hook + " priority -100; }'; sudo nft add rule inet labcut " + hook + " " + rule + " drop").join("; "));
const cut = (rule) => table([["input", "ip saddr " + a.ip + " tcp dport 443 " + rule], ...(rule ? [] : [["output", "ip daddr " + a.ip + " tcp sport 443"]])]);
const mend = () => dir.ssh("sudo nft delete table inet labcut 2>/dev/null || true");
const signInAt = async (server, email, secret, pw) => {
  await nextWindow();
  const page = await fresh();
  await open(page, server, "/reseller/login");
  await fill(page, { "login[email]": email, "login[password]": pw });
  await submit(page, "#login-form");
  if (await page.$("#totp-form")) { await fill(page, { "totp[code]": totp(secret) }); await submit(page, "#totp-form"); }
  return { page, url: page.url(), ok: !/login|2fa/.test(new URL(page.url()).pathname) };
};

try {
  // ---- Cell a as a normal installation
  if (status_() !== "in no directory") cli(a, "directory_leave()");
  cleanUp(a);
  mend();
  a.rpc(`for {r, 0} <- QPBX.Core.list_resellers(), do: QPBX.Notify.delete_reseller(r, ${actor})
${json("1")}`);
  const own = a.rpc(`
{:ok, _} = QPBX.Core.update_platform_settings(%{billing_currency: "EUR"}, ${actor})
{:ok, p} = QPBX.Core.create_plan(%{name: "dp own ${run}", allowed_destination_classes: ["local", "mobile"]}, ${actor})
{:ok, _} = QPBX.Billing.put_prices(p, %{monthly: "40", included_extensions: 1, extension_price: "3", included_minutes: 10, included_classes: ["local"], minute_prices: %{"local" => "0.02", "mobile" => "0.09"}}, ${actor})
png = fn -> <<0x89, "PNG", 13, 10, 26, 10>> <> :crypto.strong_rand_bytes(500_000) end
ids = for n <- ["r1", "r2"] do
  {:ok, r} = QPBX.Core.create_reseller(%{name: "Dp #{n}", slug: "dp-#{n}-${run}", plan_ids: [p.id]}, ${actor})
  {:ok, r} = QPBX.Core.update_reseller_brand(r, %{product_name: "Brand #{n}", smtp_host: "mail.example.com", smtp_port: 587, mail_from: "#{n}@example.com", smtp_password: "lab-#{n}-${run}"}, ${actor})
  {:ok, r} = QPBX.Core.finish_reseller_onboarding(r, ${actor})
  {:ok, r} = QPBX.Notify.put_brand_logo(r, "light", png.(), ${actor})
  {:ok, r} = QPBX.Notify.put_brand_logo(r, "dark", png.(), ${actor})
  {:ok, _} = QPBX.Billing.put_discount(r, "5", ${actor})
  {:ok, _} = QPBX.Core.create_reseller_admin(r, %{name: "Admin #{n}", email: "dp-#{n}-${run}@r.test"}, ${actor})
  r.id
end
${json("%{plan: p.id, r: ids}")}`);
  const cos = [company(a, "dp-co1-" + run, own.plan, own.r[0]), company(a, "dp-co2-" + run, own.plan, own.r[1]), company(a, "dp-co3-" + run, own.plan)];
  const radminMail = "dp-r1-" + run + "@r.test";
  mayTry();
  const radmin = await setUpAccount(browser, link(a, 'setup_link("' + radminMail + '")'), a.url, password);
  const rkey = key(a, '%QPBX.Core.Scope{kind: :reseller, reseller_id: "' + own.r[0] + '"}');
  const withKey = () => status(v1(a, rkey, "GET", "/extensions", {}, cos[0].id));
  const before = ids(a);
  check("cell a: a plan with prices, two resellers with companies, an admin with a second factor, an API key that works", before.resellers.length >= 2 && !!radmin.totpSecret && withKey() === "200", JSON.stringify(counts(a)) + " key " + withKey());
  // The month up to today, as the nightly job would have recorded it.
  a.rpc(`:ok = QPBX.Billing.Day.record()
QPBX.Repo.query!("INSERT INTO billing_days (tenant_id, day, tenant_name, reseller_id, reseller_name, plan_id, extensions, suspended, seconds, own, billed) SELECT tenant_id, g::date, tenant_name, reseller_id, reseller_name, plan_id, extensions, suspended, seconds, own, billed FROM billing_days, generate_series(date_trunc('month', day), day - 1, '1 day') g WHERE day = current_date ON CONFLICT DO NOTHING")
${json("1")}`);

  // ---- Two phones on a call
  a.rpc('QPBX.Telephony.ESL.Connection.api("127.0.0.1", "hupall");' + json("1")); // what a stopped run left
  a.ssh("pkill -f '[q]pbx-sipua' || true");
  await sleep(9000);
  const ua = sipuaOn(a.ip);
  phones.push(ua);
  for (const [n, ip] of [["101", "127.0.0.81"], ["102", "127.0.0.82"]]) await ua.send({ cmd: "phone", name: "p" + n, ip, user: n + "-desk", domain: cos[0].domain, password: cos[0].pw[n] });
  const held = await ua.send({ cmd: "call", from: "p101", to: "102", hold: true, wait: 12 });
  const during = channels();
  check("two phones of a company are on a call", held.status === "200" && /^2 total/m.test(during), held.status + ", " + during);

  // ---- A directory that has a plan
  dir.rpc(`{:ok, _} = QPBX.Core.create_plan(%{name: "dp there ${run}", allowed_destination_classes: ["local"]}, ${actor})
${json("1")}`);
  const refusal = invite();
  check("a directory that already has a plan refuses to invite a first cell", /only a new directory takes a first cell.*plans: 1/.test(refusal), refusal.slice(0, 160));
  const dropPlan = () => dir.rpc(`for p <- QPBX.Core.list_plans(), do: QPBX.Repo.delete!(p)
${json("1")}`);
  dropPlan();

  // ---- No
  const token = invite().split("\n").pop();
  const wasA = counts(a), wasIds = ids(a);
  const no = a.ssh("printf '%s\\nno\\n' '" + token + "' | " + join());
  check("answering no changes nothing, on either side", /nothing was handed up/.test(no) && status_() === "in no directory" && eq(counts(a), wasA) && eq(ids(a), wasIds) && empty() && changes(a, own.plan) === "ok" && /invited until/.test(cli(dir, "directory_cells()")), no.replace(/\s+/g, " ").slice(-240));

  // ---- Joined, and the directory is not new any more
  dir.rpc(`{:ok, _} = QPBX.Core.create_plan(%{name: "dp there2 ${run}", allowed_destination_classes: ["local"]}, ${actor})
${json("1")}`);
  const late = a.ssh("echo '" + token + "' | " + join(", :yes"));
  check("a plan made after the invitation: joined, nothing moved, the cell changes its settings", /not new any more/.test(late) && eq(counts(dir).resellers, 0) && changes(a, own.plan) === "ok" && !status_().includes("in no directory"), late.replace(/\s+/g, " ").slice(-260));
  dropPlan();

  // ---- Cut in the middle of the upload (the command asks for no token now)
  cut("quota over 1 mbytes");
  let t = Date.now();
  const mid = await later(a, join(", :yes"));
  const cutAfter = Math.round((Date.now() - t) / 1000);
  const dropped = dir.ssh("sudo nft list table inet labcut").match(/quota .*/)?.[0];
  mend();
  check("the directory's network cut mid-upload: the command says so, nothing moved", /Run the same command again/.test(mid) && empty() && eq(ids(a), wasIds) && changes(a, own.plan) === "ok", cutAfter + " s; " + dropped + "; " + mid.replace(/\s+/g, " ").slice(-220));
  check("the call is still up", channels() === during, channels());

  // ---- Run again; the answer is lost
  dir.rpc(`spawn(fn -> QPBX.Repo.transaction(fn -> QPBX.Repo.query!("LOCK TABLE number_rules IN ACCESS EXCLUSIVE MODE"); Process.sleep(12_000) end, timeout: 60_000) end)
${json("1")}`);
  t = Date.now();
  const second = later(a, join(", :yes"));
  await sleep(7000);
  cut("");
  const lost = await second;
  const lostAfter = Math.round((Date.now() - t) / 1000);
  mend();
  check("cut after the upload: the directory has it all, the cell is told to run it again", /Run the same command again/.test(lost) && counts(dir).resellers === wasIds.resellers.length, lostAfter + " s; " + lost.replace(/\s+/g, " ").slice(-220));
  const copied = await until(() => /settings copied\t2/.test(status_()), 2 * MINUTE);
  check("the cell takes the copy by itself, the directory's network back", copied, copied + " s; " + shown());
  const again = a.ssh(join());
  check("the same command once more says it is done", /handed up before/.test(again), again.slice(-200));

  // ---- What moved
  check("the call lived through the move", channels() === during, channels());
  const bye = await ua.send({ cmd: "bye", dialog: held.dialog });
  const next = await ua.send({ cmd: "call", from: "p102", to: "101", hold: true, wait: 12 });
  check("it hangs up normally and a new call works, the phones not having registered again", bye.status === "200" && next.status === "200", "bye " + bye.status + ", new call " + next.status);
  if (next.status === "200") await ua.send({ cmd: "bye", dialog: next.dialog });
  const [ia, id] = [ids(a), ids(dir)];
  check("plans, prices, resellers and their admins are on the directory with the same ids", eq(ia, id) && eq(ia, wasIds), JSON.stringify({ plans: id.plans.length, prices: id.prices.length, resellers: id.resellers.length, admins: id.admins.length }));
  const brand = (s) => s.rpc(json(`for {r, _} <- QPBX.Core.list_resellers(), r.slug =~ "${run}" do %{slug: r.slug, brand: r.product_name, host: r.smtp_host, pw: r.smtp_password, logos: for(x <- ["light", "dark"], do: (case QPBX.Notify.brand_logo(r, x) do {:ok, _, b} -> Base.encode16(:crypto.hash(:sha256, b)); e -> inspect(e) end))} end |> Enum.sort_by(& &1.slug)`));
  check("brands, mail passwords and logos are the same on both", eq(brand(a), brand(dir)) && brand(dir).length === 2 && brand(dir)[0].pw === "lab-r1-" + run);
  const refused = [changes(a, own.plan), a.rpc(json(`inspect(QPBX.Billing.put_prices(QPBX.Core.get_plan!("${own.plan}"), %{monthly: "1"}, ${actor}))`)), a.rpc(json(`inspect(QPBX.Core.update_reseller_brand(QPBX.Core.get_reseller!("${own.r[0]}"), %{product_name: "x"}, ${actor}))`))];
  check("they are read-only in the cell", refused.every((r) => r.includes(":directory")), refused.join(" | "));
  const boss = await platformAdmin(a, "local");
  await open(boss, a, "/platform/limits");
  check("and its pages say so", await boss.evaluate(() => !!document.querySelector("#limits-form fieldset")?.disabled), (await text(boss, "main")).slice(0, 160));

  // ---- The reseller's admin, before setting up on the directory
  const old = await signInAt(a, radminMail, radmin.totpSecret, password);
  check("the admin still signs in at the cell with the old password and code, the API key goes on", old.ok && withKey() === "200", old.url.replace(a.url, "") + ", key " + withKey());
  const mails = () => dir.rpc(json(`QPBX.Repo.query!("select count(*) from oban_jobs where queue = 'notify' and args::text like '%${run}@r.test%'").rows |> hd |> hd`));
  check("nobody was mailed by the move", mails() === 0, mails() + " jobs");
  const chief = await platformAdmin(dir, "boss");
  await open(chief, dir, "/platform/resellers/" + own.r[0]);
  await press(chief, "#send-setup-links");
  await sleep(2500);
  check("the directory's reseller page sends the setup links", mails() >= 1, mails() + " job(s); " + (await text(chief, "[role=alert]")).slice(0, 100));
  const atDir = await setUpAccount(browser, link(dir, 'setup_link("' + radminMail + '")'), dir.url, newPassword);
  t = Date.now();
  const gone = await until(() => a.rpc(json(`(fn x -> x.hashed_password == nil and x.totp_secret == nil and x.from_directory end).(QPBX.Repo.get_by!(QPBX.Core.ResellerAdmin, email: "${radminMail}"))`)), 150);
  check("within about two minutes the account in the cell loses password and second factor", gone && gone <= 130, gone + " s");
  await old.page.reload({ waitUntil: "networkidle0" });
  check("the session begun with them ends", /login/.test(old.page.url()), old.page.url().replace(a.url, ""));
  const stale = await signInAt(a, radminMail, radmin.totpSecret, password);
  check("the old password no longer works in the cell", !stale.ok, stale.url.replace(a.url, "") + " " + (await text(stale.page, "[role=alert]")).slice(0, 80));
  mayTry();
  await open(atDir, dir, "/reseller");
  await openCell(atDir, "/reseller", "a");
  await goOn(atDir);
  check("entering the cell from the directory works, the API key still goes on", atDir.url().startsWith(a.url) && !/login|enter/.test(atDir.url()) && withKey() === "200", atDir.url().replace(a.url, "") + ", key " + withKey());
  check("directory_status names no admin the directory lacks", /admins the directory does not have\t0/.test(status_()), shown());

  // ---- The month of the move
  const month = new Date().toISOString().slice(0, 8) + "01";
  const nextMonth = new Date(Date.UTC(+month.slice(0, 4), +month.slice(5, 7), 5)).toISOString().slice(0, 10);
  a.rpc(':ok = QPBX.Billing.Day.record();' + json("1"));
  const mine = a.rpc(json(`Enum.sort(QPBX.Repo.all(QPBX.Billing.Handover.own(~D[${month}])))`));
  const wanted = cos.map((c) => c.id);
  check("the cell keeps the month of the move for its companies", wanted.every((c) => mine.includes(c)), mine.length + " companies own, since " + a.rpc(json("QPBX.Billing.Handover.since()")));
  const drafted = a.rpc(`r = QPBX.Billing.Statements.draft(~D[${month}], nil, ~U[${nextMonth} 06:00:00Z])
import Ecto.Query
${json(`%{r: inspect(r, limit: 3) |> String.slice(0, 80), companies: for(s <- QPBX.Repo.all(from s in QPBX.Billing.Statement, where: s.month == ^~D[${month}]), x <- s.sections, do: x.tenant_id)}`)}`);
  check("and drafts it itself, with all three", wanted.every((c) => drafted.companies.includes(c)), drafted.companies.length + " companies on its drafts");
  dir.rpc(`:ok = QPBX.Directory.BillingDays.collect(~D[${nextMonth}])
r = QPBX.Billing.Statements.draft(~D[${month}], nil, ~U[${nextMonth} 06:00:00Z])
${json("inspect(r, limit: 3)")}`);
  const theirs = dir.rpc(`import Ecto.Query
${json(`for(s <- QPBX.Repo.all(from s in QPBX.Billing.Statement, where: s.month == ^~D[${month}]), x <- s.sections, do: x.tenant_id)`)}`);
  check("the directory bills none of them for that month", wanted.every((c) => !theirs.includes(c)), theirs.length + " companies on its drafts");
  a.rpc(`QPBX.Repo.query!("delete from billing_statements where status != 'approved'")
${json("1")}`);
  check("no page broke its content security policy", csp.length === 0, csp.slice(0, 2).join(" | "));
} finally {
  mend();
  for (const p of phones) p.kill();
  await browser.close();
}
process.exit(done());

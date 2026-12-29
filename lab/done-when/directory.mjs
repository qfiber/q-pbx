// Lab check (#9, G-4 and G-5): a directory and two cells, with a real browser.
//   node lab/done-when/directory.mjs <directory-ip> <cell-a-ip> <cell-b-ip>
// Three servers set up by the playbook, the directory with qpbx_roles: [directory], none joined yet, that find
// and trust each other's portal.<domain> (names in /etc/hosts, a common test CA). What an earlier run left is
// taken back first. Cell b first gets a premium prefix the directory lacks (which has another: an empty list
// there takes nothing away). Both join; a company's name is in one cell only; an email leads from the
// directory to its cell, where the person signs in, an unknown one always to the same cell; a reseller's admin
// signs in on the directory itself (directory-passes.mjs goes on into the cells); cell b refuses the directory's settings, saying why, stays editable and keeps the prefix premium until the directory has it; then
// plans and limits are copied and read-only; with the directory down people sign in at their cell, and only a
// new company waits; cell b leaves, stops trusting the directory and changes its own settings again.
import puppeteer from "puppeteer-core";
import { fill, reporter, rpcVia, setUpAccount, sleep, sshTo, submit, totp } from "./lib.mjs";

const [dir, a, b] = process.argv.slice(2).map((ip) => {
  const ssh = sshTo(ip);
  const host = ssh("sudo grep -h ^PHX_HOST= /etc/qpbx/*.env").trim().split("=")[1];
  return { ip, ssh, rpc: rpcVia(ssh), host, url: `https://${host}` };
});
const run = Date.now().toString(36);
const [gold, own] = ["Gold " + run, "Cell b " + run];
const password = "dir-password-" + run;
const { check, done } = reporter();
const actor = '{:system, "lab"}';
const platform = "%QPBX.Core.Scope{kind: :platform}";
const cli = (server, code) => server.ssh(`sudo /usr/local/sbin/qpbx rpc 'QPBX.Release.${code}'`).trim();
const until = async (what, seconds = 90) => {
  for (let i = 0; i < seconds / 3; i++) { if (what()) return true; await sleep(3000); }
  return false;
};
const company = (cell, name) => cell.rpc(`
r = QPBX.Core.create_tenant(%{name: "${name}", slug: "${name}", timezone: "Asia/Jerusalem", locale: "en", plan_id: Enum.find(QPBX.Core.list_plans(), &String.starts_with?(&1.name, "Cell ") && String.ends_with?(&1.name, "${run}")).id}, ${actor})
IO.puts("JSON" <> Jason.encode!(case r do {:ok, t} -> %{id: t.id}; {:error, cs} -> %{error: inspect(cs.errors)} end))`);
const person = (cell, id, email) => cell.rpc(`
{:ok, u} = QPBX.Core.create_user(QPBX.Core.get_tenant!("${id}"), %{email: "${email}", name: "Dana"}, "tenant_admin", ${actor})
IO.puts("JSON" <> Jason.encode!(u.email))`);
const plan = (server, name) => server.rpc(`
{:ok, p} = QPBX.Core.create_plan(%{name: "${name}", allowed_destination_classes: ["local", "mobile"]}, ${actor})
IO.puts("JSON" <> Jason.encode!(p.name))`);
const state = (cell) => cell.rpc(`
m = QPBX.Directory.membership()
p = Enum.find_value(QPBX.Core.list_number_classes(), &(&1.prefix == "+972199" && &1.class))
IO.puts("JSON" <> Jason.encode!(%{error: m && m.settings_error, refused: m && m.settings_refused, at: m && m.settings_at, prefix: p,
  plans: Enum.map(QPBX.Core.list_plans(), & &1.name), hours: QPBX.Core.platform_limits().session_hours, managed: QPBX.Directory.managed_by()}))`);
const prefix = (server, prefix, cls) => server.rpc(`
{:ok, _} = QPBX.Core.create_number_class(${platform}, %{prefix: "${prefix}", class: "${cls}"}, ${actor})
IO.puts("JSON1")`);
const cleanUp = (server) => server.rpc(`
for c <- QPBX.Core.list_number_classes(), c.prefix in ["+972199", "+972188"], do: QPBX.Core.delete_number_class(${platform}, c.id, ${actor})
for {%{slug: "dm-" <> _} = r, 0} <- QPBX.Core.list_resellers(), do: QPBX.Notify.delete_reseller(r, ${actor})
IO.puts("JSON1")`);
const link = (server, code) => server.ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.${code}'`).trim().split("\n").pop();

const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: ["--host-resolver-rules=" + [dir, a, b].map((s) => `MAP ${s.host} ${s.ip}`).join(","), "--ignore-certificate-errors"],
});
const fresh = async () => (await browser.createBrowserContext()).newPage();
// The directory's page asks for the email and leads on; where the browser ends.
const ask = async (email) => {
  const page = await fresh();
  await page.goto(dir.url + "/login", { waitUntil: "networkidle0" });
  await fill(page, { "login[email]": email });
  await submit(page, "#find-cell-form");
  await page.waitForSelector("#login-form", { timeout: 20000 });
  return page;
};
const signIn = async (page, secret) => {
  await page.type('[name="login[password]"]', password);
  await submit(page, "#login-form");
  await fill(page, { "totp[code]": totp(secret) });
  await submit(page, "#totp-form");
  return page.url();
};
const openLimits = async (page, cell) => {
  await page.goto(cell.url + "/platform/limits", { waitUntil: "networkidle0" });
  return page.evaluate(() => ({ locked: !!document.querySelector("#limits-form fieldset")?.disabled, refusal: document.querySelector("#directory-refused")?.textContent ?? "" }));
};

try {
  for (const cell of [a, b]) if (cli(cell, "directory_status()") !== "in no directory") cli(cell, "directory_leave()");
  for (const name of ["a", "b"]) if (cli(dir, "directory_cells()").match(new RegExp(`^${name}\\t`, "m"))) { cli(dir, `directory_remove("${name}")`); cli(dir, `directory_release("${name}")`); }
  for (const server of [dir, a, b]) cleanUp(server);
  plan(a, "Cell a " + run); plan(b, own); prefix(b, "+972199", "premium"); prefix(dir, "+972188", "mobile");
  const one = company(a, `one-${run}`), two = company(b, `two-${run}`);
  const [ann, bob] = [person(a, one.id, `ann+${run}@one.test`), person(b, two.id, `bob-${run}@two.test`)];

  for (const [name, cell] of [["a", a], ["b", b]]) {
    const token = cli(dir, `directory_invite("${name}", "${cell.url}")`).split("\n").pop();
    cell.ssh(`echo '${token}' | sudo /usr/local/sbin/qpbx rpc 'QPBX.Release.directory_join("${dir.url}")'`);
  }
  check("both cells joined", (cli(dir, "directory_cells()").match(/\tjoined /g) ?? []).length === 2);
  const compared = () => [a, b].every((c) => !cli(c, "directory_status()").includes("names compared\tnever"));
  check("their names are compared", await until(compared));
  const twice = company(b, `one-${run}`);
  check("a company's name of one cell is refused in the other", /taken/.test(twice.error ?? ""), twice.error);

  const page = await setUpAccount(browser, link(a, `setup_link("${ann}")`), a.url, password);
  const p1 = await ask(ann);
  check("the directory leads a known email to its cell's own address", p1.url().startsWith(a.url + "/login"), p1.url());
  check("the email is filled in there, and not in the address", (await p1.$eval('[name="login[email]"]', (e) => e.value)) === ann && !p1.url().includes("one.test"));
  await sleep(31000); // a code works once
  const home = await signIn(p1, page.totpSecret);
  check("the person signs in there", home.startsWith(a.url) && !/login|2fa/.test(home), home);
  const p2 = await ask(bob);
  check("an email of the other cell leads there", p2.url().startsWith(b.url + "/login"), p2.url());
  const nobody = [];
  for (let i = 0; i < 2; i++) nobody.push(new URL((await ask(`nobody-${run}@none.test`)).url()).host);
  check("an email nobody has leads to a cell too, always the same", nobody[0] === nobody[1] && [a.host, b.host].includes(nobody[0]), nobody[0]);
  dir.rpc(`
{:ok, r} = QPBX.Core.create_reseller(%{name: "Dm", slug: "dm-${run}"}, ${actor})
{:ok, r} = QPBX.Core.finish_reseller_onboarding(r, ${actor})
{:ok, _} = QPBX.Core.create_reseller_admin(r, %{name: "Rita", email: "rita-${run}@r.test"}, ${actor})
IO.puts("JSON1")`);
  const rita = await setUpAccount(browser, link(dir, `setup_link("rita-${run}@r.test")`), dir.url, password);
  await rita.goto(dir.url + "/reseller", { waitUntil: "networkidle0" });
  check("a reseller's admin signs in on the directory", rita.url() === dir.url + "/reseller", rita.url());
  const p5 = await fresh();
  await p5.goto(a.url + "/reseller/login", { waitUntil: "networkidle0" });
  check("and a cell's reseller page leads there", (await p5.$eval("#on-directory", (e) => e.href)) === dir.url + "/reseller");

  plan(dir, gold);
  check("cell b refuses the directory's settings", await until(() => state(b).refused), state(b).error);
  let s = state(b);
  check("its prefix stays premium and nothing is copied", s.prefix === "premium" && !s.plans.includes(gold) && s.managed === null);
  check("the directory shows why", await until(() => cli(dir, "directory_cells()").includes("settings refused")));
  const admin = await setUpAccount(browser, link(b, `create_platform_admin("lab-${run}@two.test", "Lab")`), b.url, password);
  b.rpc(`{:ok, _} = QPBX.Core.accept_terms(QPBX.Repo.get_by!(QPBX.Core.PlatformAdmin, email: "lab-${run}@two.test")); IO.puts("JSON1")`);
  let seen = await openLimits(admin, b);
  check("its pages say so and can be changed", !seen.locked && seen.refusal.includes("+972199"));

  prefix(dir, "+972199", "premium");
  check("with the prefix on the directory, cell b takes them", await until(() => state(b).managed !== null));
  s = state(b);
  check("the plan is there, the prefix still premium, the cell's own plan kept", s.plans.includes(gold) && s.plans.includes(own) && s.prefix === "premium", s.plans.join(", "));
  seen = await openLimits(admin, b);
  check("its pages are read-only", seen.locked && !seen.refusal);
  const limit = (hours) => `IO.puts("JSON" <> Jason.encode!(case QPBX.Core.update_platform_limits(%{session_hours: ${hours}}, ${actor}) do {:ok, _} -> "ok"; {:error, e} -> inspect(e) end))`;
  check("a change in the cell is refused", b.rpc(limit(3)) === ":directory", b.rpc(limit(3)));
  const hours = s.hours === 7 ? 8 : 7;
  dir.rpc(limit(hours));
  check("a limit changed on the directory reaches both cells", await until(() => [a, b].every((c) => c.rpc('IO.puts("JSON" <> Jason.encode!(QPBX.Core.platform_limits().session_hours))') === hours)));

  dir.ssh("sudo systemctl stop nginx qpbx");
  const p3 = await fresh();
  await p3.goto(a.url + "/login", { waitUntil: "networkidle0" });
  await fill(p3, { "login[email]": ann });
  await sleep(31000);
  const again = await signIn(p3, page.totpSecret);
  check("with the directory down the person signs in at the cell", again.startsWith(a.url) && !/login|2fa/.test(again), again);
  const late = company(a, `late-${run}`);
  check("only a new company waits", /does not answer/.test(late.error ?? ""), late.error);
  dir.ssh("sudo systemctl start qpbx nginx");
  check("and is made once it is back", await until(() => company(a, `late-${run}`).id));

  const trusts = (cell) => cell.ssh("ls /etc/nginx/qpbx-directory* /etc/nginx/conf.d/*client-cert* 2>/dev/null; sudo grep -rl ssl_client_certificate /etc/nginx/ || true");
  const before = trusts(b);
  cli(b, "directory_leave()");
  await sleep(5000);
  check("cell b left: in no directory, its nginx changed", cli(b, "directory_status()") === "in no directory" && trusts(b) !== before && b.ssh("systemctl is-active nginx").trim() === "active");
  check("and it changes its own settings again, the copied ones kept", b.rpc(limit(5)) === "ok" && b.rpc('IO.puts("JSON" <> Jason.encode!(Enum.map(QPBX.Core.list_plans(), & &1.name)))').includes(gold));
  check("cell a goes on as before", !cli(a, "directory_status()").includes("in no directory") && a.rpc(limit(5)) === ":directory");
} finally {
  dir.ssh("sudo systemctl start qpbx nginx");
  await browser.close();
}
process.exit(done());

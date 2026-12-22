// R-5 and R-6 lab check: a reseller's brand and addresses in Chrome. The onboarding wizard (name,
// logo, own domain, the platform's mail kept); its certificate (`ownDomain` in lib.mjs); its
// sign-in page there under its name and logo; its companies' links and sign-in pages; the
// platform's pages and another reseller's admin refused there; back to the platform's brand. The
// throwaway resellers are removed after.
// usage: node lab/done-when/reseller-brand.mjs <vm-ip>   (screenshots into <lab>/work/reseller-brand)
import { mkdirSync } from "node:fs";
import { fileURLToPath } from "node:url";
import puppeteer from "puppeteer-core";
import { fill, lab, ownDomain, reporter, rpcVia, setUpAccount, shot, sleep, sshTo, submit } from "./lib.mjs";

const vm = process.argv[2];
const base = "https://portal.pbx.lab.test";
const run = Date.now().toString(36);
const own = `portal-${run}.acme.example`;
const password = "rb-password-" + run;
const shots = `${lab}/work/reseller-brand`;
mkdirSync(shots, { recursive: true });
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);
const cleanup = `alias QPBX.Core
a = {:system, "lab"}
for {r, _} <- Core.list_resellers(), String.starts_with?(r.slug, "rb-") do
  for t <- Core.reseller_tenants(r), do: QPBX.Telephony.delete_tenant(t, a)
  {:ok, _} = QPBX.Notify.delete_reseller(r, a)
end`;

const S = rpc(`${cleanup}
plan = hd(Core.list_plans())
[one, two] = for n <- ~w(one two) do
  {:ok, r} = Core.create_reseller(%{name: "Reseller " <> n, slug: "rb-" <> n <> "-${run}", plan_ids: [plan.id]}, a)
  {:ok, adm} = Core.create_reseller_admin(r, %{name: "Robin", email: "rb-" <> n <> "-${run}@x.test"}, a)
  %{id: r.id, email: adm.email, address: Core.reseller_default_address(r)}
end
{:ok, t} = Core.create_tenant(%{name: "Dental", slug: "rb-d-${run}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id, reseller_id: one.id}, a)
{:ok, u} = Core.create_user(t, %{email: "rb-d-${run}@x.test", name: "Dana"}, "tenant_admin", a)
IO.puts("JSON" <> Jason.encode!(%{one: one, two: two, domain: t.sip_domain, user: u.email}))`);
const link = (email) => ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${email}")'`).trim().split("\n").pop();
const cert = ownDomain(ssh, vm, own);

const { check, done } = reporter();
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.pbx.lab.test ${vm}, MAP *.acme.example ${vm}`, "--ignore-certificate-errors"],
});
const csp = [];
const watch = (page) => page.on("console", (m) => /Content Security Policy|Refused to/.test(m.text()) && csp.push(m.text()));
const text = (page, sel = "body") => page.$eval(sel, (e) => e.textContent.replace(/\s+/g, " ").trim());
const open = (page, url) => page.goto(url, { waitUntil: "networkidle0" });
const press = async (page, sel) => {
  await page.click(sel);
  await sleep(1200);
};
const save = "#brand-form button:not([type=button])";
// The pictures shown on a page that loaded, by the brand's address.
const logos = (page) => page.$$eval("img[src*='brand']", (is) => is.filter((i) => i.complete && i.naturalWidth > 0).length);

try {
  const page = watch(await setUpAccount(browser, link(S.one.email), base, password));
  await open(page, `${base}/reseller`);
  check("a new reseller starts in the wizard", page.url().includes("/reseller/welcome"), page.url());
  await fill(page, { "brand[product_name]": "Acme Voice", "brand[support_email]": "help@acme.example" });
  await press(page, save);
  await press(page, "#welcome-next");
  for (const theme of ["light", "dark"]) {
    const input = await page.$(`#logo-${theme}-form input[type=file]`);
    await input.uploadFile(fileURLToPath(new URL("../../priv/static/images/email-logo.png", import.meta.url)));
    await sleep(1000);
    await press(page, `#logo-${theme}-form button`);
  }
  check("both logos uploaded and shown", (await logos(page)) >= 2, String(await logos(page)));
  await shot(page, `${shots}/logo.png`, { width: 1280, height: 800 }, "light");
  await press(page, "#welcome-next");
  await fill(page, { "brand[portal_domain]": own });
  await press(page, save);
  check("the own domain saved, with its CNAME", (await text(page)).includes(`CNAME record for ${own} pointing to ${S.one.address}`));
  const issued = cert.issue();
  await sleep(4000);
  check(`its certificate (${issued ? "issued by the timer's job" : "self-signed"}) served`, cert.served(443));
  await press(page, "#check-dns");
  check("the wizard says where it points", /certificate is issued|No DNS record/.test(await text(page, "#dns-state")), await text(page, "#dns-state"));
  await press(page, "#welcome-next");
  await press(page, "#welcome-finish");
  check("finished, its home page opens", new URL(page.url()).pathname === "/reseller", page.url());

  const there = watch(await (await browser.createBrowserContext()).newPage());
  await open(there, `https://${own}/reseller/login`);
  check("its sign-in page there has its name and logo, not ours", (await logos(there)) > 0 && /Acme Voice/.test((await there.title()) + (await text(there))) && !/Q-PBX/.test(await there.title()), await there.title());
  await shot(there, `${shots}/login.png`, { width: 1280, height: 800 }, "light");
  check("the platform's sign-in is not there", (await there.goto(`https://${own}/platform/login`)).status() === 404);
  check("nor on its default address", (await there.goto(`https://${S.one.address}/platform/login`)).status() === 404 && (await there.goto(`https://${S.one.address}/reseller/login`)).status() === 200);

  await setUpAccount(browser, link(S.two.email), base, password);
  const signIn = async (email) => {
    const p = await (await browser.createBrowserContext()).newPage();
    await open(p, `https://${own}/reseller/login`);
    const names = await p.$$eval("#login-form input[type=email], #login-form input[type=password]", (es) => es.map((e) => e.name));
    await fill(p, { [names[0]]: email, [names[1]]: password });
    await submit(p, "#login-form");
    return new URL(p.url()).pathname;
  };
  const other = await signIn(S.two.email);
  const mine = await signIn(S.one.email);
  check("another reseller's admin cannot sign in there, its own can", other === "/reseller/login" && mine === "/2fa", `${other} ${mine}`);

  const url = link(S.user);
  check("its company's setup link goes there", url.startsWith(`https://${own}/setup/`), url.replace(/setup.*/, ""));
  const user = watch(await setUpAccount(browser, url, `https://${own}`, password));
  await open(user, `https://${own}/app`);
  check("the company's portal opens there under the brand", (await logos(user)) > 0 && !/Q-PBX/.test(await user.title()), await user.title());
  await shot(user, `${shots}/company.png`, { width: 1280, height: 800 }, "light");
  await open(there, `https://${S.domain}/login`);
  check("and its own address too", (await logos(there)) > 0);

  for (const step of ["name", "logo", "address"]) {
    await open(page, `${base}/reseller/welcome?step=${step}`);
    await press(page, "#use-platform");
  }
  await sleep(5000);
  cert.drop();
  await sleep(4000);
  await open(there, `https://${S.one.address}/reseller/login`);
  check("back to the platform's brand, its domain gone", (await logos(there)) === 0 && !cert.served(443));
  check("no CSP violations", csp.length === 0, csp.slice(0, 2).join(" | "));
} finally {
  await browser.close();
  rpc(`${cleanup}\nIO.puts("JSON1")`);
  cert.drop();
}
process.exit(done(shots));

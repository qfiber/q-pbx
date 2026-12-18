// #64 lab check: passkeys as the second factor, in Chrome with its virtual authenticators, through nginx.
//   node lab/done-when/passkeys.mjs <vm-ip>
// A throwaway company admin sets up their account on the company's own address with a passkey
// instead of the app (authenticator A), signs out and signs in with it on the portal's address
// (one passkey for the base domain). On "My account" they add a second (authenticator B) and
// remove A's; signed out, A is refused (the page names only B's key) and B signs in. The page
// shows no CSP violations.
import puppeteer from "puppeteer-core";
import { fill, reporter, rpcVia, savedRecoveryCodes, sshTo, submit } from "./lib.mjs";

const vm = process.argv[2] ?? "192.168.10.31";
const domain = "pbx.lab.test";
const run = Date.now().toString(36);
const slug = `pk-${run}`;
const password = "pk-password-" + run;
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);
const { check, done } = reporter();
const cleanup = `for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "pk-"), do: QPBX.Repo.delete!(t)`;

const S = rpc(`${cleanup}
a = {:system, "lab"}
{:ok, t} = QPBX.Core.create_tenant(%{name: "Passkey check", slug: "${slug}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(QPBX.Core.list_plans()).id}, a)
{:ok, _} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}, {:system, "lab"})
{:ok, u} = QPBX.Core.create_user(t, %{email: "${slug}@acme.test", name: "Dana"}, "tenant_admin", a)
IO.puts("JSON" <> Jason.encode!(%{email: u.email, id: u.id}))`);
const link = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${S.email}")'`).trim().split("\n").pop();
const state = () => rpc(`require Ecto.Query
u = QPBX.Core.get_user("${S.id}")
logins = QPBX.Repo.all(Ecto.Query.from(l in QPBX.Core.AuditLog, where: l.action == "account.login" and l.target_id == ^u.id, select: l.changes["method"]))
IO.puts("JSON" <> Jason.encode!(%{totp: QPBX.Core.totp_enabled?(u), passkeys: Enum.map(QPBX.Core.list_passkeys(u), & &1.name), codes: QPBX.Core.recovery_codes_left(u), logins: logins}))`);

const portal = `https://portal.${domain}`;
const company = `https://${slug}.${domain}`;
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});

const page = await (await browser.createBrowserContext()).newPage();
const csp = [];
page.on("console", (m) => /Content Security Policy|Refused to/.test(m.text()) && csp.push(m.text()));
const cdp = await page.createCDPSession();
await cdp.send("WebAuthn.enable");
const authenticator = async () =>
  (await cdp.send("WebAuthn.addVirtualAuthenticator", {
    options: { protocol: "ctap2", transport: "internal", hasResidentKey: true, hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true },
  })).authenticatorId;

const passkeyClick = async (id) => {
  await Promise.all([page.waitForNavigation({ waitUntil: "networkidle0" }).catch(() => null), page.click(id)]);
};
const signIn = async (base) => {
  await page.deleteCookie(...(await page.cookies()));
  await page.goto(`${base}/login`, { waitUntil: "networkidle0" });
  await fill(page, { "login[email]": S.email, "login[password]": password });
  await submit(page, "#login-form");
};

try {
  // Set up on the company's own address: a passkey instead of the app.
  const a = await authenticator();
  await page.goto(link.replace(/^https?:\/\/[^/]+/, company), { waitUntil: "networkidle0" });
  await fill(page, { "account[password]": password, "account[password_confirmation]": password });
  await submit(page, "#setup-form");
  await passkeyClick("#passkey-create");
  const codesShown = (await page.$("#recovery-form")) !== null;
  const codes = await savedRecoveryCodes(page);
  let s = state();
  check("set up with a passkey instead of the app; recovery codes shown and kept",
    codesShown && page.url().endsWith("/app") && !s.totp && s.passkeys.length === 1 && s.codes === 10, JSON.stringify(s));

  // Signed out; on the portal's address the same passkey signs in.
  await signIn(portal);
  const offered = (await page.$("#passkey-get")) !== null;
  await passkeyClick("#passkey-get");
  s = state();
  check("on the portal's address: password, then the passkey; signed in",
    offered && page.url() === `${portal}/app` && s.logins.includes("passkey"), `${page.url()} ${JSON.stringify(s.logins)}`);

  // My account: a second passkey (authenticator B), then A's removed.
  const aCreds = (await cdp.send("WebAuthn.getCredentials", { authenticatorId: a })).credentials;
  await cdp.send("WebAuthn.removeVirtualAuthenticator", { authenticatorId: a });
  const b = await authenticator();
  await page.goto(`${portal}/app/account`, { waitUntil: "networkidle0" });
  await page.waitForSelector("[data-phx-main].phx-connected");
  await page.click("#add-passkey-button");
  await page.waitForSelector("#add-passkey-form");
  // Passkey-only: a recovery code is the current code a change of second factor asks for.
  await fill(page, { "check[name]": "Laptop B", "check[current_password]": password, "check[current_code]": codes[0] });
  await page.click("#passkey-create");
  await page.waitForFunction(() => document.querySelector("#passkey-list")?.textContent.includes("Laptop B"), { timeout: 10000 }).catch(() => null);
  s = state();
  check("My account: a second passkey added after the password and a recovery code", s.passkeys.includes("Laptop B") && s.passkeys.length === 2, JSON.stringify(s.passkeys));

  const first = await page.$eval("#passkey-list li", (li) => li.id);
  await page.click(`#${first} button`);
  await page.waitForSelector("#remove-passkey-form");
  await fill(page, { "check[current_password]": password, "check[current_code]": codes[1] });
  await page.click("#remove-passkey");
  await page.waitForFunction(() => document.querySelectorAll("#passkey-list li").length === 1, { timeout: 10000 }).catch(() => null);
  s = state();
  check("the first passkey removed; the second stays", s.passkeys.length === 1 && s.passkeys[0] === "Laptop B", JSON.stringify(s.passkeys));

  // Only A in the browser: refused (the page asks for B's key only).
  const bCreds = (await cdp.send("WebAuthn.getCredentials", { authenticatorId: b })).credentials;
  await cdp.send("WebAuthn.removeVirtualAuthenticator", { authenticatorId: b });
  const a2 = await authenticator();
  for (const c of aCreds) await cdp.send("WebAuthn.addCredential", { authenticatorId: a2, credential: c });
  await signIn(portal);
  await page.click("#passkey-get");
  const refused = await page.waitForSelector("[data-passkey-error]:not([hidden])", { timeout: 15000 }).then(() => true, () => false);
  check("the removed passkey is refused; still on the second step", refused && page.url().endsWith("/2fa"), page.url());

  // B back in the browser: the same page signs in with it.
  await cdp.send("WebAuthn.removeVirtualAuthenticator", { authenticatorId: a2 });
  const b2 = await authenticator();
  for (const c of bCreds) await cdp.send("WebAuthn.addCredential", { authenticatorId: b2, credential: c });
  await passkeyClick("#passkey-get");
  check("the remaining passkey signs in", page.url() === `${portal}/app`, page.url());

  check("no CSP violations", csp.length === 0, csp.join(" | "));
} finally {
  await browser.close();
  rpc(`${cleanup}
IO.puts("JSON{}")`);
}
done();

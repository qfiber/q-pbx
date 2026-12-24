// #92 lab check: single sign-on with a real provider, Keycloak (lab/tools/keycloak.sh <backup-ip>
// first): an organization set up on its page, then people of a Keycloak realm signing in through
// Chrome, and its directory sync (SCIM) by the requests Entra ID and Okta send. Usage: node lab/done-when/sso.mjs <vm-ip> <backup-ip>
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import puppeteer from "puppeteer-core";
import { fill, lab, reporter, rpcVia, setUpAccount, sleep, sshTo } from "./lib.mjs";

const [vm, backup] = process.argv.slice(2);
const base = "https://portal.pbx.lab.test", run = Date.now().toString(36);
const { check, done } = reporter();
const ssh = sshTo(vm), rpc = rpcVia(ssh);
const env = Object.fromEntries(readFileSync(lab + "/keycloak.env", "utf8").trim().split("\n").map((l) => l.split("=")));
const kcUrl = env.KEYCLOAK_URL, realm = "lab-" + run, password = "sso-password-" + run;

// The realm, through Keycloak's admin API.
const curl = (args, input) =>
  execFileSync("curl", ["-sS", "--fail-with-body", "--cacert", lab + "/lab-ca/ca.pem", "--resolve", `keycloak.lab.test:8443:${backup}`, ...args], { input, encoding: "utf8" });
let token;
const login = () => {
  const form = new URLSearchParams({ grant_type: "password", client_id: "admin-cli", username: "admin", password: env.KEYCLOAK_ADMIN_PASSWORD });
  token = JSON.parse(curl(["-d", "@-", kcUrl + "/realms/master/protocol/openid-connect/token"], form.toString())).access_token;
};
const kc = (method, path, body) => {
  login();
  const out = curl(["-X", method, "-H", "Authorization: Bearer " + token, "-H", "Content-Type: application/json", ...(body ? ["-d", "@-"] : []), kcUrl + "/admin/realms" + path], body && JSON.stringify(body));
  return out && JSON.parse(out);
};
const person = (name, email, groups) => ({
  username: name, email, emailVerified: true, enabled: true, firstName: name, lastName: "Lab", groups,
  credentials: [{ type: "password", value: password, temporary: false }],
});
const secret = "client-" + run + "-" + Math.random().toString(36).slice(2);
kc("POST", "", {
  realm, enabled: true, groups: [{ name: "pbx-admins" }, { name: "pbx-users" }],
  clients: [{
    clientId: "q-pbx", secret, redirectUris: [base + "/sso/callback"], standardFlowEnabled: true,
    protocolMappers: [{
      name: "groups", protocol: "openid-connect", protocolMapper: "oidc-group-membership-mapper",
      config: { "claim.name": "groups", "full.path": "false", "id.token.claim": "true" },
    }],
  }],
  users: [
    person("dana", `dana-${run}@x.test`, ["pbx-admins"]), person("omar", `omar-${run}@x.test`, ["pbx-users"]),
    person("guest", `guest-${run}@x.test`, []), person("stranger", `s-${run}@other.test`, ["pbx-users"]),
  ],
});

ssh(`sudo sed -i '/keycloak.lab.test/d' /etc/hosts; echo '${backup} keycloak.lab.test' | sudo tee -a /etc/hosts >/dev/null`);
const cleanup = 'for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "sso-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})';
const S = rpc(cleanup + `
alias QPBX.Core
a = {:system, "lab"}
{:ok, t} = Core.create_tenant(%{name: "Dental", slug: "sso-${run}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}, a)
{:ok, u} = Core.create_user(t, %{email: "boss-${run}@x.test", name: "Boss"}, "tenant_admin", a)
IO.puts("JSON" <> Jason.encode!(%{id: t.id, email: u.email, slug: t.slug}))`);
const roles = () => rpc(`IO.puts("JSON" <> Jason.encode!(Map.new(QPBX.Core.list_tenant_users(%QPBX.Core.Scope{kind: :tenant, tenant_id: "${S.id}"}), &{hd(String.split(&1.email, "-")), QPBX.Core.User.role(&1)})))`);
const link = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${S.email}")'`).trim().split("\n").pop();
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome", headless: true,
  args: [`--host-resolver-rules=MAP *.pbx.lab.test ${vm}, MAP keycloak.lab.test ${backup}`, "--ignore-certificate-errors"],
});

// Signs in at Keycloak in a private window; the page the portal then shows.
const signIn = async (name) => {
  const page = await (await browser.createBrowserContext()).newPage();
  await page.goto(`${base}/sso/${S.slug}`, { waitUntil: "networkidle0" });
  await page.type("#username", name);
  await page.type("#password", password);
  await Promise.all([page.waitForNavigation({ waitUntil: "networkidle0" }), page.click("#kc-login")]);
  return page;
};
const where = (page) => new URL(page.url()).pathname;
const said = (page) => page.evaluate(() => [...document.querySelectorAll("#flash-error, [role=alert]")].map((e) => e.textContent.replace(/\s+/g, " ").trim())[0] || "");

try {
  const admin = await setUpAccount(browser, link, base, password);
  await admin.goto(base + "/app/single-sign-on", { waitUntil: "networkidle0" });
  await fill(admin, {
    "sso[issuer]": `${kcUrl}/realms/${realm}`, "sso[client_id]": "q-pbx", "sso[client_secret]": secret,
    "sso[email_domains]": "x.test", "sso[admin_groups]": "pbx-admins", "sso[user_groups]": "pbx-users",
  });
  await admin.click("#save-sso");
  await sleep(4000);
  check("the provider's address is accepted on the page", (await admin.$("#sso-link")) !== null, await said(admin));

  const dana = await signIn("dana");
  check("someone in the admin group signs in", where(dana).startsWith("/app"), where(dana) + " " + (await said(dana)));
  const omar = await signIn("omar");
  check("someone in the user group signs in", where(omar).startsWith("/app"), where(omar) + " " + (await said(omar)));
  const guest = await signIn("guest");
  check("someone in neither group is refused", where(guest) === "/login", await said(guest));
  const stranger = await signIn("stranger");
  check("an email outside the organization's domains is refused", where(stranger) === "/login", await said(stranger));
  const r = roles();
  check("each got the role of their group", r.dana === "tenant_admin" && r.omar === "tenant_user" && !r.guest && !r.s, JSON.stringify(r));

  // The directory: finds omar's account made at sign-in, then disables him.
  await admin.goto(base + "/app/single-sign-on", { waitUntil: "networkidle0" });
  await admin.click("#new-scim-token");
  await admin.waitForSelector("#scim-token-value");
  const scimToken = await admin.$eval("#scim-token-value", (e) => e.textContent.trim());
  const scimUrl = await admin.$eval("#scim-url", (e) => e.textContent.trim());
  const scim = (method, path, body) => {
    const out = execFileSync("curl", ["-sSk", "--resolve", `portal.pbx.lab.test:443:${vm}`, "-X", method, "-w", "\n%{http_code}", "-H", "Authorization: Bearer " + scimToken, "-H", "Content-Type: application/scim+json", ...(body ? ["-d", "@-"] : []), scimUrl + path], { input: body && JSON.stringify(body), encoding: "utf8" });
    const at = out.lastIndexOf("\n");
    return { status: +out.slice(at + 1), body: at > 0 ? JSON.parse(out.slice(0, at)) : null };
  };
  const omarMail = `omar-${run}@x.test`;
  const found = scim("GET", "/Users?filter=" + encodeURIComponent(`userName eq "${omarMail}"`));
  check("the directory finds an account made at sign-in", found.status === 200 && found.body.totalResults === 1, String(found.status));
  const id = found.body.Resources[0].id;
  const active = (value) => scim("PATCH", "/Users/" + id, { schemas: ["urn:ietf:params:scim:api:messages:2.0:PatchOp"], Operations: [{ op: "Replace", path: "active", value }] });
  const disabled = active("False");
  const from = Date.now();
  await omar.bringToFront();
  while (where(omar) !== "/login" && Date.now() - from < 15000) await sleep(100);
  check("disabled by the directory: his open page is signed out", disabled.body.active === false && where(omar) === "/login", `${where(omar)} after ${Date.now() - from} ms`);
  const refused = await signIn("omar");
  check("…and he cannot sign in, though the provider lets him", where(refused) === "/login", await said(refused));
  active("True");
  const made = scim("POST", "/Users", { userName: `new-${run}@x.test`, externalId: "n1", displayName: "New Person", active: true });
  check("a new person is added, without an admin's role", made.status === 201 && roles().new === "tenant_user", String(made.status));

  const client = kc("GET", `/${realm}/clients?clientId=q-pbx`)[0];
  kc("PUT", `/${realm}/clients/${client.id}`, { ...client, attributes: { ...client.attributes, "id.token.signed.response.alg": "ES256" } });
  const again = await signIn("omar");
  check("an ID token signed with ES256 works too", where(again).startsWith("/app"), where(again) + " " + (await said(again)));

  const user = kc("GET", `/${realm}/users?username=omar`)[0];
  kc("PUT", `/${realm}/users/${user.id}`, { ...user, enabled: false });
  const off = await signIn("omar");
  check("disabled at the provider: no new sign-in", new URL(off.url()).host.startsWith("keycloak"), off.url().split("?")[0]);
} finally {
  await browser.close();
  rpc(cleanup + '\nIO.puts("JSON1")');
  kc("DELETE", "/" + realm);
  ssh("sudo sed -i '/keycloak.lab.test/d' /etc/hosts");
}
process.exit(done());

// Lab check: the admin pages by address, through nginx, and a company portal on its own address.
//   node lab/done-when/admin-pages.mjs <vm-ip>
// A throwaway platform admin and company admin sign in (Chrome, from this machine); each portal's
// live page connects (the company's at <slug>.pbx.lab.test: the socket's origin check). "From
// elsewhere" is the server calling its own nginx on 127.0.0.1, an address on no list (this machine
// is inside the lab's management network, allowed for All). From there an "Admin pages" entry
// that leaves it out is refused. From here an address is allowed for admin pages; then from
// elsewhere the platform login, the platform admin's cookie and the platform key get 404 while the
// company's login answers; here the platform and company live pages still connect. The entry
// removed: open to all again.
import puppeteer from "puppeteer-core";
import { fill, reporter, sshTo, submit, totp, savedRecoveryCodes, dropPlatformAdmins } from "./lib.mjs";

const vm = process.argv[2] ?? "192.168.10.31";
const domain = "pbx.lab.test";
const run = Date.now().toString(36);
const slug = `adm-${run}`;
const password = "adm-password-" + run;
const ssh = sshTo(vm);
const rpc = (code) => JSON.parse(ssh(`sudo /usr/local/sbin/qpbx rpc '${code.replace(/'/g, "'\\''")}'`).match(/JSON(.*)$/m)[1]);
const { check, done } = reporter();
const cleanup = `
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "adm-"), do: QPBX.Repo.delete!(t)
for k <- QPBX.Repo.all(QPBX.Core.ApiKey), String.starts_with?(k.name, "adm-"), do: QPBX.Repo.delete!(k)
for e <- QPBX.Firewall.list_entries(level: "platform"), e.reason == "adm-lab", do: QPBX.Repo.delete!(e)
QPBX.Firewall.sync_now()`;

const S = rpc(`${cleanup}
a = {:system, "lab"}
{:ok, t} = QPBX.Core.create_tenant(%{name: "Admin check", slug: "${slug}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(QPBX.Core.list_plans()).id}, a)
{:ok, u} = QPBX.Core.create_user(t, %{email: "${slug}@acme.test", name: "Dana"}, "tenant_admin", a)
{:ok, _, key} = QPBX.Core.create_api_key(%QPBX.Core.Scope{kind: :platform}, %{name: "${slug}", scopes: ~w(read write admin)}, a)
IO.puts("JSON" <> Jason.encode!(%{email: u.email, key: key}))`);
const adminLink = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.create_platform_admin("${slug}@${domain}", "Lab")'`).trim().split("\n").pop();
const userLink = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${S.email}")'`).trim().split("\n").pop();

const portal = `https://portal.${domain}`;
const company = `https://${slug}.${domain}`;
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});

async function signIn(link, base) {
  const page = await (await browser.createBrowserContext()).newPage();
  await page.goto(link.replace(/^https?:\/\/[^/]+/, base), { waitUntil: "networkidle0" });
  await fill(page, { "account[password]": password, "account[password_confirmation]": password });
  await submit(page, "#setup-form");
  const secret = await page.$eval("#totp-secret", (e) => e.textContent.trim());
  await fill(page, { "totp[code]": totp(secret) });
  await submit(page, "#totp-setup-form");
  await savedRecoveryCodes(page);
  return page;
}

// The live page joined its socket: LiveView marks the main element phx-connected.
async function connected(page, url) {
  await page.goto(url, { waitUntil: "networkidle0" });
  return page.waitForSelector("[data-phx-main].phx-connected", { timeout: 10000 }).then(() => true, () => false);
}

const api = async (method, path, body) => {
  const r = await fetch(`https://${vm}${path}`, {
    method,
    headers: { host: `portal.${domain}`, authorization: `Bearer ${S.key}`, "content-type": "application/json" },
    body: body && JSON.stringify(body),
  });
  return { status: r.status, body: await r.json().catch(() => null) };
};
const entry = (cidr) => api("POST", "/v1/firewall", { kind: "allow", scope: "admin", cidr, reason: "adm-lab" });

// From elsewhere: the server through its own nginx on 127.0.0.1 (nginx sends that as the address).
const fromServer = (path, extra = "", out = "-o /dev/null -w '%{http_code}'") =>
  ssh(`curl -sk ${out} --resolve portal.${domain}:443:127.0.0.1 --resolve ${slug}.${domain}:443:127.0.0.1 ${extra} 'https://${path}'`).trim();

try {
  process.env.NODE_TLS_REJECT_UNAUTHORIZED = "0";
  const admin = await signIn(adminLink, portal);
  check("the platform admin's live page connects", await connected(admin, `${portal}/platform`));
  const user = await signIn(userLink, company);
  check("the company portal on its own address: the live page connects", await connected(user, `${company}/app`));

  const body = JSON.stringify({ kind: "allow", scope: "admin", cidr: "192.0.2.1", reason: "adm-lab" });
  const refused = fromServer(`portal.${domain}/v1/firewall`,
    `-X POST -H 'authorization: Bearer ${S.key}' -H 'content-type: application/json' -d '${body}'`, "");
  check("from elsewhere: an admin entry leaving it out is refused", refused.includes("admin_lockout"), refused.slice(0, 80));
  const added = await entry("192.0.2.1");
  check("from here (management network): an address allowed for admin pages", added.status === 201, `${added.status}`);

  check("from elsewhere: the platform login answers 404", fromServer(`portal.${domain}/platform/login`) === "404");
  const cookie = (await admin.cookies()).find((c) => c.name === "_qpbx_key");
  check("from elsewhere: the platform admin's cookie gets 404", fromServer(`portal.${domain}/platform`, `-H 'cookie: _qpbx_key=${cookie.value}'`) === "404");
  check("from elsewhere: the platform key gets 404", fromServer(`portal.${domain}/v1/me`, `-H 'authorization: Bearer ${S.key}'`) === "404");
  check("from elsewhere: the company login still answers", fromServer(`${slug}.${domain}/login`) === "200");
  check("from here: the platform page still connects", await connected(admin, `${portal}/platform/firewall`));
  check("the company's live page still connects", await connected(user, `${company}/app`));

  const gone = await api("DELETE", `/v1/firewall/${added.body.data.id}`);
  check("the entry removed: open to all again", gone.status === 204 && fromServer(`portal.${domain}/platform/login`) === "200");
} finally {
  await browser.close();
  rpc(cleanup + '\nIO.puts("JSON{}")');
  dropPlatformAdmins(ssh, "adm-");
}
process.exit(done());

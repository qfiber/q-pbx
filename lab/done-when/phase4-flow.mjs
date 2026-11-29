// 4-8 lab check: the call-flow editor in Chrome. A tenant with a number routed through a time
// condition into an IVR menu (a key to a ring group, a key back to itself); the tree drawn, a
// palette item dragged onto a branch, another placed by clicking, a branch cleared; no CSP
// violations. Screenshots (desktop and phone, light and dark, Arabic) for design review.
// usage: node lab/done-when/phase4-flow.mjs <vm-ip> [out-dir]   (default ~/.local/share/qpbx-lab/work/flow)
import puppeteer from "puppeteer-core";
import { mkdirSync } from "node:fs";
import { fill, lab, sshTo, submit, totp, savedRecoveryCodes, reporter, sleep } from "./lib.mjs";

const vm = process.argv[2];
const out = process.argv[3] ?? `${lab}/work/flow`;
const domain = "pbx.lab.test";
const base = `https://portal.${domain}`;
const run = Date.now().toString(36);
const password = "flow-password-" + run;
mkdirSync(out, { recursive: true });
const ssh = sshTo(vm);
const rpc = (code) => {
  const b64 = Buffer.from(code).toString("base64");
  return JSON.parse(ssh(`sudo /usr/local/sbin/qpbx rpc 'Code.eval_string(Base.decode64!("${b64}"))'`).match(/JSON(.*)$/m)[1]);
};
const cleanup = `
p = %QPBX.Core.Scope{kind: :platform}
for d <- QPBX.Core.list_dids(p), String.starts_with?(d.number, "+9723999"), do: QPBX.Repo.delete!(d)
for t <- QPBX.Core.list_trunks(p), String.starts_with?(t.name, "flow-"), do: QPBX.Repo.delete!(t)
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "flow-"), do: QPBX.Repo.delete!(t)`;

const S = rpc(`${cleanup}
alias QPBX.Core
a = {:system, "lab"}
{:ok, t} = Core.create_tenant(%{name: "Acme Dental", slug: "flow-${run}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}, a)
{:ok, u} = Core.create_user(t, %{email: "flow-${run}@acme.test", name: "Dana Levi"}, "tenant_admin", a)
s = Core.scope_for(u)
exts = for {n, name} <- [{"101", "Reception"}, {"102", "Dr. Cohen"}, {"103", "Billing"}], do: elem(Core.create_extension(s, %{number: n, name: name}, a), 1)
[r, c, b] = exts
{:ok, rg} = Core.create_ring_group(s, %{name: "Front desk", members: [%{type: "extension", extension_id: r.id}, %{type: "extension", extension_id: c.id}], no_answer_type: "voicemail", no_answer_id: r.id}, a)
{:ok, ivr} = Core.create_ivr(s, %{name: "Main menu"}, a)
{:ok, ivr} = Core.update_ivr(s, ivr, %{options: [%{key: "1", type: "ring_group", id: rg.id}, %{key: "9", type: "ivr", id: ivr.id}], timeout_type: "extension", timeout_id: r.id, invalid_type: "hangup"}, a)
{:ok, tc} = Core.create_time_condition(s, %{name: "Office hours", open_type: "ivr", open_id: ivr.id, closed_type: "voicemail", closed_id: r.id}, a)
p = %Core.Scope{kind: :platform}
{:ok, trunk} = Core.create_trunk(p, %{name: "flow-${run}", auth_mode: "ip", addresses: [%{host: "192.0.2.99"}]}, a)
{:ok, did} = Core.create_did(p, %{number: "+9723999${1000 + Math.floor(Math.random() * 9000)}", trunk_id: trunk.id, tenant_id: t.id}, a)
{:ok, _} = Core.set_did_destination(s, Core.get_did!(s, did.id), %{destination_type: "time_condition", destination_id: tc.id}, a)
IO.puts("JSON" <> Jason.encode!(%{email: u.email, did: did.id, ivr: ivr.id, billing: b.id, tenant: t.id}))`);
const link = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${S.email}")'`).trim().split("\n").pop();
const state = () =>
  rpc(`s = %QPBX.Core.Scope{kind: :tenant, tenant_id: "${S.tenant}"}
ivr = QPBX.Core.get_ivr!(s, "${S.ivr}")
IO.puts("JSON" <> Jason.encode!(%{keys: Enum.map(ivr.options, &[&1.key, &1.type, &1.id]), invalid: ivr.invalid_type}))`);

const { check, done } = reporter();
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});
const sizes = { desktop: { width: 1440, height: 900 }, phone: { width: 390, height: 844, isMobile: true, hasTouch: true, deviceScaleFactor: 2 } };
async function shot(page, name, size, theme) {
  await page.setViewport(sizes[size]);
  await page.evaluate((t) => document.documentElement.setAttribute("data-theme", t), theme);
  await sleep(300);
  const rtl = await page.evaluate(() => document.documentElement.dir === "rtl");
  await page.screenshot({ path: `${out}/flow-${name}-${size}-${theme}.png`, fullPage: size === "desktop" && !rtl });
}

let code = 1;
try {
  const page = await (await browser.createBrowserContext()).newPage();
  const csp = [];
  page.on("console", (m) => /Content Security Policy|Refused to/.test(m.text()) && csp.push(m.text()));
  await page.goto(link.replace(/^https?:\/\/[^/]+/, base), { waitUntil: "networkidle0" });
  await fill(page, { "account[password]": password, "account[password_confirmation]": password });
  await submit(page, "#setup-form");
  const secret = await page.$eval("#totp-secret", (e) => e.textContent.trim());
  await fill(page, { "totp[code]": totp(secret) });
  await submit(page, "#totp-setup-form");
  await savedRecoveryCodes(page);

  await page.goto(`${base}/app/numbers`, { waitUntil: "networkidle0" });
  await page.click(`#flow-${S.did}`);
  await page.waitForSelector("#flow-tree");
  const text = (await page.$eval("#flow-tree", (e) => e.innerText)).replace(/[\u2068\u2069]/g, "");
  check("the tree: time condition, IVR keys, ring group, a menu back to itself", ["Office hours", "Main menu", "Key 1", "Front desk", "Rings: 101 Reception, 102 Dr. Cohen", "Back to"].every((t) => text.includes(t)), text.split("\n").length + " lines");
  for (const size of ["desktop", "phone"]) for (const theme of ["light", "dark"]) await shot(page, "tree", size, theme);
  await page.setViewport(sizes.desktop);

  // Drag 103 onto "add a key" (real mouse drag; Chrome fires the HTML drag events).
  const slot = (ref) => `[data-slot='${JSON.stringify(ref)}']`;
  const item = `#item-extension-${S.billing}`;
  const center = async (sel) => {
    const el = await page.$(sel);
    await el.scrollIntoView();
    const b = await el.boundingBox();
    return { x: b.x + b.width / 2, y: b.y + b.height / 2 };
  };
  await page.setDragInterception(true);
  const from = await center(item);
  const to = await center(slot(["ivr_add", S.ivr]));
  await page.mouse.dragAndDrop(from, to, { delay: 100 });
  await page.setDragInterception(false);
  await sleep(1000);
  let st = state();
  check("drag and drop: 103 dropped on 'add a key' becomes key 2", st.keys.some(([k, t, id]) => k === "2" && t === "extension" && id === S.billing), JSON.stringify(st.keys));

  // Click "hang up" in the palette, then key 1's branch.
  await page.click("#item-hangup-x");
  await page.click(slot(["ivr_key", S.ivr, "1"]));
  await sleep(1000);
  st = state();
  check("click to place: key 1 now hangs up", st.keys.some(([k, t]) => k === "1" && t === "hangup"), JSON.stringify(st.keys));

  // Clear key 9 (the × asks first).
  page.once("dialog", (d) => d.accept());
  const x = await page.$$eval("button[phx-click=clear]", (bs, ref) => bs.findIndex((b) => b.getAttribute("phx-value-slot") === ref), JSON.stringify(["ivr_key", S.ivr, "9"]));
  const buttons = await page.$$("button[phx-click=clear]");
  await buttons[x].click();
  await sleep(1000);
  st = state();
  check("clear: key 9 removed", !st.keys.some(([k]) => k === "9"), JSON.stringify(st.keys));
  await shot(page, "edited", "desktop", "light");

  await page.goto(`${base}/locale/ar`, { waitUntil: "networkidle0" });
  await page.goto(`${base}/app/numbers/${S.did}/flow`, { waitUntil: "networkidle0" });
  check("Arabic: the page is translated and right to left", await page.evaluate(() => document.documentElement.dir === "rtl" && document.body.innerText.includes("مسار المكالمة")));
  await shot(page, "ar", "desktop", "light");
  await shot(page, "ar", "phone", "dark");
  check("no CSP violations", csp.length === 0, csp.join(" | "));
  code = done(out);
} finally {
  await browser.close();
  rpc(`${cleanup}\nIO.puts("JSON{}")`);
}
process.exit(code);

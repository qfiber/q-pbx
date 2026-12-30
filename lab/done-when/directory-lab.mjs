// What the lab checks of a directory and its two cells share (directory-passes.mjs, directory-overview.mjs): the
// servers <directory-ip> <cell-a-ip> <cell-b-ip> of the command line, a browser that finds their names, passes, and
// phones that call each other all the time.
import puppeteer from "puppeteer-core";
import { reporter, rpcVia, sipuaOn, sleep, sshTo, submit } from "./lib.mjs";

export const [dir, a, b] = process.argv.slice(2).map((ip) => {
  const ssh = sshTo(ip);
  const host = ssh("sudo grep -h ^PHX_HOST= /etc/qpbx/*.env").trim().split("=")[1];
  return { ip, ssh, rpc: rpcVia(ssh), host, url: "https://" + host };
});
export const run = Date.now().toString(36);
export const password = "dp-password-" + run;
export const { check, done } = reporter();
export const actor = '{:system, "lab"}';
export const json = (value) => "IO.puts(\"JSON\" <> Jason.encode!(" + value + "))";
export const cli = (server, code) => server.ssh("sudo /usr/local/sbin/qpbx rpc 'QPBX.Release." + code + "'").trim();
export const link = (server, code) => server.ssh("sudo /usr/local/sbin/qpbx eval 'QPBX.Release." + code + "'").trim().split("\n").pop();
export const until = async (what, seconds = 90) => {
  const start = Date.now();
  while (Date.now() - start < seconds * 1000) {
    if (await what()) return Math.max(1, Math.round((Date.now() - start) / 1000));
    await sleep(3000);
  }
  return false;
};
export const MINUTE = 80; // a heartbeat a minute, and the look at its result

export const cleanUp = (server) => server.rpc(`
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "dp-"), do: QPBX.Telephony.delete_tenant(t, ${actor})
for {r, _} <- QPBX.Core.list_resellers(), String.starts_with?(r.slug, "dp-"), do: QPBX.Notify.delete_reseller(r, ${actor})
p = %QPBX.Core.Scope{kind: :platform}
for old <- QPBX.Core.list_trunks(p), String.starts_with?(old.name, "dp-") do
  for e <- QPBX.Core.list_emergency_routes(), e.trunk_id == old.id, do: QPBX.Core.delete_emergency_route(p, e.id, ${actor})
  for d <- QPBX.Core.list_dids(p), d.trunk_id == old.id, do: QPBX.Core.delete_did(p, d, ${actor})
  QPBX.Core.delete_trunk(p, old, ${actor})
end
for m <- [QPBX.Core.PlatformAdmin, QPBX.Core.ResellerAdmin], x <- QPBX.Repo.all(m), String.starts_with?(x.email, "dp-"), do: QPBX.Repo.delete!(x)
${json("1")}`);
export const plan = () => dir.rpc(`
{:ok, p} = QPBX.Core.create_plan(%{name: "dp ${run}", allowed_destination_classes: ["local", "mobile"]}, ${actor})
${json("p.id")}`);
// A company with two phones; its emergency calls go to the carrier on 127.0.0.30.
export const company = (cell, slug, planId, reseller) => cell.rpc(`
{:ok, t} = QPBX.Core.create_tenant(%{name: "${slug}", slug: "${slug}", timezone: "Asia/Jerusalem", locale: "en", plan_id: "${planId}"${reseller ? `, reseller_id: "${reseller}"` : ""}}, ${actor})
s = %QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}
pw = for n <- ["101", "102"], into: %{} do
  {:ok, e} = QPBX.Core.create_extension(s, %{number: n, name: n}, ${actor})
  {:ok, _, pw} = QPBX.Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, ${actor})
  {n, pw}
end
${json("%{id: t.id, domain: t.sip_domain, pw: pw}")}`);
export const carrier = (cell) => cell.rpc(`
p = %QPBX.Core.Scope{kind: :platform}
{:ok, tr} = QPBX.Core.create_trunk(p, %{name: "dp-${run}", auth_mode: "ip", addresses: [%{host: "127.0.0.30", port: 5090}]}, ${actor})
r = QPBX.Core.create_emergency_route(p, %{number: "100", trunk_id: tr.id}, ${actor})
${json("elem(r, 0)")}`);
export const reseller = (cell, id) => cell.rpc(`
r = QPBX.Core.get_reseller("${id}")
logo = r && r.logo_light && (case QPBX.Notify.brand_logo(r, "light") do {:ok, _, bin} -> byte_size(bin); e -> inspect(e) end)
${json("r && %{name: r.name, copy: r.from_directory, suspended: r.suspended_at != nil, mail: r.smtp_password, host: r.smtp_host, logo: logo, brand: r.product_name}")}`);
export const accounts = (cell) => cell.rpc(`
import Ecto.Query
n = fn m -> QPBX.Repo.all(from x in m, where: x.from_directory, select: x.email) end
${json('%{admins: n.(QPBX.Core.PlatformAdmin) ++ n.(QPBX.Core.ResellerAdmin), sessions: QPBX.Repo.aggregate(from(s in QPBX.Core.UserSession, where: not is_nil(s.directory_pass_id)), :count), resellers: length(QPBX.Core.list_resellers())}')}`);
export const audited = (server, action) => server.rpc(json(`Enum.count(QPBX.Core.list_audit_logs(limit: 500), &(&1.action == "${action}"))`));
export const asked = (question) => dir.rpc(`
{us, answers} = :timer.tc(fn -> QPBX.Directory.ask_cells("${question}") end)
${json(`%{ms: div(us, 1000), cells: Map.new(answers, fn {c, {:ok, r}} when is_list(r) -> {c.name, %{${question}: r}}; {c, {:ok, r}} -> {c.name, r}; {c, {:error, e}} -> {c.name, %{error: e}} end)}`)}`);

export const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: ["--host-resolver-rules=" + [dir, a, b].map((s) => "MAP " + s.host + " " + s.ip).join(","), "--ignore-certificate-errors"],
});
export const csp = [];
export const watch = (page) => {
  page.setViewport({ width: 1280, height: 900 });
  page.on("console", (m) => /Content Security Policy|Refused to/.test(m.text()) && csp.push(m.text()));
  page.on("dialog", (d) => d.accept());
  return page;
};
export const fresh = async () => watch(await (await browser.createBrowserContext()).newPage());
export const beside = async (page) => watch(await page.browserContext().newPage());
export const text = (page, sel = "body") => page.$eval(sel, (e) => e.textContent.replace(/\s+/g, " ").trim()).catch(() => "");
export const at = (page) => new URL(page.url()).pathname;
export const press = async (page, sel) => { await page.bringToFront(); await page.waitForSelector(sel, { timeout: 15000 }); await page.click(sel); };
export const open = (page, server, path) => page.goto(server.url + path, { waitUntil: "networkidle0" });
export const passes = [];
// "Open" beside a cell, as far as the cell's page that asks to continue.
export const openCell = async (page, home, name) => {
  await open(page, dir, home);
  await press(page, "#open-" + name);
  await page.waitForSelector("#enter-form", { timeout: 20000 });
  await sleep(500);
};
export const goOn = async (page) => { await page.bringToFront(); await submit(page, "#enter-form"); };
// A pass given by the directory, not followed: what a thief of it would hold.
export const pass = async (page, home, name) => {
  await open(page, dir, home);
  const url = await page.evaluate(async (id) => {
    const l = document.querySelector("#open-" + id);
    const body = new URLSearchParams({ _csrf_token: l.dataset.csrf, _method: "post" });
    const html = await (await fetch(l.dataset.to, { method: "POST", body })).text();
    return new DOMParser().parseFromString(html, "text/html").querySelector("a[data-continue]")?.getAttribute("href");
  }, name);
  passes.push(url.split("#pass=")[1]);
  return passes.at(-1);
};
export const use = async (cell, token) => {
  const page = await fresh();
  await open(page, cell, "/enter#pass=" + token);
  await goOn(page);
  return { page, at: at(page), said: await text(page, "[role=alert]") };
};
export const signedIn = async (page) => { await page.reload({ waitUntil: "networkidle0" }); return !/login/.test(at(page)); };

// Two phones of a company call each other over and over; what is not answered is kept with its time.
export const calls = { made: 0, failed: [] };
export const phones = [];
export const loops = [];
// Refused passes count as failed sign-ins: five and this address waits an hour.
export const mayTry = () => {
  for (const s of [dir, a, b])
    s.rpc('{:ok, ip} = :inet.parse_address(~c"' + s.ssh("echo $SSH_CONNECTION").split(" ")[0] + '"); QPBX.Core.login_unblock(ip); QPBX.Core.login_succeeded(ip);' + json("1"));
};
let ringing = true;
export const keepCalling = async (cell, name, c) => {
  const ua = sipuaOn(cell.ip);
  phones.push(ua);
  for (const [n, ip] of [["101", "127.0.0.81"], ["102", "127.0.0.82"]])
    await ua.send({ cmd: "phone", name: "p" + n, ip, user: n + "-desk", domain: c.domain, password: c.pw[n] });
  loops.push((async () => {
    for (let n = 1; ringing; n++) {
      const call = await ua.send({ cmd: "call", from: "p101", to: "102", hold: true, wait: 10 });
      calls.made++;
      if (call.status === "200") { await sleep(1500); await ua.send({ cmd: "bye", dialog: call.dialog }); }
      else calls.failed.push(name + " " + call.status + " " + new Date().toISOString().slice(11, 19) + " " + cell.mayFail);
      // Their registrations last ten minutes.
      if (n % 30 === 0) for (const name of ["p101", "p102"]) await ua.send({ cmd: "register", name });
      await sleep(4000);
    }
  })());
};
export const curl = (from, args) => from.ssh("curl -sk -m 15 -w ' %{http_code}' " + args + " || true").trim();
export const quiet = async () => { ringing = false; await Promise.all(loops); };

// Both cells taken out and what earlier runs left removed, then joined again: the id of a new plan, in both.
export const join = async () => {
  for (const cell of [a, b]) { if (cli(cell, "directory_status()") !== "in no directory") cli(cell, "directory_leave()"); cleanUp(cell); }
  cleanUp(dir);
  const listed = cli(dir, "directory_cells()");
  for (const n of ["a", "b"]) if (new RegExp("^" + n + "\\t", "m").test(listed)) { if (!new RegExp("^" + n + "\\t.*removed", "m").test(listed)) cli(dir, 'directory_remove("' + n + '")'); cli(dir, 'directory_release("' + n + '")'); }
  const planId = plan();
  for (const [n, cell] of [["a", a], ["b", b]]) {
    const token = cli(dir, 'directory_invite("' + n + '", "' + cell.url + '")').split("\n").pop();
    cell.ssh("echo '" + token + "' | sudo /usr/local/sbin/qpbx rpc 'QPBX.Release.directory_join(\"" + dir.url + "\")'");
  }
  const has = (cell) => cell.rpc(json('QPBX.Repo.get(QPBX.Core.Plan, "' + planId + '") != nil'));
  check("both cells joined and have the directory's plan", await until(() => has(a) && has(b)), [a, b].map((c) => cli(c, "directory_status()").match(/settings error\t.*/)?.[0]).join(" | "));
  return planId;
};

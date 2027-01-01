// Lab check (#10, M-4, M-5): a company moves from one cell of a directory to another, with real phones and calls, by the
// directory's pages in Chrome (pictures of them in ~/.local/share/qpbx-lab/work/move).
//   node lab/done-when/directory-move.mjs <directory-ip> <cell-a-ip> <cell-b-ip>
// The three servers of lab/done-when/directory.mjs (what they need is at its top); cell b in `per_host` certificate mode with
// lab/acme/pebble.sh <cell-b-ip> on this machine, whose root all three trust. What an earlier run left is taken back first.
// A company with two phones, one provisioned, a voicemail message, a number and an admin with a passkey: its certificate is in
// cell b while its address still leads to a; the switch, timed; phones, calls, the message and the passkey in b; a call that
// still came to a is in b's records; a's copy gone. About 8 minutes. The DNS record is a line in each server's /etc/hosts.
import { execFileSync } from "node:child_process";
import { mkdirSync } from "node:fs";
import {
  dir, a, b, run, password, check, done, actor, json, until, link, platform, csp, watch, company, carrier, cleanUp, phones, browser, audited, join, platformAdmin, page, press, shooter, text,
} from "./directory-lab.mjs";
import { fill, savedRecoveryCodes, sipuaOn, sleep, submit } from "./lib.mjs";
import puppeteer from "puppeteer-core";

const slug = "dp-move-" + run, did = "+97239" + String(Date.now()).slice(-6), mac = "02" + String(Date.now()).slice(-10);
let co, move, admin;
const shots = process.env.HOME + "/.local/share/qpbx-lab/work/move";
mkdirSync(shots, { recursive: true });
const shoot = shooter(shots);
// Back on the page after it: the change of language leaves it.
const picture = async (p, name, path) => { await shoot(p, name, path); await page(p, path); };
const shows = (sel, what, s = 15) => until(async () => what.test(await text(admin, sel)), s);
const seconds = (from, to) => Math.round((Date.parse(to) - Date.parse(from)) / 1000);
const moves = () => dir.rpc(`
m = Enum.find(QPBX.Directory.list_moves(), &(&1.organization_id == "${co.id}"))
${json("Map.take(m, [:id, :state, :said, :old_said, :problem, :held_at, :moved_at, :arrived_at, :removed_at]) |> Map.put(:blocked, QPBX.Directory.move_blocked(m))")}`);
const point = (server) => {
  for (const s of [dir, a, b]) s.ssh(`sudo sed -i '/${co.domain}/d' /etc/hosts; echo '${server.ip} ${co.domain} fax.${co.domain}' | sudo tee -a /etc/hosts >/dev/null; sudo resolvectl flush-caches`);
  for (const host of [co.domain, "fax." + co.domain])
    execFileSync("curl", ["-sf", "-X", "POST", "-d", JSON.stringify({ host: host + ".", addresses: [server.ip] }), "http://localhost:8055/add-a"]);
};
const register = (server, expires) => {
  try {
    return execFileSync("python3", ["lab/tools/sip_register.py", server.ip, "101-desk", co.domain, co.pw["101"], ...(expires ? ["101-desk", expires] : [])], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim();
  } catch { return "no answer"; }
};
const issuer = (server) => server.ssh(`echo | openssl s_client -connect ${server.ip}:443 -servername ${co.domain} 2>/dev/null | openssl x509 -noout -issuer -ext subjectAltName || true`).replace(/\s+/g, " ").trim();
const desks = async (server, extra = {}) => {
  const ua = sipuaOn(server.ip);
  phones.push(ua);
  const got = [];
  for (const [n, ip] of [["101", "127.0.0.81"], ["102", "127.0.0.82"]])
    got.push((await ua.send({ cmd: "phone", name: "p" + n, ip, user: n + "-desk", domain: co.domain, password: co.pw[n], ...extra })).status);
  await ua.send({ cmd: "carrier", name: "c", ip: "127.0.0.30", port: 5090, mode: "answer" });
  return { ua, got };
};
const call = async (ua, from, to) => {
  const c = await ua.send({ cmd: "call", from, to, hold: true, wait: 15 });
  if (c.status === "200") { await sleep(1500); await ua.send({ cmd: "bye", dialog: c.dialog }); }
  return c.status;
};
const files = (server) => server.rpc(`
import Ecto.Query
m = QPBX.Repo.all(from v in "voicemails", where: v.tenant_id == type(^"${co.id}", :binary_id), select: v.file_key)
${json("for k <- m, do: [k, case QPBX.Storage.get(k) do {:ok, bin} -> Base.encode16(:crypto.hash(:sha256, bin)); e -> inspect(e) end]")}`);
const cdrs = (server) => server.rpc(`
import Ecto.Query
${json(`QPBX.Repo.aggregate(from(c in "cdrs", where: c.tenant_id == type(^"${co.id}", :binary_id)), :count)`)}`);
const here = (server) => server.rpc(json(`case QPBX.Core.get_tenant("${co.id}") do nil -> nil; t -> %{to: t.moved_to, address: t.moved_address} end`));
// The browser that has the passkey: where it finds the company's name.
const chrome = async (server) => {
  const it = await puppeteer.launch({
    executablePath: "/usr/bin/google-chrome", headless: true,
    args: [`--host-resolver-rules=MAP ${co.domain} ${server.ip}`, "--ignore-certificate-errors"],
  });
  const page = watch(await it.newPage());
  const cdp = await page.createCDPSession();
  await cdp.send("WebAuthn.enable");
  const { authenticatorId } = await cdp.send("WebAuthn.addVirtualAuthenticator", {
    options: { protocol: "ctap2", transport: "internal", hasResidentKey: true, hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true },
  });
  return { it, page, cdp, authenticatorId };
};

let one, two;
try {
  const planId = await join();
  co = company(a, slug, planId);
  carrier(a); carrier(b);
  const email = `dp-${run}@move.test`;
  const secret = a.rpc(`
p = ${platform}
s = %QPBX.Core.Scope{kind: :tenant, tenant_id: "${co.id}"}
t = QPBX.Core.get_tenant!("${co.id}")
{:ok, u} = QPBX.Core.create_user(t, %{email: "${email}", name: "Dana"}, "tenant_admin", ${actor})
tr = Enum.find(QPBX.Core.list_trunks(p), &(&1.name == "dp-${run}"))
e = Enum.find(QPBX.Core.list_extensions(s), &(&1.number == "101"))
{:ok, d} = QPBX.Core.create_did(p, %{number: "${did}", trunk_id: tr.id, tenant_id: t.id}, ${actor})
{:ok, _} = QPBX.Core.set_did_destination(s, d, %{destination_type: "extension", destination_id: e.id}, ${actor})
for x <- QPBX.Core.list_extensions(s), do: {:ok, _} = QPBX.Core.update_extension(s, x, %{no_answer_seconds: 5}, ${actor})
{:ok, _} = QPBX.Telephony.save_mailbox(QPBX.Core.scope_for(u), e.id, %{pin: "4831"}, u)
{:ok, d, _} = QPBX.Core.add_device(s, e, %{label: "prov", kind: "desk_phone", mac: "${mac}", model: "GRP2614"}, ${actor})
${json("QPBX.Repo.get!(QPBX.Core.Device, d.id).prov_secret")}`);
  point(a);
  await sleep(9000);

  // ---- In cell a
  const at = await desks(a);
  check("the phones register and call each other in cell a", at.got.every((s) => s === "200") && (await call(at.ua, "p102", "101")) === "200", at.got.join());
  await at.ua.send({ cmd: "mode", name: "p101", mode: "ring" });
  const left = await at.ua.send({ cmd: "call", from: "p102", to: "101", hold: true, wait: 20 });
  await sleep(12500);
  await at.ua.send({ cmd: "audio", dialog: left.dialog, seconds: 5 });
  await at.ua.send({ cmd: "bye", dialog: left.dialog });
  await at.ua.send({ cmd: "mode", name: "p101", mode: "answer" });
  await until(() => files(a).length === 1, 20);
  const message = files(a);
  check("101 has a voicemail message", message.length === 1, JSON.stringify(message));
  one = await chrome(a);
  await one.page.goto(link(a, `setup_link("${email}")`).replace(/^https?:\/\/[^/]+/, "https://" + co.domain), { waitUntil: "networkidle0" });
  await fill(one.page, { "account[password]": password, "account[password_confirmation]": password });
  await submit(one.page, "#setup-form");
  await Promise.all([one.page.waitForNavigation({ waitUntil: "networkidle0" }).catch(() => null), one.page.click("#passkey-create")]);
  await savedRecoveryCodes(one.page);
  const { credentials } = await one.cdp.send("WebAuthn.getCredentials", { authenticatorId: one.authenticatorId });
  check("its admin set up a passkey on the company's address", credentials.length === 1 && one.page.url().endsWith("/app"), one.page.url() + " " + credentials[0]?.rpId);
  const long = register(a, "3600");

  // ---- Prepared: everything there, the address still leading to a
  admin = await platformAdmin(dir, "mover");
  await page(admin, "/platform/cells/companies");
  await press(admin, "#move-" + co.id);
  await admin.waitForSelector("#start-move", { timeout: 15000 });
  await picture(admin, "start", "/platform/cells/moves/new/" + co.id);
  await admin.select("#move_cell", "b");
  await press(admin, "#start-move button");
  check("a move is started from the company's row", await shows("#copy", /./), admin.url());
  const at_move = new URL(admin.url()).pathname;
  const prepared = await until(() => { move = moves(); return move.said.prepared_at; }, 200);
  check("cell b has the whole company while it works in a", prepared && (await call(at.ua, "p102", "101")) === "200", prepared + " s, " + JSON.stringify(move.said));
  if (!prepared) throw new Error("not prepared: " + move.said.error);
  const stands = (code) => move.blocked.some((x) => x.code === code);
  // Its own timer may have brought the certificate already.
  check("the switch waits for the certificate and a trunk", stands("trunks") && stands("certificate") !== (move.said.certificate === "issued"), JSON.stringify([move.blocked, move.said.certificate]));
  b.ssh("sudo systemctl start qpbx-acme-tenants.service");
  let sure;
  await until(() => (sure = issuer(b)).includes(co.domain), 60); // nginx takes it up a moment later
  check("cell b has a certificate for its address, asked through cell a", /Pebble/.test(sure) && sure.includes(co.domain), sure);
  if (!sure.includes(co.domain)) throw new Error("no certificate (a restarted Pebble knows no account of before): " + moves().said.certificate);
  await until(() => { move = moves(); return move.said.certificate === "issued" && move.said.dns?.length; });
  check("the directory hears of it, and that the address still leads to a", move.said.certificate === "issued" && move.said.dns.length === 2 && move.said.dns.every((d) => !d.here && d.addresses[0] === a.ip), JSON.stringify(move.said.dns));
  check("the page names the records, still to cell a, and lets it be switched", (await shows("#dns-records", new RegExp(co.domain + ".*" + a.host + ".*" + a.ip.replaceAll(".", "\\."), "s"))) && (await until(async () => !(await admin.$("#in-the-way")) && !(await admin.$("#switch-form button[disabled]")), 15)), await text(admin, "#dns-records"));
  await picture(admin, "prepared", at_move);
  const short = register(a, "3600");
  check("phones are now asked to register every minute", / 200 .*\n3600$/s.test(long) && / 200 .*\n60$/s.test(short), [long, short].join(" | ").replace(/\n/g, " "));

  // ---- The switch: a phone registers every second where the name leads, which changes once the directory says moved
  const trunk = move.old_said.trunks[0].id;
  const other = move.said.trunks.find((t) => t.name === "dp-" + run).id;
  await press(admin, "#switch-form button[type=submit], #switch-form button");
  check("it is not switched before a trunk is chosen", await until(async () => /Choose the new cell's trunk/.test(await text(admin)), 15) && moves().state === "preparing");
  await admin.select("#trunk-" + trunk, other);
  await press(admin, "#switch-form button[type=submit], #switch-form button");
  check("the page says that it is switching", await shows("#switching", /./));
  const seen = [];
  let to = a, looked = 0;
  for (const start = Date.now(); Date.now() - start < 240000;) {
    const said = register(to).split("\n")[0];
    seen.push([Date.now(), to === a ? "a" : "b", said]);
    if (to === b && / 200 /.test(said)) break;
    if (to === a && Date.now() - looked > 3000) { looked = Date.now(); move = moves(); if (move.state === "moved") { point(b); to = b; } }
    await sleep(700);
  }
  move = moves();
  const ok = (cell) => seen.filter(([, c, s]) => c === cell && / 200 /.test(s)).map(([t]) => t);
  const gap = Math.round((ok("b")[0] - ok("a").at(-1)) / 1000);
  check("it is switched, and paused for less than a minute", move.state === "moved" && seconds(move.held_at, move.arrived_at ?? move.moved_at) < 60, `paused ${move.held_at}, moved ${move.moved_at}, arrived ${move.arrived_at}, ${move.problem ?? "no problem"}`);
  check("a phone that follows the name is without a cell for less than a minute", gap < 60, `${gap} s; ` + [...new Set(seen.map(([, c, s]) => c + " " + s))].join(", "));
  await until(() => { move = moves(); return move.arrived_at && here(a)?.to; });

  // ---- In cell b
  const copy = a.rpc(json(`QPBX.Core.count_by_tenant()["${co.id}"]`));
  check("the copy left in cell a is not counted", copy === null, JSON.stringify(copy));
  check("cell a refuses its phones from now on", await until(() => / 503 /.test(register(a)), 90), register(a));
  const now = await desks(b);
  check("the phones register in b with the passwords they had", now.got.every((s) => s === "200"), now.got.join());
  check("they call each other", (await call(now.ua, "p102", "101")) === "200");
  check("a call to its number reaches 101 through b's trunk", (await call(now.ua, "c", did)) === "200");
  check("its emergency call goes out through b", (await call(now.ua, "p101", "100")) === "200");
  check("the voicemail message is there, the same sound", JSON.stringify(files(b)) === JSON.stringify(message), JSON.stringify(files(b)));
  const asks = (s) => s.ssh(`curl -sk -m 15 -u phone:${secret} --resolve ${co.domain}:443:${s.ip} https://${co.domain}/prov/cfg${mac}.xml | grep -o '<P237>[^<]*' || true`).trim();
  check("a provisioned phone that asks cell a is sent to b", asks(a).includes(b.host), asks(a) + " | b: " + asks(b));
  check("cell b serves its address with its certificate", /Pebble/.test(issuer(b)));

  two = await chrome(b);
  for (const credential of credentials) await two.cdp.send("WebAuthn.addCredential", { authenticatorId: two.authenticatorId, credential });
  await two.page.goto(`https://${co.domain}/login`, { waitUntil: "networkidle0" });
  await fill(two.page, { "login[email]": email, "login[password]": password });
  await submit(two.page, "#login-form");
  await Promise.all([two.page.waitForNavigation({ waitUntil: "networkidle0" }).catch(() => null), two.page.click("#passkey-get").catch(() => null)]);
  check("its admin signs in at the same address with the same passkey", two.page.url() === `https://${co.domain}/app`, two.page.url());
  const heard = await until(() => { move = moves(); return move.said.phones?.online >= 2 && move.said.dns?.every((d) => d.here); }, 130);
  check("the directory hears which phones came and that the names lead to b", heard, JSON.stringify([move.said.phones, move.said.dns]));
  check("the page shows them, and the records to cell b", (await shows("#phones", /online in the new cell/)) && new RegExp(b.host).test(await text(admin, "#dns-records")), await text(admin, "#phones"));
  await picture(admin, "moved", at_move);

  // ---- What still came to a
  const before = cdrs(b), had = cdrs(a);
  const lost = await call(at.ua, "c", did);
  const noted = await until(() => cdrs(a) > had, 30);
  const kept = cdrs(a);
  // Handed over once ten minutes old, for their recordings: as if all that was ten minutes longer ago.
  const older = (server, table, column, where) =>
    server.rpc(`QPBX.Repo.query!("UPDATE ${table} SET ${column} = ${column} - interval '10 minutes' WHERE ${where}", [Ecto.UUID.dump!("${co.id}")]); ` + json("1"));
  older(a, "cdrs", "inserted_at", "tenant_id = $1 AND inserted_at > now() AT TIME ZONE 'utc' - interval '2 minutes'");
  older(a, "tenants", "moving_at", "id = $1");
  older(b, "moves", "late_until", "organization_id = $1");
  const came = await until(() => cdrs(b) > before, 150);
  check("a call that still came to a is refused, and in b's records", lost !== "200" && noted && came, `${lost}, a ${had} -> ${kept}, b ${before} -> ${cdrs(b)}`);

  // ---- The copy
  check("the page counts the call that still came to cell a", await shows("#late-calls", /still came to the old cell/, 90), await text(admin, "#late-calls"));
  await press(admin, "#remove-copy");
  check("its removal is asked for on the page", await shows("#old-copy", /no call came there for 30 minutes/), await text(admin, "#old-copy"));
  await sleep(65000);
  check("the copy stays while calls came lately", here(a)?.to === "b");
  a.rpc(`QPBX.Repo.query!("UPDATE cdrs SET inserted_at = inserted_at - interval '31 minutes' WHERE tenant_id = $1", [Ecto.UUID.dump!("${co.id}")]); ` + json("1"));
  const gone = await until(() => here(a) === null, 130);
  const rest = a.rpc(`
n = for t <- ~w(extensions devices voicemails cdrs dids users passkeys), into: %{}, do: {t, hd(hd(QPBX.Repo.query!("SELECT count(*) FROM " <> t <> " WHERE tenant_id = $1", [Ecto.UUID.dump!("${co.id}")]).rows))}
${json(`Map.merge(n, %{file: inspect(QPBX.Storage.get("${message[0]?.[0]}")), number: Enum.any?(QPBX.Core.list_dids(${platform}), &(&1.number == "${did}"))})`)}`);
  check("then cell a has nothing left of it", gone && rest.number === false && /enoent/.test(rest.file) && Object.entries(rest).every(([k, v]) => ["file", "number"].includes(k) || v === 0), gone + " s, " + JSON.stringify(rest));
  await until(() => (move = moves()).removed_at);
  check("the directory knows, and cell b goes on", move.removed_at && (await call(now.ua, "p102", "101")) === "200", move.removed_at);
  check("the page says that the copy is gone", await shows("#old-copy", /was removed on/), await text(admin, "#old-copy"));
  check("start, switch and removal are in the audit logs", audited(dir, "directory.move_copy_removed") > 0 && audited(a, "move.removed") > 0 && audited(b, "move.started") > 0);
  check("no CSP violations", csp.length === 0, csp.join(" | "));
} finally {
  for (const p of phones) p.kill();
  for (const c of [one, two]) await c?.it.close();
  await browser.close();
  if (co) for (const s of [dir, a, b]) s.ssh(`sudo sed -i '/${co.domain}/d' /etc/hosts`);
  for (const s of [a, b]) cleanUp(s);
}
process.exit(done(shots));

// Screenshots of the portal for design review: the sign-in page and the main pages of a
// platform admin and a tenant admin, at desktop and phone widths, light and dark, English and
// Arabic. Accounts are made for the run and removed after.
// usage: node lab/done-when/portal-shots.mjs <vm-ip> [out-dir]   (default ~/.local/share/qpbx-lab/work/shots)
import puppeteer from "puppeteer-core";
import { mkdirSync } from "node:fs";
import { lab, rpcVia, setUpAccount, shot, sshTo } from "./lib.mjs";

const vm = process.argv[2] ?? "192.168.10.25";
const out = process.argv[3] ?? `${lab}/work/shots`;
const domain = "pbx.lab.test";
const base = `https://portal.${domain}`;
const run = Date.now().toString(36);
const password = "shots-password-" + run;
mkdirSync(out, { recursive: true });
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);
const cleanup = `
for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "shots-"), do: QPBX.Repo.delete!(t)
for a <- QPBX.Repo.all(QPBX.Core.PlatformAdmin), String.starts_with?(a.email, "shots-"), do: QPBX.Repo.delete!(a)`;

const S = rpc(`${cleanup}
a = {:system, "lab"}
{:ok, t} = QPBX.Core.create_tenant(%{name: "Acme Dental", slug: "shots-${run}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(QPBX.Core.list_plans()).id}, a)
{:ok, _} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}, {:system, "lab"})
{:ok, u} = QPBX.Core.create_user(t, %{email: "shots-${run}@acme.test", name: "Dana Levi"}, "tenant_admin", a)
s = QPBX.Core.scope_for(u)
for {n, name} <- [{"101", "Reception"}, {"102", "Dr. Cohen"}, {"103", "Billing"}, {"104", "Lab"}],
    do: {:ok, _} = QPBX.Core.create_extension(s, %{number: n, name: name}, a)
{:ok, _} = QPBX.Core.apply_dial_preset(s, "no_abroad", "tenant", nil, %{abroad: "Calls abroad"}, a)
[e101 | _] = exts = QPBX.Core.list_extensions(s)
# A queue with Dana (101) and two more agents, one at lunch, one logged out.
{:ok, _} = QPBX.Core.set_user_extension(s, u.id, e101.id, a)
{:ok, q} = QPBX.Core.create_queue(s, %{name: "Front desk", number: "600", members: for(e <- Enum.take(exts, 3), do: %{extension_id: e.id})}, a)
{:ok, _} = QPBX.Core.set_agent_status(s, Enum.at(exts, 1).id, %{status: "paused", reason: "lunch"}, a)
{:ok, _} = QPBX.Core.set_agent_status(s, Enum.at(exts, 2).id, %{status: "logged_out"}, a)
{:ok, pg} = QPBX.Core.create_paging_group(s, %{name: "Whole clinic", number: "700", extension_ids: Enum.map(exts, & &1.id)}, a)
{:ok, g} = QPBX.Core.create_dial_group(s, %{name: "Managers", extension_ids: [e101.id]}, a)
{:ok, _} = QPBX.Core.create_dial_rule(s, %{target_type: "group", target_id: g.id, pattern: "00.", action: "allow", name: "Abroad"}, a)
# A finished call with its SIP messages, for the diagnosis page (as Kamailio would mirror them).
call = Ecto.UUID.generate()
alias QPBX.Telephony.{Cdrs, Trace}
leg = fn uuid, l, sip, extra -> Cdrs.from_json(%{"variables" => Map.merge(%{"uuid" => uuid, "call_uuid" => call, "originating_leg_uuid" => (l == "b" && call) || nil, "direction" => (l == "b" && "outbound") || "inbound", "qpbx_tenant" => t.id, "qpbx_caller" => "101", "qpbx_destination" => "102", "qpbx_direction" => "internal", "sip_call_id" => sip, "start_epoch" => "#{System.os_time(:second) - 60}", "answer_epoch" => "#{System.os_time(:second) - 55}", "end_epoch" => "#{System.os_time(:second) - 5}", "billsec" => "50", "hangup_cause" => "NORMAL_CLEARING", "read_codec" => "PCMA", "rtp_audio_in_media_packet_count" => "2480", "rtp_audio_in_flaw_total" => "12", "rtp_audio_in_mos" => "4.31", "rtp_audio_in_jitter_max_variance" => "3.2", "rtp_audio_out_media_packet_count" => "2500"}, extra)}) end
Cdrs.insert_batch([leg.(call, "a", "shots-a-${run}@192.0.2.10", %{"switch_r_sdp" => "c=IN IP4 192.168.1.20\r\nm=audio 4000 RTP/AVP 8\r\n", "remote_media_ip" => "192.0.2.10", "remote_media_port" => "4000"}), leg.(Ecto.UUID.generate(), "b", "shots-b-${run}@q", %{"rtp_audio_in_media_packet_count" => "0"})], %{t.id => t.timezone})
d = t.sip_domain
msg = fn first, cid -> "#{first}\r\nVia: SIP/2.0/UDP 192.0.2.10:5060;branch=z9hG4bK1\r\nFrom: <sip:101@#{d}>;tag=1\r\nTo: <sip:102@#{d}>\r\nCall-ID: #{cid}\r\nCSeq: 1 INVITE\r\nContent-Length: 0\r\n\r\n" end
ph = {{192, 0, 2, 10}, 5060}; ph2 = {{192, 0, 2, 20}, 5060}; edge = {{127, 0, 0, 1}, 5060}
t0 = DateTime.utc_now() |> DateTime.add(-60)
for {src, dst, first, cid, ms} <- [{ph, edge, "INVITE sip:102@#{d} SIP/2.0", "shots-a-${run}@192.0.2.10", 0}, {edge, ph, "SIP/2.0 100 Trying", "shots-a-${run}@192.0.2.10", 4}, {edge, ph2, "INVITE sip:102@#{d} SIP/2.0", "shots-b-${run}@q", 21}, {ph2, edge, "SIP/2.0 180 Ringing", "shots-b-${run}@q", 160}, {edge, ph, "SIP/2.0 180 Ringing", "shots-a-${run}@192.0.2.10", 162}, {ph2, edge, "SIP/2.0 200 OK", "shots-b-${run}@q", 4900}, {edge, ph, "SIP/2.0 200 OK", "shots-a-${run}@192.0.2.10", 4903}, {ph, edge, "ACK sip:102@#{d} SIP/2.0", "shots-a-${run}@192.0.2.10", 4950}, {ph, edge, "BYE sip:102@#{d} SIP/2.0", "shots-a-${run}@192.0.2.10", 55000}, {edge, ph, "SIP/2.0 200 OK", "shots-a-${run}@192.0.2.10", 55010}],
    do: Trace.Collector.ingest(Trace.Hep.encode(%{src: src, dst: dst, at: DateTime.add(t0, ms, :millisecond), payload: msg.(first, cid)}))
Trace.Collector.flush()
# Two weeks of that queue's calls, for its reports.
for d <- 0..13, h <- [8, 9, 9, 10, 11, 13, 14, 16], n <- 1..rem(d * h + h, 5)//1 do
  at = DateTime.utc_now() |> DateTime.add(-d, :day) |> Map.merge(%{hour: h, minute: n * 9})
  outcome = Enum.at(~w(answered answered answered abandoned answered overflow), rem(d + h + n, 6))
  agent = outcome == "answered" && Enum.at(exts, rem(h + n, 2)).id
  QPBX.Repo.insert!(%QPBX.Telephony.QueueCall{tenant_id: t.id, queue_id: q.id, call_uuid: Ecto.UUID.generate(), joined_at: at,
    left_at: DateTime.add(at, 4 + rem(h * n, 40)), outcome: outcome, agent_extension_id: agent || nil, wrapup_seconds: agent && 10 || nil,
    missed: if(rem(h + n, 4) == 0, do: [Enum.at(exts, 1).id], else: [])})
end
# The diagnosed call's path, and two weeks of calls with the outside, for the call reports.
path = [%{type: "number", number: "+97239990000"}, %{type: "time_condition", name: "Office hours", result: "open"}, %{type: "ivr", name: "Main menu"}, %{type: "ivr_key", key: "2", result: "ok"},
  %{type: "ring_group", id: q.id, name: "Reception"}, %{type: "ring", numbers: ["103"], result: "no_answer", by: nil}, %{type: "ring", numbers: ["101", "102"], result: "answered", by: "102"}, %{type: "recording"}]
keep = fn uuid, steps -> QPBX.Repo.insert!(%QPBX.Telephony.CallPath{call_uuid: uuid, tenant_id: t.id, steps: Enum.map(steps, &Map.put(&1, :at, DateTime.utc_now()))}) end
keep.(call, path)
trunk = Ecto.UUID.generate()
for d <- 0..13, h <- [8, 9, 9, 10, 11, 13, 14, 16], n <- 1..rem(d * h + h, 6)//1 do
  uuid = Ecto.UUID.generate()
  at = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(-d, :day) |> Map.merge(%{hour: h, minute: n * 9})
  ext = Enum.at(~w(101 102 103), rem(h + n, 3))
  row = %QPBX.Telephony.Cdr{tenant_id: t.id, leg_uuid: uuid, call_uuid: uuid, leg: "a", started_at: at, ended_at: at, duration: 90, billsec: 80 + h * n, disposition: "answered"}
  if rem(d + h + n, 3) == 0 do
    QPBX.Repo.insert!(%{row | direction: "outbound", caller_number: ext, destination: "0501234567"})
  else
    up = rem(d + h + n, 4) != 0
    QPBX.Repo.insert!(%{row | direction: "inbound", caller_number: "+97250123456#{n}", destination: Enum.at(~w(+97239990000 +97239990001), rem(n, 2)), trunk_id: trunk})
    QPBX.Repo.insert!(%{row | leg_uuid: Ecto.UUID.generate(), leg: "b", direction: "inbound", destination: ext, disposition: up && "answered" || "no_answer", billsec: up && 60 + h * n || 0})
    keep.(uuid, [%{type: "ring_group", id: q.id, name: "Reception"}, %{type: "ring", numbers: [ext], result: up && "answered" || "no_answer"}])
  end
end
IO.puts("JSON" <> Jason.encode!(%{email: u.email, tenant: t.id, call: call, queue: q.id, paging: pg.id}))`);
const adminLink = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.create_platform_admin("shots-${run}@${domain}", "Sam Ops")'`).trim().split("\n").pop();
const userLink = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${S.email}")'`).trim().split("\n").pop();

const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});
const sizes = { desktop: { width: 1440, height: 900 }, phone: { width: 390, height: 844, isMobile: true, hasTouch: true, deviceScaleFactor: 2 } };

const snap = (page, name, size, theme) => shot(page, `${out}/${name}-${size}-${theme}.png`, sizes[size], theme, size === "desktop");

const signIn = (link) => setUpAccount(browser, link, base, password);

try {
  const anon = await browser.newPage();
  // A dark system with the light theme chosen by hand: the page must be light.
  await anon.emulateMediaFeatures([{ name: "prefers-color-scheme", value: "dark" }]);
  await anon.goto(`${base}/login`, { waitUntil: "networkidle0" });
  await anon.evaluate(() => document.documentElement.setAttribute("data-theme", "light"));
  const bg = await anon.evaluate(() => getComputedStyle(document.body.firstElementChild).backgroundColor);
  console.log(`light theme on a dark system: ${bg === "rgb(238, 242, 245)" ? "light" : "NOT light (" + bg + ")"}`);
  await anon.emulateMediaFeatures([{ name: "prefers-color-scheme", value: "light" }]);
  await anon.goto(`${base}/login`, { waitUntil: "networkidle0" });
  for (const size of ["desktop", "phone"]) for (const theme of ["light", "dark"]) await snap(anon, "login", size, theme);
  // The language menu, open (it opens on focus).
  await anon.setViewport({ width: 1440, height: 900 });
  await anon.focus("#language-menu [role=button]");
  await anon.screenshot({ path: `${out}/login-language-menu-desktop-light.png` });
  await anon.goto(`${base}/locale/ar`, { waitUntil: "networkidle0" });
  await anon.goto(`${base}/login`, { waitUntil: "networkidle0" });
  await snap(anon, "login-ar", "desktop", "light");

  const admin = await signIn(adminLink);
  for (const path of ["/platform", "/platform/health", "/platform/health/backups", "/platform/calls", "/platform/tenants", "/platform/tenants/new", `/platform/tenants/${S.tenant}`, "/platform/numbers", "/platform/numbering", "/platform/trunks", "/platform/plans", "/platform/admins", "/platform/protection", "/platform/limits", "/platform/fraud", "/platform/firewall", "/platform/alerts", "/platform/audit", "/platform/settings", "/platform/emails?kind=alert_raised&locale=en"]) {
    await admin.goto(base + path, { waitUntil: "networkidle0" });
    const name = "platform" + path.replace(/\?.*$/, "").replace("/platform", "").replace(S.tenant, "one").replace(/\//g, "-");
    await snap(admin, name, "desktop", "light");
  }
  await snap(admin, "platform-plans", "desktop", "dark");
  await admin.goto(`${base}/platform/alerts`, { waitUntil: "networkidle0" });
  const open = await admin.$("[id^=open-]");
  if (open) {
    await open.click();
    await admin.waitForSelector("#deliveries", { timeout: 5000 }).catch(() => {});
    await snap(admin, "platform-alerts-details", "desktop", "light");
  }

  await admin.goto(`${base}/locale/ar`, { waitUntil: "networkidle0" });
  for (const page of ["health", "limits", "firewall", "settings", "audit"]) {
    await admin.goto(`${base}/platform/${page}`, { waitUntil: "networkidle0" });
    await snap(admin, `platform-${page}-ar`, "desktop", "light");
  }

  const user = await signIn(userLink);
  for (const path of ["/app", "/app/extensions", "/app/users", "/app/me", "/app/queues", `/app/queues/${S.queue}`, `/app/queues/${S.queue}/live`, "/app/queues/reports?from=&to=", "/app/paging-groups", `/app/paging-groups/${S.paging}`, "/app/fax-boxes/new", "/app/routes", "/app/dial-rules", "/app/call-settings", "/app/feature-codes", "/app/live-calls", "/app/calls", `/app/calls/${S.call}`, "/app/calls/reports?from=&to=", "/app/api-keys", "/app/account"]) {
    await user.goto(base + path, { waitUntil: "networkidle0" });
    const name = "tenant" + path.replace("/app", "").replace(/\?.*/, "").replace(S.queue, "one").replace(S.paging, "one").replace(S.call, "one").replace(/\//g, "-");
    await snap(user, name, "desktop", "light");
    await snap(user, name, "phone", "light");
  }
  // Three months (by week), a column's numbers open.
  await user.goto(`${base}/app/queues/reports`, { waitUntil: "networkidle0" });
  await user.setViewport(sizes.desktop);
  await user.waitForSelector(".phx-connected #last-90");
  await user.click("#last-90");
  await user.waitForFunction(() => document.querySelector("#by-day figcaption")?.textContent.includes("week"));
  await user.focus("#by-day [role=img]:last-child");
  await snap(user, "tenant-queues-reports-weeks", "desktop", "light");
  await user.goto(`${base}/app/extensions`, { waitUntil: "networkidle0" });
  await user.setViewport(sizes.phone);
  await user.click("#menu-button");
  await snap(user, "tenant-menu", "phone", "dark");
  await user.goto(`${base}/locale/ar`, { waitUntil: "networkidle0" });
  await user.goto(`${base}/app/extensions`, { waitUntil: "networkidle0" });
  await snap(user, "tenant-extensions-ar", "desktop", "light");
  await user.goto(`${base}/app/fax-boxes/new`, { waitUntil: "networkidle0" });
  await snap(user, "tenant-fax-box-ar", "desktop", "light");
  await user.goto(`${base}/app/dial-rules`, { waitUntil: "networkidle0" });
  await snap(user, "tenant-dial-rules-ar", "desktop", "light");
  await user.goto(`${base}/app/queues/${S.queue}/live`, { waitUntil: "networkidle0" });
  await snap(user, "tenant-queue-live-ar", "desktop", "light");
  await user.goto(`${base}/app/calls/reports`, { waitUntil: "networkidle0" });
  await snap(user, "tenant-calls-reports-ar", "desktop", "light");
  await user.goto(`${base}/app/calls/${S.call}`, { waitUntil: "networkidle0" });
  await snap(user, "tenant-call-ar", "desktop", "light");
  await user.goto(`${base}/app/call-settings`, { waitUntil: "networkidle0" });
  await snap(user, "tenant-call-settings-ar", "desktop", "dark");
  await user.goto(`${base}/app/queues/reports`, { waitUntil: "networkidle0" });
  await snap(user, "tenant-queue-reports-ar", "desktop", "light");
  await snap(user, "tenant-queue-reports-ar", "desktop", "dark");
  console.log(out);
} finally {
  await browser.close();
  rpc(`${cleanup}\nIO.puts("JSON{}")`);
}

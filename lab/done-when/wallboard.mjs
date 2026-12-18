// #36 lab check: a queue's live page (/app/queues/<id>/live) in Chrome, never reloaded, during
// real calls: a caller waiting with the wait counting, the agent's phone ringing, the agent on a
// call, resting, paused from the phone (*46) and available again. The same at that moment from
// GET /v1/queues/:id/live, and the queue's events on the event stream. SIP agents on the server:
// 101 calls queue 600, agent 102 rings until told to answer. The throwaway tenant is removed after.
// usage: node lab/done-when/wallboard.mjs <vm-ip>
import puppeteer from "puppeteer-core";
import { reporter, rpcVia, setUpAccount, sipuaOn, sleep, sshTo } from "./lib.mjs";

const vm = process.argv[2];
const domain = "pbx.lab.test";
const base = `https://portal.${domain}`;
const run = Date.now().toString(36);
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);
const cleanup = `for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "wb-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})`;

const S = rpc(`${cleanup}
alias QPBX.Core
a = {:system, "lab"}
{:ok, t} = Core.create_tenant(%{name: "Wallboard", slug: "wb-${run}", timezone: "Asia/Jerusalem", locale: "en", plan_id: hd(Core.list_plans()).id}, a)
{:ok, _} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}, {:system, "lab"})
{:ok, u} = Core.create_user(t, %{email: "wb-${run}@x.test", name: "Dana"}, "tenant_admin", a)
s = Core.scope_for(u)
ext = for n <- ~w(101 102), into: %{} do
  {:ok, e} = Core.create_extension(s, %{number: n, name: "E" <> n}, a)
  {:ok, _, pw} = Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, a)
  {n, %{id: e.id, pw: pw}}
end
{:ok, q} = Core.create_queue(s, %{name: "Support", number: "600", ring_seconds: 60, wrapup_seconds: 10, members: [%{extension_id: ext["102"].id}]}, a)
{:ok, _, token} = Core.create_api_key(s, %{name: "wb", scopes: ["read"]}, u)
IO.puts("JSON" <> Jason.encode!(%{email: u.email, domain: t.sip_domain, ext: ext, queue: q.id, token: token}))`);
const link = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${S.email}")'`).trim().split("\n").pop();

const { check, done } = reporter();
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});
const caller = sipuaOn(vm);
const agent = sipuaOn(vm);
const agentId = S.ext["102"].id;

try {
  const page = await setUpAccount(browser, link, base, "wb-password-" + run);
  await page.goto(`${base}/app/queues/${S.queue}/live`, { waitUntil: "networkidle0" });
  let loads = 0;
  page.on("load", () => loads++);

  // From a page with no CSP (the API's own origin): the live state and the event stream, as a client would.
  const client = await (await browser.createBrowserContext()).newPage();
  await client.goto(`${base}/health`);
  await client.evaluate((token) => {
    window.events = [];
    const b64 = btoa(token).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_");
    const ws = new WebSocket(`wss://${location.host}/v1/socket/websocket?vsn=2.0.0`, ["phoenix", `base64url.bearer.phx.${b64}`]);
    ws.onopen = () => ws.send(JSON.stringify(["1", "1", "events", "phx_join", {}]));
    ws.onmessage = (m) => { const [, , , ev, body] = JSON.parse(m.data); if (ev === "event") window.events.push(body); };
  }, S.token);
  const api = () => client.evaluate(async (path, token) => (await (await fetch(path, { headers: { authorization: `Bearer ${token}` } })).json()).data, `/v1/queues/${S.queue}/live`, S.token);

  const text = (sel) => page.$eval(sel, (e) => e.textContent.replace(/\s+/g, " ").trim()).catch(() => "");
  // Polls the open page until `sel` matches (seconds); the text seen last.
  const shows = async (sel, re, seconds = 10) => {
    let seen = "";
    for (let i = 0; i < seconds * 5; i++) {
      seen = await text(sel);
      if (re.test(seen)) return [true, seen];
      await sleep(200);
    }
    return [false, seen];
  };
  // The chip only: the row also holds the choice of every status.
  const chip = `#agent-${agentId} > span:nth-of-type(3)`;

  await agent.send({ cmd: "phone", name: "p102", ip: "127.0.0.71", user: "102-desk", domain: S.domain, password: S.ext["102"].pw, mode: "ring" });
  await caller.send({ cmd: "phone", name: "p101", ip: "127.0.0.70", user: "101-desk", domain: S.domain, password: S.ext["101"].pw });
  check("nobody waiting, the agent available", (await shows("#no-callers", /Nobody/))[0] && (await shows(chip, /^Available$/))[0], await text(chip));

  const call = await caller.send({ cmd: "call", from: "p101", to: "600", hold: true, wait: 10 });
  check("101 is answered by the queue", call.status === "200", call.status);
  check("the page shows one caller waiting, 101", (await shows("#stat-waiting", /1$/))[0] && (await shows("#callers", /101.*Ringing an agent/))[0], await text("#callers"));
  check("…and the agent ringing", (await shows(chip, /^Ringing$/))[0], await text(chip));
  const wait = async () => (await text("#stat-longest")).match(/(\d+):(\d\d)$/)?.slice(1).reduce((m, s) => m * 60 + +s, 0);
  const before = await wait();
  await sleep(3000);
  const after = await wait();
  check("…the wait counting", after > before, `${before} s, then ${after} s`);
  let live = await api();
  check("the API says the same", live.waiting === 1 && live.longest_wait_seconds >= after && live.agents[0].state === "ringing", JSON.stringify(live).slice(0, 200));

  await agent.send({ cmd: "answer", name: "p102" });
  const onCall = await shows(chip, /^On a call$/);
  check("102 answers: the agent on a call, nobody waiting", onCall[0] && (await shows("#stat-waiting", /0$/))[0], onCall[1]);
  await caller.send({ cmd: "bye", dialog: call.dialog });
  const resting = await shows(chip, /^Resting after a call$/);
  check("the call over: resting", resting[0], resting[1]);

  const pause = await agent.send({ cmd: "call", from: "p102", to: "*462", hold: true, wait: 10 });
  check("*462 from the phone: paused for lunch on the page", pause.status === "200" && (await shows(chip, /^Paused: lunch$/, 15))[0], await text(chip));
  await page.select(`#agent-status-${agentId}`, "available");
  check("set to available on the page: available after the rest", (await shows(chip, /^Available$/, 15))[0], await text(chip));
  live = await api();
  check("…and by the API", live.agents[0].state === "available" && live.waiting === 0, JSON.stringify(live.agents[0]));

  const events = (await client.evaluate(() => window.events)).map((e) => e.type + (e.data.status ? ":" + e.data.status : ""));
  const wanted = ["queue.joined", "queue.answered", "agent.status_changed:paused", "agent.status_changed:available"];
  check("the event stream carried each change, in order", JSON.stringify(events.filter((t) => /^(queue|agent)\./.test(t))) === JSON.stringify(wanted), events.join(" "));
  check("the page was never reloaded", loads === 0, loads);
} finally {
  caller.kill();
  agent.kill();
  await browser.close();
  rpc(`${cleanup}\nIO.puts("JSON1")`);
}
process.exit(done());

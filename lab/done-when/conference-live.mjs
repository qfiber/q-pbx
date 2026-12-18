// #33 lab check: a live conference room controlled from the portal, in Chrome. Three phones
// (SIP agents on the server) dial room 700; the room's page, never reloaded, lists them as they
// join (conference events). From the page: 101 muted (FreeSWITCH no longer lets it speak), 103
// removed (its call ends), the room locked, then recorded while 102 talks; the recording
// appears among the tenant's recordings, direction "conference". The throwaway tenant is
// removed after; its plan (with recording) is kept for the next run.
// usage: node lab/done-when/conference-live.mjs <vm-ip>
import puppeteer from "puppeteer-core";
import { reporter, rpcVia, setUpAccount, sipuaOn, sleep, sshTo } from "./lib.mjs";

const vm = process.argv[2];
const domain = "pbx.lab.test";
const base = `https://portal.${domain}`;
const run = Date.now().toString(36);
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);
const cleanup = `for t <- QPBX.Core.list_tenants(), String.starts_with?(t.slug, "cfl-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})`;

const S = rpc(`${cleanup}
alias QPBX.Core
a = {:system, "lab"}
plan = Enum.find(Core.list_plans(), &(&1.name == "cfl-lab")) || elem(Core.create_plan(%{name: "cfl-lab", max_extensions: 10, features: %{"recording" => true}}, a), 1)
{:ok, t} = Core.create_tenant(%{name: "Conference live", slug: "cfl-${run}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}, a)
{:ok, _} = QPBX.Core.create_dial_rule(%QPBX.Core.Scope{kind: :tenant, tenant_id: t.id}, %{target_type: "tenant", pattern: "+.", action: "allow", name: "All outside numbers"}, {:system, "lab"})
{:ok, u} = Core.create_user(t, %{email: "cfl-${run}@x.test", name: "Dana"}, "tenant_admin", a)
s = Core.scope_for(u)
pw = for n <- ~w(101 102 103), into: %{} do
  {:ok, e} = Core.create_extension(s, %{number: n, name: "E" <> n}, a)
  {:ok, _, pw} = Core.add_device(s, e, %{label: "desk", kind: "desk_phone"}, a)
  {n, pw}
end
{:ok, room} = Core.create_conference(s, %{name: "Board", number: "700"}, a)
IO.puts("JSON" <> Jason.encode!(%{email: u.email, domain: t.sip_domain, pw: pw, room: room.id, tenant: t.id}))`);
const link = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.setup_link("${S.email}")'`).trim().split("\n").pop();

// The room as FreeSWITCH has it (QPBX.Telephony.Rooms.live/1, on the leader).
const live = () =>
  rpc(`IO.puts("JSON" <> Jason.encode!(QPBX.Core.Leader.run(QPBX.Telephony.Rooms, :live, ["${S.room}"])))`);

const { check, done } = reporter();
const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});
const ua = sipuaOn(vm);
const dialogs = {};

// Polls `fn` until it returns something truthy, at most `seconds`.
const until = async (fn, seconds = 10) => {
  for (let i = 0; i < seconds * 4; i++) {
    const v = await fn();
    if (v) return v;
    await sleep(250);
  }
  return null;
};
const memberIds = (page) =>
  page.$$eval("#room-members li", (lis) => lis.map((li) => ({ id: li.id.replace("member-", ""), text: li.textContent.replace(/\s+/g, " ").trim() })));
const memberOf = async (page, number) => (await memberIds(page)).find((m) => m.text.startsWith(number));
const click = (page, sel) => page.$eval(sel, (b) => b.click());

try {
  const page = await setUpAccount(browser, link, base, "cfl-password-" + run);
  await page.goto(`${base}/app/conferences/${S.room}`, { waitUntil: "networkidle0" });
  let loads = 0;
  page.on("load", () => loads++);
  check("the room's page: nobody in the room yet", (await page.content()).includes("Nobody is in the room."));

  for (const [i, n] of ["101", "102", "103"].entries()) {
    await ua.send({ cmd: "phone", name: `p${n}`, ip: `127.0.0.${80 + i}`, user: `${n}-desk`, domain: S.domain, password: S.pw[n] });
    const r = await ua.send({ cmd: "call", from: `p${n}`, to: "700", hold: true, wait: 10 });
    dialogs[n] = r.dialog;
  }
  const three = await until(async () => (await memberIds(page)).length === 3 && memberIds(page), 15);
  check("the three callers appear on the page as they join (no reload)", three && loads === 0, JSON.stringify(three));

  const m101 = await memberOf(page, "101");
  await click(page, `#room-mute-${m101.id}`);
  const muted = await until(() => live().members.find((m) => m.number === "101" && m.muted));
  const shown = await until(async () => /Muted/.test((await memberOf(page, "101"))?.text || ""));
  check("Mute: FreeSWITCH no longer lets 101 speak; the page shows it muted", muted && shown, JSON.stringify(muted));

  const m103 = await memberOf(page, "103");
  await click(page, `#room-kick-${m103.id}`);
  const left = await until(() => !live().members.some((m) => m.number === "103") && live().members);
  const gone = await until(async () => (await memberIds(page)).length === 2);
  const channel = rpc(`
rows = for %{host: h} <- QPBX.Telephony.media_servers(), {:ok, l} <- [QPBX.Telephony.ESL.Connection.api(h, "show channels as json")], row <- Jason.decode!(l)["rows"] || [], do: row
IO.puts("JSON" <> Jason.encode!(Enum.any?(rows, &(&1["cid_num"] == "103"))))`);
  check("Remove: 103 leaves the room and its call ends; the page lists two", left && gone && channel === false, JSON.stringify(left));

  await click(page, "#room-lock");
  check("Lock the room: FreeSWITCH has it locked", await until(() => live().locked), "");

  await click(page, "#room-record");
  const recording = await until(() => live().recording);
  await ua.send({ cmd: "audio", dialog: dialogs["102"], seconds: 4 });
  await click(page, "#room-stop_recording");
  const stored = await until(
    () =>
      rpc(`s = %QPBX.Core.Scope{kind: :tenant, tenant_id: "${S.tenant}"}
IO.puts("JSON" <> Jason.encode!(for r <- QPBX.Telephony.list_recordings(s, %{"direction" => "conference"}), do: %{size: r.size, from: r.from}))`)[0],
    40,
  );
  check("Record, then stop: the room's recording is stored (direction conference)", recording && stored?.size > 1024 && stored.from === "Board", JSON.stringify(stored));
  check("the page was never reloaded", loads === 0, loads);
} finally {
  for (const d of Object.values(dialogs)) await ua.send({ cmd: "bye", dialog: d }).catch(() => {});
  ua.kill();
  await browser.close();
  rpc(`${cleanup}\nIO.puts("JSON1")`);
}
process.exit(done());

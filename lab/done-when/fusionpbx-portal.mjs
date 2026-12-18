// #80 lab check: both lab FusionPBX domains imported into two companies from the platform's page.
//   node lab/done-when/fusionpbx-portal.mjs <vm-ip>
// The exports `priv/migration/fusionpbx-export.sh` wrote on the lab FusionPBX (dental.lab.test and
// law.lab.test, in ~/.local/share/qpbx-lab/mig/) are uploaded in Chrome on each company's import
// page by a throwaway platform admin: the dry run lists them and writes nothing, Import makes them.
// Nothing is reported as not carried over that Q-PBX has: what is skipped is only what has no
// equivalent here (a call sent to a paging group). Then the companies hold what the domains held.
import { existsSync } from "node:fs";
import puppeteer from "puppeteer-core";
import { dropPlatformAdmins, lab, reporter, rpcVia, setUpAccount, sleep, sshTo } from "./lib.mjs";

const vm = process.argv[2] ?? "192.168.10.31";
const domain = "pbx.lab.test";
const run = Date.now().toString(36);
const password = "fpp-password-" + run;
const ssh = sshTo(vm);
const rpc = rpcVia(ssh);
const { check, done } = reporter();
const files = { dental: `${lab}/mig/fusionpbx-dental-export.tar.gz`, law: `${lab}/mig/fusionpbx-law-export.tar.gz` };
const numbers = { dental: ["+97235551000", "+97235551001", "+97235551002"], law: ["+97239990000"] };
for (const f of Object.values(files)) if (!existsSync(f)) throw new Error(`missing ${f}`);

const cleanup = `
alias QPBX.Core
for t <- Core.list_tenants(), String.starts_with?(t.slug, "fpp-"), do: QPBX.Telephony.delete_tenant(t, {:system, "lab"})
p = %Core.Scope{kind: :platform}
for old <- Core.list_trunks(p), String.starts_with?(old.name, "fpp-") do
  for d <- Core.list_dids(p), d.trunk_id == old.id, do: Core.delete_did(p, d, {:system, "lab"})
  Core.delete_trunk(p, old, {:system, "lab"})
end`;

dropPlatformAdmins(ssh, "fpp-");
const T = rpc(`${cleanup}
a = {:system, "lab"}
plan = Enum.find(Core.list_plans(), &(&1.name == "fusion-lab")) || elem(Core.create_plan(%{name: "fusion-lab",
  max_extensions: 20, max_queues: 5, max_conferences: 5, max_ivrs: 10}, a), 1)
{:ok, trunk} = Core.create_trunk(p, %{name: "fpp-${run}", auth_mode: "ip", addresses: [%{host: "192.0.2.96"}]}, a)
ids = for {name, nums} <- [dental: ~w(${numbers.dental.join(" ")}), law: ~w(${numbers.law.join(" ")})], into: %{} do
  {:ok, t} = Core.create_tenant(%{name: "fpp #{name}", slug: "fpp-${run}-#{name}", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}, a)
  for n <- nums, do: {:ok, _} = Core.create_did(p, %{number: n, trunk_id: trunk.id, tenant_id: t.id}, a)
  {name, t.id}
end
IO.puts("JSON" <> Jason.encode!(ids))`);
const adminLink = ssh(`sudo /usr/local/sbin/qpbx eval 'QPBX.Release.create_platform_admin("fpp-${run}@${domain}", "Lab")'`).trim().split("\n").pop();

const browser = await puppeteer.launch({
  executablePath: "/usr/bin/google-chrome",
  headless: true,
  args: [`--host-resolver-rules=MAP *.${domain} ${vm}`, "--ignore-certificate-errors"],
});

// The report's rows: kind, name, status, notes.
const rows = (page) =>
  page.$$eval("#report tbody tr", (trs) =>
    trs.map((tr) => [...tr.querySelectorAll("td")].map((td) => td.innerText.trim())));

try {
  const page = await setUpAccount(browser, adminLink, `https://portal.${domain}`, password);
  page.on("dialog", (d) => d.accept());

  for (const name of ["dental", "law"]) {
    const id = T[name];
    await page.goto(`https://portal.${domain}/platform/tenants/${id}/import`, { waitUntil: "networkidle0" });
    await page.waitForSelector("[data-phx-main].phx-connected");
    const input = await page.$("#upload-form input[type=file]");
    await input.uploadFile(files[name]);
    await sleep(1500);
    await page.click("#upload-form button[type=submit], #upload-form button");
    await page.waitForSelector("#report", { timeout: 60000 });
    const dry = await rows(page);
    const before = rpc(`IO.puts("JSON" <> Jason.encode!(length(QPBX.Core.list_extensions(%QPBX.Core.Scope{kind: :tenant, tenant_id: "${id}"}))))`);
    check(`${name}: the dry run lists ${dry.length} items and writes nothing`, dry.length > 5 && before === 0, dry.length);

    await page.click("#do-import");
    await page.waitForFunction(() => document.body.innerText.includes("What was imported"), { timeout: 120000 });
    const report = await rows(page);
    for (const r of report) console.log(`  ${r.join(" | ")}`);
    const skipped = report.filter((r) => /not imported|skipped/i.test(r[2]));
    const noEquivalent = (r) => /cannot be sent to a paging group|has no equivalent here/.test(r[3]);
    check(`${name}: nothing skipped that Q-PBX has`, skipped.every(noEquivalent), JSON.stringify(skipped));
    const later = report.filter((r) => /this version/.test(r[3]));
    check(`${name}: no note leaves anything for a later version`, later.length === 0, JSON.stringify(later));

    const got = rpc(`
s = %QPBX.Core.Scope{kind: :tenant, tenant_id: "${id}"}
IO.puts("JSON" <> Jason.encode!(%{
  extensions: length(QPBX.Core.list_extensions(s)), ring_groups: length(QPBX.Core.list_ring_groups(s)),
  ivrs: length(QPBX.Core.list_ivrs(s)), queues: length(QPBX.Core.list_queues(s)),
  conferences: length(QPBX.Core.list_conferences(s)), paging: length(QPBX.Core.list_paging_groups(s)),
  numbers: Enum.count(QPBX.Core.list_dids(s), & &1.destination_type)}))`);
    const want = name === "dental"
      ? { extensions: 8, ring_groups: 4, ivrs: 4, queues: 1, conferences: 1, paging: 1, numbers: 3 }
      : { extensions: 3, ring_groups: 1, ivrs: 1, queues: 0, conferences: 0, paging: 0, numbers: 1 };
    check(`${name}: the company holds what the domain held`, Object.entries(want).every(([k, v]) => got[k] === v), JSON.stringify(got));
  }
} finally {
  await browser.close();
  rpc(`${cleanup}\nIO.puts("JSON1")`);
  dropPlatformAdmins(ssh, "fpp-");
}
process.exit(done());

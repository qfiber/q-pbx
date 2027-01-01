# Firewall (`QPBX.Firewall`)

**Purpose:** platform and tenant allow/block lists, stored in Postgres (the source of truth)
and applied to named nftables sets through the `qpbx-fwd` helper (`fwd/`). Kamailio reads the
SIP allow entries through a view (below).

**Public API** (`QPBX.Firewall`; exported `Entry`, `Sync`):
- `list_entries/1` (`level:`, `tenant_id:`), `get_entry!/1`, `change_entry/1`
- `create_entry(attrs, actor, client_ip \\ nil)`: audited; broadcasts `FirewallChanged`; with
  `client_ip`, `{:error, :admin_lockout}` when that address could no longer reach the platform
  administration afterwards (checked inside the transaction)
- `delete_entry(entry, actor, client_ip \\ nil)`: audited; `{:error, :last_management_entry}`
  when it would remove the last non-expiring management entry; `:admin_lockout` as above
- `tenant_entries_valid?(tenant_id)`: a company's entries, written here from another cell, are such as a company may add.
- `admin_allowed?(ip_tuple)`: may this address reach the platform administration (pages,
  login, platform API keys); see admin entries below
- `allowlisted?(ip_tuple, scope)`: on the platform allowlist for that scope (or "all"); scope
  "login" matches only "login" entries
- `ban(ip, reason, seconds, actor, office_tenant_id \\ nil)`: automatic SIP block (`reason`
  "auto: ..."), extended by later bans, never shortened; `{:ok, :allowlisted}` on the platform
  SIP allowlist, `{:ok, :office_ip}` inside an office IP entry of `office_tenant_id` (the tenant
  whose logins failed); another tenant's office IP is blocked like any address;
  `{:error, :invalid_address}`. Broadcasts `FirewallChanged`.
- `office_ip?(ip_tuple, tenant_id)`: inside an office IP entry of that tenant (nil: false)
- `block(ip, scope, reason, seconds, actor)`: the same automatic block for `"mail"` (or another
  scope); `{:ok, :allowlisted}` when the platform allowlist has the address for that scope.
- `unban(ip, actor)`: removes the automatic SIP block of an address (manual entries stay)
- `sync_now/0`, `sync_status/0` (`%{at, errors, skipped}`), `helper_sets_flag/0`

**Entries:** level `platform` (any kind and scope) or `tenant` (allow + scope `sip` only,
prefix at most /24 for IPv4 or /48 for IPv6). Scope `ssh | sip | https | mail | all | admin | login` (`mail`: port 25, faxes by email). Optional
`expires_at`, required `reason`, author recorded (an admin, a user, an API key or the system). Management entry = platform allow with scope
`ssh` or `all`.

**Sign-in limit entries (scope `login`, platform allow only):** enforced by the app
(`QPBX.Web.LoginProtection`), never in nftables or Kamailio. An address inside one is never
blocked by the failed sign-in limits; it still gets the human check. `all` and `https` do not
imply it. Listed on the Firewall page as "Sign-in limits: skipped".

**Admin entries (scope `admin`, platform level, `QPBX.Firewall.AdminAccess`):** enforced by the
app, never in nftables (the admin pages share port 443). With no admin allow entry, everyone
reaches the platform administration (as before). With one, only addresses inside an admin or
`all` allow entry. An admin block entry refuses an address either way; an allow entry wins over
it. Removing the last admin allow entry opens the administration to all again.

**Sets:** `<kind>_<scope>_<v4|v6>`: 16 sets, listed by `QPBX.Firewall.Sets.all/0`. Scope
`all` fills the ssh, sip, https and mail sets; scopes `admin` and `login` fill none. Meaning comes from the base ruleset (Ansible
`nftables` role): SSH accepted only from `allow_ssh_*`; SIP/HTTPS/mail `allow_*` accepted before
`block_*` dropped (the platform allowlist wins). Tenant entries stay out of the sets: they act
only in Kamailio, for their own tenant, and a platform block applies to an office IP too. Its `output` chain lets only the accounts that use them
reach the services on this machine (the app's port 4000 and HEP, Kamailio's JSON-RPC 5071,
FreeSWITCH's SIP 5080/5082 and event socket 8021, PostgreSQL 5432): root, `qpbx`, `www-data`
(nginx), `kamailio`, `freeswitch`, `postgres`, each only for the ports it needs; anyone else
is refused. A script on the server that calls one of them runs as root (`sudo curl ...`).

**Sync (`QPBX.Firewall.Sync`, one per node):** on every `FirewallChanged` event (cluster-wide
PubSub) and every 60 s, replaces all 16 sets with the database's active entries. Expiring
block entries go with the seconds left (`Sets.timeouts/2`), so the kernel drops them even
while the app is down; other expired entries drop out at the next run. Automatic bans that
expired over a week ago are deleted (the audit log keeps them). If no management entry exists, the SSH allow sets are left
untouched (lockout guard). A run that fails after a good one is tried again in 5 seconds, then every
minute. In a cell it does
the same for the servers without the app (`remote_hosts`, `QPBX_FWD_REMOTE_HOSTS`: edge, data
and witness servers) through `Helper.Remote`: OTP's SSH client, one connection per run, as
`qpbx-relay`, whose key runs only `qpbx-fwd -relay` there (`QPBX.Core.CellSSH`; key and host keys in
`/etc/qpbx/fwd-ssh`); their errors are named `<address>/<set>`.

**Events emitted:** `QPBX.Events.FirewallChanged` (v1). **Consumed:** the same event.
**Telemetry:** `[:qpbx, :firewall, :sync]` with `duration` and `errors`.

**Config:** `config :qpbx, QPBX.Firewall, helper: Helper.Socket | Helper.Noop | fake,
socket: path, reconcile_interval: ms, retry_after: ms, reconcile_on_start: bool, remote_hosts: [address]`.
The adapter's one callback is `replace_all(target, [{set, addresses,
timeouts}])`, `target` `:local` or a remote address.

**Kamailio:** SIP allow entries (scope `sip` or `all`, not expired) are also a view,
`kamailio.address`, for Kamailio's permissions module (group 1 platform, group 2 tenant
office IPs with tag = tenant id; the view also carries the edge area's registration-trunk
carrier addresses as groups 1000 + edge id); `QPBX.Edge` reloads it on `FirewallChanged` and
every minute.

**Gotchas:** the app never runs `nft`. Seed management IPs on install with
`QPBX.Release.seed_management_ips/1` (platform allow, scope `ssh` only; servers installed
before keep their `all` entries). Tests that create entries must wait for
`Sync.status/0` before ending (the Sync process shares the sandbox).

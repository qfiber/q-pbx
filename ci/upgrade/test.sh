#!/usr/bin/env bash
# An upgrade from a published release to this commit, as a customer's server does it: a fresh
# Debian 13 container (ci/calls/Containerfile), the release installed by its own install.sh, its
# own call suite run to fill the database, then `qpbx upgrade`, `qpbx rollback` and the upgrade
# once more by this commit's own script. After each: no table lost a row and a phone registers with
# the password it had; in the end this commit's call suite. Any 1.x must upgrade straight to any
# later 1.x (docs/DECISIONS.md, 2027-01-02).
#   ci/upgrade/test.sh <tag, e.g. v1.0.0 | latest>
# Needs podman, ansible-core and gpg, the packages of this commit in out/ and the tag in git.
# About 20 minutes. On failure logs go to ci/upgrade/logs/. KEEP=1 leaves the container running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
releases=https://github.com/qfiber/q-pbx/releases
from=${1:?the release to upgrade from, e.g. v1.0.0 or latest}
[[ $from != latest ]] || from=$(curl -fsS -o /dev/null -w '%{redirect_url}' "$releases/latest" | sed 's|.*/||')
# Newer than a release of the same number, older than the next one.
to=v$(sed -n 's/^ *version: "\(.*\)",$/\1/p' "$root/mix.exs")+ci
name=qpbx-ci-upgrade-${from//[^0-9a-z]/-}
port=${QPBX_CI_SSH_PORT:-2224}
work=$(mktemp -d)
log() { printf '\n== %s %s\n' "$(date +%T)" "$*"; }
on() { podman exec "$name" "$@"; }
finish() {
  local status=$?
  if [[ $status != 0 ]] && podman container exists "$name"; then
    mkdir -p "$here/logs"
    for f in /etc/qpbx-install/install.log /var/lib/qpbx-upgrade/upgrade.log; do on cat "$f" > "$here/logs/$(basename "$f")" 2>&1 || true; done
    for unit in qpbx kamailio freeswitch nginx; do on journalctl -u "$unit" --no-pager > "$here/logs/$unit.log" 2>&1 || true; done
    echo "FAILED: logs in ci/upgrade/logs/"
  fi
  GNUPGHOME=$work/gpg gpgconf --kill all 2>/dev/null || true
  [[ ${KEEP:-0} == 1 ]] || podman rm -f "$name" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap finish EXIT

log "$from, its signature checked, signed again with a key of this run (the release key is not here)"
mkdir -p "$work/from" "$work/old" && install -d -m 700 "$work/gpg"
for f in install.sh qpbx-bundle.tar.gz qpbx-bundle.tar.gz.sig; do curl -fsSL -o "$work/from/$f" "$releases/download/$from/$f"; done
gpg --homedir "$work/gpg" --batch --dearmor < "$root/packaging/release/qpbx-release.asc" > "$work/release.gpg"
gpgv --keyring "$work/release.gpg" "$work/from/qpbx-bundle.tar.gz.sig" "$work/from/qpbx-bundle.tar.gz"
export GNUPGHOME=$work/gpg
gpg --batch --quiet --passphrase '' --quick-gen-key upgrade-test@example.com ed25519 sign never
gpg --armor --export upgrade-test@example.com > "$work/from/key.asc"
gpg --batch --yes --detach-sign -u upgrade-test@example.com -o "$work/from/qpbx-bundle.tar.gz.sig" "$work/from/qpbx-bundle.tar.gz"
"$root/packaging/release/build-bundle.sh" "$to" upgrade-test@example.com >/dev/null
mkdir "$work/to" && cp "$root"/out/release/qpbx-bundle.tar.gz{,.sig} "$work/to/"
git -C "$root" archive "$from" ci/calls lab | tar x -C "$work/old"
# The old suite removes its companies when it ends: here they are what the upgrade must keep.
sed -i "s/^    app(CLEANUP + .*JSON{}.*/    pass/" "$work/old/ci/calls/run.py"
[[ $(grep -c '^    pass$' "$work/old/ci/calls/run.py") == 1 ]] || { echo "the end of $from's call suite changed: adapt the line above"; exit 1; }

log "a fresh server"
ssh-keygen -q -t ed25519 -N "" -f "$work/key"
podman build -q -t qpbx-ci-server "$root/ci/calls" >/dev/null
podman rm -f "$name" >/dev/null 2>&1 || true
podman run -d --name "$name" --privileged --systemd=always -p "127.0.0.1:$port:22" qpbx-ci-server >/dev/null
for _ in $(seq 30); do on systemctl is-system-running 2>/dev/null | grep -E "running|degraded" >/dev/null && break; sleep 1; done
podman cp "$work/key.pub" "$name:/home/debian/.ssh/authorized_keys"
on bash -c "chown debian: /home/debian/.ssh/authorized_keys && chmod 600 /home/debian/.ssh/authorized_keys"
podman cp "$work/from" "$name:/root/from" && podman cp "$work/to" "$name:/root/to"
podman cp "$root/lab/tools/sip_register.py" "$name:/root/sip_register.py"
# What only a container needs (ansible/inventories/ci/group_vars/qpbx.yml), beside the installer's inventory.
on install -d /etc/qpbx-install/group_vars
printf 'qpbx_in_container: true\nqpbx_kamailio_keepalive_timeout: 0\n' | podman exec -i "$name" tee /etc/qpbx-install/group_vars/qpbx.yml >/dev/null
podman exec -i "$name" tee /root/answers >/dev/null <<'ANSWERS'
QPBX_DOMAIN=pbx.ci.test
QPBX_ADMIN_EMAIL=admin@pbx.ci.test
QPBX_MANAGEMENT_IPS=0.0.0.0/0
QPBX_CERT_MODE=selfsigned
QPBX_COUNTRY=IL
QPBX_TIMEZONE=Asia/Jerusalem
QPBX_AUTO_UPDATES=off
ANSWERS

log "$from installed by its installer"
on bash /root/from/install.sh --answers /root/answers --yes --bundle /root/from/qpbx-bundle.tar.gz --key /root/from/key.asc > "$work/install.out" 2>&1 \
  || { tail -40 "$work/install.out"; exit 1; }

suite() { # suite FOLDER SECTIONS
  QPBX_CALLS_ONLY=$2 python3 "$1/ci/calls/run.py" debian@127.0.0.1 -p "$port" -i "$work/key" \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
}
log "$from's own call suite, its companies, calls and recordings kept"
suite "$work/old" basic,outbound,dialrules,inbound,ringgroups,timeconditions,ivr,recording,records

sql() { on runuser -u postgres -- psql -d qpbx -tAc "$1"; }
phone=$(on qpbx rpc '
alias QPBX.Core
a = {:system, "ci"}
{:ok, plan} = Core.create_plan(%{name: "Kept"}, a)
{:ok, t} = Core.create_tenant(%{name: "Kept", slug: "kept", timezone: "Asia/Jerusalem", locale: "en", plan_id: plan.id}, a)
{:ok, u} = Core.create_user(t, %{email: "admin@kept.test", name: "A"}, "tenant_admin", a)
s = Core.scope_for(u)
{:ok, e} = Core.create_extension(s, %{number: "201", name: "Kept"}, a)
{:ok, d, pw} = Core.add_device(s, e, %{label: "", kind: "softphone"}, a)
d = QPBX.Repo.preload(d, :sip_credential)
IO.puts("PHONE #{d.sip_credential.username} #{t.sip_domain} #{pw}")' | sed -n 's/^PHONE //p')
[[ -n $phone ]] || { echo "no phone made"; exit 1; }

# Rows in each table, without those that come and go by themselves.
rows() {
  sql "select format('%s %s', c.oid::regclass, (xpath('/row/n/text()', query_to_xml(format('select count(*) n from %s', c.oid::regclass), false, true, '')))[1])
    from pg_class c join pg_namespace n on n.oid = c.relnamespace where c.relkind = 'r' and n.nspname = 'public' and c.relname !~ '^oban' order by 1"
}
registers() {
  local _
  for _ in 1 2 3 4 5 6; do
    # shellcheck disable=SC2086 # user, domain and password, three words
    [[ $(on python3 /root/sip_register.py 127.0.0.1 $phone "${phone%% *}" 3600 2>/dev/null | head -1) == "SIP/2.0 200 OK" ]] && { echo "PASS  the phone registers"; return 0; }
    sleep 3
  done
  echo "FAIL  the phone does not register"
  return 1
}
kept() { # kept VERSION: on it, with every row of before and the phone's password good
  [[ $(on cat /etc/qpbx-install/version) == "$1" ]] || { echo "FAIL  the server is on $(on cat /etc/qpbx-install/version), not $1"; return 1; }
  rows > "$work/now"
  # A table that is gone was dropped by a migration on purpose: shown, not counted as lost.
  awk 'NR==FNR {now[$1] = $2; next} !($1 in now) {print "note  table " $1 " is gone"; next}
       now[$1] < $2 {print "FAIL  " $1 " had " $2 " rows, now " now[$1]; bad = 1}
       END {if (!bad) print "PASS  no table lost a row (" FNR " tables)"; exit bad}' "$work/now" "$work/before"
  registers
}

registers
rows > "$work/before"
echo "$(awk '{n += $2} END {print n}' "$work/before") rows, database version $(sql 'select max(version) from schema_migrations')"

log "$from to $to, by $from's own qpbx upgrade"
on qpbx upgrade --bundle /root/to/qpbx-bundle.tar.gz --yes
kept "$to"
echo "database version $(sql 'select max(version) from schema_migrations')"

log "back to $from"
on qpbx rollback --yes
kept "$from"

log "to $to again, by this commit's qpbx upgrade"
podman cp "$root/ansible/roles/qpbx_app/files/qpbx-upgrade" "$name:/root/qpbx-upgrade"
# The call suite's phones are gone by now: no five minutes for them.
on env QPBX_PHONES_WAIT=20 bash /root/qpbx-upgrade upgrade --bundle /root/to/qpbx-bundle.tar.gz --yes 2>&1 | tee "$work/upgrade.out"
grep -E "[1-9][0-9]* phones were registered before" "$work/upgrade.out" >/dev/null || { echo "FAIL  the registered phones were not looked at"; exit 1; }
kept "$to"

log "this commit's call suite on the upgraded server"
suite "$root" basic,inbound,recording
log "$from to $to: passed"

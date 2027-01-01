#!/usr/bin/env bash
# Install by role: the playbook into a fresh Debian 13 systemd container once per role that
# stands alone today (media, data, witness, directory; or those named as arguments), then checks
# the server runs that role's services and none of the others', and of a directory that cells
# join it (directory.sh) and that it refuses company. edge and app alone need a database on
# another server (cells steps 3 to 6) and are not tried. Same image and inventory as
# ci/calls/test.sh; needs the packages in out/. KEEP=1 leaves the last container running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
name=qpbx-ci
net=$name-roles
work=$(mktemp -d)
trap 'rm -rf "$work"; [[ ${KEEP:-0} == 1 ]] || { podman rm -f "$name"; podman network rm "$net"; } >/dev/null 2>&1 || true' EXIT
ssh-keygen -q -t ed25519 -N "" -f "$work/key"
podman build -q -t qpbx-ci-server "$root/ci/calls" >/dev/null

# The role's services; every other one must be absent.
declare -A wants=([media]="freeswitch" [data]="postgresql" [witness]="" [directory]="postgresql qpbx nginx")
all="freeswitch postgresql kamailio qpbx nginx valkey-server valkey-sentinel etcd patroni postfix"
status=0

playbook() { # log, then ansible-playbook's arguments
  (cd "$root/ansible" && QPBX_CI_KEY="$work/key" ANSIBLE_DEPRECATION_WARNINGS=False \
    ansible-playbook -i inventories/ci site.yml -l qpbx "${@:2}" > "$work/$1.log" 2>&1)
}

directory() {
  local ca=/etc/nginx/qpbx-directory-ca.pem before vars started
  before=$(podman exec "$name" sha256sum "$ca")
  # Again, the app trusting a throwaway authority that signed the web certificate (a self-signed one
  # it refuses, as any cell would): the installation joins itself as a cell.
  podman exec -i "$name" bash -s > "$work/ca.pem" <<'EOF' || { echo "FAIL directory: no web certificate"; return 1; }
set -euo pipefail
cd "$(mktemp -d)"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 -subj "/CN=Q-PBX CI CA" -keyout ca.key -out ca.pem 2>/dev/null
openssl req -new -key /etc/qpbx/tls/privkey.pem -subj /CN=portal.pbx.ci.test -out server.csr
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 30 \
  -extfile <(echo subjectAltName=DNS:portal.pbx.ci.test) 2>/dev/null | runuser -u qpbx-acme -- tee /etc/qpbx/tls/fullchain.pem >/dev/null
/usr/local/sbin/qpbx-tls-reload
cat ca.pem
EOF
  vars=$(python3 -c 'import json, sys; print(json.dumps({"qpbx_roles": ["directory"], "qpbx_outbound_ca_pem": open(sys.argv[1]).read()}))' "$work/ca.pem")
  started=$(podman exec "$name" systemctl show qpbx -p ActiveEnterTimestampMonotonic --value)
  playbook again -e "$vars" || { tail -30 "$work/again.log"; echo "FAIL directory: the second run failed"; return 1; }
  [[ $(podman exec "$name" sha256sum "$ca") == "$before" ]] || { echo "FAIL directory: another authority"; return 1; }
  # Its settings changed: skipped once, since another role had brought the app's handlers along with its own `when`.
  [[ $(podman exec "$name" systemctl show qpbx -p ActiveEnterTimestampMonotonic --value) != "$started" ]] ||
    { echo "FAIL directory: the app was not restarted"; return 1; }
  podman exec -i "$name" bash -s portal.pbx.ci.test < "$here/directory.sh" || return 1

  # Refused with another role, and with another server beside it, whichever of the two is the directory.
  printf 'all: {children: {qpbx: {hosts: {other: {qpbx_roles: [directory]}}}}}\n' > "$work/beside.yml"
  refused() {
    if playbook refused "$@" || ! grep -q "The directory role goes with no other role" "$work/refused.log"; then
      echo "FAIL directory: not refused: $*"; return 1
    fi
  }
  refused -e '{"qpbx_roles": ["directory", "app"]}' && refused -i "$work/beside.yml" -l qpbx-ci &&
    refused -i "$work/beside.yml" -l qpbx-ci -e '{"qpbx_roles": ["directory"]}'
}

# A network of its own has a DNS server: the directory's nginx finds the cell, itself, by name there.
podman network exists "$net" || podman network create "$net" >/dev/null
[[ $# -gt 0 ]] || set -- media data witness directory
for role in "$@"; do
  podman rm -f "$name" >/dev/null 2>&1 || true
  podman run -d --name "$name" --network "$net" --network-alias portal.pbx.ci.test --privileged --systemd=always -p 127.0.0.1:2222:22 qpbx-ci-server >/dev/null
  for _ in $(seq 30); do podman exec "$name" systemctl is-system-running 2>/dev/null | grep -qE "running|degraded" && break; sleep 1; done
  podman cp "$work/key.pub" "$name:/home/debian/.ssh/authorized_keys"
  podman exec "$name" bash -c "chown debian: /home/debian/.ssh/authorized_keys && chmod 600 /home/debian/.ssh/authorized_keys"
  if ! playbook "$role" -e "{\"qpbx_roles\": [\"$role\"]}"; then
    tail -30 "$work/$role.log"; echo "FAIL $role: the playbook failed"; status=1; continue
  fi
  for svc in $all; do
    active=$(podman exec "$name" systemctl is-active "$svc" 2>/dev/null || true)
    if [[ " ${wants[$role]} " == *" $svc "* ]]; then
      [[ $active == active ]] || { echo "FAIL $role: $svc is $active"; status=1; }
    else
      [[ $active != active ]] || { echo "FAIL $role: $svc runs"; status=1; }
    fi
  done
  podman exec "$name" nft list ruleset > "$work/nft"
  grep -q "dport 22 " "$work/nft" || { echo "FAIL $role: no SSH rule"; status=1; }
  if [[ $role == media ]]; then grep -q "5060" "$work/nft" && { echo "FAIL media: SIP open"; status=1; }; fi
  if [[ $role == directory ]]; then
    grep -qE "5060|dport 25 " "$work/nft" && { echo "FAIL directory: SIP or mail open"; status=1; }
    directory || status=1
  fi
  [[ $status == 0 ]] && echo "ok $role"
done
exit $status

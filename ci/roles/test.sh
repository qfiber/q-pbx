#!/usr/bin/env bash
# Install by role: the playbook into a fresh Debian 13 systemd container once per role that
# stands alone today (media, data, witness), then checks the server runs that role's services
# and none of the others'. edge and app alone need a database on another server (cells steps
# 3 to 6) and are not tried. Same image and inventory as ci/calls/test.sh; needs the packages
# in out/. KEEP=1 leaves the last container running.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
name=qpbx-ci
work=$(mktemp -d)
trap 'rm -rf "$work"; [[ ${KEEP:-0} == 1 ]] || podman rm -f "$name" >/dev/null 2>&1 || true' EXIT
ssh-keygen -q -t ed25519 -N "" -f "$work/key"
podman build -q -t qpbx-ci-server "$root/ci/calls" >/dev/null

# The role's services; every other one must be absent.
declare -A wants=([media]="freeswitch" [data]="postgresql" [witness]="")
all="freeswitch postgresql kamailio qpbx nginx"
status=0
for role in media data witness; do
  podman rm -f "$name" >/dev/null 2>&1 || true
  podman run -d --name "$name" --privileged --systemd=always -p 127.0.0.1:2222:22 qpbx-ci-server >/dev/null
  for _ in $(seq 30); do podman exec "$name" systemctl is-system-running 2>/dev/null | grep -qE "running|degraded" && break; sleep 1; done
  podman cp "$work/key.pub" "$name:/home/debian/.ssh/authorized_keys"
  podman exec "$name" bash -c "chown debian: /home/debian/.ssh/authorized_keys && chmod 600 /home/debian/.ssh/authorized_keys"
  if ! (cd "$root/ansible" && QPBX_CI_KEY="$work/key" ANSIBLE_DEPRECATION_WARNINGS=False \
        ansible-playbook -i inventories/ci site.yml -l qpbx -e "{\"qpbx_roles\": [\"$role\"]}" > "$work/$role.log" 2>&1); then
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
  [[ $status == 0 ]] && echo "ok $role"
done
exit $status

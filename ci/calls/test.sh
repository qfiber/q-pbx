#!/usr/bin/env bash
# Call tests end to end: a fresh Debian 13 systemd container, the real playbook against it
# (inventory ansible/inventories/ci, packages from out/), a second container as the fax peer
# (fax-peer.yml) on the same container network, then the SIPp tests (run.py), fax included.
# Needs podman, ansible-core with the collections in ansible/requirements.yml, and the
# packages in out/ (app, qpbx-fwd, qpbx-sounds, qpbx-freeswitch).
# On failure the services' logs go to ci/calls/logs/. KEEP=1 leaves the container running.
# QPBX_CALLS_ONLY=a,b runs only those sections (CI's shards); the fax peer only with fax.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
name=${QPBX_CI_CONTAINER:-qpbx-ci}
peer=$name-peer
net=$name-net
work=$(mktemp -d)
trap 'rm -rf "$work"; [[ ${KEEP:-0} == 1 ]] || { podman rm -f "$name" "$peer" >/dev/null 2>&1; podman network rm "$net" >/dev/null 2>&1; } || true' EXIT

ssh-keygen -q -t ed25519 -N "" -f "$work/key"
# Webhooks are HTTPS only: a throwaway CA the server trusts, and a certificate for the test
# receiver run.py starts on the server at 127.0.0.90 (the one inside address allowed).
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 -subj "/CN=Q-PBX CI CA" \
  -keyout "$work/ca.key" -out "$work/ca.pem" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=127.0.0.90" \
  -keyout "$work/receiver.key" -out "$work/receiver.csr" 2>/dev/null
openssl x509 -req -in "$work/receiver.csr" -CA "$work/ca.pem" -CAkey "$work/ca.key" -CAcreateserial -days 2 \
  -extfile <(echo "subjectAltName=IP:127.0.0.90") -out "$work/receiver.pem" 2>/dev/null
python3 -c 'import json,sys; print(json.dumps({"qpbx_outbound_ca_pem": open(sys.argv[1]).read(), "qpbx_outbound_allow_cidrs": ["127.0.0.90/32"]}))' \
  "$work/ca.pem" > "$work/vars.json"
podman build -q -t qpbx-ci-server "$here" >/dev/null
podman rm -f "$name" "$peer" >/dev/null 2>&1 || true
podman network rm "$net" >/dev/null 2>&1 || true
podman network create "$net" >/dev/null
# Privileged and with systemd: nftables, the services' sandboxing and FreeSWITCH need it.
podman run -d --name "$name" --network "$net" --privileged --systemd=always -p 127.0.0.1:2222:22 qpbx-ci-server >/dev/null
podman run -d --name "$peer" --network "$net" --privileged --systemd=always -p 127.0.0.1:2223:22 qpbx-ci-server >/dev/null
# shortcut: the peer container starts in every shard (cheap); only its playbook is skipped.
for c in "$name" "$peer"; do
  for _ in $(seq 30); do podman exec "$c" systemctl is-system-running 2>/dev/null | grep -qE "running|degraded" && break; sleep 1; done
  podman cp "$work/key.pub" "$c:/home/debian/.ssh/authorized_keys"
  podman exec "$c" bash -c "chown debian: /home/debian/.ssh/authorized_keys && chmod 600 /home/debian/.ssh/authorized_keys"
done
# SIP between the containers goes over the container network.
ip_of() { podman inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$1"; }
server_ip=$(ip_of "$name") && peer_ip=$(ip_of "$peer")

ssh_opts=(-p 2222 -i "$work/key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
status=0
(cd "$root/ansible" && QPBX_CI_KEY="$work/key" ANSIBLE_DEPRECATION_WARNINGS=False ansible-playbook -i inventories/ci site.yml -e "@$work/vars.json") || status=$?
fax=1
[[ -z ${QPBX_CALLS_ONLY:-} || ,$QPBX_CALLS_ONLY, == *,fax,* ]] || fax=0
if [[ $status == 0 && $fax == 1 ]]; then
  (cd "$root/ansible" && QPBX_CI_KEY="$work/key" ANSIBLE_DEPRECATION_WARNINGS=False ansible-playbook -i inventories/ci fax-peer.yml \
    -e "fax_peer_ip=$peer_ip" -e "fax_peer_server_ip=$server_ip") || status=$?
fi
if [[ $status == 0 ]]; then
  QPBX_CALLS_RECEIVER="$work" QPBX_CALLS_FAX_PEER=debian@127.0.0.1 QPBX_CALLS_FAX_PEER_IP="$peer_ip" \
    QPBX_CALLS_SERVER_IP="$server_ip" \
    QPBX_CALLS_FAX_PEER_SSH="-p 2223 -i $work/key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR" \
    python3 "$here/run.py" debian@127.0.0.1 "${ssh_opts[@]}" || status=$?
fi
if [[ $status != 0 ]]; then
  mkdir -p "$here/logs"
  for unit in qpbx kamailio freeswitch nginx postgresql@17-main qpbx-fwd; do
    podman exec "$name" journalctl -u "$unit" --no-pager > "$here/logs/$unit.log" 2>&1 || true
  done
  podman exec "$peer" journalctl -u fax-peer --no-pager > "$here/logs/fax-peer.log" 2>&1 || true
  echo "Logs in ci/calls/logs/"
fi
exit $status

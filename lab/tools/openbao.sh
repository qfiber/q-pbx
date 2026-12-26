#!/usr/bin/env bash
# Lab only: a key service of one's own on the backup VM, OpenBao under podman (in memory: a new key each time) on
# 127.0.0.1:8200, with nginx in front on port 9001 serving HTTPS with the lab CA's certificate
# (lab/tools/s3-store.sh put it there). A Transit key `qpbx` and an AppRole that may only encrypt and decrypt with it; the
# installer's answers for it go to ~/.local/share/qpbx-lab/openbao.env (never committed).
#   lab/tools/openbao.sh <backup-vm-ip>          (stop it: ... <backup-vm-ip> stop)
set -euo pipefail
ip=${1:?backup VM address}
# shellcheck source=SCRIPTDIR/../lib/lab.sh
. "$(dirname "$0")/../lib/lab.sh"
IMAGE=quay.io/openbao/openbao:2.4.1
SSH=(ssh "${LAB_SSH[@]}" "debian@$ip")
if [[ ${2:-} == stop ]]; then
  "${SSH[@]}" "sudo podman rm -f openbao >/dev/null; sudo rm -f /etc/nginx/sites-enabled/openbao-lab; sudo systemctl reload nginx"
  rm -f "$LAB/openbao.env"
  exit 0
fi
login=$("${SSH[@]}" sudo bash -s "$IMAGE" <<'REMOTE'
set -euo pipefail
token=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')
podman rm -f openbao >/dev/null 2>&1 || true
podman run -d --name openbao --network host --cap-add IPC_LOCK -e BAO_DEV_ROOT_TOKEN_ID="$token" \
  -e BAO_DEV_LISTEN_ADDRESS=127.0.0.1:8200 "$1" server -dev >/dev/null
bao() { podman exec ${stdin:-} -e BAO_ADDR=http://127.0.0.1:8200 -e BAO_TOKEN="$token" openbao bao "$@"; }
for _ in $(seq 30); do bao status >/dev/null 2>&1 && break; sleep 1; done
{
  bao secrets enable transit
  bao write -f transit/keys/qpbx
  bao auth enable approle
  printf 'path "transit/%s/qpbx" { capabilities = ["update"] }\n' encrypt decrypt | stdin=-i bao policy write qpbx -
  bao write auth/approle/role/qpbx token_policies=qpbx token_ttl=5m
} >/dev/null
cat > /etc/nginx/sites-enabled/openbao-lab <<'NGINX'
server {
  listen 9001 ssl;
  ssl_certificate /etc/garage-lab/cert.pem;
  ssl_certificate_key /etc/garage-lab/key.pem;
  location / { proxy_pass http://127.0.0.1:8200; }
}
NGINX
nginx -t 2>/dev/null && systemctl reload nginx
echo "$(bao read -field=role_id auth/approle/role/qpbx/role-id) $(bao write -f -field=secret_id auth/approle/role/qpbx/secret-id)"
REMOTE
)
umask 077
cat > "$LAB/openbao.env" <<ENV
QPBX_KEY_STORE=vault
QPBX_VAULT_ADDR=https://$ip:9001
QPBX_VAULT_MOUNT=transit
QPBX_VAULT_KEY=qpbx
QPBX_VAULT_ROLE_ID=${login% *}
QPBX_VAULT_SECRET_ID=${login#* }
QPBX_VAULT_CA_FILE=/tmp/s3-ca.pem
ENV
echo "OpenBao at https://$ip:9001, answers in $LAB/openbao.env"

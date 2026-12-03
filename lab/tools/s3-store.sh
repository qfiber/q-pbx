#!/usr/bin/env bash
# Lab only: an S3-compatible store on the backup VM for the backup tests. Garage (its official
# container image, under podman) on 127.0.0.1:3900, with nginx in front on port 9000 serving
# HTTPS with the lab CA's certificate for the VM's address (lab/tools/lab-ca.sh). A bucket
# `qpbx-backups` and a key for it; the endpoint, region and key go to
# ~/.local/share/qpbx-lab/s3.env (never committed). Run again: it keeps what exists.
#   lab/tools/s3-store.sh <backup-vm-ip>
set -euo pipefail
ip=${1:?backup VM address}
LAB=~/.local/share/qpbx-lab
IMAGE=docker.io/dxflrs/garage:v1.1.0
SSH=(ssh -o IdentitiesOnly=yes -i "$LAB/id_ed25519" -o UserKnownHostsFile="$LAB/known_hosts" "debian@$ip")
[[ -f $LAB/lab-ca/receiver.pem ]] || { echo "no lab certificate: run lab/tools/lab-ca.sh first" >&2; exit 1; }

"${SSH[@]}" "sudo mkdir -p /etc/garage-lab && sudo tee /etc/garage-lab/cert.pem >/dev/null" < "$LAB/lab-ca/receiver.pem"
"${SSH[@]}" "sudo tee /etc/garage-lab/key.pem >/dev/null && sudo chmod 600 /etc/garage-lab/key.pem" < "$LAB/lab-ca/receiver.key"

"${SSH[@]}" sudo bash -s "$IMAGE" <<'REMOTE'
set -euo pipefail
image=$1
command -v podman >/dev/null && command -v nginx >/dev/null ||
  DEBIAN_FRONTEND=noninteractive apt-get -qq install -y podman nginx-light >/dev/null
mkdir -p /var/lib/garage/meta /var/lib/garage/data
if [[ ! -f /etc/garage-lab/garage.toml ]]; then
  cat > /etc/garage-lab/garage.toml <<TOML
metadata_dir = "/var/lib/garage/meta"
data_dir = "/var/lib/garage/data"
db_engine = "sqlite"
replication_factor = 1
rpc_bind_addr = "127.0.0.1:3901"
rpc_public_addr = "127.0.0.1:3901"
rpc_secret = "$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"

[s3_api]
s3_region = "garage"
api_bind_addr = "127.0.0.1:3900"
root_domain = ".s3.garage.localhost"
TOML
  chmod 600 /etc/garage-lab/garage.toml
fi
if ! podman container exists garage; then
  podman run -d --name garage --restart always --network host \
    -v /etc/garage-lab/garage.toml:/etc/garage.toml:ro -v /var/lib/garage:/var/lib/garage "$image" >/dev/null
fi
podman start garage >/dev/null
g() { podman exec -e RUST_LOG=warn garage /garage "$@"; }
for _ in $(seq 30); do g status >/dev/null 2>&1 && break; sleep 1; done
if ! g layout show 2>/dev/null | grep -q 'dc1'; then
  node=$(g node id -q | cut -d@ -f1)
  g layout assign -z dc1 -c 10G "$node" >/dev/null
  g layout apply --version 1 >/dev/null
fi
g bucket info qpbx-backups >/dev/null 2>&1 || g bucket create qpbx-backups >/dev/null
g key info qpbx >/dev/null 2>&1 || g key create qpbx >/dev/null
g bucket allow --read --write --owner qpbx-backups --key qpbx >/dev/null

cat > /etc/nginx/sites-enabled/garage-lab <<'NGINX'
server {
  listen 9000 ssl;
  ssl_certificate /etc/garage-lab/cert.pem;
  ssl_certificate_key /etc/garage-lab/key.pem;
  client_max_body_size 0;
  proxy_request_buffering off;
  proxy_buffering off;
  location / {
    proxy_pass http://127.0.0.1:3900;
    proxy_set_header Host $http_host;
    proxy_http_version 1.1;
  }
}
NGINX
nginx -t -q && systemctl reload nginx
REMOTE

keys=$("${SSH[@]}" sudo podman exec -e RUST_LOG=warn garage /garage key info qpbx --show-secret)
id=$(sed -n 's/^Key ID: *//p' <<< "$keys")
secret=$(sed -n 's/^Secret key: *//p' <<< "$keys")
[[ -n $id && -n $secret ]] || { echo "could not read the key:" >&2; echo "$keys" >&2; exit 1; }
umask 077
cat > "$LAB/s3.env" <<ENV
QPBX_BACKUP_S3_ENDPOINT=$ip:9000
QPBX_BACKUP_S3_BUCKET=qpbx-backups
QPBX_BACKUP_S3_REGION=garage
QPBX_BACKUP_S3_ACCESS_KEY=$id
QPBX_BACKUP_S3_SECRET_KEY=$secret
QPBX_BACKUP_S3_PATH_STYLE=yes
ENV
curl -s -o /dev/null -w 'S3 store at https://%{remote_ip}:9000: HTTP %{http_code}\n' --cacert "$LAB/lab-ca/ca.pem" "https://$ip:9000/"
echo "settings in $LAB/s3.env"

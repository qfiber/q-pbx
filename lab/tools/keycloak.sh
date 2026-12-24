#!/usr/bin/env bash
# Lab only: Keycloak on the backup VM as https://keycloak.lab.test:8443 (a certificate from the lab
# CA, lab/tools/lab-ca.sh), to test single sign-on against a real provider. The image is the one
# podman holds here. Every run starts it empty; its admin password goes to
# ~/.local/share/qpbx-lab/keycloak.env (never committed).
#   lab/tools/keycloak.sh <backup-vm-ip>          (stop it: ... <backup-vm-ip> stop)
set -euo pipefail
ip=${1:?backup VM address}
# shellcheck source=SCRIPTDIR/../lib/lab.sh
. "$(dirname "$0")/../lib/lab.sh"
IMAGE=quay.io/keycloak/keycloak:26.4
SSH=(ssh "${LAB_SSH[@]}" "debian@$ip")
if [[ ${2:-} == stop ]]; then
  "${SSH[@]}" "sudo podman rm -f keycloak >/dev/null"
  exit
fi
name=keycloak.lab.test
[[ -f $LAB/lab-ca/ca.key ]] || { echo "no lab certificate: run lab/tools/lab-ca.sh first" >&2; exit 1; }
crt=$(mktemp -d)
trap 'rm -rf "$crt"' EXIT
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=$name" -keyout "$crt/key.pem" -out "$crt/csr" 2>/dev/null
openssl x509 -req -in "$crt/csr" -CA "$LAB/lab-ca/ca.pem" -CAkey "$LAB/lab-ca/ca.key" -days 825 \
  -extfile <(printf 'subjectAltName=DNS:%s\n' "$name") -out "$crt/cert.pem" 2>/dev/null
"${SSH[@]}" "command -v podman >/dev/null || sudo DEBIAN_FRONTEND=noninteractive apt-get -qq install -y podman >/dev/null"
"${SSH[@]}" "sudo podman image exists $IMAGE" || podman save "$IMAGE" | "${SSH[@]}" "sudo podman load -q"
"${SSH[@]}" "sudo install -d -m 755 /etc/keycloak-lab && sudo tee /etc/keycloak-lab/cert.pem >/dev/null" < "$crt/cert.pem"
"${SSH[@]}" "sudo tee /etc/keycloak-lab/key.pem >/dev/null && sudo chown 1000 /etc/keycloak-lab/key.pem && sudo chmod 400 /etc/keycloak-lab/key.pem" < "$crt/key.pem"
password=$(openssl rand -hex 16)
(umask 077 && printf 'KEYCLOAK_URL=https://%s:8443\nKEYCLOAK_ADMIN_PASSWORD=%s\n' "$name" "$password" > "$LAB/keycloak.env")
"${SSH[@]}" "sudo podman rm -f keycloak >/dev/null 2>&1 || true; umask 077; sudo tee /etc/keycloak-lab/env >/dev/null" <<ENV
KC_BOOTSTRAP_ADMIN_USERNAME=admin
KC_BOOTSTRAP_ADMIN_PASSWORD=$password
KC_HOSTNAME=https://$name:8443
KC_HTTPS_CERTIFICATE_FILE=/certs/cert.pem
KC_HTTPS_CERTIFICATE_KEY_FILE=/certs/key.pem
ENV
"${SSH[@]}" "sudo podman run -d --name keycloak --network host --memory 1500m --env-file /etc/keycloak-lab/env -v /etc/keycloak-lab:/certs:ro $IMAGE start-dev --http-enabled=false --https-port=8443 >/dev/null"
for _ in $(seq 60); do
  curl -sf -o /dev/null --resolve "$name:8443:$ip" --cacert "$LAB/lab-ca/ca.pem" "https://$name:8443/realms/master/.well-known/openid-configuration" && { echo "Keycloak at https://$name:8443"; exit; }
  sleep 3
done
"${SSH[@]}" "sudo podman logs --tail 30 keycloak" >&2
exit 1

#!/usr/bin/env bash
# Lab only: a template VM with Q-PBX installed, cloned instead of building a server each test.
#   lab/tools/vm-template.sh make [bundle-dir] [public-key.asc]
#       a fresh Debian 13 VM (2 vCPU, 2 GB) at a fixed address, Q-PBX installed by the
#       installer from the bundle (default out/release, signed with the lab key), then shut off;
#       in another country with QPBX_TEMPLATE_COUNTRY=GB QPBX_TEMPLATE_TIMEZONE=Europe/London
#   lab/tools/vm-template.sh clone NAME     a copy of it, started, at the same address
#   lab/tools/vm-template.sh drop NAME      remove a clone
# The server's address is in its configuration (Kamailio, FreeSWITCH, the firewall), so a clone
# keeps the template's address and network card: one clone runs at a time (drop it, or move it
# with lab/tools/static-ip.sh and rerun the installer there, which reconfigures it).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=SCRIPTDIR/../lib/lab.sh
. "$(dirname "$0")/../lib/lab.sh"
NAME=qpbx-template
IP=${QPBX_TEMPLATE_IP:-192.168.10.240}
DOMAIN=tpl.lab.test
export LIBVIRT_DEFAULT_URI=qemu:///system
K=("${LAB_SSH[@]}" -o StrictHostKeyChecking=accept-new)

wait_ssh() {
  for _ in $(seq 90); do ssh "${K[@]}" -o ConnectTimeout=2 "debian@$IP" true 2>/dev/null && return 0; sleep 2; done
  echo "no SSH at $IP" >&2; return 1
}

case ${1:-} in
  make)
    bundle=${2:-$ROOT/out/release} key=${3:-$LAB/release-test/public.asc}
    QPBX_LAB_NAME=$NAME "$ROOT/lab/create-vm.sh" destroy
    ip=$(QPBX_LAB_NAME=$NAME QPBX_LAB_VCPUS=2 QPBX_LAB_MEMORY=2048 "$ROOT/lab/create-vm.sh" | tail -1)
    ssh-keygen -q -R "$IP" -f "$LAB/known_hosts" 2>/dev/null || true
    "$ROOT/lab/tools/static-ip.sh" "$ip" "$IP" || true
    wait_ssh
    scp -q "${K[@]}" "$bundle"/{install.sh,qpbx-bundle.tar.gz,qpbx-bundle.tar.gz.sig} "debian@$IP:/tmp/"
    scp -q "${K[@]}" "$key" "debian@$IP:/tmp/release.asc"
    # shellcheck disable=SC2087 # the answers are filled in here, on purpose
    ssh "${K[@]}" "debian@$IP" "cat > /tmp/answers.env" <<ANS
QPBX_DOMAIN="$DOMAIN"
QPBX_ADMIN_EMAIL="admin@$DOMAIN"
QPBX_ADMIN_NAME="Lab"
QPBX_MANAGEMENT_IPS="192.168.10.0/24"
QPBX_CERT_MODE="selfsigned"
QPBX_SMTP_HOST="192.168.10.85"
QPBX_SMTP_PORT="2525"
QPBX_SMTP_USERNAME=""
QPBX_MAIL_FROM="noreply@$DOMAIN"
QPBX_BACKUP_TYPE="none"
QPBX_AUTO_UPDATES="off"
QPBX_COUNTRY="${QPBX_TEMPLATE_COUNTRY:-IL}"
QPBX_TIMEZONE="${QPBX_TEMPLATE_TIMEZONE:-Asia/Jerusalem}"
QPBX_UPDATE_HOUR="3"
ANS
    ssh "${K[@]}" "debian@$IP" "sudo bash /tmp/install.sh --answers /tmp/answers.env --yes --bundle /tmp/qpbx-bundle.tar.gz --key /tmp/release.asc" | tail -4
    # sip-tester for the call suite; the template stays off while its clones run.
    ssh "${K[@]}" "debian@$IP" "sudo DEBIAN_FRONTEND=noninteractive apt-get -qq install -y sip-tester >/dev/null; sudo poweroff" || true
    for _ in $(seq 60); do [[ $(virsh domstate $NAME) == "shut off" ]] && break; sleep 2; done
    echo "template $NAME ready (shut off), clones at $IP"
    ;;
  clone)
    clone=${2:?clone name}
    [[ $(virsh domstate $NAME 2>/dev/null) == "shut off" ]] || { echo "the template must exist and be shut off" >&2; exit 1; }
    if ping -c1 -W1 "$IP" >/dev/null 2>&1; then echo "$IP is in use: drop the running clone first" >&2; exit 1; fi
    mac=$(virsh domiflist $NAME | awk '/:/{print $5; exit}')
    virt-clone --original $NAME --name "$clone" --auto-clone --mac "$mac" --check mac_in_use=off >/dev/null
    virsh start "$clone" >/dev/null
    wait_ssh
    for _ in $(seq 60); do ssh "${K[@]}" "debian@$IP" "sudo curl -sf http://127.0.0.1:4000/health" >/dev/null 2>&1 && break; sleep 2; done
    echo "$IP"
    ;;
  drop)
    clone=${2:?clone name}
    [[ $clone != "$NAME" ]] || { echo "that is the template" >&2; exit 1; }
    virsh destroy "$clone" 2>/dev/null || true
    # Only the clone's own disk: it may share others with the template.
    virsh undefine "$clone" --storage vda >/dev/null
    ;;
  *) sed -n '2,11p' "$0"; exit 2 ;;
esac

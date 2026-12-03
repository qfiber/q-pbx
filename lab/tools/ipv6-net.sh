#!/usr/bin/env bash
# Lab only: IPv6 between this workstation and lab VMs, on a private network (no internet).
# A libvirt network `qpbx-v6` (bridge with fd51:7b0::1/64 on this machine, no forwarding);
# each VM gets a second network card on it, the address fd51:7b0::<last part of its IPv4>, and
# an IPv6 default route through this machine, so the installer sees a global-scope IPv6 address
# (Ansible's default IPv6) as it would on a real server.
#   lab/tools/ipv6-net.sh up <vm-name> <vm-ipv4>     the network (once) and the VM's card
#   lab/tools/ipv6-net.sh down <vm-name> <vm-ipv4>   the VM's card off; the network removed
#                                                    when no VM uses it any more
set -euo pipefail
export LIBVIRT_DEFAULT_URI=qemu:///system
LAB=~/.local/share/qpbx-lab
NET=qpbx-v6
PREFIX=fd51:7b0
action=${1:?up|down} vm=${2:?vm name} ip4=${3:?vm IPv4}
ip6="$PREFIX::${ip4##*.}"
# The card's address is fixed per VM, so its netplan file finds it again.
mac=$(printf '52:54:00:6b:00:%02x' "${ip4##*.}")
SSH=(ssh -o IdentitiesOnly=yes -i "$LAB/id_ed25519" -o UserKnownHostsFile="$LAB/known_hosts" "debian@$ip4")

case $action in
  up)
    if ! virsh net-info $NET >/dev/null 2>&1; then
      virsh net-define /dev/stdin >/dev/null <<XML
<network>
  <name>$NET</name>
  <bridge name="virbr-qv6" stp="on" delay="0"/>
  <ip family="ipv6" address="$PREFIX::1" prefix="64"/>
</network>
XML
      virsh net-autostart $NET >/dev/null
    fi
    virsh net-info $NET | grep -q 'Active: *yes' || virsh net-start $NET >/dev/null
    virsh domiflist "$vm" | grep -q "$mac" ||
      virsh attach-interface "$vm" network $NET --mac "$mac" --model virtio --live --config >/dev/null
    "${SSH[@]}" sudo sh -s "$mac" "$ip6" "$PREFIX::1" <<'REMOTE'
set -eu
mac=$1 ip6=$2 gw=$3
cat > /etc/netplan/60-qpbx-v6.yaml <<NP
# Lab IPv6 (lab/tools/ipv6-net.sh).
network:
  version: 2
  ethernets:
    v6lab:
      match: {macaddress: "$mac"}
      set-name: v6lab
      dhcp4: false
      dhcp6: false
      accept-ra: false
      addresses: ["$ip6/64"]
      routes: [{to: "::/0", via: "$gw"}]
NP
chmod 600 /etc/netplan/60-qpbx-v6.yaml
netplan apply
REMOTE
    for _ in $(seq 20); do ping -6 -c1 -W1 "$ip6" >/dev/null 2>&1 && break; sleep 1; done
    ping -6 -c1 -W1 "$ip6" >/dev/null && echo "$vm at $ip6"
    ;;
  down)
    "${SSH[@]}" "sudo rm -f /etc/netplan/60-qpbx-v6.yaml && sudo netplan apply" || true
    virsh detach-interface "$vm" network --mac "$mac" --live --config >/dev/null 2>&1 || true
    if ! virsh list --name | xargs -r -n1 virsh domiflist 2>/dev/null | grep -q " $NET "; then
      virsh net-destroy $NET >/dev/null 2>&1 || true
      virsh net-undefine $NET >/dev/null 2>&1 || true
    fi
    ;;
  *) sed -n '2,11p' "$0"; exit 2 ;;
esac

#!/bin/sh
# Pins a lab VM to a fixed address (the router's DHCP moves VMs between addresses, which breaks
# the lab inventory and the fax peer): cloud-init stops managing the network, netplan (ifupdown
# on Debian 11) gets the address, the lab gateway and DNS. The SSH session drops when the address changes.
# usage: lab/tools/static-ip.sh <current-ip> <fixed-ip> [gateway]
set -eu
from=$1 to=$2 gw=${3:-192.168.10.1}
LAB=$HOME/.local/share/qpbx-lab
ssh -o IdentitiesOnly=yes -i "$LAB/id_ed25519" -o UserKnownHostsFile="$LAB/known_hosts" "debian@$from" sudo sh -s "$to" "$gw" <<'REMOTE'
set -eu
to=$1 gw=$2
nic=$(ip -o -4 route show default | awk '{print $5; exit}')
mac=$(cat /sys/class/net/$nic/address)
echo "network: {config: disabled}" > /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
if [ ! -d /etc/netplan ]; then
  cat > /etc/network/interfaces.d/50-cloud-init <<EN
# Fixed lab address (lab/tools/static-ip.sh).
auto $nic
iface $nic inet static
  address $to/24
  gateway $gw
EN
  printf 'nameserver %s\n' "$gw" > /etc/resolv.conf
  nohup sh -c "sleep 2; ip addr flush dev $nic; systemctl restart networking" >/dev/null 2>&1 &
  exit 0
fi
cat > /etc/netplan/50-cloud-init.yaml <<NP
# Fixed lab address (lab/tools/static-ip.sh).
network:
  version: 2
  ethernets:
    $nic:
      match: {macaddress: "$mac"}
      set-name: $nic
      dhcp4: false
      addresses: [$to/24]
      routes: [{to: default, via: $gw}]
      nameservers: {addresses: [$gw]}
NP
chmod 600 /etc/netplan/50-cloud-init.yaml
# Applied after this session has returned (the address goes away under it).
nohup sh -c 'sleep 2; netplan apply' >/dev/null 2>&1 &
REMOTE
sleep 8
ssh -o IdentitiesOnly=yes -i "$LAB/id_ed25519" -o UserKnownHostsFile="$LAB/known_hosts" -o StrictHostKeyChecking=accept-new "debian@$to" 'hostname; ip -4 -o addr show scope global | awk "{print \$4}"'

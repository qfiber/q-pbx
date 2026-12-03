#!/usr/bin/env bash
# Copies the lab-only DNS plugin into acme.sh on the lab VM (for testing wildcard mode with Pebble).
set -euo pipefail
ip=${1:?usage: $0 <lab-vm-ip>}
# shellcheck source=SCRIPTDIR/../lib/lab.sh
. "$(dirname "$0")/../lib/lab.sh"
ssh_opts=("${LAB_SSH[@]}")
scp -q "${ssh_opts[@]}" "$(dirname "$0")/dns_challtestsrv.sh" "debian@$ip:/tmp/"
ssh "${ssh_opts[@]}" "debian@$ip" 'sudo install -m 0644 /tmp/dns_challtestsrv.sh /opt/acme.sh/dnsapi/'

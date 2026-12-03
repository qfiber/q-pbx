# shellcheck shell=bash
# Sourced by the lab's shell tools: where the lab's keys live and how ssh reaches a lab VM.
#   . "$(dirname "$0")/../lib/lab.sh"; ssh "${LAB_SSH[@]}" "debian@$ip" ...
LAB=$HOME/.local/share/qpbx-lab
# shellcheck disable=SC2034 # used by the scripts that source this
LAB_SSH=(-o IdentitiesOnly=yes -i "$LAB/id_ed25519" -o UserKnownHostsFile="$LAB/known_hosts")

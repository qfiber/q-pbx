#!/usr/bin/env bash
# Fails when FreeSWITCH has news for us: a release newer than the one we build
# (packaging/freeswitch/build.sh), or a published security advisory whose fix is newer than
# that version or that has no fix yet. Runs daily in CI (.github/workflows/freeswitch-watch.yml);
# needs `gh` signed in (GH_TOKEN in CI).
set -euo pipefail
repo=signalwire/freeswitch
ours=$(sed -nE 's/^FS_VERSION=\$\{FS_VERSION:-v([0-9.]+)\}.*/\1/p' "$(dirname "$0")/../packaging/freeswitch/build.sh")
[[ -n "$ours" ]] || { echo "FS_VERSION not found in build.sh"; exit 2; }

# "a newer than b" by version order.
newer() { [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" == "$1" ]]; }

status=0
latest=$(gh api "repos/$repo/releases/latest" --jq .tag_name)
if newer "${latest#v}" "$ours"; then
  echo "FreeSWITCH $latest is out; we build $ours: read its notes and update FS_VERSION."
  status=1
fi

while IFS=$'\t' read -r id severity fixed summary; do
  fix=$(grep -oE '[0-9]+(\.[0-9]+)+' <<<"$fixed" | head -1 || true)
  if [[ -z "$fix" ]] || newer "$fix" "$ours"; then
    echo "$id ($severity): ${summary} - fixed in: ${fixed:-no fix yet}; we build $ours"
    status=1
  fi
done < <(gh api --paginate "repos/$repo/security-advisories?state=published&per_page=100" \
  --jq '.[] | [.ghsa_id, .severity, ([.vulnerabilities[]?.patched_versions // ""] | join(" ")), .summary] | @tsv')

[[ $status -eq 0 ]] && echo "FreeSWITCH $ours: no newer release, no open advisory."
exit "$status"

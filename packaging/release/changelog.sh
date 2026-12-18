#!/usr/bin/env bash
# packaging/release/changelog.sh <tag> [CHANGELOG.md]
# Prints the tag's section of the changelog (without its heading), for the release notes; fails
# when the tag has no section or it is empty, so no release goes out without its changes. A
# bullet's wrapped lines are joined: GitHub breaks release notes at every line end.
set -euo pipefail
tag=${1:?tag}
file=${2:-$(dirname "$0")/../../CHANGELOG.md}
notes=$(awk -v h="## [$tag]" '
  index($0, h) == 1 { on = 1; next }
  on && /^## / { exit }
  on { print }
' "$file" | sed -e '/./,$!d' | sed -e ':a' -e '/^\n*$/{$d;N;ba' -e '}' | awk '
  /^  +[^ ]/ && held != "" { sub(/^ +/, ""); held = held " " $0; next }
  { if (have) print held; held = $0; have = 1 }
  END { if (have) print held }
')
[[ -n ${notes//[[:space:]]/} ]] || { echo "CHANGELOG.md has no section for $tag" >&2; exit 1; }
printf '%s\n' "$notes"

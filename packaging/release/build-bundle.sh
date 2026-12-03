#!/usr/bin/env bash
# Builds the release bundle the installer installs from: the packages in out/ (the newest of
# each), the Ansible playbook and roles, and the Ansible collections they need (so the server
# downloads nothing else); then signs it when a key is given.
#   packaging/release/build-bundle.sh <version> [gpg key id]
# QPBX_SECURITY=1 marks a security release (automatic updates set to "security" install it).
# packaging/release/upgrade-from: the oldest version that can upgrade straight to this one
# (raise it when a release needs a step in between; qpbx upgrade refuses to skip it).
# Output in out/release/: qpbx-bundle.tar.gz, its .sig (detached, binary) and install.sh.
set -euo pipefail
version=${1:?version, e.g. v0.1.0}
key=${2:-}
root=$(cd "$(dirname "$0")/../.." && pwd)
dest=$root/out/release
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
b=$work/qpbx-$version
mkdir -p "$b/out" "$dest"

# shellcheck disable=SC2012,SC2086 # $1 is a glob to expand; the names are our own packages
newest() { ls "$root"/out/$1 2>/dev/null | sort | tail -1; }
for pattern in 'qpbx_*_amd64.deb' 'qpbx-fwd_*_amd64.deb' 'qpbx-sounds_*_all.deb' 'qpbx-freeswitch_*_amd64.deb'; do
  f=$(newest "$pattern")
  [[ -n $f ]] || { echo "missing out/$pattern (build the packages first)" >&2; exit 1; }
  cp "$f" "$b/out/"
done

# The playbook without the lab's and CI's inventories.
rsync -a --exclude inventories --exclude .ansible "$root/ansible/" "$b/ansible/"
# --force: installed here even when this machine already has them elsewhere.
ansible-galaxy collection install --force -r "$root/ansible/requirements.yml" -p "$b/collections" >/dev/null
for c in community/postgresql ansible/posix ansible/utils; do
  [[ -d $b/collections/ansible_collections/$c ]] || { echo "collection $c missing from the bundle" >&2; exit 1; }
done
echo "$version" > "$b/VERSION"
cp "$root/packaging/release/upgrade-from" "$b/UPGRADE_FROM"
[[ ${QPBX_SECURITY:-0} == 1 ]] && touch "$b/SECURITY"

tar czf "$dest/qpbx-bundle.tar.gz" -C "$work" "qpbx-$version"
# The installer carries the release's public key (packaging/release/qpbx-release.asc).
python3 - "$root/packaging/release/install.sh" "$root/packaging/release/qpbx-release.asc" "$dest/install.sh" <<'PY'
import os, sys
src, key, out = sys.argv[1:]
s = open(src).read()
if os.path.exists(key):
    s = s.replace('RELEASE_KEY=""', 'RELEASE_KEY="' + open(key).read().strip() + '"', 1)
open(out, "w").write(s)
PY
chmod +x "$dest/install.sh"
rm -f "$dest/qpbx-bundle.tar.gz.sig"
if [[ -n $key ]]; then
  gpg --batch --yes --local-user "$key" --detach-sign -o "$dest/qpbx-bundle.tar.gz.sig" "$dest/qpbx-bundle.tar.gz"
fi
(cd "$dest" && sha256sum qpbx-bundle.tar.gz > qpbx-bundle.tar.gz.sha256)
ls -la "$dest"

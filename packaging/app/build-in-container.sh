#!/usr/bin/env bash
# Builds the app and qpbx-fwd .deb packages in the Debian 13 Elixir image; output in ./out/.
# Sources are copied to a temp dir first, so SELinux relabeling (:Z) never touches the repo.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
out=${OUT_DIR:-$root/out}
image=${ELIXIR_IMAGE:-docker.io/hexpm/elixir:1.18.4-erlang-28.4.1-debian-trixie-20260610}
mkdir -p "$out"
src=$(mktemp -d) && dst=$(mktemp -d)
trap 'rm -rf "$src" "$dst"' EXIT
excludes=(--exclude _build --exclude deps --exclude out --exclude .git --exclude priv/plts --exclude .ansible)
# Also skip whatever this checkout excludes locally (editor and tool folders).
[[ -f $root/.git/info/exclude ]] && excludes+=(--exclude-from "$root/.git/info/exclude")
rsync -a "${excludes[@]}" "$root/" "$src/"
engine=$(command -v podman || command -v docker) ||
  { echo "This needs podman or docker, and neither is installed (Debian: sudo apt install podman)." >&2; exit 1; }
sounds=$(sed -n 's/^VERSION=//p' "$root/packaging/sounds/build.sh")-$(sed -n 's/^REVISION=//p' "$root/packaging/sounds/build.sh")
skip_sounds=0
[[ -f $out/qpbx-sounds_${sounds}_all.deb ]] && skip_sounds=1
# The commit built (shown in the portal's footer, linked to GitHub); "-modified" when the
# checkout has uncommitted changes.
revision=$(git -C "$root" rev-parse --short=7 HEAD 2>/dev/null || echo unknown)
[[ -n $(git -C "$root" status --porcelain 2>/dev/null) ]] && revision="$revision-modified"
# A named volume keeps downloads and compiled dependencies between local builds (packaging/app/
# build.sh); QPBX_BUILD_CACHE=0 builds from nothing, as CI does.
cache=()
[[ ${QPBX_BUILD_CACHE:-1} == 1 ]] && cache=(-v qpbx-build-cache:/cache:Z)
"$engine" run --rm "${cache[@]}" -e QPBX_SKIP_SOUNDS=$skip_sounds -e QPBX_REVISION="$revision" -v "$src:/src:ro,Z" -v "$dst:/out:Z" "$image" \
  bash /src/packaging/app/build.sh
cp "$dst"/*.deb "$out/"

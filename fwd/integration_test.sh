#!/usr/bin/env bash
# Integration test of qpbx-fwd against real nftables in a Debian 13 container.
# Needs podman or docker. The container gets CAP_NET_ADMIN in its own network namespace only.
set -euo pipefail
cd "$(dirname "$0")"
# Copy to a temp dir so SELinux relabeling (:Z) never touches the repo.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
CGO_ENABLED=0 go build -o "$tmp/qpbx-fwd" .
cp -a testdata "$tmp/"
engine=$(command -v podman || command -v docker) ||
  { echo "This needs podman or docker, and neither is installed (Debian: sudo apt install podman)." >&2; exit 1; }
"$engine" run --rm --cap-add NET_ADMIN -v "$tmp:/fwd:ro,Z" docker.io/library/debian:13 bash /fwd/testdata/integration.sh

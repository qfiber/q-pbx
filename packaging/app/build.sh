#!/usr/bin/env bash
# Builds the Q-PBX app (mix release) and qpbx-fwd as Debian 13 packages. Runs inside the
# hexpm/elixir Debian trixie image so the bundled Erlang runtime matches Debian 13's libraries.
# Output: /out/qpbx_<version>_amd64.deb and /out/qpbx-fwd_<version>_amd64.deb
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive MIX_ENV=prod
apt-get -qq update && apt-get -qq install -y --no-install-recommends git build-essential curl ca-certificates >/dev/null

cp -a /src/. /build/
cd /build
# A cache volume at /cache (local builds, build-in-container.sh): downloads and compiled
# dependencies kept between builds; the app itself is still compiled from the copied sources.
if [[ -d /cache ]]; then
  mkdir -p /cache/deps /cache/mix /cache/hex /cache/go
  ln -s /cache/deps deps
  # Copied, not linked: the release links the app's priv/ relative to _build.
  [[ -d /cache/_build ]] && cp -a /cache/_build _build
  export MIX_HOME=/cache/mix HEX_HOME=/cache/hex GOCACHE=/cache/go/build GOMODCACHE=/cache/go/mod
fi
# One command a line: set -e does not see a failure left of &&.
mix local.hex --force >/dev/null
mix local.rebar --force >/dev/null
mix deps.get --only prod
mix compile
# Fetched here, not by mix tailwind.install: that refuses GitHub's certificate chain (limited to depth 2).
tailwind=$(sed -nE '/^config :tailwind,/,/version:/s/^ *version: "([^"]+)",/\1/p' config/config.exs)
if [[ ! -x _build/tailwind-linux-x64-$tailwind ]]; then
  curl -fsSL --retry 3 -o /tmp/tailwind "https://github.com/tailwindlabs/tailwindcss/releases/download/v$tailwind/tailwindcss-linux-x64"
  # Of 4.1.12: a new version in config.exs needs its own.
  echo "5eeee66ea237eae9a160fa3314fd0cf76ab993551a99fafb16fa1db6c6b90289  /tmp/tailwind" | sha256sum -c - >/dev/null
  install -D -m 0755 /tmp/tailwind "_build/tailwind-linux-x64-$tailwind"
fi
mix assets.setup
mix assets.deploy
# Not beside what an older version left there.
rm -rf _build/prod/rel
mix release --overwrite
# Without these the portal has no styles and nobody can sign in.
for f in cache_manifest.json assets/css/app.css assets/js/app.js; do
  [[ -s $(echo _build/prod/rel/qpbx/lib/qpbx-*/priv/static)/$f ]] || { echo "the release has no $f" >&2; exit 1; }
done
if [[ -d /cache ]]; then rm -rf /cache/_build && cp -a _build /cache/_build; fi
version=$(sed -nE 's/^\s*version: "([^"]+)",/\1/p' mix.exs | head -1)
# Build stamp, so every build is a new package version (apt upgrades even without a version bump).
version="$version+$(date -u +%Y%m%d%H%M%S)"

stage=/stage/qpbx && mkdir -p $stage/opt $stage/DEBIAN
cp -a _build/prod/rel/qpbx $stage/opt/qpbx
# The check of faxes sent by email, at the path its AppArmor sandbox goes by.
install -D -m 0755 priv/fax/mail_check.py $stage/usr/lib/qpbx/fax-mail-check
cat > $stage/DEBIAN/control <<CTL
Package: qpbx
Version: $version
Architecture: amd64
Maintainer: qFiber <ops@qfiber.co.il>
Depends: libc6, libssl3, libncurses6, libstdc++6, zlib1g, coreutils, util-linux, libtiff-tools, ghostscript, python3-pil, python3-dkim, python3-spf, python3-publicsuffix2
Description: Q-PBX control plane
 Elixir/Phoenix release of the Q-PBX control plane (portal, API, health endpoint).
CTL
dpkg-deb --build --root-owner-group "$stage" "/out/qpbx_${version}_amd64.deb" >/dev/null

# qpbx-fwd: static Go binary.
go=go1.24.13
if [[ -d /cache ]]; then
  [[ -x /cache/go/$go/bin/go ]] || { mkdir -p /cache/go/$go && curl -fsSL https://go.dev/dl/$go.linux-amd64.tar.gz | tar -C /cache/go/$go --strip-components=1 -xz; }
  ln -s /cache/go/$go /usr/local/go
else
  curl -fsSL https://go.dev/dl/$go.linux-amd64.tar.gz | tar -C /usr/local -xz
fi
(cd /build/fwd && CGO_ENABLED=0 /usr/local/go/bin/go build -trimpath -ldflags "-s -w" -o /tmp/qpbx-fwd .)
fstage=/stage/fwd && mkdir -p $fstage/usr/sbin $fstage/DEBIAN
install -m 0755 /tmp/qpbx-fwd $fstage/usr/sbin/qpbx-fwd
cat > $fstage/DEBIAN/control <<CTL
Package: qpbx-fwd
Version: $version
Architecture: amd64
Maintainer: qFiber <ops@qfiber.co.il>
Depends: nftables
Description: Q-PBX firewall helper
 Applies Q-PBX allow and block lists to named nftables sets; the only Q-PBX part with CAP_NET_ADMIN.
CTL
dpkg-deb --build --root-owner-group "$fstage" "/out/qpbx-fwd_${version}_amd64.deb" >/dev/null

# Voice prompts (a separate package: they change rarely).
# The prompts change only with their pinned version: skipped when out/ already has it.
[[ ${QPBX_SKIP_SOUNDS:-0} == 1 ]] || bash /src/packaging/sounds/build.sh
ls -1 /out/*.deb

#!/usr/bin/env bash
# Builds qpbx-sounds: the voice prompts callers hear, in English, Arabic and Hebrew (8 kHz, files/). Our
# own recordings (docs/DECISIONS.md, 2026-12-10). The English ones keep FreeSWITCH's file names
# and its "callie" folder, where `say` and the app look for them. Runs inside the app build
# container (needs dpkg-deb). Output: /out/qpbx-sounds_<version>-<revision>_all.deb
set -euo pipefail
VERSION=2.1.0
# Raised with every change to files/.
REVISION=1
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mktemp -d) && trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/usr/share/qpbx/sounds" "$stage/usr/share/doc/qpbx-sounds" "$stage/DEBIAN"
cp -r "$here/files/." "$stage/usr/share/qpbx/sounds/"
chmod -R u=rwX,go=rX "$stage/usr"
cat > "$stage/usr/share/doc/qpbx-sounds/copyright" <<TXT
Voice prompts of Q-PBX (https://github.com/qfiber/q-pbx), AGPL-3.0 as the rest of it.
The voice is computer generated, with SILMA TTS v1 (English) and VoxCPM2 (Arabic and Hebrew), both Apache-2.0.
TXT
cat > "$stage/DEBIAN/control" <<CTL
Package: qpbx-sounds
Version: $VERSION-$REVISION
Architecture: all
Maintainer: qFiber <ops@qfiber.co.il>
Description: English, Arabic and Hebrew voice prompts for Q-PBX
 What callers hear from voicemail, menus, queues and conference rooms (8 kHz).
CTL
dpkg-deb --build --root-owner-group "$stage" "/out/qpbx-sounds_${VERSION}-${REVISION}_all.deb" >/dev/null

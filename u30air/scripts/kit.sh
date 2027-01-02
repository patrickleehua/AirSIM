#!/bin/sh
# Collect what the owner needs for a device test into one folder and a zip.
# Run build.sh --apk first. Nothing is uploaded and no device is contacted.
set -eu
U30=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=${U30AIR_OUT:-${XDG_CACHE_HOME:-$HOME/.cache}/u30air}
fail() { echo "kit: $*" >&2; exit 1; }
VERSION=$(cat "$U30/gateway/VERSION")
APK=luci-app-airsim-$VERSION.apk
[ -f "$OUT/apk/$APK" ] || fail "missing $APK; run build.sh --apk first"
for tool in shasum zip git; do command -v "$tool" >/dev/null || fail "missing tool: $tool"; done
(cd "$OUT/apk" && grep "  $APK\$" SHA256SUMS | shasum -a 256 -c - >/dev/null) || fail 'the package does not match its SHA256SUMS'
COMMIT=$(git -C "$U30" rev-parse --short=12 HEAD)
[ -z "$(git -C "$U30" status --porcelain -- .)" ] || COMMIT=$COMMIT-dirty
NAME=airsim-u30air-$VERSION-$COMMIT
KIT=$OUT/kit/$NAME
rm -rf "$KIT" "$KIT.zip"
mkdir -p "$KIT"
cp "$OUT/apk/$APK" "$U30/scripts/doctor.sh" "$KIT/"
cp "$U30/../docs/u30-air/INSTALL.md" "$KIT/安装指南.md"
cp "$U30/gateway/LICENSE" "$U30/gateway/NOTICE" "$U30/gateway/THIRD_PARTY_NOTICES.md" "$KIT/"
(cd "$KIT" && shasum -a 256 "$APK" doctor.sh > SHA256SUMS)
(cd "$OUT/kit" && zip -qrX "$NAME.zip" "$NAME")
cat "$KIT/SHA256SUMS"
echo "kit: $KIT.zip"

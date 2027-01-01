#!/bin/sh
# Build airsim-mu300d and airsim-agent for linux/arm64 in a pinned, offline
# container. Nothing is written below u30air/; results go to the output directory.
set -eu
U30=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
GW=$U30/gateway
OUT=${U30AIR_OUT:-${XDG_CACHE_HOME:-$HOME/.cache}/u30air}
INPUTS=${U30AIR_INPUTS:-$GW}
# golang:1.24-bookworm (go1.24.13) and node:22-alpine (apk-tools 3.0.12)
GO_IMAGE=golang@sha256:1a6d4452c65dea36aac2e2d606b01b4a029ec90cc1ae53890540ce6173ea77ac
APK_IMAGE=node@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400
VERIFY=0 APK=0
fail() { echo "build: $*" >&2; exit 1; }
usage() {
 cat <<'USAGE'
Usage: build.sh [--verify] [--apk]
  --verify  build twice from clean trees and require identical SHA-256
  --apk     also create the OpenWrt package (run fetch-inputs.sh --package first)
Environment:
  U30AIR_OUT     output directory (default ~/.cache/u30air)
  U30AIR_INPUTS  directory given to fetch-inputs.sh --dest (default u30air/gateway)
  U30AIR_KEY     package signing key; a local throwaway key is made when unset
USAGE
}
for arg; do
 case "$arg" in --verify) VERIFY=1 ;; --apk) APK=1 ;; --help|-h) usage; exit 0 ;; *) usage >&2; exit 2 ;; esac
done
command -v docker >/dev/null || fail 'docker is required'
mkdir -p "$OUT"
OUT=$(CDPATH= cd -- "$OUT" && pwd)
WORK=$(mktemp -d "$OUT/work.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' HUP INT TERM
VERSION=$(cat "$GW/VERSION")

compile() {
 mkdir -p "$1"
 docker run --rm --network none --user "$(id -u):$(id -g)" -e HOME=/tmp/home \
  -v "$GW:/src:ro" -v "$1:/result" "$GO_IMAGE" sh -euc '
   mkdir -p /tmp/home /tmp/src
   cd /src && tar -cf - --exclude=./out --exclude=./dist --exclude=./backups . | tar -xf - -C /tmp/src
   sh /tmp/src/scripts/build.sh >/tmp/build.log 2>&1 || { cat /tmp/build.log >&2; exit 1; }
   cp -R /tmp/src/out/linux-arm64 /tmp/src/out/upstream-notices /tmp/src/out/dependency-licenses /result/
   cd /result/linux-arm64 && sha256sum airsim-agent airsim-mu300d > SHA256SUMS'
}
echo "build: airsim $VERSION for linux/arm64"
compile "$WORK/first"
if [ "$VERIFY" = 1 ]; then
 compile "$WORK/second"
 cmp "$WORK/first/linux-arm64/SHA256SUMS" "$WORK/second/linux-arm64/SHA256SUMS" || fail 'two clean builds differ'
 echo 'build: two clean builds are identical'
fi
mkdir -p "$OUT/linux-arm64"
cp "$WORK/first/linux-arm64/"* "$OUT/linux-arm64/"
cat "$OUT/linux-arm64/SHA256SUMS"

if [ "$APK" = 1 ]; then
 for tool in node openssl shasum; do command -v "$tool" >/dev/null || fail "missing tool for --apk: $tool"; done
 [ -f "$INPUTS/out/audio-deps/airsim-audio-0.1.0-r16.tar.gz" ] || fail 'packaging inputs missing; run fetch-inputs.sh --package'
 KEY=${U30AIR_KEY:-$OUT/signing/throwaway.pem}
 mkdir -p "$(dirname "$KEY")"
 if [ ! -s "$KEY" ]; then (umask 077; openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out "$KEY" 2>/dev/null); fi
 # Package from a disposable copy, so the checkout never receives build output.
 P=$WORK/package
 mkdir -p "$P/out"
 (cd "$GW" && tar -cf - --exclude=./out --exclude=./dist --exclude=./backups .) | tar -xf - -C "$P"
 cp "$INPUTS/third_party/audio-6.18.67.tar.gz" "$P/third_party/"
 for name in alsa-packages audio-deps release-sources; do cp -R "$INPUTS/out/$name" "$P/out/"; done
 cp -R "$WORK/first/linux-arm64" "$WORK/first/upstream-notices" "$WORK/first/dependency-licenses" "$P/out/"
 AIRSIM_PREBUILT=1 AIRSIM_OFFLINE=1 AIRSIM_APK_IMAGE=$APK_IMAGE AIRSIM_PACKAGE_KEY=$KEY sh "$P/scripts/package-apk.sh"
 mkdir -p "$OUT/apk"
 cp "$P/dist/"* "$OUT/apk/"
 cat "$OUT/apk/SHA256SUMS"
fi
echo "build: results are in $OUT"

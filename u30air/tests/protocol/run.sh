#!/bin/sh
# iOS client <-> U30 Air gateway contract, simulated on this computer only.
#   run.sh           everything must pass; there are no known gaps
#   run.sh --update  rewrite fixtures/ios-client.json from the iOS sources
# The live iOS client needs macOS and a free port 7580. Without them it is reported
# as skipped; PROTOCOL_STRICT=1 makes that a failure.
# MU300_LINUX_SRC=DIR, a clone of dikeckaan/mu300-linux, also runs the SMS tests
# in OpenWrt (Docker) with that system's own AT service and awk.
# Nothing is written to iOS/, module/ or u30air/gateway/: tests are overlaid.
set -eu
PROTOCOL_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROTOCOL_REPO=$(CDPATH= cd -- "$PROTOCOL_DIR/../../.." && pwd)
GATEWAY=$PROTOCOL_REPO/u30air/gateway
export PROTOCOL_DIR PROTOCOL_REPO
TMP=$(mktemp -d "${TMPDIR:-/tmp}/airsim-protocol.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
trap 'exit 1' HUP INT TERM

PROTOCOL_IOS_CLIENT=
if [ "$(uname -s)" = Darwin ] && command -v xcrun >/dev/null && xcrun --find swiftc >/dev/null 2>&1; then
  sh "$PROTOCOL_DIR/ios/build.sh" "$PROTOCOL_REPO" "$TMP"
  PROTOCOL_IOS_CLIENT=$TMP/ios-client
  "$PROTOCOL_IOS_CLIENT" fixture >"$TMP/ios-client.json"
  [ "${1:-}" != --update ] || cp "$TMP/ios-client.json" "$PROTOCOL_DIR/fixtures/ios-client.json"
  cmp "$TMP/ios-client.json" "$PROTOCOL_DIR/fixtures/ios-client.json" ||
    { echo "iOS output changed: review it, then run $0 --update" >&2; exit 1; }
elif [ "${PROTOCOL_STRICT:-}" = 1 ]; then
  echo "protocol: PROTOCOL_STRICT=1 needs macOS with swiftc" >&2
  exit 1
else
  echo "swiftc not available: using the committed iOS fixture, without the live client"
fi
export PROTOCOL_IOS_CLIENT

# The same preserved baseline and patch the gateway build uses. To try a fix
# first, point PROTOCOL_AGENT_TREE at an already patched tree; it is copied.
mkdir "$TMP/agent"
if [ -n "${PROTOCOL_AGENT_TREE:-}" ]; then
  cp -R "$PROTOCOL_AGENT_TREE/module" "$TMP/agent/"
else
  tar -xzf "$GATEWAY/third_party/airsim-agent-base.tar.gz" -C "$TMP/agent"
  git -C "$TMP/agent" init -q
  git -C "$TMP/agent" apply "$GATEWAY/patches/AirSIM-mu300.patch"
fi
AGENT=$TMP/agent/module/module-agent
cp "$PROTOCOL_DIR"/agent/*.go "$AGENT/"
PROTOCOL_AGENT_TEST=$TMP/agent.test
export PROTOCOL_AGENT_TEST
STATUS=0
(cd "$AGENT" && go test -c -o "$PROTOCOL_AGENT_TEST" .)
(cd "$AGENT" && "$PROTOCOL_AGENT_TEST" -test.v -test.run '^TestProtocol' -test.skip '^TestProtocolServe$') || STATUS=1
if [ -n "${MU300_LINUX_SRC:-}" ]; then
  # aarch64_generic-25.12.6, the image u30air/scripts/test.sh uses
  OPENWRT_IMAGE=openwrt/rootfs@sha256:22f13387da208c0fb4150c41f3ec12e34cc5994a0717a49e50aa9f9ae6cb5e7b
  git -C "$MU300_LINUX_SRC" show 833616a6c03a7c0245300c5946d98ec98b09bb94:rootfs/overlay/opt/mu300/lib/sms-pdu.awk >"$TMP/old.awk"
  (cd "$AGENT" && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go test -c -o "$TMP/agent-linux.test" .)
  docker run --rm --network none --cpus 2 -v "$TMP:/work:ro" -v "$PROTOCOL_DIR:/protocol:ro" \
    -v "$MU300_LINUX_SRC/rootfs/overlay/opt/mu300:/router:ro" -e PROTOCOL_DIR=/protocol -e PROTOCOL_ROUTER=/router \
    -e PROTOCOL_OLD_CODEC=/work/old.awk "$OPENWRT_IMAGE" /work/agent-linux.test -test.v -test.run '^TestProtocol.*(SMSRead|SMSLength|Emoji|ATService)' || STATUS=1
fi

cat >"$TMP/overlay.json" <<JSON
{"Replace": {
  "$GATEWAY/internal/pairing/zz_protocol_test.go": "$PROTOCOL_DIR/gateway/pairing_contract_test.go",
  "$GATEWAY/internal/gateway/zz_protocol_test.go": "$PROTOCOL_DIR/gateway/gateway_contract_test.go",
  "$GATEWAY/cmd/airsim-mu300d/zz_protocol_test.go": "$PROTOCOL_DIR/gateway/live_contract_test.go"
}}
JSON
cd "$GATEWAY"
go test -count=1 -v -overlay "$TMP/overlay.json" -run '^TestProtocol' ./internal/pairing ./internal/gateway ./cmd/airsim-mu300d >"$TMP/gateway.log" 2>&1 || STATUS=1
cat "$TMP/gateway.log"
if grep -q -e '--- SKIP' "$TMP/gateway.log"; then
  echo "protocol: SKIPPED, not passed:"
  grep -B 1 -e '--- SKIP' "$TMP/gateway.log"
  [ "${PROTOCOL_STRICT:-}" != 1 ] || STATUS=1
fi
exit $STATUS

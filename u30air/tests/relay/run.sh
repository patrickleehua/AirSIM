#!/bin/sh
# Simulated cloud path, on this computer only: the unchanged push-relay-worker in
# its real runtime (workerd), the real patched Agent, and a simulated modem, DSP,
# phone and APNs. No Apple, Cloudflare or Relay host is contacted. The macOS
# sandbox or a Linux network namespace also blocks all but loopback; where neither
# works the run warns, or fails when RELAY_SIM_ISOLATION=required.
# Needs Go, Node.js 22 or newer and npm. The pinned runtime is downloaded once to
# $RELAY_SIM_CACHE (default ~/.cache/u30air/relay-sim), never into the repository.
# Extra arguments go to the Go test, for example: run.sh -test.run TestRelaySim/SMS
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO=$(CDPATH= cd -- "$HERE/../../.." && pwd)
GATEWAY=$REPO/u30air/gateway
HOSTED=$REPO/push-relay-worker/self-hosted
CACHE=${RELAY_SIM_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/u30air/relay-sim}
TMP=$(mktemp -d "${TMPDIR:-/tmp}/airsim-relay.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
trap 'exit 1' HUP INT TERM

mkdir -p "$CACHE"
if ! cmp -s "$HOSTED/package-lock.json" "$CACHE/package-lock.json" || [ ! -d "$CACHE/node_modules/workerd" ]; then
  rm -rf "$CACHE/node_modules" "$CACHE/package-lock.json"
  cp "$HOSTED/package.json" "$CACHE/"
  cp "$HOSTED/package-lock.json" "$TMP/"
  cp "$TMP/package-lock.json" "$CACHE/"
  # Not --prefix: npm 11 rejects the lock file when that path has a symlink (/tmp on macOS).
  (cd "$CACHE" && npm ci --ignore-scripts --omit=dev --no-audit --no-fund)
fi
RELAY_SIM_WORKERD=$(find "$CACHE/node_modules/@cloudflare" -path '*/bin/workerd' -type f | head -n 1)
[ -x "$RELAY_SIM_WORKERD" ] || { echo "relay: no workerd for this computer" >&2; exit 1; }
RELAY_SIM_REPO=$REPO
RELAY_SIM_CONFIG=$HERE/workerd-config.mjs
export RELAY_SIM_WORKERD RELAY_SIM_REPO RELAY_SIM_CONFIG

# To try a fix first, point RELAY_SIM_AGENT_TREE at an already patched tree.
mkdir "$TMP/agent"
if [ -n "${RELAY_SIM_AGENT_TREE:-}" ]; then
  cp -R "$RELAY_SIM_AGENT_TREE/module" "$TMP/agent/"
else
  tar -xzf "$GATEWAY/third_party/airsim-agent-base.tar.gz" -C "$TMP/agent"
  git -C "$TMP/agent" init -q
  git -C "$TMP/agent" apply "$GATEWAY/patches/AirSIM-mu300.patch"
fi
AGENT=$TMP/agent/module/module-agent
# The simulated modem is the one the protocol tests use.
cp "$REPO/u30air/tests/protocol/agent/protocol_agent_test.go" "$HERE/relay_env_test.go" "$HERE/relay_test.go" "$HERE/relay_private_test.go" "$AGENT/"
(cd "$AGENT" && go test -c ${RELAY_SIM_RACE:+-race} -o "$TMP/relay.test" .)

cd "$AGENT"
simulate() {
  name=$1; shift
  set -- "$TMP/relay.test" -test.v -test.timeout 5m -test.run "^$name\$" "$@"
  if [ "$(uname -s)" = Darwin ]; then
    sandbox-exec -p '(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))' "$@"
  elif unshare --map-root-user --net ip link set lo up 2>/dev/null; then
    unshare --map-root-user --net sh -c 'ip link set lo up && exec "$@"' sh "$@"
  elif [ "${RELAY_SIM_ISOLATION:-}" = required ]; then
    echo "relay: cannot block outside connections: needs unshare, ip and unprivileged user namespaces" >&2
    return 1
  else
    echo "relay: WARNING: outside connections are not blocked on this computer" >&2
    "$@"
  fi
}
# Extra arguments choose the test themselves. Otherwise the ordinary and the
# private Relay run side by side, each with its own Relay, Agent and ports.
if [ $# -gt 0 ]; then simulate TestRelaySim "$@"; exit; fi
(simulate TestPrivateRelaySim > "$TMP/private.log" 2>&1) & private=$!
status=0
simulate TestRelaySim || status=1
wait "$private" || status=1
cat "$TMP/private.log"
exit $status

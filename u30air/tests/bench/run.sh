#!/bin/sh
# The real U30 Air gateway and Agent on this computer, with a simulated modem and
# DSP. No call is placed and no SMS is sent. Nothing is kept after exit.
#   run.sh                 interactive, this computer only (127.0.0.1:8580)
#   run.sh --lan [en0]     interactive, reachable by an iPhone on the same LAN
#   run.sh --auto [60]     automated calls and faults for about that many seconds
# --control PORT also accepts the interactive commands on a loopback HTTP port.
# BENCH_STRICT=1 makes --auto fail on known gaps. Needs Go; works on macOS and Linux.
set -eu
BENCH=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO=$(CDPATH= cd -- "$BENCH/../../.." && pwd)
GATEWAY=$REPO/u30air/gateway
PROTOCOL_DIR=$REPO/u30air/tests/protocol
PROTOCOL_REPO=$REPO
BENCH_MODE=interactive BENCH_LAN= BENCH_CONTROL= BENCH_SECONDS=60
while [ $# -gt 0 ]; do
  case "$1" in
    --lan) BENCH_LAN=auto; case "${2:-}" in ''|-*) ;; *) BENCH_LAN=$2; shift ;; esac ;;
    --auto) BENCH_MODE=auto; case "${2:-}" in ''|-*) ;; *) BENCH_SECONDS=$2; shift ;; esac ;;
    --control) BENCH_CONTROL=${2:?--control needs a port}; shift ;;
    *) sed -n '2,9s/^# \{0,1\}//p' "$0"; [ "$1" = --help ] && exit 0; exit 2 ;;
  esac
  shift
done
# A short path: Unix socket names are limited to about 100 bytes.
TMP=$(mktemp -d /tmp/airsim-bench.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
CHILD=
# The bench stops first, then the directory goes.
trap '[ -z "$CHILD" ] || { kill -TERM "$CHILD" 2>/dev/null || true; wait "$CHILD" || true; }; exit 1' HUP TERM INT

mkdir "$TMP/agent" "$TMP/overlay" "$TMP/root"
BENCH_ROOT=$TMP/root
mkdir -p "$BENCH_ROOT/usr/bin" "$BENCH_ROOT/proc/asound"

# The Agent the gateway build uses, with the protocol tests' simulated modem.
if [ -n "${PROTOCOL_AGENT_TREE:-}" ]; then
  cp -R "$PROTOCOL_AGENT_TREE/module" "$TMP/agent/"
else
  tar -xzf "$GATEWAY/third_party/airsim-agent-base.tar.gz" -C "$TMP/agent"
  git -C "$TMP/agent" init -q
  git -C "$TMP/agent" apply "$GATEWAY/patches/AirSIM-mu300.patch"
fi
AGENT=$TMP/agent/module/module-agent
cp "$PROTOCOL_DIR/agent/protocol_agent_test.go" "$BENCH/agent/bench_agent_test.go" "$AGENT/"
BENCH_AGENT_TEST=$TMP/agent.test
(cd "$AGENT" && go test -c ${BENCH_GOFLAGS:-} -o "$BENCH_AGENT_TEST" .)

# The gateway names router paths and one fixed port. Copies with only those
# strings redirected are overlaid at build time; the sources stay untouched.
redirect() { # package file expression
  sed "$3" "$GATEWAY/internal/$1/$2" >"$TMP/overlay/$1-$2"
  ! cmp -s "$GATEWAY/internal/$1/$2" "$TMP/overlay/$1-$2" ||
    { echo "bench: $1/$2 changed; update the redirects in $0" >&2; exit 1; }
}
ROUTER='s#"\(/usr/bin/mu300-[a-z]*\)"#benchPath("\1")#g; s#"\(/proc/asound/[a-z]*\)"#benchPath("\1")#g'
redirect audio session.go "$ROUTER"
redirect audio early_media.go "$ROUTER"
redirect audio prerequisites.go "$ROUTER"
redirect audio devices.go "$ROUTER"
redirect gateway gateway.go 's#"127\.0\.0\.1:7580"#benchDSP()#'
redirect gateway watch_pcm.go 's#"127\.0\.0\.1:7580"#benchDSP()#'
cat >"$TMP/overlay/audio.go" <<'GO'
package audio

import "os"

func benchPath(path string) string { return os.Getenv("BENCH_ROOT") + path }
GO
cat >"$TMP/overlay/gateway.go" <<'GO'
package gateway

import "os"

func benchDSP() string { return os.Getenv("BENCH_DSP") }
GO
{
  echo '{"Replace": {'
  for f in session early_media prerequisites devices; do echo "\"$GATEWAY/internal/audio/$f.go\": \"$TMP/overlay/audio-$f.go\","; done
  for f in gateway watch_pcm; do echo "\"$GATEWAY/internal/gateway/$f.go\": \"$TMP/overlay/gateway-$f.go\","; done
  for f in bench dsp interactive soak; do echo "\"$GATEWAY/cmd/airsim-mu300d/zz_${f}_test.go\": \"$BENCH/gateway/${f}_test.go\","; done
  echo "\"$GATEWAY/internal/audio/zz_bench.go\": \"$TMP/overlay/audio.go\","
  echo "\"$GATEWAY/internal/gateway/zz_bench.go\": \"$TMP/overlay/gateway.go\""
  echo '}}'
} >"$TMP/overlay.json"
(cd "$GATEWAY" && go test -c ${BENCH_GOFLAGS:-} -overlay "$TMP/overlay.json" -o "$TMP/bench.test" ./cmd/airsim-mu300d)

(cd "$BENCH" && go build -o "$BENCH_ROOT/usr/bin/bench-tool" tool/main.go)
for name in mu300-at mu300-voice mu300-audio-dsp pcmhost ctlset amixer aplay arecord; do
  ln -s bench-tool "$BENCH_ROOT/usr/bin/$name"
done
echo ' 0 [sprdphonesc2730]: simulated' >"$BENCH_ROOT/proc/asound/cards"
printf '00-01: FE_ST_VOICE_PCM_P : simulated\n00-02: FE_ST_DUMP : simulated\n' >"$BENCH_ROOT/proc/asound/pcm"

PATH=$BENCH_ROOT/usr/bin:$PATH
export PATH PROTOCOL_DIR PROTOCOL_REPO BENCH_ROOT BENCH_AGENT_TEST BENCH_MODE BENCH_LAN BENCH_CONTROL BENCH_SECONDS
STATUS=0
if [ "$BENCH_MODE" = interactive ]; then
  "$TMP/bench.test" -test.run '^TestBench$' -test.timeout 0 <&0 &
else
  "$TMP/bench.test" -test.v -test.run '^TestBenchAuto$' -test.timeout 0 &
fi
CHILD=$!
wait "$CHILD" || STATUS=$?
CHILD=
[ "$STATUS" = 0 ] || [ "$BENCH_MODE" = interactive ] || tail -n 20 "$BENCH_ROOT"/TestBench*.log
exit "$STATUS"

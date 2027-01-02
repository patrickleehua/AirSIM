#!/bin/sh
# Drive the unmodified app in one simulator against the bench on this computer.
#   run.sh <simulator UDID> <AirSIM.app built for the simulator> <output directory>
# BENCH_IFACE names a local interface with a private address, such as a virtual
# machine bridge. Not en0: the app pins that subnet to Wi-Fi, and a Mac reaches
# its own Wi-Fi address over loopback, so calls fail there. 127.0.0.1 is refused.
# BENCH_CALLKIT=1 keeps the default mode. The simulator ends every CallKit call at
# once, so dialling fails there; the app must stay usable afterwards.
# BENCH_MIC=1 allows the microphone. The app then opens this computer's default
# input, which can block for good; without it, audio is reported as not judged.
# Use a simulator created for this: the app is installed there. Needs xcodegen.
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
[ $# -eq 3 ] || { sed -n '2,11s/^# \{0,1\}//p' "$0"; exit 2; }
DEVICE=$1 APP=$2
mkdir -p "$3"; OUT=$(CDPATH= cd -- "$3" && pwd)
CONTROL=${BENCH_CONTROL:-8590}
TMP=$(mktemp -d /tmp/airsim-bench-ui.XXXXXX)
BENCH_PID=
trap '[ -z "$BENCH_PID" ] || { kill -TERM "$BENCH_PID"; wait "$BENCH_PID" || true; }; rm -rf "$TMP"' EXIT
trap 'exit 1' HUP INT TERM

cp "$HERE/project.yml" "$HERE/BenchUITests.swift" "$TMP/"
(cd "$TMP" && xcodegen generate --quiet)
xcodebuild -project "$TMP/BenchUI.xcodeproj" -scheme BenchUI -destination "platform=iOS Simulator,id=$DEVICE" \
  -derivedDataPath "$TMP/derived" -jobs 4 build-for-testing >"$OUT/ui-build.log" 2>&1 || { tail -20 "$OUT/ui-build.log"; exit 1; }

"$HERE/../run.sh" --lan "${BENCH_IFACE:?set BENCH_IFACE, see $0}" --control "$CONTROL" </dev/null >"$TMP/bench.log" 2>&1 &
BENCH_PID=$!
for _ in $(seq 120); do grep -q '^配对码' "$TMP/bench.log" && break; kill -0 "$BENCH_PID" 2>/dev/null || { cat "$TMP/bench.log" >&2; BENCH_PID=; exit 1; }; sleep 1; done
HOST=$(sed -n 's/^地址 \([0-9.]*\).*/\1/p' "$TMP/bench.log")

xcrun simctl bootstatus "$DEVICE" -b >/dev/null
xcrun simctl uninstall "$DEVICE" com.example.airsim || true
xcrun simctl install "$DEVICE" "$APP"
xcrun simctl privacy "$DEVICE" grant contacts com.example.airsim
[ "${BENCH_MIC:-0}" = 1 ] && access=grant || access=revoke
xcrun simctl privacy "$DEVICE" "$access" microphone com.example.airsim
SIMCTL_CHILD_NSUnbufferedIO=YES xcrun simctl launch --stdout="$OUT/app.log" --stderr=/dev/null "$DEVICE" com.example.airsim \
  -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN >/dev/null
TEST_RUNNER_BENCH_HOST=$HOST TEST_RUNNER_BENCH_CALLKIT=${BENCH_CALLKIT:-0} TEST_RUNNER_BENCH_MIC=${BENCH_MIC:-0} \
  TEST_RUNNER_BENCH_CONTROL=$CONTROL TEST_RUNNER_BENCH_SHOTS=$OUT \
  xcodebuild -project "$TMP/BenchUI.xcodeproj" -scheme BenchUI -destination "platform=iOS Simulator,id=$DEVICE" \
  -derivedDataPath "$TMP/derived" test-without-building >"$OUT/ui-test.log" 2>&1 || true
# The address and the code are of no use later; keep the event lines only.
grep '^·' "$TMP/bench.log" >"$OUT/ui-bench.log" || true
grep -E '^BENCH-UI (PASS|FAIL|SKIP|audio)' "$OUT/ui-test.log"
! grep -q '^BENCH-UI FAIL' "$OUT/ui-test.log"

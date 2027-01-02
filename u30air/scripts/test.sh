#!/bin/sh
# Run the gateway's own test suites in pinned containers. No device is used.
# Suites run concurrently; a full log per suite is kept in the output directory.
set -eu
U30=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
GW=$U30/gateway
OUT=${U30AIR_OUT:-${XDG_CACHE_HOME:-$HOME/.cache}/u30air}
INPUTS=${U30AIR_INPUTS:-$GW}
GO_IMAGE=golang@sha256:1a6d4452c65dea36aac2e2d606b01b4a029ec90cc1ae53890540ce6173ea77ac
NODE_IMAGE=node@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400
OPENWRT_IMAGE=openwrt/rootfs@sha256:22f13387da208c0fb4150c41f3ec12e34cc5994a0717a49e50aa9f9ae6cb5e7b # aarch64_generic-25.12.6
ALL='plugin agent node python stage lifecycle'
case "${1:-}" in
 --help|-h) echo "Usage: test.sh [suite ...]   suites: $ALL (default: all). Run fetch-inputs.sh --tests first."; exit 0 ;;
esac
[ $# -gt 0 ] || set -- $ALL
for suite; do case " $ALL " in *" $suite "*) ;; *) echo "test: unknown suite $suite" >&2; exit 2 ;; esac; done
command -v docker >/dev/null || { echo 'test: docker is required' >&2; exit 1; }
for path in third_party/audio-6.18.67.tar.gz out/test-inputs/mu300-audio out/kernel73/mu300-update.legacy; do
 [ -e "$INPUTS/$path" ] || { echo "test: missing $path; run fetch-inputs.sh --tests" >&2; exit 1; }
done
LOGS=$OUT/test-logs
CACHE=$OUT/go-build-cache
mkdir -p "$LOGS" "$CACHE"
WORK=$(mktemp -d "$OUT/test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
trap 'exit 1' HUP INT TERM

# Each suite works on a private copy inside its container; mounts are read-only.
cat > "$WORK/suite.sh" <<'SUITE'
set -eu
mkdir -p /tmp/home /tmp/repo
cd /src && tar -cf - --exclude=./out --exclude=./dist --exclude=./backups . | tar -xf - -C /tmp/repo
cp /inputs/third_party/audio-6.18.67.tar.gz /tmp/repo/third_party/
cd /tmp/repo
case "$1" in
 plugin|agent)
  export GOTOOLCHAIN=local GOPROXY=off GOSUMDB=off GOFLAGS=-mod=vendor AIRSIM_KERNEL_UPDATER_FIXTURES=/inputs/out/kernel73
  if [ "$1" = plugin ]; then python3 scripts/preserved-sources.py plugin-vendor "$PWD" --module "$PWD"
  else cd "$(sh scripts/prepare-agent.sh)/module/module-agent"; fi
  rc=0
  for step in 'vet' 'test -count=1 -v' 'test -count=1 -v -race'; do
   echo "### go $step"
   if go $step ./... > /tmp/step.log 2>&1; then result=pass; else result=FAIL; rc=1; fi
   cat /tmp/step.log
   [ "$step" = vet ] && echo "RESULT go vet: $result" ||
    echo "RESULT go $step: $result ($(grep -cE '^ *--- PASS' /tmp/step.log || true) passed, $(grep -cE '^ *--- FAIL' /tmp/step.log || true) failed, $(grep -cE '^ *--- SKIP' /tmp/step.log || true) skipped)"
  done
  exit $rc ;;
 node)
  rc=0; node --test scripts/*.test.mjs > /tmp/step.log 2>&1 || rc=1
  cat /tmp/step.log
  echo "RESULT node: $(grep -E '^# (pass|fail|skipped) ' /tmp/step.log | tr -d '#' | tr '\n' ' ')"
  exit $rc ;;
 python)
  rc=0
  for file in scripts/*.test.py; do
   if AIRSIM_AUDIO_SOURCE=/inputs/out/test-inputs/mu300-audio python3 "$file" > /tmp/step.log 2>&1; then result=pass; else result=FAIL; rc=1; fi
   cat /tmp/step.log
   echo "RESULT ${file#scripts/}: $result ($(grep -E '^Ran ' /tmp/step.log || echo 'did not run'))"
  done
  exit $rc ;;
esac
SUITE

run_suite() {
 case "$1" in
  stage)
   docker run --rm --network none -v "$GW:/repo:ro" "$NODE_IMAGE" sh /repo/scripts/openwrt-audio-stage.test.sh
   echo 'RESULT stage: pass'; return ;;
  lifecycle)
   NODE_IMAGE=$NODE_IMAGE OPENWRT_IMAGE=$OPENWRT_IMAGE sh "$GW/scripts/lifecycle.test.sh" "$WORK"
   echo 'RESULT lifecycle: pass (7 scenarios: full cycle, failed install, changed files, interruption, 6.18, no-audio mode, switching modes)'; return ;;
  node) image=$NODE_IMAGE ;;
  *) image=$GO_IMAGE ;;
 esac
 docker run --rm --network none --cpus "${U30AIR_CPUS:-4}" --user "$(id -u):$(id -g)" -e HOME=/tmp/home -e GOCACHE=/gocache \
  -v "$GW:/src:ro" -v "$INPUTS:/inputs:ro" -v "$CACHE:/gocache" -v "$WORK/suite.sh:/suite.sh:ro" "$image" sh /suite.sh "$1"
}
for suite; do
 (set +e; (set -e; run_suite "$suite") > "$LOGS/$suite.log" 2>&1; echo $? > "$WORK/$suite.rc") &
done
wait
status=0
for suite; do
 rc=$(cat "$WORK/$suite.rc" 2>/dev/null || echo 1)
 [ "$rc" = 0 ] && word=PASS || { word=FAIL; status=1; }
 echo "$word $suite"
 sed -n 's/^RESULT /     /p' "$LOGS/$suite.log"
 [ "$rc" = 0 ] || tail -40 "$LOGS/$suite.log"
done
echo "test: logs are in $LOGS"
exit $status

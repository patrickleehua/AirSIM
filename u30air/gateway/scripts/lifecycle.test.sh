#!/bin/sh
# Install, reboot, upgrade, fail and remove the package with real apk and procd in
# disposable OpenWrt containers. Runs on the host; needs Docker only.
# NODE_IMAGE builds the test packages; OPENWRT_IMAGE is the device.
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
NODE_IMAGE=${NODE_IMAGE:-node:22-alpine}
OPENWRT_IMAGE=${OPENWRT_IMAGE:-openwrt/rootfs:aarch64_generic-25.12.6}
WORK=$(mktemp -d "${1:-${TMPDIR:-/tmp}}/lifecycle.XXXXXX")
NAME=airsim-lifecycle-$$
LIST='cycle failed changed crash mainline noaudio switch'
trap 'for n in $LIST; do docker rm -f "$NAME-$n" >/dev/null 2>&1 || true; done; rm -rf "$WORK"' EXIT
trap 'exit 1' HUP INT TERM
docker run --rm --network none -v "$HERE:/src:ro" -v "$WORK:/out" "$NODE_IMAGE" sh /src/scripts/lifecycle/build.sh
cp "$HERE/scripts/lifecycle/device.sh" "$WORK/"

scenario() {
 box=$NAME-$1 kernel=$2; shift 2
 docker run -d --platform linux/aarch64_generic --network none --name "$box" -v "$WORK:/test:ro" "$OPENWRT_IMAGE" /sbin/init >/dev/null
 docker exec "$box" sh /test/device.sh boot
 docker exec "$box" sh /test/device.sh setup "$kernel"
 for step; do
  echo "--- $step"
  if [ "$step" = reboot ]; then
   docker exec "$box" sh /test/device.sh halt
   docker restart -t 5 "$box" >/dev/null
   docker exec "$box" sh /test/device.sh boot
  else docker exec "$box" sh /test/device.sh "$step"; fi
 done
}
K54=5.4.254-gb50db5b6224c
run() { name=$1; (set +e; (set -e; scenario "$@") > "$WORK/$name.log" 2>&1; echo $? > "$WORK/$name.rc") & }
run cycle $K54 install reboot installed upgrade failed-upgrade uninstall reboot left
run failed 7.2.8 failed-install
run changed $K54 install reboot installed uninstall-changed
run crash $K54 crash reboot crashed
run mainline 6.18.67 install-618 reboot uninstall-618
run noaudio 7.3.8 no-audio-off no-audio-on reboot no-audio-rebooted no-audio-upgrade no-audio-uninstall reboot no-audio-left
run switch $K54 switch-to-no-audio reboot no-audio-rebooted switch-to-audio reboot installed switch-back reboot switched-back
wait
status=0
for name in $LIST; do
 echo "=== $name"; cat "$WORK/$name.log"
 if [ "$(cat "$WORK/$name.rc")" = 0 ]; then echo "PASS scenario $name"; else echo "FAIL scenario $name"; status=1; fi
done
exit $status

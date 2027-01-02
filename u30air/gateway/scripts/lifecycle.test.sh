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
LIST=${LIST:-'cycle failed changed crash mainline noaudio switch loop loop618 pending late hangup voice'}
trap 'for n in $LIST; do docker rm -f "$NAME-$n" >/dev/null 2>&1 || true; done; rm -rf "$WORK"' EXIT
trap 'exit 1' HUP INT TERM
docker run --rm --network none -v "$HERE:/src:ro" -v "$WORK:/out" "$NODE_IMAGE" sh /src/scripts/lifecycle/build.sh
cp "$HERE/scripts/lifecycle/device.sh" "$WORK/"

restart() {
 docker exec "$box" sh /test/device.sh "$1"
 if [ "$1" = halt ]; then docker restart -t 5 "$box" >/dev/null
 else docker kill -s KILL "$box" >/dev/null; docker start "$box" >/dev/null; fi
}
scenario() {
 box=$NAME-$1 kernel=$2; shift 2
 docker run -d --platform linux/aarch64_generic --network none --name "$box" -v "$WORK:/test:ro" "$OPENWRT_IMAGE" /sbin/init >/dev/null
 docker exec "$box" sh /test/device.sh boot
 docker exec "$box" sh /test/device.sh setup "$kernel"
 for step; do
  echo "--- $step"
  case "$step" in
   reboot) restart halt; docker exec "$box" sh /test/device.sh boot ;;
   reboot-only) restart halt ;;
   # The router resets: nothing gets a chance to clean up.
   reset) restart power-loss; docker exec "$box" sh /test/device.sh boot ;;
   reset-only) restart power-loss ;;
   *) docker exec "$box" sh /test/device.sh $step ;; # a step may have arguments
  esac
 done
}
K54=5.4.254-gb50db5b6224c
run() { name=$1; case " $LIST " in *" $name "*) ;; *) return 0 ;; esac; (set +e; (set -e; scenario "$@") > "$WORK/$name.log" 2>&1; echo $? > "$WORK/$name.rc") & }
run cycle $K54 install reboot installed upgrade failed-upgrade uninstall reboot left
run failed 7.2.8 failed-install
run changed $K54 install reboot installed uninstall-changed
run crash $K54 crash reboot crashed
run mainline 6.18.67 install-618 reboot uninstall-618
run noaudio 7.3.8 no-audio-off no-audio-on reboot no-audio-rebooted no-audio-upgrade no-audio-uninstall reboot no-audio-left
run switch $K54 switch-to-no-audio reboot no-audio-rebooted switch-to-audio reboot installed switch-back reboot switched-back
# loop: reset while starting, seconds after starting, and while reserving memory. Later boots must leave it alone.
run loop $K54 install 'armed start' reboot-only 'hanging start' reset 'blocked start 1' reset still-off \
 retry reboot installed 'starts 1' 'armed' reboot 'starts 1' reset 'blocked start 1' retry reboot installed settled reset 'starts 1' \
 settled 'armed reserve' reboot-only 'hanging reserve' reset 'blocked reserve 1' loop-end
run loop618 6.18.67 install-618 settled 'armed start' reboot-only 'hanging start' reset 'blocked start 1' retry 'starts 1' loop-end
run pending $K54 pending pending-upgrade reboot pending-failed \
 'armed start' reboot-only 'hanging start' reset 'back 1' retry armed reboot pending-ready reset 'back 1' loop-end
run late $K54 late reboot-only late-init boot late-ready reboot-only late-init boot late-ready loop-end
run hangup $K54 hangup
run voice $K54 voice reboot voice-failed voice-pending
wait
status=0
for name in $LIST; do
 echo "=== $name"; cat "$WORK/$name.log"
 if [ "$(cat "$WORK/$name.rc")" = 0 ]; then echo "PASS scenario $name"; else echo "FAIL scenario $name"; status=1; fi
done
exit $status

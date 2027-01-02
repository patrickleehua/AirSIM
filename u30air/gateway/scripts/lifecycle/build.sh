#!/bin/sh
# Build two test packages from the real hooks, init scripts and setup scripts.
# Runs in the pinned Node/Alpine container: /src is read-only, /out is writable.
# Only hardware paths, pinned digests and the two programs are replaced.
set -eu
P=/src/packaging
sum() { sha256sum "$1" | cut -d' ' -f1; }
mkdir -p /w/bundle /w/618
printf 'CONFIG_TEST=y\n' > /w/config
CONFIG=$(sum /w/config)
audit() { node -p "const a=require('/src/contrib/airsim-mu300-6.18/audit.json');$1"; }
VERSION618=$(printf fixture | sha256sum | cut -d' ' -f1)
cat > /w/hardware.sed <<SED
s#/proc/config\\.gz#/fixture/config.gz#g
s#/proc/mounts#/fixture/mounts#g
s#/proc/version#/fixture/version#g
s#/proc/sys/kernel/random/boot_id#/fixture/boot_id#g
s#/proc/asound#/fixture/asound#g
s#/sys/module#/fixture/module#g
s#/sys/class#/fixture/class#g
s#1057cb97e0d2d7f26816e8bf7841faac1153833a01d4893cdc196b75ae6356b3#$CONFIG#g
s#$(audit a.config_sha256)#$CONFIG#g
s#$(audit a.proc_version_sha256)#$VERSION618#g
SED
audit "Object.entries(a.providers).map(([n,d])=>'s#'+d+'#'+require('crypto').createHash('sha256').update(n).digest('hex')+'#g').join('\n')" >> /w/hardware.sed
adapt() { for f; do [ ! -f "$f" ] || sed -i -f /w/hardware.sed "$f"; done; }

# 5.4 bundle: the real staging, preparation and reservation scripts.
K=5.4.254-gb50db5b6224c
cd /w/bundle
mkdir -p bin integration etc "modules/$K"
cp $P/openwrt-audio/stage-device.sh $P/openwrt-audio/prepare $P/openwrt-audio/airsim-audio-reserve integration/
adapt integration/*
cat > bin/mu300-audio-dsp <<'DSP'
#!/bin/sh
# hang: the router resets in this step; the host then kills the container.
hang() { [ ! -e "/fixture/$1-reset" ] || { touch "/fixture/$1-hangs"; sync; exec sleep 1000000; }; }
echo "$1 $(cat /fixture/boot_id)" >> /fixture/dsp.log
case "$1" in
 reserve) hang reserve; mkdir -p /fixture/module/audio_reserve/parameters
  echo 0 > /fixture/module/audio_reserve/parameters/missing
  echo '0xaf700000,0x300000;0xafa00000,0x600000' > /fixture/module/audio_reserve/parameters/ranges ;;
 drivers) echo /usr/lib/airsim/audio618/modules/6.18.67 ;;
 start) hang start; [ ! -e /fixture/start-fails ] || exit 1
  mkdir -p /fixture/asound; echo sprdphone > /fixture/asound/cards
  printf 'FE_ST_VOICE_PCM_P\nFE_ST_DUMP\n' > /fixture/asound/pcm ;;
esac
DSP
for c in pcmhost ctlset mu300-hfp mu300-voice; do printf '#!/bin/sh\n# AirSIM %s\nexec sleep 1000000\n' $c > bin/$c; done
chmod 755 bin/* integration/*
echo fixture > etc/modprobe-mu300-audio.conf
echo fixture > "modules/$K/audio.ko"
printf 'KREL=%s\nCONFIG=%s\n' $K "$CONFIG" > "modules/$K/KERNEL"
echo '{"abi_pass": true}' > abi-report.json
find . -type f ! -name manifest -exec sha256sum {} + > manifest
tar -czf /w/bundle.tgz .
# 6.18 tree.
cd /w/618
mkdir -p modules/6.18.67 bin
for n in $(seq 25); do echo "$n" > "modules/6.18.67/$n.ko"; done
cp /w/bundle/bin/* bin/
find . -type f ! -name manifest -exec sha256sum {} + > manifest
echo fixture > /w/618.tgz

for release in r1 r2; do
 S=/w/$release
 mkdir -p $S
 cp -R $P/openwrt/root/. $S/
 L=$S/usr/lib/airsim
 mkdir -p $L/bin $L/deps
 echo 0.1.0-$release > $L/VERSION
 cp /w/bundle.tgz $L/deps/airsim-audio-0.1.0-r16.tar.gz
 cp /w/618.tgz $L/deps/audio-6.18.67.tar.gz
 cp -R /w/618 $L/audio618
 for name in audio-preflight audio-setup audio-restore activate prepare-618; do cp $P/openwrt/$name $L/; done
 cat > $L/airsim-mu300d <<'BRIDGE'
#!/bin/sh
case "$1" in
 --prepare-service) exec /usr/lib/airsim/prepare ;;
 --run-agent|--update-monitor|--power-monitor) exec sleep 1000000 ;;
 --device-boot) exit 0 ;;
 --manage) cat > /dev/null; echo '{"ok":true}'; exit 0 ;;
esac
mkdir -p /tmp/status
audio='"no_audio":false,"audio_available":true'
[ ! -e /mnt/mu300-disk/extra/airsim/data/no-audio ] || audio='"no_audio":true,"audio_available":false'
printf '{"version":"%s",'"$audio"',"agent":{"reachable":true},"audio":{"active":false},"call_active":false}' "$(cat /usr/lib/airsim/VERSION)" > /tmp/status/status
# Calls of a test: /fixture/calls.json; hanging up works unless /fixture/hangup-fails exists.
if [ -e /fixture/calls.json ]; then
 mkdir -p /tmp/status/call; cp /fixture/calls.json /tmp/status/status
 cat > /tmp/status/call/action <<'CGI'
#!/bin/sh
body=$(cat); echo "$body" >> /fixture/call-actions
printf 'Content-Type: application/json\r\n\r\n'
if [ -e /fixture/hangup-fails ]; then echo '{"error":"unconfirmed","uncertain":true}'; exit 0; fi
rm -f /fixture/clcc; sed -i 's/"calls":{.*$/"calls":{"available":true,"calls":[]}}/' /tmp/status/status
echo '{"ok":true}'
CGI
 chmod 755 /tmp/status/call/action
fi
exec uhttpd -f -p 127.0.0.1:7581 -h /tmp/status -x /call
BRIDGE
 for c in amixer aplay arecord; do printf '#!/bin/sh\nexit 0\n' > $L/bin/$c; done
 rm -rf /w/hooks; mkdir /w/hooks
 cp $P/openwrt/pre-deinstall $P/openwrt/post-deinstall $P/openwrt/post-install-complete $P/openwrt/audio-preflight /w/hooks/
 cat $P/openwrt/audio-preflight $P/openwrt/pre-upgrade > /w/hooks/pre-upgrade
 adapt $(find $L /w/hooks -maxdepth 1 -type f) $S/etc/init.d/* $S/usr/libexec/rpcd/*
 sed -i -e "s#5af9b2dd888905b453b61273668736c24e1dd67b821d5fdb5a59c807a0134af3#$(sum /w/bundle.tgz)#" \
  -e "s#1b041a4eb3b641932fea25091003c8d69a1f85a7e0faa7f0c60d3e82af8acb9b#$(sum /w/618.tgz)#" $L/audio-setup
 sed -i 's#^SETTLE=600$#SETTLE=$(cat /fixture/settle 2>/dev/null || echo 600)#' $L/dsp-guard; grep -q fixture/settle $L/dsp-guard
 sed -i "s#$(sum /src/contrib/airsim-mu300-6.18/manifest)#$(sum /w/618/manifest)#" $L/prepare-618
 sed -i "s#d64a3130ba4142c5e02efdb463cac0213f06f35cce4da8c32ba476876299f3d2#$(sum /w/bundle/integration/prepare)#" $L/audio-preflight /w/hooks/audio-preflight /w/hooks/pre-upgrade
 find $S -type d -exec chmod 755 {} +
 find $L -maxdepth 1 -type f ! -name VERSION ! -name '*.json' -exec chmod 755 {} +
 chmod 755 $L/bin/* $L/audio618/bin/* $S/etc/init.d/* $S/usr/libexec/rpcd/*
 # The hooks must be the ones the real package registers.
 set --
 for pair in pre-install:audio-preflight post-install:post-install-complete post-upgrade:post-install-complete \
  pre-upgrade:pre-upgrade pre-deinstall:pre-deinstall post-deinstall:post-deinstall; do
  set -- "$@" --script "${pair%%:*}:/w/hooks/${pair#*:}"
  grep -q -- "script \"*${pair%%:*}:" /src/scripts/package-apk.sh || { echo "package-apk.sh has no ${pair%%:*} hook"; exit 1; }
 done
 apk mkpkg "$@" --compat 3.0.0_pre3 --xattrs=no --info name:luci-app-airsim --info "version:0.1.0-$release" \
  --info arch:aarch64_generic --info 'depends:rpcd uclient-fetch ca-bundle' --files $S --output /out/$release.apk
done

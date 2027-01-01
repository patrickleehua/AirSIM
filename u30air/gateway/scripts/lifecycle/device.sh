# Sourced inside a disposable OpenWrt container that runs the real procd.
# Hardware, the device's own audio tools and Nikki are fixtures.
set -u
D=/mnt/mu300-disk/extra
VENDOR='pcmhost ctlset mu300-hfp mu300-voice mu300-audio-dsp'
CONFIGS='/etc/config/network
/etc/config/firewall
/etc/config/dhcp
/etc/config/wireless
/etc/config/nikki
/etc/nikki/config.yaml'
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
pkg() { apk --allow-untrusted --no-network "$@" 2>&1; }
running() { /etc/init.d/"$1" running >/dev/null 2>&1; }
enabled() { /etc/init.d/"$1" enabled; }
kernel() { echo "$1" > /fixture/kernel; }
state() { /usr/lib/airsim/audio-setup --status; }
boot_wait() { n=0; until logread 2>/dev/null | grep -q 'init complete'; do n=$((n + 1)); [ $n -lt 60 ] || fail 'boot did not finish'; sleep 1; done; sleep 3; }
# mode, owner, link target and content of everything except volatile directories
tree() {
 set -- / \( -path /proc -o -path /sys -o -path /dev -o -path /tmp -o -path /fixture -o -path /test -o -path /lib/apk/db \) -prune -o
 find "$@" -type d -exec ls -ldn {} + | awk '{print $NF, $1, $3, $4}'
 find "$@" ! -type d -exec ls -ldn {} + | awk '{p=$9; $2=$5=$6=$7=$8=$9=""; print p, $0}'
 find "$@" -type f -exec sha256sum {} + | awk '{print $2, $1}'
}
snapshot() { tree | sort > "/fixture/$1"; cp $CONFIGS "/fixture/configs-$1" 2>/dev/null || { mkdir -p "/fixture/configs-$1"; cp $CONFIGS "/fixture/configs-$1/"; }; }
# changed FROM: names whose line differs from that snapshot
changed() {
 tree | sort > /tmp/now
 for f in $CONFIGS; do cmp -s "$f" "/fixture/configs-$1/${f##*/}" || fail "$f changed"; done
 awk 'NR == FNR { old[$0] = 1; next } $0 in old { delete old[$0]; next } { print $1 } END { for (l in old) { split(l, w, " "); print w[1] } }' \
  "/fixture/$1" /tmp/now > /tmp/names || fail 'comparison failed'
 sort -u /tmp/names
}
# only_changed FROM PATTERN...: nothing outside the patterns may differ
only_changed() {
 from=$1; shift
 changed "$from" > /tmp/other
 for pattern; do grep -vE "^($pattern)\$" /tmp/other > /tmp/other2; mv /tmp/other2 /tmp/other; done
 [ ! -s /tmp/other ] || { cat /tmp/other; fail "unexpected changes since $from"; }
}
OWNED='/usr/lib/airsim(/.*)?
/etc/init.d/(airsim|airsim-audio-setup|airsim-device-settings|airsim-update|u30-power-policy)
/etc/rc.d/[SK][0-9]+(airsim|airsim-audio-setup|airsim-device-settings|airsim-update|u30-power-policy)
/usr/libexec/rpcd(/airsim)?
/usr/share/(luci/menu.d|rpcd/acl.d)/luci-app-airsim.json
/www/luci-static/resources/view/airsim(/.*)?
/www/luci-static/resources/view
/etc/config/airsim(.apk-new)?
/etc/apk/world
/mnt/mu300-disk/extra/airsim(/.*)?
/mnt/mu300-disk/extra/.airsim-complete-install(-6.18.67)?(/.*)?'
STAGED='/mnt/mu300-disk/extra/airsim-audio(/.*)?
/mnt/mu300-disk/extra/.airsim-audio-recovery-backup(/.*)?
/(opt/mu300|usr)/bin/(pcmhost|ctlset|mu300-hfp|mu300-voice|mu300-audio-dsp)
/etc/airsim(/prepare.local)?
/etc/modprobe.d(/mu300-audio.conf)?
/etc/init.d/airsim-audio-reserve
/etc/rc.d/(S10airsim-audio-reserve|S14mu300-audio|S96mu300-voice)'
owned() { from=$1; IFS='
'; set -f; only_changed "$from" $OWNED ${2:-}; unset IFS; set +f; }
no_service() {
 for s in airsim airsim-update airsim-device-settings airsim-audio-setup u30-power-policy; do
  ! ls /etc/rc.d/[SK]*[0-9]$s >/dev/null 2>&1 || fail "$s is enabled"
 done
 for s in airsim airsim-update u30-power-policy; do ! running $s || fail "$s is running"; done
}

setup() {
 mkdir -p /fixture /opt/mu300/bin /opt/mu300/lib /opt/mu300/busybox-bin /etc/mu300 /etc/nikki /lib/firmware $D/audio/bin /lib/modules/6.18.67
 printf 'CONFIG_TEST=y\n' | gzip > /fixture/config.gz
 echo '/dev/test /mnt/mu300-disk ext4 rw 0 0' > /fixture/mounts
 printf fixture > /fixture/version
 echo boot-1 > /fixture/boot_id
 echo fixture > /opt/mu300/lib/run-dir.sh
 echo 'device-owned firmware' > /lib/firmware/agdsp.bin
 for b in audio_structure dsp_vbc cvs; do echo fixture > /lib/firmware/$b; done
 for m in sipc-core snd-pcm snd-timer; do printf '%s.ko' $m > /lib/modules/6.18.67/$m.ko; done
 cat > /usr/sbin/uname <<'SH'
#!/bin/sh
case "$1" in -m) echo aarch64 ;; -r) cat /fixture/kernel ;; *) exec /bin/uname "$@" ;; esac
SH
 printf '#!/bin/sh\ncat /fixture/clcc 2>/dev/null || echo OK\n' > /usr/bin/mu300-at
 printf '#!/bin/sh\necho "AirSIM DSP: reserved 9 MiB at 0xaf700000"\n' > /usr/sbin/dmesg
 printf '#!/bin/sh\necho u30air\n' > /opt/mu300/bin/mu300-device
 printf '#!/bin/sh\nshift\nexec "$@"\n' > /opt/mu300/busybox-bin/timeout
 # Power loss while the extension is copied: half a copy, then nothing runs on.
 cat > /usr/sbin/cp <<'SH'
#!/bin/sh
if [ -e /fixture/crash ] && [ "${3:-}" = /mnt/mu300-disk/extra/airsim-audio ]; then
 rm /fixture/crash; mkdir -p "$3/bin"; /bin/cp "$2/bin/ctlset" "$3/bin/"
 p=$PPID
 for n in 1 2 3; do q=$(awk '/^PPid/ {print $2}' /proc/$p/status); kill -9 $p; p=$q; done
 exit 1
fi
if [ -e /fixture/crash-restore ] && [ "${3:-}" = /usr/bin/mu300-voice.airsim-restore ]; then
 rm /fixture/crash-restore; kill -9 $PPID; exit 1
fi
exec /bin/cp "$@"
SH
 for c in $VENDOR; do
  printf '#!/bin/sh\n# device %s\nexec sleep 1000000\n' $c > $D/audio/bin/$c
  ln -s $D/audio/bin/$c /opt/mu300/bin/$c
 done
 ln -s $D/audio/bin/mu300-voice /usr/bin/mu300-voice
 mkdir -p /etc/modprobe.d; echo 'device modprobe rules' > /etc/modprobe.d/mu300-audio.conf
 printf '#!/bin/sh /etc/rc.common\nSTART=14\nboot() { :; }\nstart() { :; }\n' > /etc/init.d/mu300-audio
 cat > /etc/init.d/mu300-voice <<'SH'
#!/bin/sh /etc/rc.common
START=96
STOP=10
USE_PROCD=1
start_service() {
	procd_open_instance
	procd_set_param command /opt/mu300/bin/mu300-voice watch
	procd_set_param respawn 3600 5 0
	procd_close_instance
}
SH
 chmod 755 /usr/sbin/uname /usr/bin/mu300-at /usr/sbin/dmesg /usr/sbin/cp /opt/mu300/bin/mu300-device /opt/mu300/busybox-bin/timeout $D/audio/bin/* /etc/init.d/mu300-*
 ln -s ../init.d/mu300-audio /etc/rc.d/S14mu300-audio
 /etc/init.d/mu300-voice enable; /etc/init.d/mu300-voice start
 [ -f /etc/config/wireless ] || echo "config wifi-device 'radio0'" > /etc/config/wireless
 echo "config nikki 'config'" > /etc/config/nikki
 echo 'mixed-port: 7890' > /etc/nikki/config.yaml
 mkdir -p /fixture/class/power_supply/bq2560x_charger/device
 for n in u30air_auto u30air_3a; do echo untouched > /fixture/class/power_supply/bq2560x_charger/device/$n; done
 kernel "$1"
 running mu300-voice || fail 'fixture voice service did not start'
 snapshot base
 ok 'baseline recorded'
}
charger() { cat /fixture/class/power_supply/bq2560x_charger/device/u30air_3a; }
user_data() {
 uci set airsim.main.enabled=1; uci commit airsim
 mkdir -p $D/airsim/data; echo paired > $D/airsim/data/vowlan-clients.json
}
check_user_data() {
 [ "$(uci -q get airsim.main.enabled)" = 1 ] && [ "$(cat $D/airsim/data/vowlan-clients.json)" = paired ] || fail 'configuration or pairing data lost'
}
LEFT='/etc/config/airsim
/mnt/mu300-disk/extra/airsim(/.*)?'
after_uninstall() { from=$1; IFS='
'; set -f; only_changed "$from" $LEFT ${2:-}; unset IFS; set +f; running mu300-voice || fail 'voice service not running after uninstall'; }

case "${1:?}" in
setup) setup "$2" ;;
boot) boot_wait ;;
halt) echo "$(cat /fixture/boot_id)+" > /fixture/boot_id; rm -rf /tmp/run/airsim* /fixture/module /fixture/asound /tmp/status ;;

# Full cycle on 5.4.
install)
 pkg add /test/r1.apk || fail 'install failed'
 [ "$(state)" = reboot_required ] || fail "state $(state)"
 enabled airsim-audio-setup && [ -L /etc/rc.d/S10airsim-audio-reserve ] || fail 'setup will not resume'
 ! enabled u30-power-policy && ! running u30-power-policy || fail 'charging policy enabled without a saved setting'
 ! running airsim-update || fail 'update monitor runs without a source'
 owned base "$STAGED"
 user_data
 pkg add --force-reinstall /test/r1.apk || fail 'reinstall before reboot failed'
 [ "$(state)" = reboot_required ] && enabled airsim-audio-setup || fail 'reinstall lost the staged audio'
 ok 'installed, staged, only listed files changed' ;;
installed)
 [ "$(state)" = ready ] || { cat /tmp/airsim-audio-setup.log; fail "state $(state)"; }
 running airsim || fail 'airsim not running'
 ! running mu300-voice || fail 'two owners of the voice scene'
 ! enabled airsim-audio-setup || fail 'setup still enabled'
 owned base "$STAGED"; ok 'ready after reboot' ;;
upgrade)
 snapshot before
 pkg add /test/r2.apk > /tmp/out.log || { cat /tmp/out.log; fail 'upgrade failed'; }
 ! grep -q deinstall /tmp/out.log || fail 'upgrade ran the uninstall hook'
 [ "$(cat /usr/lib/airsim/VERSION)" = 0.1.0-r2 ] && [ "$(state)" = ready ] && running airsim || fail 'not ready after upgrade'
 check_user_data
 IFS='
'; set -f; only_changed before /usr/lib/airsim/VERSION /etc/apk/world "$D/.airsim-complete-install(/.*)?"; unset IFS; set +f
 pkg add --force-reinstall /test/r2.apk || fail 'reinstall failed'
 running airsim && check_user_data
 ok 'upgrade and reinstall kept configuration, pairing data and staged audio' ;;
failed-upgrade)
 kernel 5.4.999; pkg add /test/r1.apk > /tmp/out.log && fail 'unsupported kernel accepted'
 grep -q 'installed but not active: the preflight failed' /tmp/out.log || { cat /tmp/out.log; fail 'no reason given'; }
 no_service; check_user_data
 [ -d $D/airsim-audio ] && [ -f $D/.airsim-audio-recovery-backup/complete ] || fail 'staged audio lost'
 kernel 5.4.254-gb50db5b6224c; /usr/lib/airsim/activate || fail 'activate failed'
 running airsim && enabled airsim || fail 'not active again'
 echo '+CLCC: 1,0,0,0,0' > /fixture/clcc
 pkg add /test/r2.apk >/dev/null && fail 'upgrade during a call accepted'
 ! enabled airsim || fail 'still enabled'
 rm /fixture/clcc; /usr/lib/airsim/activate || fail 'activate after the call failed'
 ok 'failed upgrades leave the services off and can be repeated' ;;
uninstall)
 pkg del luci-app-airsim || fail 'uninstall failed'
 [ "$(charger)" = untouched ] || fail 'charger node written'
 after_uninstall base
 [ "$(cat $D/airsim/data/vowlan-clients.json)" = paired ] || fail 'pairing data lost'
 pkg add /test/r2.apk || fail 'install after uninstall failed'
 pkg del luci-app-airsim || fail 'second uninstall failed'
 after_uninstall base
 ok 'system restored; only the user data remains' ;;
left) after_uninstall base; ok 'still restored after a reboot'; changed base ;;

# Unsupported kernel, then a missing firmware file.
failed-install)
 pkg add /test/r1.apk > /tmp/out.log && fail 'unsupported kernel accepted'
 cat /tmp/out.log; grep -q 'not active: the preflight failed' /tmp/out.log || fail 'no reason given'
 no_service; owned base
 pkg del luci-app-airsim || fail 'uninstall failed'
 changed base | grep . && fail 'failed install left something'
 kernel 5.4.254-gb50db5b6224c; mv /lib/firmware/agdsp.bin /fixture/; snapshot nofw
 pkg add /test/r1.apk > /tmp/out.log && fail 'missing firmware accepted'
 grep -q 'is missing and is not part of this package' /tmp/out.log || fail 'no reason given'
 no_service; owned nofw
 pkg del luci-app-airsim || fail 'uninstall failed'
 changed nofw | grep . && fail 'failed install left something'
 running mu300-voice || fail 'voice service touched'
 ok 'failed installs enable nothing and uninstall cleanly' ;;

# Files the user changed, removed under another kernel.
uninstall-changed)
 echo 'user override' > /etc/airsim/prepare.local
 ln -sfn /root/my-hfp /opt/mu300/bin/mu300-hfp
 kernel 6.12.0
 pkg del luci-app-airsim > /tmp/out.log || fail 'uninstall failed'; cat /tmp/out.log
 [ "$(cat /etc/airsim/prepare.local)" = 'user override' ] && [ "$(readlink /opt/mu300/bin/mu300-hfp)" = /root/my-hfp ] || fail 'user change overwritten'
 grep -q '/opt/mu300/bin/mu300-hfp: changed' /tmp/out.log && grep -q 'left /etc/airsim/prepare.local' /tmp/out.log || fail 'kept files not reported'
 after_uninstall base '/etc/airsim(/prepare.local)?
/opt/mu300/bin/mu300-hfp
/mnt/mu300-disk/extra/.airsim-audio-recovery-backup(/.*)?'
 rm /opt/mu300/bin/mu300-hfp /etc/airsim/prepare.local
 sh $D/.airsim-audio-recovery-backup/audio-restore || fail 'repeated restore failed'
 after_uninstall base
 ok 'user changes kept and reported; the saved script finished the restore' ;;

# Power loss during staging.
crash)
 touch /fixture/crash; pkg add /test/r1.apk >/dev/null && fail 'interrupted staging accepted'
 [ ! -e /fixture/crash ] && [ -d $D/airsim-audio ] && [ -e $D/.airsim-complete-install/staging ] || fail 'the crash was not simulated'
 ok 'staging interrupted' ;;
crashed)
 cat /tmp/airsim-audio-setup.log 2>/dev/null
 /usr/lib/airsim/activate || fail 'activate after the crash failed'
 [ "$(state)" = reboot_required ] || fail "state $(state)"
 owned base "$STAGED"
 pkg del luci-app-airsim || fail 'uninstall failed'
 changed base | grep . && fail 'something left behind'
 touch /fixture/crash; pkg add /test/r1.apk >/dev/null && fail 'interrupted staging accepted'
 pkg del luci-app-airsim || fail 'uninstall failed'
 changed base | grep . && fail 'uninstall after interrupted staging left something'
 # The restore itself is cut short: the saved copy finishes it.
 pkg add /test/r1.apk >/dev/null || fail 'install failed'
 touch /fixture/crash-restore; pkg del luci-app-airsim > /tmp/out.log
 [ ! -e /fixture/crash-restore ] && grep -q "run: sh $D/.airsim-audio-recovery-backup/audio-restore" /tmp/out.log || { cat /tmp/out.log; fail 'interrupted restore not reported'; }
 sh $D/.airsim-audio-recovery-backup/audio-restore || fail 'repeated restore failed'
 changed base | grep . && fail 'repeated restore left something'
 running mu300-voice || fail 'voice service not running'
 ok 'interrupted staging recovers, and uninstalls cleanly' ;;

# 6.18 profile, with a saved charging policy.
install-618)
 pkg add /test/r1.apk || fail 'install failed'
 [ "$(state)" = ready ] && ! running mu300-voice || fail 'not prepared'
 owned base
 user_data; /etc/init.d/airsim start; running airsim || fail 'airsim not running'
 echo '{"config":"{}"}' | /usr/libexec/rpcd/airsim call device_write >/dev/null
 ! enabled u30-power-policy || fail 'charging policy enabled without a saved setting'
 printf 'AUTO=1\nSTOP_C=45\nRESUME_C=40\nRETRY_S=60\n' > /etc/airsim-power.conf
 echo '{"config":"{}"}' | /usr/libexec/rpcd/airsim call device_write >/dev/null
 enabled u30-power-policy || fail 'saved charging policy not enabled'
 pkg add /test/r2.apk || fail 'upgrade failed'
 enabled u30-power-policy && check_user_data && ok '6.18 installed and upgraded' ;;
uninstall-618)
 running airsim && ! running mu300-voice || fail 'not running after reboot'
 pkg del luci-app-airsim || fail 'uninstall failed'
 [ "$(charger)" = 0 ] || fail 'active policy not withdrawn'
 after_uninstall base /etc/airsim-power.conf
 ok '6.18 restored; voice service runs again' ;;
*) fail "unknown step $1" ;;
esac

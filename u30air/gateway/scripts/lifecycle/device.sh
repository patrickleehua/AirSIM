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
# init is done, and so is whatever our own boot steps left running in the background
boot_wait() { init_wait; n=0; while pgrep -f /usr/lib/airsim/boot-start >/dev/null; do n=$((n + 1)); [ $n -lt 90 ] || fail 'the boot step hangs'; sleep 1; done; sleep 1; }
init_wait() { n=0; until logread 2>/dev/null | grep -q 'init complete'; do n=$((n + 1)); [ $n -lt 60 ] || fail 'boot did not finish'; sleep 1; done; sleep 3; }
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
/etc/init.d/(airsim|airsim-audio-setup|airsim-boot-guard|airsim-device-settings|airsim-update|u30-power-policy)
/etc/rc.d/[SK][0-9]+(airsim|airsim-audio-setup|airsim-boot-guard|airsim-device-settings|airsim-update|u30-power-policy)
/usr/libexec/rpcd(/airsim)?
/usr/share/(luci/menu.d|rpcd/acl.d)/luci-app-airsim.json
/www/luci-static/resources/view/airsim(/.*)?
/www/luci-static/resources/view
/etc/config/airsim(.apk-new)?
/etc/apk/world
/mnt/mu300-disk/extra/.airsim-dsp-attempt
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
 [ -L /etc/rc.d/S10airsim-audio-reserve ] || ! enabled airsim-boot-guard || fail 'the boot guard has nothing to guard'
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
 # Without the broker's fifo the real command opens the modem port itself, which wedges it.
 printf '#!/bin/sh\n[ -p /run/mu300-at/cmd ] || { echo "$*" >> /fixture/at-too-early; echo ERROR; exit 1; }\necho "$*" >> /fixture/at.log\ncat /fixture/clcc 2>/dev/null || echo OK\n' > /usr/bin/mu300-at
 printf '#!/bin/sh\necho "AirSIM DSP: reserved 9 MiB at 0xaf700000"\n' > /usr/sbin/dmesg
 printf '#!/bin/sh\ncat /fixture/model 2>/dev/null || echo u30air\n' > /opt/mu300/bin/mu300-device
 printf '#!/bin/sh\nshift\nexec "$@"\n' > /opt/mu300/busybox-bin/timeout
 # Power loss while the extension is copied: half a copy, then nothing runs on.
 cat > /usr/sbin/cp <<'SH'
#!/bin/sh
if [ -e /fixture/crash ] && [ "${3:-}" = /mnt/mu300-disk/extra/airsim-audio ]; then
 rm /fixture/crash; mkdir -p "$3/bin"; /bin/cp "$2/bin/ctlset" "$3/bin/"
 # The outermost script first: none may react to the death of the one it called.
 p=$PPID all=
 for n in 1 2 3; do all="$p $all"; p=$(awk '/^PPid/ {print $2}' /proc/$p/status); done
 kill -9 $all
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
 # The AT service answers some time after its start; the delay is set by a test.
 cat > /etc/init.d/mu300-atd <<'SH'
#!/bin/sh /etc/rc.common
START=19
start() { mkdir -p /run/mu300-at; (sleep "$(cat /fixture/at-delay 2>/dev/null || echo 0)"; rm -f /run/mu300-at/cmd; mkfifo /run/mu300-at/cmd) >/dev/null 2>&1 & }
SH
 chmod 755 /etc/init.d/mu300-atd; /etc/init.d/mu300-atd enable; /etc/init.d/mu300-atd start; sleep 1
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
# No-audio mode may not run any of these. The wrappers sit first in the search path.
watch_audio() {
 for c in modprobe insmod rmmod mu300-audio-dsp amixer aplay arecord; do
  printf '#!/bin/sh\necho "%s $*" >> /fixture/audio-used\nexit 1\n' $c > /usr/sbin/$c; chmod 755 /usr/sbin/$c
 done
 # Power loss between choosing the mode and starting the service.
 printf '#!/bin/sh\nif [ -e /fixture/crash-mode ] && [ "$1" = set ]; then rm /fixture/crash-mode; kill -9 $PPID; exit 1; fi\nexec /sbin/uci "$@"\n' > /usr/sbin/uci
 chmod 755 /usr/sbin/uci
}
voice_pid() { ubus call service list '{"name":"mu300-voice"}' | jsonfilter -e '@["mu300-voice"].instances.*.pid'; }
NO_AUDIO=$D/airsim/data/no-audio
# Everything that must hold while the mode is on. AUDIO_FILES: allowed leftovers of an earlier audio installation.
no_audio_on() {
 [ -e $NO_AUDIO ] || fail 'the mode is not stored'
 running airsim && enabled airsim || fail 'the gateway is not running'
 wget -q -O - http://127.0.0.1:7581/status | jsonfilter -e '@.no_audio' | grep -qx true || fail 'the service was started for audio'
 ! enabled airsim-audio-setup || fail 'audio would be prepared at boot'
 ! enabled u30-power-policy && ! running u30-power-policy || fail 'charging policy enabled'
 [ "$(charger)" = untouched ] || fail 'charger node written'
 [ ! -e /fixture/audio-used ] || { cat /fixture/audio-used; fail 'an audio program ran'; }
 [ ! -e /fixture/module ] && [ ! -e /fixture/asound ] || fail 'audio modules were loaded'
 [ "$(sort -u /fixture/at.log)" = '-t 3 AT+CLCC' ] || { sort -u /fixture/at.log; fail 'unexpected AT command'; }
 /usr/libexec/rpcd/airsim call status | jsonfilter -e '@.no_audio' | grep -Eqx 'true|1' || fail 'LuCI does not show the mode'
}
calls_refused() {
 [ -e $NO_AUDIO ] && running airsim || fail 'the no-audio service is not running'
 wget -q -O - http://127.0.0.1:7581/status | jsonfilter -e '@.no_audio' | grep -qx true || fail 'calls are not refused'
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
halt) for k in /etc/rc.d/K*airsim*; do [ ! -x "$k" ] || "$k" shutdown >/dev/null 2>&1; done # as procd does on a clean reboot
 sh "$0" power-loss ;;
power-loss) echo "$(cat /fixture/boot_id)+" > /fixture/boot_id; rm -rf /tmp/run/airsim* /tmp/run/mu300-at /fixture/module /fixture/asound /tmp/status ;;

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
# No-audio mode on a kernel without call audio.
no-audio-off)
 watch_audio; rm -f /fixture/at.log; snapshot base
 pkg add /test/r1.apk > /tmp/out.log && fail 'unsupported kernel accepted'
 grep -q 'activate --without-audio' /tmp/out.log || { cat /tmp/out.log; fail 'the mode is not offered'; }
 no_service; [ ! -e $NO_AUDIO ] || fail 'the mode started by itself'
 for wrong in model clcc; do
  echo f50 > /fixture/$wrong # Another device; as an AT reply it is no valid answer.
  /usr/lib/airsim/activate --without-audio > /tmp/out.log 2>&1 && fail "wrong $wrong accepted"
  grep -q 'nothing was changed' /tmp/out.log || fail 'no reason given'
  rm /fixture/$wrong
 done
 mv /usr/bin/mu300-at /fixture/; /usr/lib/airsim/activate --without-audio && fail 'missing AT service accepted'; mv /fixture/mu300-at /usr/bin/
 /usr/lib/airsim/activate --nonsense && fail 'unknown option accepted'
 no_service; [ ! -e $NO_AUDIO ] || fail 'a refused attempt stored the mode'
 owned base
 ok 'off by default; wrong device and missing AT service refused' ;;
no-audio-on)
 voice=$(voice_pid)
 touch /fixture/crash-mode; /usr/lib/airsim/activate --without-audio && fail 'the crash was not simulated'
 [ ! -e /fixture/crash-mode ] && ! running airsim && ! enabled airsim || fail 'unexpected state after the crash'
 pkg del luci-app-airsim || fail 'uninstall after the crash failed'
 [ ! -e $NO_AUDIO ] || fail 'the mode survived uninstalling'
 after_uninstall base
 pkg add /test/r1.apk > /dev/null && fail 'the removed mode came back'
 no_service
 /usr/lib/airsim/activate --without-audio || fail 'activate --without-audio failed'
 no_audio_on; user_data; owned base
 /usr/lib/airsim/activate --without-audio && no_audio_on || fail 'repeating it failed'
 /usr/lib/airsim/activate > /tmp/out.log 2>&1 || { cat /tmp/out.log; fail 'plain activate failed'; }
 grep -q 'no-audio mode stays on' /tmp/out.log || fail 'plain activate did not explain'
 no_audio_on; owned base
 [ -n "$voice" ] && [ "$voice" = "$(voice_pid)" ] || fail 'the voice service was restarted'
 ok 'running without audio; interruption recovers; only listed files changed' ;;
no-audio-rebooted) no_audio_on; check_user_data; running mu300-voice || fail 'voice service not running'; ok 'still on after a reboot' ;;
no-audio-upgrade)
 snapshot before; voice=$(voice_pid)
 pkg add /test/r2.apk || fail 'upgrade failed'
 [ "$(cat /usr/lib/airsim/VERSION)" = 0.1.0-r2 ] || fail 'not upgraded'
 no_audio_on; check_user_data
 IFS='
'; set -f; only_changed before /usr/lib/airsim/VERSION /etc/apk/world /etc/config/airsim.apk-new; unset IFS; set +f
 uci set airsim.main.enabled=0; uci commit airsim; /etc/init.d/airsim stop
 pkg add --force-reinstall /test/r2.apk || fail 'reinstall failed'
 ! running airsim && [ -e $NO_AUDIO ] || fail 'a service switched off in LuCI was started'
 echo '{}' | /usr/libexec/rpcd/airsim call start | grep -q starting || fail 'LuCI cannot start it'
 sleep 3; no_audio_on
 echo f50 > /fixture/model; pkg add --force-reinstall /test/r2.apk > /dev/null && fail 'another device accepted'
 no_service; rm /fixture/model; /usr/lib/airsim/activate || fail 'activate failed'
 no_audio_on; check_user_data
 [ -n "$voice" ] && [ "$voice" = "$(voice_pid)" ] || fail 'the voice service was restarted'
 ok 'upgrade and reinstall keep the mode and the user data' ;;
no-audio-uninstall)
 pkg del luci-app-airsim || fail 'uninstall failed'
 [ ! -e $NO_AUDIO ] || fail 'the mode survived uninstalling'
 [ "$(charger)" = untouched ] && [ ! -e /fixture/audio-used ] || fail 'charging or audio touched'
 after_uninstall base
 ok 'everything outside the list is byte-identical' ;;
no-audio-left) after_uninstall base; [ ! -e /fixture/audio-used ] || fail 'an audio program ran'; ok 'still restored after a reboot'; changed base ;;

# A supported kernel without firmware: into the mode, out of it, and back again.
switch-to-no-audio)
 mv /lib/firmware/agdsp.bin /fixture/; rm -f /fixture/at.log; snapshot nofw
 pkg add /test/r1.apk > /tmp/out.log && fail 'missing firmware accepted'
 grep -q 'activate --without-audio' /tmp/out.log || fail 'the mode is not offered'
 voice=$(voice_pid); /usr/lib/airsim/activate --without-audio || fail 'activate --without-audio failed'
 no_audio_on; user_data
 /usr/lib/airsim/activate > /tmp/out.log 2>&1 || fail 'plain activate failed'
 grep -q 'is missing and is not part' /tmp/out.log && grep -q 'stays on' /tmp/out.log || { cat /tmp/out.log; fail 'no reason given'; }
 no_audio_on; owned nofw
 [ -n "$voice" ] && [ "$voice" = "$(voice_pid)" ] || fail 'the voice service was restarted'
 # Staging that is cut short is undone, and the mode stays.
 mv /fixture/agdsp.bin /lib/firmware/
 touch /fixture/crash; /usr/lib/airsim/activate > /dev/null 2>&1 && fail 'interrupted staging accepted'
 [ -e $D/.airsim-complete-install/staging ] && [ -e $NO_AUDIO ] || fail 'the crash was not simulated'
 kernel 7.3.8; rm -f /fixture/at.log
 /usr/lib/airsim/activate > /tmp/out.log 2>&1 || { cat /tmp/out.log; fail 'activate failed'; }
 kernel 5.4.254-gb50db5b6224c
 no_audio_on; running mu300-voice || fail 'voice service not running'; owned base
 ok 'missing firmware and interrupted staging leave the mode on' ;;
switch-to-audio)
 /usr/lib/airsim/activate || fail 'activate failed'
 [ "$(state)" = reboot_required ] && enabled airsim-audio-setup || fail 'audio is not waiting for the restart'
 calls_refused; ok 'audio installed; no-audio mode until the restart' ;;
switch-back)
 snapshot before
 echo '+CLCC: 1,0,0,0,0' > /fixture/clcc
 /usr/lib/airsim/activate --without-audio && fail 'accepted during a call'
 running airsim && enabled airsim || fail 'a refused attempt stopped the service'
 rm /fixture/clcc; /usr/lib/airsim/activate --without-audio || fail 'activate --without-audio failed'
 wget -q -O - http://127.0.0.1:7581/status | jsonfilter -e '@.no_audio' | grep -qx true || fail 'the service still runs with audio'
 IFS='
'; set -f; only_changed before "$D/airsim/data(/no-audio|/no-audio-return)?" $D/.airsim-dsp-attempt; unset IFS; set +f
 ok 'an installed audio extension is left as it is' ;;
switched-back)
 [ ! -e /fixture/asound ] && running airsim || fail 'audio was prepared at boot'
 /usr/lib/airsim/activate || fail 'activate failed'
 [ ! -e $NO_AUDIO ] && [ "$(state)" = ready ] && running airsim || fail 'not back with audio'
 wget -q -O - http://127.0.0.1:7581/status | jsonfilter -e '@.audio_available' | grep -qx true || fail 'the service still refuses calls'
 /usr/lib/airsim/activate --without-audio || fail 'activate --without-audio failed'
 pkg del luci-app-airsim || fail 'uninstall failed'
 after_uninstall base
 ok 'both directions work, and uninstalling restores the device' ;;
# A router that resets while the DSP starts, seconds after it started, or while memory is reserved.
armed) for s in ${2:-}; do touch "/fixture/$s-reset"; done; rm -f /fixture/dsp.log; echo 600 > /fixture/settle ;;
hanging) n=0; until [ -e "/fixture/$2-hangs" ]; do n=$((n + 1)); [ $n -lt 60 ] || fail "no $2 in this boot"; sleep 1; done; rm "/fixture/$2-hangs" ;;
blocked)
 n=$(grep -c "^$2 " /fixture/dsp.log); [ "$n" = "$3" ] || { cat /fixture/dsp.log; fail "$2 ran $n times, not $3"; }
 [ "$(state)" = failed ] || fail "state $(state)"
 ! enabled airsim-audio-setup && ! running airsim || fail 'the next boot tries again'
 logread | grep airsim | grep -q 'did not survive' || fail 'no reason in the system log'
 running mu300-voice && enabled mu300-voice || fail 'voice service not restored'
 for f in $CONFIGS; do cmp -s "$f" "/fixture/configs-base/${f##*/}" || fail "$f changed"; done
 # An upgrade is no permission to try again.
 pkg add --force-reinstall /test/r1.apk >/dev/null && fail 'the package script tried again'
 [ "$(grep -c "^$2 " /fixture/dsp.log)" = "$3" ] || fail 'the package script started the DSP'
 rm -f /fixture/*-reset; ok "$2 was not repeated" ;;
still-off) n=$(grep -c '^start ' /fixture/dsp.log); [ "$n" = 1 ] && ! running airsim || fail "$n DSP starts"; ok 'the next boots leave it alone' ;;
retry) /usr/lib/airsim/activate || fail 'an explicit activate was refused'; ok 'explicit retry accepted' ;;
settled) echo 3 > /fixture/settle; /etc/init.d/airsim-boot-guard restart; sleep 14
 [ ! -e $D/.airsim-dsp-attempt ] || fail 'the boot never counts as stable'; ok 'stable' ;;
starts) n=$(grep -c "^start $(cat /fixture/boot_id)\$" /fixture/dsp.log); [ "$n" = "$2" ] || { cat /fixture/dsp.log; fail "$n DSP starts in this boot"; }
 running airsim || fail 'not running'; ok "$n DSP start in this boot" ;;
loop-end) pkg del luci-app-airsim || fail 'uninstall failed'; after_uninstall base /etc/airsim-power.conf; [ ! -e $D/.airsim-dsp-attempt ] || fail 'record left'; ok 'removed' ;;

# Out of no-audio mode: it ends when audio is ready, not when a restart is needed.
pending)
 pkg add /test/r1.apk >/dev/null; /usr/lib/airsim/activate; pkg del luci-app-airsim >/dev/null
 kernel 7.3.8; pkg add /test/r1.apk >/dev/null 2>&1; kernel 5.4.254-gb50db5b6224c
 /usr/lib/airsim/activate --without-audio && user_data || fail 'no-audio mode failed'
 /usr/lib/airsim/activate || fail 'activate failed'
 [ "$(state)" = reboot_required ] && enabled airsim-audio-setup || fail 'audio is not waiting for the restart'
 calls_refused; ok 'waiting for the restart, calls still refused' ;;
pending-upgrade) pkg add /test/r2.apk || fail 'upgrade failed'
 [ "$(state)" = reboot_required ] && enabled airsim-audio-setup || fail 'the upgrade dropped the waiting audio'
 calls_refused; touch /fixture/start-fails; ok 'upgrade keeps both' ;;
pending-failed)
 [ "$(grep -c '^start ' /fixture/dsp.log)" = 1 ] || fail 'the DSP was not tried once'
 rm /fixture/start-fails; calls_refused; running mu300-voice || fail 'voice service not running'
 ! enabled airsim-audio-setup || fail 'tries again at every boot'; check_user_data
 /usr/lib/airsim/activate || fail 'second attempt refused'; calls_refused; ok 'back in no-audio mode; a new attempt waits' ;;
back) [ "$(grep -c '^start ' /fixture/dsp.log)" = "$2" ] || { cat /fixture/dsp.log; fail 'the DSP was started again'; }
 calls_refused; check_user_data; running mu300-voice && ! enabled airsim-audio-setup || fail 'not back to normal'
 rm -f /fixture/*-reset; ok 'the router reset; no-audio mode is back' ;;
pending-ready) [ ! -e $NO_AUDIO ] && [ "$(state)" = ready ] && running airsim || fail 'the mode did not end'
 wget -q -O - http://127.0.0.1:7581/status | jsonfilter -e '@.no_audio' | grep -qx false || fail 'calls still refused'; ok 'mode ended when audio was ready' ;;

# A late AT service, and a lock left by a power cut.
late)
 pkg add /test/r1.apk || fail 'install failed'; user_data; rm -f /fixture/dsp.log /fixture/at-too-early
 mkdir -p $D/.airsim-complete-install/lock; : > $D/.airsim-complete-install/lock/boot; : > $D/.airsim-complete-install/lock/pid
 echo 25 > /fixture/at-delay; ok 'waiting AT service and an empty lock' ;;
late-init) init_wait; [ ! -p /run/mu300-at/cmd ] || fail 'the boot waited for the AT service'; ok 'the boot was not held up' ;;
late-ready)
 [ "$(state)" = ready ] && running airsim || { cat /tmp/airsim-audio-setup.log; fail "state $(state), service off"; }
 [ ! -e /fixture/at-too-early ] || fail 'AT command before the broker was ready'
 [ "$(grep -c '^start ' /fixture/dsp.log)" = 1 ] || fail 'DSP starts'; rm /fixture/dsp.log; ok 'ready, one DSP start' ;;

# Uninstalling with a call.
hangup)
 pkg add /test/r1.apk >/dev/null; kernel 7.3.8; /usr/lib/airsim/activate --without-audio || fail 'start failed'; user_data
 removal() { # CALL OWN: the modem and the service report this call
  echo '+CLCC: 1,0,0,0,0' > /fixture/clcc; rm -f /fixture/call-actions
  printf '{"version":"x","no_audio":true,"agent":{"reachable":true},"audio":{"active":%s},"call_active":true,"calls":{"available":true,"calls":[{"id":"%s","state":"active","direction":"%s"}]}}' "$2" "$1" "$3" > /fixture/calls.json
  /etc/init.d/airsim stop; sleep 1; /etc/init.d/airsim start; sleep 3
  pkg del luci-app-airsim > /tmp/out.log || fail 'removal did not finish'; cat /tmp/out.log
  ! pgrep -f airsim-mu300d >/dev/null && [ ! -e /usr/lib/airsim/activate ] || fail 'not removed'
 }
 again() { rm -f /fixture/clcc /fixture/calls.json /fixture/hangup-fails; pkg add /test/r1.apk >/dev/null 2>&1; /usr/lib/airsim/activate --without-audio >/dev/null || fail 'reinstall failed'; }
 mkdir -p $D/airsim/data/mu300-calls; echo '{"version":1,"records":{"a":{"call_id":"mu300-dialled","status":"confirmed"}}}' > $D/airsim/data/mu300-calls/operations.json
 removal mu300-dialled false outgoing; grep -q '"hangup","call_id":"mu300-dialled"' /fixture/call-actions || fail 'own call not ended'
 [ ! -e /fixture/clcc ] && ! grep -qi 'still connected' /tmp/out.log || fail 'wrong report'
 again; removal mu300-answered true incoming; grep -q mu300-answered /fixture/call-actions || fail 'answered call not ended'
 again; removal mu300-other false incoming; [ ! -e /fixture/call-actions ] || fail 'ended a call that is not AirSIM'"'"'s'
 grep -q 'not started by AirSIM' /tmp/out.log && grep -q 'STILL CONNECTED' /tmp/out.log || fail 'not reported'
 again; touch /fixture/hangup-fails; removal mu300-dialled false outgoing
 grep -q 'STILL CONNECTED' /tmp/out.log || fail 'unconfirmed hangup not reported'
 rm -f /fixture/clcc /fixture/calls.json /fixture/hangup-fails; after_uninstall base; ok 'own calls end, others are reported' ;;

# After a failed setup the device's voice service runs again.
voice)
 pkg add /test/r1.apk || fail 'install failed'; touch /fixture/start-fails; ok 'staged' ;;
voice-failed)
 [ "$(state)" = failed ] || fail "state $(state)"
 /usr/lib/airsim/activate > /tmp/out.log 2>&1 && fail 'activate accepted'; cat /tmp/out.log
 running mu300-voice && enabled mu300-voice || fail 'off left the voice service stopped'
 rm /fixture/start-fails; /usr/lib/airsim/activate || fail 'retry refused'
 [ "$(state)" = reboot_required ] || fail 'the retry is broken'; ok 'off restores the voice service; a retry works' ;;
voice-pending)
 /usr/lib/airsim/activate --without-audio || fail 'no-audio mode failed'
 running mu300-voice && enabled mu300-voice || fail 'no-audio mode left the voice service stopped'
 [ ! -e $D/airsim-audio ] || fail 'the unused extension stays'
 user_data; pkg del luci-app-airsim || fail 'uninstall failed'; after_uninstall base; ok 'no-audio mode restores the voice service' ;;
*) fail "unknown step $1" ;;
esac

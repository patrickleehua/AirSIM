#!/bin/sh
# Runs inside the container (see run.sh). Every case has a fake root of its own; they run in parallel.
set -u
export LC_ALL=C
W=/work
S=$W/stubs
K54=5.4.254-gb50db5b6224c
V54="$K54 SMP preempt mod_unload modversions aarch64"
V618='6.18.67 SMP mod_unload aarch64'
C54=1057cb97e0d2d7f26816e8bf7841faac1153833a01d4893cdc196b75ae6356b3
C618=10d31850767b06e6fb7d5f115ad780efecfe7ef45eeebceff750d383e4a6a906
NL='
'
# identifiers that must never be printed (all made up)
SECRETS='867530901234567 460019876543210 89860123456789012345 +8613800138000 13800138000 02:1a:2b:3c:4d:5e 203.0.113.77
2001:db8:77::1 192.168.78.1 MyHomeWifi wifi-pass-1 patricks-router SN4242XYZ tok_secret nikki-node sub.example.net'

mkdir -p "$S" "$W/out" "$W/roots"
# --- commands the script uses, answering from the fake root; and commands it must never run, which leave a trace
printf '#!/bin/sh\n[ "$1" = -m ] && echo "${FAKE_MACHINE:-aarch64}" || echo wrong-uname-r\n' > "$S/uname"
printf '#!/bin/sh\n[ $# = 0 ] || echo "dmesg $*" >> "$DOCTOR_ROOT.forbidden"\ncat "$DOCTOR_ROOT/dmesg.txt"\n' > "$S/dmesg"
printf '#!/bin/sh\n[ "$*" = --version ] && echo "apk-tools 3.0.5, compiled for aarch64." || echo "apk $*" >> "$DOCTOR_ROOT.forbidden"\n' > "$S/apk"
printf '#!/bin/sh\necho "${FAKE_UID:-0}"\n' > "$S/id"
for c in mu300-at mu300-audio-dsp mu300-voice mu300-device mu300-update mu300-extra pcmhost ctlset amixer aplay arecord \
    insmod modprobe rmmod depmod uci ubus nft iptables fw4 service wget curl uclient-fetch logger reboot sync mount \
    mktemp tee touch rm mv cp ln mkdir chmod dd kill killall ip ifconfig tar; do
    printf '#!/bin/sh\necho "%s $*" >> "$DOCTOR_ROOT.forbidden"\n' "$c" > "$S/$c"
done
chmod 755 "$S"/*

put() { mkdir -p "${1%/*}"; printf '%s\n' "$2" > "$1"; }
ko() { mkdir -p "${1%/*}"; printf '\177ELF\002\001junk\000license=GPL\000vermagic=%s\000name=x\000' "$2" > "$1"; }
# proc ROOT PID PPID COMM FDS ARG...: a process; FDS are link targets separated by spaces
proc() {
    _d=$1/proc/$2; _pp=$3; _c=$4; _fds=$5; shift 5
    mkdir -p "$_d/fd"
    put "$_d/comm" "$_c"
    printf 'Name:\t%s\nPid:\t1\nPPid:\t%s\n' "$_c" "$_pp" > "$_d/status"
    for _a in "$@"; do printf '%s\000' "$_a"; done > "$_d/cmdline"
    ln -s /dev/null "$_d/fd/0"
    _n=3; for _f in $_fds; do ln -s "$_f" "$_d/fd/$_n"; _n=$((_n + 1)); done
}
kernel() { put "$1/proc/sys/kernel/osrelease" "$2"; cp "/tests/fixtures/config-$3.gz" "$1/proc/config.gz"; }

# a healthy U30 Air on 5.4 with the audio stack, and identifiers planted wherever a real system has them
base() {
    r=$1
    mkdir -p "$r/proc/device-tree/charger_policy_service" "$r/dev/snd" "$r/etc/rc.d" "$r/etc/init.d" "$r/tmp" \
        "$r/mnt/mu300-disk" "$r/lib/firmware" "$r/sys/class/net/br-lan" "$r/sys/class/block/mmcblk0p1" "$r/var/run" "$r/www"
    kernel "$r" "$K54" "$K54"
    put "$r/proc/version" 'Linux version 5.4.254-gb50db5b6224c (root@38e33e4ab9cb) (Ubuntu clang version 12.0.0-3ubuntu1~20.04.5, LLD 12.0.0) #1 SMP PREEMPT Sat Dec 19 16:09:32 UTC 2026'
    printf 'ZTE,u30air\000sprd,ums9620\000' > "$r/proc/device-tree/compatible"
    printf 'SN4242XYZ\000' > "$r/proc/device-tree/serial-number"
    put "$r/proc/cmdline" 'androidboot.serialno=SN4242XYZ imei=867530901234567'
    put "$r/run/mu300/device" u30air
    put "$r/etc/openwrt_release" "DISTRIB_ID='OpenWrt'
DISTRIB_RELEASE='25.12.6'
DISTRIB_TARGET='armsr/armv8'
DISTRIB_ARCH='aarch64_generic'
DISTRIB_DESCRIPTION='OpenWrt for patricks-router'"
    put "$r/etc/mu300/image-version" v2026.12.21.1
    put "$r/etc/apk/arch" aarch64_generic
    put "$r/etc/hostname" patricks-router
    put "$r/etc/config/system" "option hostname 'patricks-router'"
    put "$r/etc/config/network" "option macaddr '02:1a:2b:3c:4d:5e' option ipaddr '192.168.78.1'"
    put "$r/etc/config/wireless" "option ssid 'MyHomeWifi' option key 'wifi-pass-1'"
    put "$r/etc/config/nikki" "list url 'https://sub.example.net/tok_secret'"
    put "$r/etc/nikki/run/config.yaml" 'proxies: [{name: nikki-node, server: 203.0.113.77, password: tok_secret}]'
    put "$r/sys/class/net/br-lan/address" 02:1a:2b:3c:4d:5e
    put "$r/sys/class/block/mmcblk0p1/uevent" 'PARTNAME=boot_a'
    put "$r/run/mu300-at/urc/stty_nr0.log" '+CLIP: "+8613800138000" IMSI 460019876543210 ICCID 89860123456789012345'
    put "$r/dmesg.txt" '[1.0] usb 1-1: SerialNumber: SN4242XYZ 02:1a:2b:3c:4d:5e'
    put "$r/proc/meminfo" 'MemTotal:        3900000 kB
MemAvailable:    2048000 kB'
    put "$r/proc/mounts" '/dev/mmcblk1p2 /mnt/mu300-disk ext4 rw 0 0'
    put "$r/proc/modules" 'audio_reserve 16384 0 [permanent], Live 0x0
audio_mem 20480 1 - Live 0x0
agdsp_access 20480 1 - Live 0x0
audio_sipc 20480 1 - Live 0x0
sprd_audcp_boot 20480 1 - Live 0x0
snd_soc_sprd_vbc_v4 20480 1 - Live 0x0
snd_soc_sprd_vbc_fe 20480 1 - Live 0x0
snd_soc_sprd_card 20480 1 - Live 0x0
snd_soc_sprd_codec_ump9620 20480 1 - Live 0x0'
    put "$r/sys/module/audio_reserve/parameters/missing" 0
    put "$r/sys/module/audio_reserve/parameters/ranges" '0xaf700000,0x300000;0xafa00000,0x600000'
    m=$r/mnt/mu300-disk/extra/airsim-audio/modules/$K54
    for k in audio_reserve audio_mem agdsp_access sprd_audcp_boot snd-soc-sprd-card; do ko "$m/$k.ko" "$V54"; done
    put "$m/KERNEL" "KEY=5.4
KREL=$K54
CONFIG=$C54"
    put "$r/lib/firmware/agdsp.bin" 'not a real image'
    put "$r/proc/asound/cards" ' 0 [Loopback       ]: Loopback - Loopback
                      Loopback 1
 1 [sprdphonesc2730]: sprdphone-sc2730 - sprdphone-sc2730
                      sprdphone-sc2730'
    put "$r/proc/asound/pcm" '00-00: Loopback PCM : Loopback PCM : playback 8 : capture 8
01-16: FE_ST_DUMP (*) :  : capture 1
01-52: FE_ST_VOICE_PCM_PX (*) :  : playback 1
01-53: FE_ST_VOICE_PCM_P (*) :  : playback 1'
    : > "$r/dev/snd/pcmC1D16c"; : > "$r/dev/snd/pcmC1D53p"; : > "$r/dev/stty_nr1"; : > "$r/dev/stty_nr2"
    for t in mu300-at mu300-audio-dsp mu300-voice pcmhost ctlset amixer aplay arecord sha256sum tar gzip timeout wget \
        jsonfilter ubus uci cmp awk modprobe insmod apk tailscaled mihomo; do
        mkdir -p "$r/opt/mu300/bin"; cp "$S/mu300-at" "$r/opt/mu300/bin/$t"
    done
    put "$r/opt/mu300/lib/run-dir.sh" '# lib'
    for s in firewall nikki tailscale; do put "$r/etc/init.d/$s" '#!/bin/sh'; ln -s "../init.d/$s" "$r/etc/rc.d/S95$s"; done
    put "$r/var/run/fw4.state" '{"lan":"192.168.78.1"}'
    put "$r/lib/apk/db/installed" 'P:busybox
V:1.37.0-r5
m:admin@sub.example.net'
    proc "$r" 1 0 procd '' /sbin/procd
    proc "$r" 200 1 busybox '/dev/stty_nr1 /dev/stty_nr0' /opt/mu300/bin/busybox ash /opt/mu300/bin/mu300-atd
    proc "$r" 201 200 busybox '/dev/stty_nr1' dd bs=1 if=/dev/stty_nr1
    proc "$r" 210 1 busybox '/dev/stty_nr2' /opt/mu300/bin/busybox ash /opt/mu300/bin/mu300-atd
    proc "$r" 300 1 mihomo 'socket:[7001]' /usr/bin/mihomo -d /etc/nikki/run --secret tok_secret
    proc "$r" 310 1 tailscaled 'socket:[7002]' /usr/sbin/tailscaled --hostname patricks-router
    put "$r/proc/net/tcp" '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 014EA8C0:2382 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 7001 1
   1: 014EA8C0:2184 4D7100CB:C350 01 00000000:00000000 00:00000000 00000000     0        0 7009 1'
    put "$r/proc/net/tcp6" '  sl  local_address remote_address st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode'
}
listen() { echo "   2: 014EA8C0:$2 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 $3 1" >> "$1/proc/net/tcp"; }
on618() {   # the audited 6.18.67 DSP build; its module providers cannot be faked, so they differ here
    kernel "$1" 6.18.67 6.18.67
    put "$1/proc/version" 'Linux version 6.18.67 (root@929c125504ee) (gcc (Ubuntu 15.2.0-16ubuntu1) 15.2.0, GNU ld (GNU Binutils for Ubuntu) 2.46) #1 SMP Wed Dec  9 08:34:08 UTC 2026'
    ko "$1/usr/lib/airsim/audio618/modules/6.18.67/sprd_audcp_boot.ko" "$V618"
    put "$1/usr/lib/airsim/audio618/modules/6.18.67/KERNEL" "CONFIG=$C618"
}
append_config() { { gzip -dc "$1/proc/config.gz"; printf '%s\n' "$2"; } | gzip > "$1/config.new"; mv "$1/config.new" "$1/proc/config.gz"; }

# --- checks: the report's last block holds KEY=VALUE
bad() { echo "  $*" >> "$W/out/$C.fail"; }
want() { for _w in "$@"; do grep -Fqx -- "$_w" "$W/out/$C.txt" || bad "missing: $_w (have: $(grep "^${_w%%=*}=" "$W/out/$C.txt"))"; done; }
has() { grep -q "^$1=.*$2" "$W/out/$C.txt" || bad "no $2 in $1 (have: $(grep "^$1=" "$W/out/$C.txt"))"; }
# doctor: run it as the owner does (the script on stdin), then what holds for every case
doctor() {
    before=$(tar -cf - -C "$r" . 2>/dev/null | sha256sum)
    DOCTOR_ROOT=$r DOCTOR_PATH=${CASE_PATH:-$S:/usr/sbin:/usr/bin:/sbin:/bin} \
        sh -s < "${DOCTOR:-/scripts/doctor.sh}" > "$W/out/$C.txt" 2> "$W/out/$C.err"
    [ $? = 0 ] || bad 'exit status is not 0'
    [ "$before" = "$(tar -cf - -C "$r" . 2>/dev/null | sha256sum)" ] || bad 'the fake root changed'
    [ ! -s "$W/out/$C.err" ] || bad "stderr: $(head -n 3 "$W/out/$C.err")"
    [ ! -e "$r.forbidden" ] || bad "ran: $(cat "$r.forbidden")"
    grep -qx -e '--- END airsim-doctor ---' "$W/out/$C.txt" || bad 'the report is not complete'
    for _s in $SECRETS; do ! grep -Fqi -- "$_s" "$W/out/$C.txt" || bad "printed $_s"; done
    ! sed -e 's/[0-9a-f]\{64\}//g' -e 's/v20[0-9][0-9]\.[0-9.]*//g' "$W/out/$C.txt" | grep -Eq '[0-9]{11}|([0-9a-fA-F]{2}:){5}|[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' ||
        bad 'something that looks like a number, MAC or address'
}

case_match_54() {
    doctor
    want device=u30air soc=ums9620 openwrt_release=25.12.6 mu300_image=v2026.12.21.1 "kernel_release=$K54" \
        "kernel_config_sha256=$C54" kernel_build=mu300-linux-v2026.12.21.1 audio_profile=u30-5.4 \
        'audio_modules_1=airsim-audio files=5 release_match=yes config_match=yes mixed=no' "audio_modules_1_vermagic=$V54" \
        audio_modules_loaded=9/9 dsp_reserve_missing_pages=0 dsp_reserve_ranges_ok=yes agdsp=present agdsp_known_image=no \
        agdsp_size=17 agdsp_partition=no 'alsa_cards=0:Loopback 1:sprdphone' pcm_FE_ST_VOICE_PCM_P=01-53 \
        pcm_FE_ST_DUMP=01-16 at_owner=mu300-atd at_port_stty_nr1=mu300-atd at_port_stty_nr2=mu300-atd tcp_8580=free \
        airsim_package=none airsim_service=no airsim_running=no mihomo_running=yes nikki_enabled=yes \
        tailscale_running=yes firewall_loaded=yes tools_missing=none apk_tools=3.0.5 mem_total_mb=3808 \
        verdict=ready-for-call-test blockers=none todo=none
}
case_config_differs() { append_config "$r" CONFIG_SOMETHING_ELSE=y; doctor
    want "kernel_release=$K54" audio_profile=unsupported audio_profile_reason=config-mismatch audio_modules_fit=no \
        verdict=stop blockers=kernel-config-mismatch; }
case_618_audited() { on618 "$r"; doctor
    want audio_profile=u30-6.18.67 kernel_build=airsim-dsp-audited "kernel_config_sha256=$C618" audio_modules_fit=yes \
        kernel_audio_providers_match=no blockers=kernel-modules-mismatch todo=dsp-profiles-missing; }
case_618_stock() { on618 "$r"   # the same configuration, the release's own build
    put "$r/proc/version" 'Linux version 6.18.67 (root@e105b462632f) (gcc (Ubuntu 15.2.0-16ubuntu1) 15.2.0, GNU ld (GNU Binutils for Ubuntu) 2.46) #1 SMP Tue Dec  8 16:23:03 UTC 2026'
    doctor; want audio_profile=unsupported kernel_build=mu300-linux-v2026.12.08.1 verdict=stop blockers=kernel-build-not-audited; }
case_618_latest() { on618 "$r"; append_config "$r" "CONFIG_SPRD_UMS9620_UNUSED_PD=y${NL}CONFIG_OF_RESERVED_MEM_ADD=\"0xaf700000:0x300000,0xafa00000:0x600000\""
    put "$r/dmesg.txt" '[0.0] Reserved memory: 0x00000000af700000 size 0x0000000000300000 (reserved_mem_add)'
    doctor; want audio_profile_reason=stock-v2026.12.21.1-no-audited-modules dsp_reserve_boot_log=stock-kernel verdict=stop \
        kernel_config_sha256=7b465723bc881d9dda6546d7f373fb360fa8ede0241fa8489f3eb61db447395f; }
case_unknown_kernel() { put "$r/proc/sys/kernel/osrelease" 7.3.8; doctor
    want kernel_release=7.3.8 audio_profile=unsupported audio_profile_reason=no-profile verdict=stop blockers=kernel-unsupported; }
case_no_firmware() { rm "$r/lib/firmware/agdsp.bin"; doctor; want agdsp=missing verdict=action-needed todo=dsp-firmware-missing; }
case_fresh_54() {   # a stock image: nothing of the audio stack, no firmware, no card
    rm -rf "$r/mnt/mu300-disk/extra" "$r/lib/firmware/agdsp.bin" "$r/sys/module" "$r/proc/asound" "$r"/opt/mu300/bin/a[mpr]*[yrd]
    doctor; want audio_module_sets=0 dsp_reserve_missing_pages=not-loaded alsa_cards=none pcm_FE_ST_VOICE_PCM_P=none \
        verdict=action-needed todo=audio-modules-missing,dsp-firmware-missing,sound-card-missing; }
case_at_conflict() { proc "$r" 400 1 smsd /dev/stty_nr1 /usr/sbin/smsd --imei 867530901234567; doctor
    want at_owner=conflict at_port_stty_nr1=mu300-atd,smsd verdict=stop blockers=at-port-conflict; }
case_at_two_brokers() { proc "$r" 401 1 busybox /dev/stty_nr1 /bin/busybox ash /opt/mu300/bin/mu300-atd; doctor
    want at_owner=conflict verdict=stop; }
case_at_stranger() { proc "$r" 402 1 MyHomeWifi /dev/stty_nr2 /root/MyHomeWifi 13800138000; doctor
    want at_owner=conflict at_port_stty_nr2=mu300-atd,other:pid=402; }
case_port_conflict() { proc "$r" 500 1 nginx 'socket:[8001]' nginx; listen "$r" 2185 8001; doctor
    want tcp_8581=other:pid=500 tcp_8580=free verdict=stop blockers=port-8581-in-use; }
# installed ROOT STATUS: the package, switched on and running, with this state of the audio setup
installed() {
    proc "$1" 610 1 airsim-agent '' /usr/lib/airsim/airsim-agent
    put "$1/etc/config/airsim" "config service 'main'
	option enabled '1'"
    put "$1/etc/init.d/airsim" '#!/bin/sh'; ln -sf ../init.d/airsim "$1/etc/rc.d/S98airsim"
    printf 'P:luci-app-airsim\nV:0.1.0-r31\n' >> "$1/lib/apk/db/installed"
    put "$1/proc/sys/kernel/random/boot_id" 11111111-aaaa-bbbb-cccc-222222222222
    [ -z "$2" ] || put "$1/mnt/mu300-disk/extra/.airsim-complete-install/status" "$2"
}
bridge() { proc "$1" 600 1 airsim-mu300d 'socket:[9001]' /usr/lib/airsim/airsim-mu300d; listen "$1" 2184 9001; }
case_setup_failed() { installed "$r" failed; bridge "$r"; doctor
    want airsim_audio_setup_5_4=failed verdict=action-needed todo=audio-setup-failed audio_items=audio-setup-failed; says '通话声音的准备失败'; }
case_setup_preparing() { installed "$r" preparing; bridge "$r"; doctor; want verdict=action-needed todo=audio-setup-preparing; }
case_setup_restart() { installed "$r" reboot_required; doctor; want verdict=action-needed todo=audio-restart-needed; }
case_setup_missing() { installed "$r" ''; bridge "$r"; doctor; want verdict=action-needed todo=audio-setup-not-ready; }
case_setup_other_kernel() { installed "$r" ''; bridge "$r"   # ready, but for the kernel that is not running
    put "$r/mnt/mu300-disk/extra/.airsim-complete-install-6.18.67/status" ready; doctor; want todo=audio-setup-not-ready; }
case_setup_ready() { installed "$r" ready; bridge "$r"
    put "$r/mnt/mu300-disk/extra/.airsim-dsp-attempt" 'returned 11111111-aaaa-bbbb-cccc-222222222222 90'; doctor
    want airsim_switched_on=yes airsim_audio_start=settling verdict=ready-for-call-test todo=none; }
case_start_interrupted() { installed "$r" failed
    put "$r/mnt/mu300-disk/extra/.airsim-dsp-attempt" 'starting 99999999-aaaa-bbbb-cccc-222222222222 90'; doctor
    want airsim_audio_start=interrupted verdict=action-needed todo=audio-start-interrupted; says '意外重启'
    ! grep -q 99999999-aaaa "$W/out/$C.txt" || bad 'printed a boot id'; }
case_not_running() { installed "$r" ready; rm -rf "$r/proc/610"; printf "config service 'main'\n\toption enabled '0'\n" > "$r/etc/config/airsim"; doctor
    want airsim_switched_on=no airsim_running=no verdict=action-needed todo=airsim-not-running; }
case_half_running() { installed "$r" ready; doctor; want verdict=action-needed todo=airsim-not-running; }   # the Agent alone
case_no_audio_stopped() { put "$r/proc/sys/kernel/osrelease" 7.3.8; no_audio; installed "$r" ''; rm -rf "$r/proc/610"; doctor
    want verdict=action-needed todo=airsim-not-running audio_items=kernel-unsupported; }
case_installed() {
    put "$r/mnt/mu300-disk/extra/.airsim-complete-install/status" ready; proc "$r" 610 1 airsim-agent '' /usr/lib/airsim/airsim-agent
    proc "$r" 600 1 airsim-mu300d 'socket:[9001] socket:[9002] /dev/snd/pcmC1D53p' /usr/lib/airsim/airsim-mu300d
    listen "$r" 2184 9001; listen "$r" 2186 9002
    put "$r/etc/init.d/airsim" '#!/bin/sh'; ln -s ../init.d/airsim "$r/etc/rc.d/S98airsim"; put "$r/usr/lib/airsim/VERSION" 0.1.0-r31
    printf 'P:luci-app-airsim\nV:0.1.0-r31\n' >> "$r/lib/apk/db/installed"
    doctor; want airsim_package=0.1.0-r31 airsim_version=0.1.0-r31 airsim_enabled=yes airsim_running=yes tcp_8580=airsim-mu300d \
        tcp_8582=airsim-mu300d pcm_in_use=yes verdict=action-needed todo=pcm-in-use; }
no_audio() { put "$r/mnt/mu300-disk/extra/airsim/data/no-audio" without-audio; }
says() { grep -Fq -- "$1" "$W/out/$C.txt" || bad "does not say: $1"; }
case_no_audio_mode() {   # an unsupported kernel without sound, firmware or audio tools, and the gateway running
    put "$r/proc/sys/kernel/osrelease" 7.3.8; rm -rf "$r/lib/firmware/agdsp.bin" "$r/sys/module" "$r/proc/asound"; no_audio
    proc "$r" 600 1 airsim-mu300d 'socket:[9001]' /usr/lib/airsim/airsim-mu300d; listen "$r" 2184 9001
    doctor; want airsim_no_audio_mode=yes verdict=no-audio-mode blockers=none todo=none audio_items=kernel-unsupported
    says '无声音模式：通话已关闭'; says '[通话] 当前内核没有可用的通话音频驱动'; }
case_no_audio_supported() { rm "$r/lib/firmware/agdsp.bin"; no_audio; doctor   # only the firmware is missing
    want verdict=no-audio-mode blockers=none todo=none audio_items=dsp-firmware-missing; says '通话已关闭'; }
case_no_audio_conflict() {   # what has nothing to do with audio still stops it
    put "$r/proc/sys/kernel/osrelease" 7.3.8; put "$r/run/mu300/device" f50; no_audio
    proc "$r" 400 1 smsd /dev/stty_nr1 /usr/sbin/smsd; doctor
    want verdict=stop blockers=not-u30air,at-port-conflict audio_items=kernel-unsupported no_audio_mode_possible=no; says '通话已关闭'; }
case_no_audio_offer() { put "$r/proc/sys/kernel/osrelease" 7.3.8; doctor
    want airsim_no_audio_mode=no verdict=stop blockers=kernel-unsupported no_audio_mode_possible=yes; says '[可选]'; }
case_clock_ok() { export DOCTOR_NOW=$(date +%s); doctor; want verdict=ready-for-call-test todo=none; }
case_clock_slow() { export DOCTOR_NOW=$(($(date +%s) + 7200)); doctor; want verdict=action-needed todo=clock-skew; }
case_clock_garbage() { export DOCTOR_NOW='1; echo 13800138000'; doctor; want clock_offset_seconds=not-compared todo=none; }
case_not_u30() { put "$r/run/mu300/device" f50; doctor; want device=f50 verdict=stop blockers=not-u30air; }
case_not_root() { export FAKE_UID=1000; listen "$r" 2184 9001; doctor; want at_owner=unknown-not-root tcp_8580=unknown blockers=none todo=run-as-root; }
case_hostile() {   # identifiers inside the very fields that are reported
    put "$r/proc/sys/kernel/osrelease" 5.4.254-patricks-router; put "$r/run/mu300/device" SN4242XYZ
    put "$r/etc/mu300/image-version" 'v2026.12.21.1 867530901234567'; put "$r/etc/apk/arch" patricks-router
    put "$r/etc/openwrt_release" "DISTRIB_RELEASE='patricks-router'${NL}DISTRIB_TARGET='MyHomeWifi'${NL}DISTRIB_ARCH='aarch64_SN4242XYZ'"
    put "$r/usr/lib/airsim/VERSION" 0.1.0-867530901234567; put "$r/sys/module/audio_reserve/parameters/missing" 460019876543210
    put "$r/mnt/mu300-disk/extra/.airsim-complete-install/status" tok_secret
    printf 'P:luci-app-airsim\nV:13800138000\n' >> "$r/lib/apk/db/installed"
    put "$r/proc/asound/cards" ' 2 [SN4242XYZ      ]: USB-Audio - patricks-router'
    ko "$r/mnt/mu300-disk/extra/airsim-audio/modules/$K54/audio_mem.ko" '5.4.254-patricks-router SMP SN4242XYZ'
    proc "$r" 700 1 patricks-router /dev/ttyUSB0 /root/patricks-router
    doctor; want kernel_release=5.4.254-custom mu300_image=unrecognized openwrt_target=unrecognized apk_arch=unrecognized \
        alsa_cards=2:other at_port_ttyUSB0=other:pid=700 airsim_version=unrecognized verdict=stop; }
case_few_commands() {   # no sha256sum, gzip, awk, sort, cut, head, df, dmesg, apk
    mkdir -p "$W/few"; for c in sh cat ls sed grep tr wc uname id; do ln -s "$(command -v $c)" "$W/few/$c"; done
    CASE_PATH=$W/few; doctor; want kernel_config_sha256=unavailable audio_profile=unsupported verdict=stop; }
case_empty_root() { rm -rf "${r:?}"/*; doctor; want device=none openwrt_release=none verdict=stop; has blockers not-openwrt; }

base "$W/roots/base"
ALL=${*:-$(sed -n 's/^case_\([a-z0-9_]*\)() .*/\1/p' "$0")}
for C in $ALL; do
    ( r=$W/roots/$C; cp -a "$W/roots/base" "$r"; "case_$C" ) &
done
wait
failed=0; n=0
for C in $ALL; do
    n=$((n + 1))
    if [ ! -s "$W/out/$C.txt" ] || [ -e "$W/out/$C.fail" ]; then failed=$((failed + 1)); echo "FAIL $C"; cat "$W/out/$C.fail" 2>/dev/null
    else echo "ok   $C"; fi
done
# nothing was left anywhere else that can be written to
left=$(ls -A /tmp; ls -A /dev/shm 2>/dev/null; ls -A $W | grep -Evx 'few|out|roots|stubs')
[ -z "$left" ] || { failed=$((failed + 1)); echo "FAIL files left behind: $left"; }
[ -z "${SHOW:-}" ] || cat "$W/out/$SHOW.txt"
echo "$n cases, $failed failed"
[ "$failed" = 0 ]

#!/bin/sh
# AirSIM U30 Air doctor: a strictly read-only report of what this router has for the call gateway.
#
# Run it over SSH without leaving a file on the router (from the repository root on the computer):
#   ssh root@192.168.78.1 "DOCTOR_NOW=$(date +%s) sh -s" < u30air/scripts/doctor.sh
# DOCTOR_NOW is the computer's clock: pairing and every signed request fail when the two clocks are over 30 s apart.
#
# What it does not do: send AT commands, open a PCM device, load a module, write anywhere (no temporary files
# either), start or stop a service, or use the network. It does not run mu300-at, mu300-audio-dsp, amixer, aplay,
# ubus or nft: "mu300-audio-dsp status" opens a PCM and clears the kernel log, nft can load modules. It never
# reads /sys/devices/platform/audiocp_boot or any audio register: with the DSP asleep that can hang the bus.
#
# Privacy: nothing raw is printed. Every value goes through a fixed word list or a strict pattern; anything else is
# shown as "unrecognized", "custom" or "other". Process arguments, addresses and configuration are never printed.
#
# For tests only: DOCTOR_ROOT is a fake / to read from, DOCTOR_PATH replaces the command search path.
set -u
export LC_ALL=C
export PATH="${DOCTOR_PATH:-$PATH:/usr/sbin:/usr/bin:/sbin:/bin:/opt/mu300/bin:/opt/mu300/busybox-bin}"
R=${DOCTOR_ROOT:-}
FORMAT=1

# --- what the gateway accepts; tests/hardware/run.sh compares these with cmd/airsim-mu300d/audio_catalog.json
K54=5.4.254-gb50db5b6224c
K54_CONFIG=1057cb97e0d2d7f26816e8bf7841faac1153833a01d4893cdc196b75ae6356b3
K618=6.18.67
K618_CONFIG=10d31850767b06e6fb7d5f115ad780efecfe7ef45eeebceff750d383e4a6a906
# the audited DSP build of 6.18.67 (audio-preflight): a stock 6.18.67 has the same configuration and another build
K618_BUILD=2574a127c73d97af651d4b7af6b0b01254ff1d359ad2cbdd417ca568b2101be5
K618_SIPC=0d1f4d4b5662de62b599821dfeabcb294efdbbe240dd710751f22aa5bbaecc93
K618_PCM=22d9ea3baeedf5f2fcb6463684e94c8e2778d08fcc553e2fbe4eeae5614aa6c3
K618_TIMER=65e8d025f54af7e5abb2c5df64822253f285a02f28def08d3d1cdd553aa46cf6
REFERENCE_ONLY='6.18.60 7.3.1'
# the 6.18.67 configuration of mu300-linux v2026.12.21.1, with the DSP memory reserved by the stock kernel
K618_CONFIG_1221=7b465723bc881d9dda6546d7f373fb360fa8ede0241fa8489f3eb61db447395f
AGDSP=378ceea78dbf013e10625e71efd6fab487d727e371884ae8daf078da2828b937
RANGES='0xaf700000,0x300000;0xafa00000,0x600000'
EMPTY=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855

KV=
NL='
'
STOPS=
TODO=

section() { printf '\n[%s]\n' "$1"; }
# kv KEY VALUE: a line of the report, and the same for the machine-readable part at the end
kv() { printf '  %-26s %s\n' "$1" "$2"; KV="$KV$1=$2$NL"; }
stop() { STOPS="${STOPS:+$STOPS,}$1"; }
todo() { TODO="${TODO:+$TODO,}$1"; }
yn() { if "$@" 2>/dev/null; then echo yes; else echo no; fi; }

# first FILE: its first line, or nothing
first() {
    _l=
    [ -r "$1" ] && { IFS= read -r _l < "$1"; } 2>/dev/null
    printf '%s' "$_l"
}
# like VALUE ERE: the whole value fits the pattern
like() { printf '%s\n' "$1" | grep -Eqx -- "$2" 2>/dev/null; }
# pick VALUE ERE [ELSE]: the value if it fits the pattern
pick() {
    if [ -z "$1" ]; then echo none
    elif like "$1" "$2"; then printf '%s\n' "$1"
    else echo "${3:-unrecognized}"; fi
}
# word VALUE WORD...: the value if it is one of the words
word() {
    _w=$1; shift
    [ -n "$_w" ] || { echo none; return; }
    for _x in "$@"; do [ "$_w" = "$_x" ] && { echo "$_x"; return; }; done
    echo unrecognized
}
# tool NAME: is it in one of the directories the gateway looks in
tool() {
    for _d in /usr/lib/airsim/bin /usr/sbin /usr/bin /sbin /bin /opt/mu300/bin /opt/mu300/busybox-bin; do
        [ -x "$R$_d/$1" ] && return 0
    done
    return 1
}
size_of() { wc -c 2>/dev/null < "$1" | tr -cd '0-9'; }
sha_of() {
    _s=$(sha256sum "$1" 2>/dev/null | cut -d' ' -f1 2>/dev/null)
    like "$_s" '[0-9a-f]{64}' && printf '%s\n' "$_s"
}
# safe_release RELEASE: x.y.z with a git suffix is printed; a custom suffix may name somebody, so only its number is
safe_release() {
    if like "$1" '[0-9]+\.[0-9]+\.[0-9]+(-g[0-9a-f]{7,12})?\+?'; then printf '%s\n' "$1"
    else
        _n=$(printf '%s\n' "$1" | sed -n 's/^\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' 2>/dev/null)
        [ -n "$_n" ] && echo "$_n-custom" || echo unrecognized
    fi
}

# --- processes -------------------------------------------------------------------------------------------------
KNOWN='mu300-atd mu300-at mu300-sms mu300-smsd mu300-sms-forward mu300-call-watch mobile-data mu300-voice mu300-hfp
pcmhost ctlset aplay arecord airsim-agent airsim-mu300d modem_control refnotify cp_diskserver ModemManager qmi-proxy
mbim-proxy uqmi umbim comgt gcom chat pppd smsd smstools sms_tool minicom picocom screen cat mihomo nikki tailscaled'
# pname PID: the program's name when it is a known one, else nothing. For a shell, the script it runs.
pname() {
    _args=$(tr '\000' '\n' 2>/dev/null < "$R/proc/$1/cmdline" | head -n 4 2>/dev/null)
    _found=
    _old=$IFS; IFS=$NL
    set -f
    for _a in $_args; do
        _b=${_a##*/}
        IFS=$_old
        for _k in $KNOWN; do [ "$_b" = "$_k" ] && { _found=$_k; break; }; done
        IFS=$NL
        [ -n "$_found" ] && break
        case $_b in sh|ash|bash|dash|busybox) ;; *) break ;; esac
    done
    set +f
    IFS=$_old
    printf '%s' "$_found"
}
ppid() { sed -n 's/^PPid:[^0-9]*\([0-9][0-9]*\)$/\1/p' "$R/proc/$1/status" 2>/dev/null; }
# holder PID: "NAME" or "other:pid=PID"; a child of the AT broker (a shell of its own, dd, timeout) is the broker.
# For the broker the pid of its topmost process follows, which tells two brokers on one port apart.
holder() {
    _p=$1; _top=; _i=0
    _name=$(pname "$1")
    while [ -n "$_p" ] && [ "$_p" -gt 1 ] 2>/dev/null && [ "$_i" -lt 6 ]; do
        [ "$(pname "$_p")" = mu300-atd ] && _top=$_p
        _p=$(ppid "$_p"); _i=$((_i + 1))
    done
    if [ -n "$_top" ]; then echo "mu300-atd $_top"
    else echo "${_name:-other:pid=$1} $1"; fi
}
# running NAME...: a process of one of these names exists
running() {
    for _r in "$@"; do
        printf '%s\n' "$COMMS" | grep -Fqx -- "$_r" 2>/dev/null && return 0
    done
    return 1
}
enabled() { for _e in "$R"/etc/rc.d/S[0-9][0-9]"$1"; do [ -e "$_e" ] || [ -L "$_e" ] && return 0; done; return 1; }

# --- sections --------------------------------------------------------------------------------------------------
system() {
    section '系统 system'
    kv root "$( [ "$(id -u 2>/dev/null)" = 0 ] && echo yes || echo no)"
    # the same rule as mu300-device, read here instead of run
    DT=$R/proc/device-tree
    DEVICE=$(word "$(first "$R/run/mu300/device")" f50 u30air v50)
    case $DEVICE in none|unrecognized) [ -d "$DT/charger_policy_service" ] && DEVICE=u30air ;; esac
    kv device "$DEVICE"
    _soc=other
    tr '\000' '\n' 2>/dev/null < "$DT/compatible" | grep -qi 'ums9620' 2>/dev/null && _soc=ums9620
    [ -r "$DT/compatible" ] || _soc=unknown
    kv soc "$_soc"
    MACHINE=$(word "$(uname -m 2>/dev/null)" aarch64 armv7l x86_64)
    kv machine "$MACHINE"
    _rel=$(sed -n "s/^DISTRIB_RELEASE=['\"]\{0,1\}\([^'\"]*\).*/\1/p" "$R/etc/openwrt_release" 2>/dev/null)
    _tgt=$(sed -n "s/^DISTRIB_TARGET=['\"]\{0,1\}\([^'\"]*\).*/\1/p" "$R/etc/openwrt_release" 2>/dev/null)
    _arch=$(sed -n "s/^DISTRIB_ARCH=['\"]\{0,1\}\([^'\"]*\).*/\1/p" "$R/etc/openwrt_release" 2>/dev/null)
    OPENWRT=$(pick "$_rel" '[0-9]{2}\.[0-9]{2}(\.[0-9]{1,2})?(-rc[0-9]{1,2}|-SNAPSHOT)?|SNAPSHOT')
    kv openwrt_release "$OPENWRT"
    kv openwrt_target "$(word "$_tgt" armsr/armv8)"
    kv openwrt_arch "$(pick "$_arch" 'aarch64_(generic|cortex-a[0-9]{2})')"
    kv mu300_image "$(pick "$(first "$R/etc/mu300/image-version")" 'v?20[0-9]{2}\.[0-9]{2}\.[0-9]{2}(\.[0-9]{1,2})?|dev')"
    _off=not-compared
    _now=$(date +%s 2>/dev/null)
    if like "${DOCTOR_NOW:-}" '[1-9][0-9]{9}' && like "$_now" '[0-9]{1,10}'; then
        _off=$((_now - DOCTOR_NOW))
        if [ "$_off" -gt 20 ] || [ "$_off" -lt -20 ]; then todo clock-skew; fi
    fi
    kv clock_offset_seconds "$_off"
    case $DEVICE in u30air) ;; *) stop not-u30air ;; esac
    [ "$MACHINE" = aarch64 ] || stop not-aarch64
    [ "$OPENWRT" != none ] || stop not-openwrt
}

kernel() {
    section '内核 kernel'
    KREL=$(first "$R/proc/sys/kernel/osrelease")
    [ -n "$KREL" ] || KREL=$(uname -r 2>/dev/null)
    KSHOW=$(safe_release "$KREL")
    kv kernel_release "$KSHOW"
    # exactly what audio-preflight and stage-device.sh compute
    CONFIG_SHA=
    if [ -r "$R/proc/config.gz" ]; then
        CONFIG_SHA=$(gzip -dc "$R/proc/config.gz" 2>/dev/null | grep -E '^(CONFIG_|# CONFIG_)' 2>/dev/null |
            sort 2>/dev/null | sha256sum 2>/dev/null | cut -d' ' -f1 2>/dev/null)
        like "$CONFIG_SHA" '[0-9a-f]{64}' && [ "$CONFIG_SHA" != "$EMPTY" ] || CONFIG_SHA=
    fi
    kv kernel_config_sha256 "${CONFIG_SHA:-unavailable}"
    _build=$(sha_of "$R/proc/version")
    case $_build in
        bd63f02a49ad2fe809bc9bdccf0c8ee372c3965331dd9c245ebc63d921cd0acb) BUILD=mu300-linux-v2026.10.30.1 ;;
        edc46468c8063338376b75e6073089162839d88cacde2bbab49224825045c0c8) BUILD=mu300-linux-v2026.12.08.1 ;;
        9cfe374c6e6858c712db701e67493d3d35e2fd2e3c3a857145e510df81e76c3d) BUILD=mu300-linux-v2026.12.21.1 ;;
        7b4691eb9cfb24248123420d525d55a830ec9c358865365595fc92598b44626a) BUILD=mu300-linux-v2026.12.08.1 ;;
        ae688ee04a09e3f387482086ab85e2299f6a32ac13e1a158f3afc2bfc50307bd) BUILD=mu300-linux-v2026.12.21.1 ;;
        7482f749e5f01e71ee7966dc316ed9170416246a6b875c8b6df6408b9df2be1a) BUILD=mu300-linux-v2026.12.21.1 ;;
        "$K618_BUILD") BUILD=airsim-dsp-audited ;;
        '') BUILD=unknown ;;
        *) BUILD=not-in-list ;;
    esac
    kv kernel_build "$BUILD"

    PROFILE=unsupported
    if [ "$KREL" = "$K54" ]; then
        if [ -z "$CONFIG_SHA" ]; then WHY=config-unavailable; stop kernel-config-unavailable
        elif [ "$CONFIG_SHA" = "$K54_CONFIG" ]; then PROFILE=u30-5.4; WHY=exact-match
        else WHY=config-mismatch; stop kernel-config-mismatch; fi
    elif [ "$KREL" = "$K618" ]; then
        if [ -z "$CONFIG_SHA" ]; then WHY=config-unavailable; stop kernel-config-unavailable
        elif [ "$CONFIG_SHA" = "$K618_CONFIG_1221" ]; then WHY=stock-v2026.12.21.1-no-audited-modules; stop kernel-config-mismatch
        elif [ "$CONFIG_SHA" != "$K618_CONFIG" ]; then WHY=config-mismatch; stop kernel-config-mismatch
        elif [ "$_build" != "$K618_BUILD" ]; then WHY=config-match-but-not-the-audited-dsp-build; stop kernel-build-not-audited
        else PROFILE=u30-6.18.67; WHY=exact-match; fi
    else
        WHY=no-profile
        for _k in $REFERENCE_ONLY; do [ "$KREL" = "$_k" ] && WHY=reference-only-not-installable; done
        stop kernel-unsupported
    fi
    kv audio_profile "$PROFILE"
    kv audio_profile_reason "$WHY"
    if [ "$KREL" = "$K618" ]; then
        _m=$R/lib/modules/$K618
        _same=yes
        [ "$(sha_of "$_m/sipc-core.ko")" = "$K618_SIPC" ] && [ "$(sha_of "$_m/snd-pcm.ko")" = "$K618_PCM" ] &&
            [ "$(sha_of "$_m/snd-timer.ko")" = "$K618_TIMER" ] || _same=no
        kv kernel_audio_providers_match "$_same"
        [ "$_same" = yes ] || [ "$PROFILE" = unsupported ] || stop kernel-modules-mismatch
    fi
}

# module_set LABEL DIR: one directory of audio drivers
module_set() {
    [ -f "$2/sprd_audcp_boot.ko" ] || [ -f "$2/audio_reserve.ko" ] || return 0
    SETS=$((SETS + 1))
    _n=0; _vm=; _mixed=no
    for _f in "$2"/*.ko; do
        case ${_f##*/} in
            audio*|agdsp*|sprd_a*|sprd-*|snd-*|saudio*|mcdt*|virt-dma*) ;;
            *) continue ;;
        esac
        # the kernel's own sound modules share the flat directory with the drivers on some releases
        case $1:${_f##*/} in kernel-*:snd-soc-sprd*) ;; kernel-*:snd-*|kernel-*:sprd-sipc*) continue ;; esac
        _n=$((_n + 1))
        _v=$(tr '\000' '\n' 2>/dev/null < "$_f" | sed -n 's/^vermagic=//p' 2>/dev/null | head -n 1 2>/dev/null)
        if [ "$_n" = 1 ]; then _vm=$_v; elif [ "$_v" != "$_vm" ]; then _mixed=yes; fi
    done
    _release=${_vm%% *}
    _flags=
    case $_vm in *' '*) for _x in ${_vm#* }; do
        case $_x in SMP|preempt|preempt_rt|mod_unload|modversions|aarch64) _flags="$_flags $_x" ;; *) _flags="$_flags ?" ;; esac
    done ;; esac
    _fits=no
    [ "$_release" = "$KREL" ] && [ "$_mixed" = no ] && _fits=yes
    _cfg=unknown
    if [ -r "$2/KERNEL" ] && [ -n "$CONFIG_SHA" ]; then
        _cfg=no; grep -Fqx "CONFIG=$CONFIG_SHA" "$2/KERNEL" 2>/dev/null && _cfg=yes
    fi
    kv "audio_modules_$SETS" "$1 files=$_n release_match=$_fits config_match=$_cfg mixed=$_mixed"
    kv "audio_modules_${SETS}_vermagic" "$(safe_release "$_release")$_flags"
    [ "$_fits" = yes ] && [ "$_cfg" = yes ] && SET_FITS=yes
}

audio() {
    section '通话音频 audio'
    SETS=0; SET_FITS=no
    for _d in "$R"/mnt/mu300-disk/extra/airsim-audio/modules/*; do module_set airsim-audio "$_d"; done
    for _d in "$R"/usr/lib/airsim/audio618/modules/*; do module_set airsim-618 "$_d"; done
    for _d in "$R"/mnt/mu300-disk/extra/mu300-audio/modules/* "$R"/mnt/mu300-disk/extra/audio/modules/*; do
        module_set mu300-audio "$_d"
    done
    case $KREL in ''|*/*) ;; *)
        for _d in audio extra ''; do module_set "kernel-${_d:-flat}" "$R/lib/modules/$KREL${_d:+/$_d}"; done ;;
    esac
    kv audio_module_sets "$SETS"
    kv audio_modules_fit "$SET_FITS"
    _n=0
    for _m in audio_reserve audio_mem agdsp_access audio_sipc sprd_audcp_boot snd_soc_sprd_vbc_v4 snd_soc_sprd_vbc_fe \
        snd_soc_sprd_card snd_soc_sprd_codec_ump9620; do
        grep -q "^$_m " "$R/proc/modules" 2>/dev/null && _n=$((_n + 1))
    done
    kv audio_modules_loaded "$_n/9"

    # the DSP's 9 MiB: audio_reserve's own word, and what the kernel said at boot
    _p=$R/sys/module/audio_reserve/parameters
    MISSING=$(pick "$(first "$_p/missing")" '[0-9]{1,5}')
    [ -d "$_p" ] || MISSING=not-loaded
    kv dsp_reserve_missing_pages "$MISSING"
    _ok=not-loaded
    [ -d "$_p" ] && { _ok=no; [ "$(first "$_p/ranges")" = "$RANGES" ] && _ok=yes; }
    kv dsp_reserve_ranges_ok "$_ok"
    _log=not-in-log
    _d=$(dmesg 2>/dev/null | grep -F -e 'AirSIM DSP: reserved 9 MiB at 0xaf700000' -e '(reserved_mem_add)' 2>/dev/null)
    case $_d in
        *'AirSIM DSP: reserved'*) _log=airsim-dsp-kernel ;;
        *'left alone'*|*'could not be reserved'*) _log=stock-kernel-refused ;;
        *'(reserved_mem_add)'*) _log=stock-kernel ;;
    esac
    kv dsp_reserve_boot_log "$_log"

    _f=$R/lib/firmware/agdsp.bin
    FW=missing
    if [ -s "$_f" ]; then
        FW=present
        _s=$(sha_of "$_f")
        kv agdsp_size "$(size_of "$_f")"
        kv agdsp_sha256 "${_s:-unavailable}"
        kv agdsp_known_image "$([ "$_s" = "$AGDSP" ] && echo yes || echo no)"
    elif [ -e "$_f" ] || [ -L "$_f" ]; then FW=empty-or-broken-link; fi
    kv agdsp "$FW"
    PROFILES=0
    for _b in audio_structure dsp_vbc cvs dsp_smartamp; do
        if [ -s "$R/lib/firmware/$_b" ]; then
            [ "$_b" = dsp_smartamp ] || PROFILES=$((PROFILES + 1))
            _s=$(sha_of "$R/lib/firmware/$_b")
            kv "dsp_profile_$_b" "size=$(size_of "$R/lib/firmware/$_b") sha256=${_s:-unavailable}"
        else kv "dsp_profile_$_b" missing; fi
    done
    # does this unit have an AGDSP partition of its own? (names only, nothing is opened)
    _has=unknown
    for _u in "$R"/sys/class/block/*/uevent; do
        [ -r "$_u" ] && { _has=no; break; }
    done
    [ "$_has" = no ] && cat "$R"/sys/class/block/*/uevent 2>/dev/null | grep -Eqi '^PARTNAME=.*(agdsp|audcp)' 2>/dev/null &&
        _has=yes
    kv agdsp_partition "$_has"

    CARD=no
    _cards=$(sed -n 's/^ *\([0-9][0-9]*\) \[\([^] ]*\) *\].*/\1 \2/p' "$R/proc/asound/cards" 2>/dev/null)
    _out=
    while IFS=' ' read -r _i _id; do
        [ -n "$_i" ] || continue
        case $_id in
            sprdphone*) CARD=yes; _out="$_out $_i:sprdphone" ;;
            Loopback) _out="$_out $_i:Loopback" ;;
            Dummy) _out="$_out $_i:Dummy" ;;
            *) _out="$_out $_i:other" ;;
        esac
    done <<-END
	$_cards
	END
    _out=${_out# }
    kv alsa_cards "${_out:-none}"
    PCMS=0
    for _name in FE_ST_VOICE_PCM_P FE_ST_VOICE_PCM_C FE_ST_DUMP FE_ST_VOICE; do
        _at=$(sed -n "s/^\([0-9][0-9]*-[0-9][0-9]*\): $_name\( .*\)\{0,1\}\$/\1/p" "$R/proc/asound/pcm" 2>/dev/null | head -n 1 2>/dev/null)
        [ -n "$_at" ] && case $_name in FE_ST_VOICE_PCM_P|FE_ST_DUMP) PCMS=$((PCMS + 1)) ;; esac
        kv "pcm_$_name" "$(pick "$_at" '[0-9]{2}-[0-9]{2,3}')"
    done
    _n=0
    for _d in "$R"/dev/snd/pcmC*; do [ -e "$_d" ] && _n=$((_n + 1)); done
    kv pcm_device_nodes "$_n"
}

tools() {
    section '工具 tools'
    _miss=; _have=
    # needed by the gateway's own preflight and preparation
    for _t in mu300-at sha256sum tar gzip timeout wget jsonfilter ubus uci cmp awk modprobe insmod apk; do
        tool "$_t" && _have="$_have $_t" || _miss="$_miss $_t"
    done
    _miss=${_miss# }
    kv tools_missing "${_miss:-none}"
    _a=
    for _t in mu300-audio-dsp mu300-voice pcmhost ctlset amixer aplay arecord; do tool "$_t" || _a="$_a $_t"; done
    _a=${_a# }
    kv audio_tools_missing "${_a:-none}"
    kv mu300_run_dir_lib "$(yn [ -r "$R/opt/mu300/lib/run-dir.sh" ])"
    [ -z "$_miss" ] || todo tools-missing
    _v=none
    tool apk && _v=$(apk --version 2>/dev/null | sed -n 's/^apk-tools \([0-9][0-9.]*\).*/\1/p' 2>/dev/null)
    kv apk_tools "${_v:-unknown}"
    kv apk_arch "$(pick "$(first "$R/etc/apk/arch")" 'aarch64(_generic|_cortex-a[0-9]{2})?|noarch')"
}

modem() {
    section 'AT 端口与网关端口 ports'
    # one listing of every open file; only modem ports, PCM nodes and sockets are kept
    _fds=$(ls -l "$R"/proc/[0-9]*/fd 2>/dev/null | awk '
        /\/proc\/[0-9]+\/fd:$/ { n = split($0, a, "/"); pid = a[n-1]; next }
        / -> / { t = $NF
            if (t ~ /^\/dev\/(stty_nr[0-9]+|ttyUSB[0-9]+|ttyACM[0-9]+|cdc-wdm[0-9]+|wwan[0-9a-z]+|snd\/pcmC[0-9]+D[0-9]+[pc])$/ ||
                t ~ /^socket:\[[0-9]+\]$/) print pid, t }' 2>/dev/null)
    _held=$(printf '%s\n' "$_fds" | grep ' /dev/' 2>/dev/null)
    AT=; MEDIA=no; CONFLICT=no
    while IFS=' ' read -r _pid _port; do
        [ -n "$_port" ] || continue
        case $_port in /dev/snd/*) MEDIA=yes; continue ;; esac
        _e="${_port##*/} $(holder "$_pid")"
        case "$NL$AT" in *"$NL$_e$NL"*) ;; *) AT="$AT$_e$NL" ;; esac
    done <<-END
	$_held
	END
    _ports=$(printf '%s' "$AT" | cut -d' ' -f1 2>/dev/null | sort -u 2>/dev/null)
    for _port in $_ports; do
        _names=; _n=0
        while IFS=' ' read -r _p _name _top; do
            [ "$_p" = "$_port" ] || continue
            _n=$((_n + 1)); _names="${_names:+$_names,}$_name"
            case $_port:$_name in stty_nr*:mu300-atd) ;; stty_nr*) CONFLICT=yes ;; esac
        done <<-END
		$AT
		END
        case $_port in stty_nr*) [ "$_n" -le 1 ] || CONFLICT=yes ;; esac
        kv "at_port_$_port" "$_names"
    done
    _n=0
    for _d in "$R"/dev/stty_nr*; do [ -e "$_d" ] && _n=$((_n + 1)); done
    kv at_port_nodes "$_n"
    if [ "$(id -u 2>/dev/null)" != 0 ]; then OWNER=unknown-not-root; todo run-as-root
    elif [ "$CONFLICT" = yes ]; then OWNER=conflict; stop at-port-conflict
    elif [ -z "$_ports" ]; then OWNER=none; todo at-broker-not-running
    else OWNER=mu300-atd; fi
    kv at_owner "$OWNER"
    kv at_broker_fifo "$(yn [ -p "$R/run/mu300-at/cmd" ])"
    kv pcm_in_use "$MEDIA"
    [ "$MEDIA" = no ] || todo pcm-in-use

    _tcp=$(cat "$R/proc/net/tcp" "$R/proc/net/tcp6" 2>/dev/null | awk '$4 == "0A" { n = split($2, a, ":"); print a[n], $10 }' 2>/dev/null)
    for _pair in 8580:2184 8581:2185 8582:2186 7581:1D9D 8575:217F; do
        _inode=$(printf '%s\n' "$_tcp" | sed -n "s/^${_pair#*:} \([0-9][0-9]*\)\$/\1/p" 2>/dev/null | head -n 1 2>/dev/null)
        if [ -z "$_inode" ]; then _who=free
        else
            _pid=$(printf '%s\n' "$_fds" | sed -n "s/^\([0-9][0-9]*\) socket:\[$_inode\]\$/\1/p" 2>/dev/null | head -n 1 2>/dev/null)
            _who=unknown
            [ -n "$_pid" ] && { _who=$(pname "$_pid"); _who=${_who:-other:pid=$_pid}; }
            # without root the owner cannot be seen, and it may be AirSIM itself: run-as-root says so
            case $OWNER:$_who in *:airsim-*|unknown-not-root:unknown) ;; *) stop "port-${_pair%:*}-in-use" ;; esac
        fi
        kv "tcp_${_pair%:*}" "$_who"
    done
    [ -r "$R/proc/net/tcp" ] || todo tcp-table-unreadable
}

# pkg NAME: its installed version from the package database ("apk" itself is not run: it may take the lock)
pkg() {
    _v=$(awk -v want="$1" '/^P:/ { p = substr($0, 3) } /^V:/ && p == want { print substr($0, 3); exit }' \
        "$R/lib/apk/db/installed" 2>/dev/null)
    pick "$_v" '[0-9]{1,4}(\.[0-9]{1,4}){0,4}([._~-][a-z]{0,6}[0-9]{1,4}){0,3}' yes
}

switched_on() { sed "s/'//g" "$R/etc/config/airsim" | grep -Eq '^[[:space:]]*option enabled 1$'; }
services() {
    section 'AirSIM'
    PACKAGE=$(pkg luci-app-airsim)
    kv airsim_package "$PACKAGE"
    kv airsim_version "$(pick "$(first "$R/usr/lib/airsim/VERSION")" '[0-9]+\.[0-9]+\.[0-9]+(-[a-z]{1,8}[0-9.]{1,6}){0,3}')"
    kv airsim_service "$(yn [ -e "$R/etc/init.d/airsim" ])"
    kv airsim_enabled "$(yn enabled airsim)"
    kv airsim_switched_on "$(yn switched_on)"
    kv airsim_running "$(yn running airsim-mu300d airsim-agent)"
    SERVING=$(yn eval 'running airsim-mu300d && running airsim-agent')
    # the owner's no-audio mode: one file, in a directory only root can look into
    _data=$R/mnt/mu300-disk/extra/airsim/data
    NO_AUDIO=$(yn eval '[ -e "$_data/no-audio" ] || [ -L "$_data/no-audio" ]')
    [ ! -d "$_data" ] || [ -x "$_data" ] || NO_AUDIO=unknown
    kv airsim_no_audio_mode "$NO_AUDIO"
    kv airsim_audio_setup_5_4 "$(word "$(first "$R/mnt/mu300-disk/extra/.airsim-complete-install/status")" \
        downloading_firmware staging reboot_required preparing ready failed)"
    kv airsim_audio_setup_6_18 "$(word "$(first "$R/mnt/mu300-disk/extra/.airsim-complete-install-6.18.67/status")" \
        downloading_firmware staging reboot_required preparing ready failed)"
    SETUP_DIR=$R/mnt/mu300-disk/extra/.airsim-complete-install
    [ "$KREL" != "$K618" ] || SETUP_DIR=$SETUP_DIR-6.18.67
    SETUP=$(word "$(first "$SETUP_DIR/status")" reboot_required preparing ready failed)
    # the record of a DSP start or memory reservation: of this boot it is normal, of another one that boot died
    START=none
    _f=$R/mnt/mu300-disk/extra/.airsim-dsp-attempt
    if [ -e "$_f" ] || [ -L "$_f" ]; then
        START=interrupted
        _boot=$(first "$R/proc/sys/kernel/random/boot_id")
        case $(first "$_f") in *" $_boot "*) [ -z "$_boot" ] || START=settling ;; esac
    fi
    kv airsim_audio_start "$START"
    kv airsim_custom_prepare "$(yn [ -e "$R/etc/airsim/prepare.local" ])"
    kv mu300_voice_service "$(yn [ -e "$R/etc/init.d/mu300-voice" ])"

    section '共存 coexistence'
    kv nikki_installed "$(yn eval '[ -e "$R/etc/init.d/nikki" ] || tool mihomo')"
    kv nikki_enabled "$(yn enabled nikki)"
    kv mihomo_running "$(yn running mihomo)"
    kv tailscale_installed "$(yn eval '[ -e "$R/etc/init.d/tailscale" ] || tool tailscaled')"
    kv tailscale_enabled "$(yn enabled tailscale)"
    kv tailscale_running "$(yn running tailscaled)"
    kv tailscale_interface "$(yn [ -e "$R/sys/class/net/tailscale0" ])"
    kv firewall_installed "$(yn [ -e "$R/etc/init.d/firewall" ])"
    kv firewall_enabled "$(yn enabled firewall)"
    kv firewall_loaded "$(yn eval '[ -e "$R/var/run/fw4.state" ] || [ -e "$R/run/fw4.state" ]')"
}

# free_mb PATH: free MiB of the file system it is on
free_mb() { df -k "$R$1" 2>/dev/null | awk 'END { if ($(NF-2) ~ /^[0-9]+$/) print int($(NF-2) / 1024) }' 2>/dev/null; }

resources() {
    section '空间与内存 resources'
    _mounted=$(yn grep -q ' /mnt/mu300-disk ' "$R/proc/mounts")
    kv mu300_disk_mounted "$_mounted"
    [ "$_mounted" = yes ] || todo mu300-disk-not-mounted
    _root=$(free_mb /); _tmp=$(free_mb /tmp)
    kv free_root_mb "${_root:-unknown}"
    kv free_tmp_mb "${_tmp:-unknown}"
    _disk=; [ "$_mounted" = yes ] && _disk=$(free_mb /mnt/mu300-disk)
    kv free_mu300_disk_mb "${_disk:-unknown}"
    if [ "${_root:-64}" -lt 64 ] || [ "${_disk:-64}" -lt 64 ]; then todo low-space; fi
    for _k in total:MemTotal available:MemAvailable; do
        _v=$(awk -v k="${_k#*:}:" '$1 == k { print int($2 / 1024) }' "$R/proc/meminfo" 2>/dev/null)
        kv "mem_${_k%:*}_mb" "$(pick "$_v" '[0-9]{1,6}')"
    done
}

explain() {
    case $1 in
        not-u30air) echo '不是 U30 Air（或无法识别机型）：本方案不适用，不要安装。' ;;
        not-aarch64) echo '不是 64 位 ARM 系统：不要安装。' ;;
        not-openwrt) echo '不是 OpenWrt：本方案不适用。' ;;
        kernel-config-unavailable) echo '读不到内核配置，无法判断驱动是否匹配：先停在这里。' ;;
        kernel-config-mismatch) echo '内核版本号对得上，但编译配置不同：现有音频驱动不能装，也不要强行加载。' ;;
        kernel-build-not-audited) echo '是原版 6.18.67，不是审核过的通话专用内核：现有音频安装器会拒绝。' ;;
        kernel-modules-mismatch) echo '内核自带的声音模块与审核版本不同：音频安装器会拒绝。' ;;
        kernel-unsupported) echo '当前内核没有可用的通话音频驱动：安装包不会启用服务，换内核需另行批准。' ;;
        at-port-conflict) echo '有别的程序占用基带 AT 端口：先停掉它，否则通话控制会失灵。' ;;
        port-*-in-use) echo "端口 $(printf '%s' "$1" | tr -cd '0-9') 已被别的程序占用：安装前需要换端口或停掉它。" ;;
        run-as-root) echo '不是 root 运行，端口占用情况不完整：请用 root 重跑。' ;;
        at-broker-not-running) echo 'AT 服务 mu300-atd 没有运行：先查基带服务。' ;;
        pcm-in-use) echo '声卡正在被使用：可能在通话，安装和升级要等空闲。' ;;
        tcp-table-unreadable) echo '读不到端口表，端口占用未知。' ;;
        tools-missing) echo '缺少安装器需要的命令，见 tools_missing。' ;;
        mu300-disk-not-mounted) echo '/mnt/mu300-disk 没有挂载：音频扩展没有地方放。' ;;
        clock-skew) echo '路由器时间与电脑相差超过 20 秒：先校时，否则配对和之后的请求会被拒绝。' ;;
        low-space) echo '剩余空间不足 64 MB。' ;;
        audio-modules-missing) echo '内核匹配，但还没有装匹配的音频驱动。' ;;
        dsp-memory-not-reserved) echo '音频驱动已在，但 DSP 内存没有预留完整：需要重启一次。' ;;
        dsp-firmware-missing) echo '缺少 DSP 固件 agdsp.bin：没有它双向无声。需要你自己提供。' ;;
        dsp-profiles-missing) echo '6.18 方案还需要 audio_structure、dsp_vbc、cvs 三个参数文件。' ;;
        audio-start-interrupted) echo '上次启动通话声音时路由器意外重启或断电，已停止自动启动。确认后运行 /usr/lib/airsim/activate 重试。' ;;
        audio-setup-failed) echo '通话声音的准备失败，现在不能打电话：运行 /usr/lib/airsim/activate 会再试一次并显示原因。' ;;
        audio-setup-preparing) echo '通话声音正在准备：等两分钟再检查；一直不变就重启一次。' ;;
        audio-restart-needed) echo '音频扩展已装好，需要重启一次路由器。' ;;
        audio-setup-not-ready) echo '软件包已安装，但当前内核还没有准备通话声音：运行 /usr/lib/airsim/activate。' ;;
        airsim-not-running) echo 'AirSIM 服务没有完整运行：在 LuCI 的 AirSIM 页面启动服务，再检查一次。' ;;
        sound-card-missing) echo '文件齐全，但通话声卡还没有启动。' ;;
    esac
}

# audio_only ITEM: it stands in the way of call audio only, not of pairing, status and SMS
audio_only() { case $1 in kernel-*|audio-*|dsp-*|sound-card-missing|pcm-in-use) return 0 ;; esac; return 1; }
# pick_items audio|other LIST: that part of a comma-separated list
pick_items() {
    _kind=$1; _rest=; _old=$IFS; IFS=,
    for _i in $2; do
        if audio_only "$_i"; then _is=audio; else _is=other; fi
        [ "$_is" != "$_kind" ] || _rest="${_rest:+$_rest,}$_i"
    done
    IFS=$_old
    printf '%s' "$_rest"
}

verdict() {
    if [ "$PROFILE" != unsupported ]; then
        if [ "$SET_FITS" != yes ]; then todo audio-modules-missing
        elif [ "$MISSING" != 0 ]; then todo dsp-memory-not-reserved; fi
        [ "$FW" = present ] || todo dsp-firmware-missing
        [ "$PROFILE" != u30-6.18.67 ] || [ "$PROFILES" = 3 ] || todo dsp-profiles-missing
        [ "$CARD" = yes ] && [ "$PCMS" = 2 ] || todo sound-card-missing
        if [ "$PACKAGE" != none ] && [ "$NO_AUDIO" != yes ]; then
            case $START:$SETUP in
                interrupted:*) todo audio-start-interrupted ;;
                *:ready) ;;
                *:failed) todo audio-setup-failed ;;
                *:preparing) todo audio-setup-preparing ;;
                *:reboot_required) todo audio-restart-needed ;;
                *) todo audio-setup-not-ready ;;
            esac
        fi
    fi
    # installed and prepared, or wanted without audio: then it has to run
    if [ "$PACKAGE" != none ] && { [ "$NO_AUDIO" = yes ] || { [ "$SETUP" = ready ] && [ "$START" != interrupted ]; }; }; then
        [ "$SERVING" = yes ] || todo airsim-not-running
    fi
    _audio=$(pick_items audio "$STOPS,$TODO")
    _possible=no; [ -n "$(pick_items other "$STOPS")" ] || _possible=yes
    V=ready-for-call-test
    if [ "$NO_AUDIO" = yes ]; then
        V=no-audio-mode
        STOPS=$(pick_items other "$STOPS"); TODO=$(pick_items other "$TODO")
    fi
    if [ -n "$STOPS" ]; then V=stop
    elif [ -n "$TODO" ]; then V=action-needed; fi
    section '结论 verdict'
    [ "$NO_AUDIO" != yes ] || echo '  无声音模式：通话已关闭，不能拨打或接听。配对、状态和短信可用。'
    case $V:$NO_AUDIO in
        action-needed:yes) echo '  还有下面这些步骤。' ;;
        no-audio-mode:*) echo '  无声音模式所需的前提都满足。' ;;
        stop:*) echo '  停止：有必须先解决的问题，不要安装或换内核。' ;;
        action-needed:*) echo '  内核匹配，还有下面这些步骤。' ;;
        *) echo '  前提都满足，可以安排经你同意的通话测试。这不代表声音已经验证。' ;;
    esac
    _old=$IFS; IFS=,
    for _i in $STOPS; do IFS=$_old; printf '  [必须] %s\n' "$(explain "$_i")"; IFS=,; done
    for _i in $TODO; do IFS=$_old; printf '  [待办] %s\n' "$(explain "$_i")"; IFS=,; done
    if [ "$NO_AUDIO" = yes ]; then
        for _i in $_audio; do IFS=$_old; printf '  [通话] %s\n' "$(explain "$_i")"; IFS=,; done
    elif [ -n "$_audio" ] && [ "$_possible" = yes ]; then
        echo '  [可选] 只想先测配对、状态和短信：可用无声音模式，见 u30air/README.md。此时不能打电话。'
    fi
    IFS=$_old
    KV="${KV}verdict=$V${NL}blockers=${STOPS:-none}${NL}todo=${TODO:-none}$NL"
    KV="${KV}audio_items=${_audio:-none}${NL}no_audio_mode_possible=$_possible$NL"
}

main() {
    echo 'AirSIM U30 Air 只读检查（不发 AT 指令、不打开声卡、不写文件）'
    COMMS=$(cat "$R"/proc/[0-9]*/comm 2>/dev/null)
    system
    kernel
    audio
    tools
    modem
    services
    resources
    verdict
    printf '\n--- BEGIN airsim-doctor ---\nformat=%s\n%s--- END airsim-doctor ---\n' "$FORMAT" "$KV"
    return 0
}
# the last line, so that a cut-off upload runs nothing; stdin is the script itself under "sh -s"
main </dev/null

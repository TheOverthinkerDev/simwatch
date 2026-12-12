#!/system/bin/sh
# SimWatch - ghi log nguyên nhân mất sóng SIM (chạy bằng root)
# Usage: simwatch.sh start|stop|restart|status|daemon|report|summary|clear

MODDIR=${MODDIR:-${0%/*}}
OUT=/sdcard/SimWatch
RUN=/data/adb/simwatch
INTERVAL=${SIMWATCH_INTERVAL:-10}
SNAP_COOLDOWN=60

mkdir -p "$RUN"

now_epoch() { date +%s; }
now_str() { date '+%Y-%m-%d %H:%M:%S'; }

event() { # TYPE DETAIL
    echo "$(now_epoch)|$(now_str)|$1|$2" >> "$OUT/events.log"
}

esoc_crash_path() {
    for d in /sys/bus/msm_subsys/devices/*; do
        case "$(cat "$d/name" 2>/dev/null)" in
            esoc0|modem|mpss) echo "$d"; return;;
        esac
    done
}

# PID trong file chỉ được coi là của SimWatch nếu cmdline khớp (tránh PID bị cấp lại sau reboot)
alive() { # PIDFILE PATTERN
    _p=$(cat "$1" 2>/dev/null)
    [ -n "$_p" ] && [ -r "/proc/$_p/cmdline" ] && tr '\0' ' ' < "/proc/$_p/cmdline" | grep -q "$2"
}

start_children() {
    mkdir -p "$OUT/radio" "$OUT/crash" "$OUT/snapshots"
    # Bộ đệm logcat liên tục (xoay vòng): radio 20x4MB, crash 4x1MB
    if ! alive "$RUN/radio.pid" SimWatch/radio; then
        logcat -b radio -v threadtime -f "$OUT/radio/radio.log" -r 4096 -n 20 &
        echo $! > "$RUN/radio.pid"
    fi
    if ! alive "$RUN/crash.pid" SimWatch/crash; then
        logcat -b crash -v threadtime -f "$OUT/crash/crash.log" -r 1024 -n 4 &
        echo $! > "$RUN/crash.pid"
    fi
    if ! alive "$RUN/kmsg.pid" simwatch.sh; then
        ( dmesg -w 2>/dev/null | grep --line-buffered -iE 'esoc|mhi|uim|subsys|ssr|qmi|modem|sdx|sim_|rmnet|ipa.*(err|fail)' >> "$OUT/kernel.log" ) &
        echo $! > "$RUN/kmsg.pid"
    fi
    if ! alive "$RUN/ims.pid" simwatch.sh; then
        ims_watch &
        echo $! > "$RUN/ims.pid"
    fi
}

# ---- Theo dõi đăng ký IMS (VoLTE / Wi-Fi Calling) từng SIM ---------------------------------
# Dựa vào log của MiuiImsRegControllerImpl[slot] (TeleService) trong buffer radio:
#   ImsPhone[n]: handleImsRegistered ... imsTransportType=WWAN|WLAN -> IMSn_REG (di động / Wi-Fi)
#   setImsUnregistered: ImsReasonInfo :: {...}  -> IMSn_UNREG (mã lỗi, mã SIP, thông điệp)
#   imsRadioTech của MIUI không theo bảng AOSP nên không dùng.
#   SIM ở 3G thì không có VoLTE: IMS huỷ đăng ký lúc đó là bình thường.
#   ACTION_VOPS_SSAC_STATUS: isVopsEnabled = X  -> VOPSn
#   doRecovery reset volte switch               -> IMSn_RECOVERY (MIUI tắt/bật lại VoLTE)
ims_watch() {
    st0=""; st1=""
    logcat -b radio -v threadtime -T 1 2>/dev/null \
      | grep --line-buffered -E 'MiuiImsRegControllerImpl\[[01]\]: (setImsUnregistered|ACTION_VOPS_SSAC_STATUS|doRecovery)|ImsPhone\[[01]\]: .*handleImsRegistered' \
      | while IFS= read -r line; do
            slot=$(echo "$line" | sed -nE 's/.*(MiuiImsRegControllerImpl|ImsPhone)\[([01])\].*/\2/p')
            [ -z "$slot" ] && continue
            eval "prev=\$st$slot"
            case "$line" in
                *handleImsRegistered*)
                    case "$line" in *imsTransportType=WLAN*) tech="Wi-Fi";; *imsTransportType=WWAN*) tech="di động";; *) tech="?";; esac
                    [ "$prev" = "REG $tech" ] && continue
                    event "IMS${slot}_REG" "SIM$((slot+1)) IMS đăng ký qua $tech"
                    eval "st$slot='REG $tech'" ;;
                *setImsUnregistered*)
                    why=$(echo "$line" | sed -nE 's/.*\{[0-9]+ : ([A-Z_]+), (-?[0-9]+), ?([^}]*)\}.*/\1 sip=\2 \3/p')
                    [ "${prev%% *}" = UNREG ] && [ "$prev" = "UNREG $why" ] && continue
                    event "IMS${slot}_UNREG" "SIM$((slot+1)) IMS huỷ đăng ký: ${why:-?}"
                    eval "st$slot='UNREG $why'" ;;
                *ACTION_VOPS_SSAC_STATUS*)
                    event "VOPS${slot}" "SIM$((slot+1)) VoPS=$(echo "$line" | sed -nE 's/.*isVopsEnabled = ([a-z]+).*/\1/p')" ;;
                *doRecovery*)
                    event "IMS${slot}_RECOVERY" "SIM$((slot+1)) MIUI tắt/bật lại VoLTE để đăng ký lại" ;;
            esac
        done
}

stop_children() {
    for p in radio:SimWatch/radio crash:SimWatch/crash kmsg:simwatch.sh ims:simwatch.sh; do
        f="$RUN/${p%%:*}.pid"
        if alive "$f" "${p#*:}"; then
            pid=$(cat "$f"); pkill -P "$pid" 2>/dev/null; kill "$pid" 2>/dev/null
        fi
        p=${p%%:*}
        rm -f "$RUN/$p.pid"
    done
}

snapshot() { # REASON
    last=$(cat "$RUN/last_snap" 2>/dev/null || echo 0)
    t=$(now_epoch)
    [ $((t - last)) -lt $SNAP_COOLDOWN ] && return
    echo "$t" > "$RUN/last_snap"
    dir="$OUT/snapshots/$(date +%Y%m%d_%H%M%S)_$1"
    mkdir -p "$dir"
    (
        sleep 2
        dumpsys telephony.registry > "$dir/telephony_registry.txt" 2>&1
        logcat -b radio -v threadtime -d -t 4000 > "$dir/radio_tail.txt" 2>&1
        logcat -b crash -v threadtime -d -t 400 > "$dir/crash_tail.txt" 2>&1
        logcat -b main,system -v threadtime -d -t 3000 > "$dir/main_tail.txt" 2>&1
        dmesg 2>/dev/null | tail -n 600 > "$dir/dmesg_tail.txt"
        getprop | grep -iE 'gsm|ril|radio|sim|modem|baseband' > "$dir/props.txt"
        dumpsys power | grep -E 'mWakefulness=|mDeviceIdleMode|mLowPowerModeEnabled' > "$dir/power.txt" 2>&1
        settings get global airplane_mode_on > "$dir/airplane.txt" 2>&1
    ) &
}

escape_freezer() {
    # Khi được bật từ WebUI, tiến trình nằm trong cgroup của app quản lý root và bị
    # Android đóng băng (freezer) khi app đó chạy nền. Chuyển sang cgroup gốc.
    for f in /sys/fs/cgroup/cgroup.procs /dev/cg2_bpf/cgroup.procs; do
        [ -w "$f" ] && echo $$ > "$f" 2>/dev/null && break
    done
    # cgroup v1 (freezer / memcg của app) nếu có
    for f in /dev/freezer/cgroup.procs /dev/memcg/cgroup.procs; do
        [ -w "$f" ] && echo $$ > "$f" 2>/dev/null
    done
    return 0
}

# ---- Tự dò lại mạng cho SIM1 ----------------------------------------------------------
# Khi mất ô yếu, modem (Qualcomm) dò lại rồi chuyển sang NOT_SEARCHING và chờ nhiều phút mới
# dò tiếp. Đổi tạm "allowed network types" của riêng SIM1 (bỏ NR) rồi trả lại giá trị cũ buộc
# modem chọn mạng lại ngay, SIM2 không bị ảnh hưởng.
# MẶC ĐỊNH TẮT từ v1.3.2: trên K40S + Viettel, 38 lần ép dò (25-27/11) không rút ngắn lần mất
# sóng nào (modem vẫn NOT_SEARCHING). Bật lại: touch /data/adb/simwatch/rescan_on
RESCAN_AFTER=${SIMWATCH_RESCAN_AFTER:-90}     # giây mất sóng liên tục trước khi ép dò
RESCAN_GAP=${SIMWATCH_RESCAN_GAP:-120}        # giây tối thiểu giữa 2 lần ép dò

# tên (GPRS|EDGE|...) -> chuỗi nhị phân cho `cmd phone set-allowed-network-types-for-users`
mask_bits() { # NAMES -> binary string, rỗng nếu gặp tên lạ
    echo "$1" | tr '|' '\n' | awk '
    BEGIN { split("GPRS EDGE UMTS CDMA EVDO_0 EVDO_A 1xRTT HSDPA HSUPA HSPA iDEN EVDO_B LTE eHRPD HSPA+ GSM TD_SCDMA IWLAN LTE_CA NR", n, " ")
            for (i in n) bit[n[i]] = i - 1 }
    NF { if (!($1 in bit)) bad = 1; else m[bit[$1]] = 1 }
    END { if (bad) exit 1; s = ""; for (i = 19; i >= 0; i--) s = s (m[i] ? "1" : "0"); sub(/^0+/, "", s); print s }'
}

restore_mask() { # khôi phục nếu lần trước bị ngắt giữa chừng
    [ -f "$RUN/rescan_restore" ] || return 0
    cmd phone set-allowed-network-types-for-users -s 0 "$(cat "$RUN/rescan_restore")" >/dev/null 2>&1 \
        && rm -f "$RUN/rescan_restore"
}

rescan_sim1() { # REASON
    names=$(cmd phone get-allowed-network-types-for-users -s 0 2>/dev/null | tr -d '\r')
    orig=$(mask_bits "$names") || { event RESCAN_SKIP "mask lạ: $names"; return; }
    [ -n "$orig" ] || return
    # bit NR (19): bỏ đi nếu đang bật, ngược lại bật lên -> chắc chắn khác giá trị cũ
    tmp=$(echo "$orig" | awk '{ s = sprintf("%020s", $0); gsub(/ /, "0", s)
          c = substr(s, 1, 1) == "1" ? "0" : "1"; s = c substr(s, 2); sub(/^0+/, "", s); print s }')
    ril=$(logcat -b radio -d 2>/dev/null | grep 'VOICE_REGISTRATION_STATE' | grep 'PHONE0' \
          | grep -oE 'regState = [A-Z_]+' | tail -1 | cut -d' ' -f3)
    echo "$orig" > "$RUN/rescan_restore"
    cmd phone set-allowed-network-types-for-users -s 0 "$tmp" >/dev/null 2>&1
    sleep 3
    if cmd phone set-allowed-network-types-for-users -s 0 "$orig" >/dev/null 2>&1; then
        rm -f "$RUN/rescan_restore"
    fi
    after=$(cmd phone get-allowed-network-types-for-users -s 0 2>/dev/null | tr -d '\r')
    [ "$after" = "$names" ] || event RESCAN_WARN "mask sau khi trả lại khác: $after"
    event RESCAN "SIM1 $1 ril=${ril:-?}"
}

daemon() {
    escape_freezer
    restore_mask
    echo $$ > "$RUN/daemon.pid"
    mkdir -p "$OUT"
    # Lần chạy trước còn ghi tới lúc nào, PID của phone khi đó, và máy có khởi động lại từ đó không.
    # Phần tóm tắt dựa vào đây để không kéo dài một lần mất sóng qua quãng SimWatch không chạy.
    prev_tick=""; prev_pid=""
    [ -f "$RUN/last_tick" ] && read prev_tick prev_pid < "$RUN/last_tick"
    boot_id=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
    old_boot=$(cat "$RUN/boot_id" 2>/dev/null)
    if [ -z "$old_boot" ]; then boot=unknown; elif [ "$old_boot" = "$boot_id" ]; then boot=same; else boot=new; fi
    echo "$boot_id" > "$RUN/boot_id"
    event START "interval=${INTERVAL}s rom=$(getprop ro.build.version.incremental) baseband=$(getprop gsm.version.baseband | cut -d, -f1) prev_tick=${prev_tick:--} boot=$boot"
    ESOC=$(esoc_crash_path)
    p_pid=""; p_sim=""; p_air=""; p_modem=""; p_wake=""
    p_s0=""; p_s1=""; p_line0=""; p_line1=""
    # cùng một lần khởi động máy: phone crash trong lúc SimWatch không chạy vẫn được ghi ở vòng lặp đầu
    [ "$boot" = same ] && p_pid=$prev_pid
    while [ -f "$RUN/enabled" ]; do
        start_children
        ts=$(now_str); te=$(now_epoch)
        pid=$(pidof com.android.phone)
        echo "$te $pid" > "$RUN/last_tick"
        sim=$(getprop gsm.sim.state | tr "," "+")   # không có dấu phẩy: CSV
        air=$(settings get global airplane_mode_on 2>/dev/null)
        modem=$( [ -n "$ESOC" ] && cat "$ESOC/crash_count" 2>/dev/null || echo -)
        mstate=$( [ -n "$ESOC" ] && cat "$ESOC/state" 2>/dev/null || echo -)
        wake=$(dumpsys power 2>/dev/null | grep -m1 -oE 'mWakefulness=[A-Za-z]+' | cut -d= -f2)
        datasub=$(settings get global multi_sim_data_call 2>/dev/null)

        csv="$OUT/state_$(date +%Y%m%d).csv"
        [ -f "$csv" ] || echo "epoch,time,slot,voice,data,rat,operator,channel,emergencyOnly,sigType,rsrp_rscp,rsrq_ecno,sinr,level,simState,phonePid,airplane,screen,modemCrash,modemState,dataSub" > "$csv"

        dumpsys telephony.registry 2>/dev/null | awk -f "$MODDIR/parse.awk" > "$RUN/cur.txt"
        while IFS='|' read slot v d rat op ch em st p1 p2 p3 lv; do
            [ -z "$slot" ] && continue
            echo "$te,$ts,$slot,$v,$d,$rat,$op,$ch,$em,$st,$p1,$p2,$p3,$lv,$sim,$pid,$air,$wake,$modem,$mstate,$datasub" >> "$csv"
            cur="$v/$d"
            sig="$rat $st rsrp=$p1 rsrq=$p2 sinr=$p3 lvl=$lv ch=$ch"
            eval "prev=\$p_s$slot; prevline=\$p_line$slot"
            if [ -z "$prev" ]; then
                # Mẫu đầu tiên sau khi daemon chạy: SIM đang không có sóng di động thì ghi lại,
                # vì sẽ không có sự kiện "-> mất" nào cho lần này.
                if [ "$v" != IN_SERVICE ] || [ "$st" = NONE ]; then
                    event "SLOT${slot}_INIT" "SIM$((slot+1)) $cur | now: $sig | screen=$wake air=$air"
                fi
            elif [ "$prev" != "$cur" ]; then
                event "SLOT${slot}_STATE" "SIM$((slot+1)) $prev -> $cur | now: $sig | before: $prevline | screen=$wake air=$air"
                case "$cur" in
                    IN_SERVICE/*) ;;
                    *) [ "$slot" = 0 ] && snapshot "SIM1_LOST";;
                esac
            fi
            eval "prat=\$p_rat$slot"
            if [ -n "$prat" ] && [ "$prat" != "$rat" ]; then
                event "SLOT${slot}_RAT" "SIM$((slot+1)) $prat -> $rat | $sig"
            fi
            eval "p_s$slot='$cur'; p_rat$slot='$rat'; p_line$slot='$sig'"
        done < "$RUN/cur.txt"

        # SIM1 mất sóng di động lâu -> ép dò lại (không khi máy bay, gọi điện, SIM chưa nạp)
        s0=$(grep '^0|' "$RUN/cur.txt" | cut -d'|' -f2)
        if [ "$s0" = OUT_OF_SERVICE ] && [ "$air" = 0 ] && [ "${sim%%+*}" = LOADED ]; then
            [ -z "$oos0_since" ] && oos0_since=$te
            calls=$(dumpsys telephony.registry 2>/dev/null | grep -E '^ +mCallState=' | grep -vc 'mCallState=0')
            if [ -f "$RUN/rescan_on" ] && [ "$calls" = 0 ] \
               && [ $((te - oos0_since)) -ge "$RESCAN_AFTER" ] \
               && [ $((te - ${last_rescan:-0})) -ge "$RESCAN_GAP" ]; then
                rescan_sim1 "mất sóng $((te - oos0_since))s"
                last_rescan=$(now_epoch)
            fi
        else
            oos0_since=""
        fi

        if [ -n "$p_pid" ] && [ "$p_pid" != "$pid" ]; then
            event PHONE_RESTART "com.android.phone pid $p_pid -> ${pid:-none}"
            snapshot "PHONE_RESTART"
        fi
        if [ -n "$p_sim" ] && [ "$p_sim" != "$sim" ]; then
            event SIM_STATE "$p_sim -> $sim"
            snapshot "SIM_STATE"
        fi
        if [ -n "$p_modem" ] && [ "$p_modem" != "$modem" ]; then
            event MODEM_CRASH "esoc crash_count $p_modem -> $modem state=$mstate"
            snapshot "MODEM_CRASH"
        fi
        [ -n "$p_air" ] && [ "$p_air" != "$air" ] && event AIRPLANE "$p_air -> $air"
        [ -n "$p_wake" ] && [ "$p_wake" != "$wake" ] && event SCREEN "$p_wake -> $wake"
        p_pid=$pid; p_sim=$sim; p_modem=$modem; p_air=$air; p_wake=$wake

        # Giữ tối đa 14 ngày state csv và 200 snapshot
        ls -1t "$OUT"/state_*.csv 2>/dev/null | tail -n +15 | while read f; do rm -f "$f"; done
        ls -1dt "$OUT"/snapshots/*/ 2>/dev/null | tail -n +201 | while read f; do rm -rf "$f"; done

        sleep "$INTERVAL"
    done
    event STOP ""
    stop_children
    rm -f "$RUN/daemon.pid"
}

summary() { # [kv]: "kv" in ra dạng dòng khoá|giá trị cho WebUI (webroot/index.html), mặc định là văn bản cho người đọc
    E="$OUT/events.log"
    [ -f "$E" ] || { [ "$1" = kv ] && echo "v|1" || echo "Chưa có dữ liệu."; return; }
    case "$(status)" in running*) run=1;; *) run=0;; esac
    # Nguyên tắc: chỉ cộng thời gian SimWatch thực sự quan sát được.
    # - Một lần mất sóng đang mở mà gặp STOP/START thì đóng ở thời điểm cuối cùng còn ghi
    #   (STOP, prev_tick trong dòng START, hoặc sự kiện cuối trước START với log cũ).
    # - Nếu sau START SIM vẫn mất (SLOTn_INIT, hoặc với log cũ: thấy "mất -> có" mà không thấy "có -> mất")
    #   và quãng không ghi <= 15 phút thì nối vào lần mất đó, không đếm thành lần mới.
    # - Thoại báo IN_SERVICE nhưng không có ô nào (RAT IWLAN, sigType NONE; hay gặp 10-20 giây giữa lúc mất
    #   sóng khi máy đang nối Wi-Fi) chỉ là "có thể đã có sóng lại" (pend). Sự kiện kế tiếp quyết định:
    #   đổi RAT sang mạng di động có tín hiệu -> có sóng lại thật; rớt tiếp mà trước đó vẫn không có
    #   tín hiệu -> vẫn là lần mất cũ.
    # - POWER_OFF (chế độ máy bay) không tính là mất sóng.
    awk -F'|' -v now="$(now_epoch)" -v running="$run" -v mode="$1" '
    function fmt(s){ return (s>=60? int(s/60) "m" (s%60) "s" : s "s") }
    function insvc(vstate, sigfield,   n) {   # sigfield = " now: RAT SIGTYPE rsrp=..."
        if (vstate != "IN_SERVICE") return 0
        split(sigfield, n, " ")
        return !(n[3] == "NONE" && (n[2] == "IWLAN" || n[2] == "Unknown"))
    }
    function open_down(slot, t, ts, how, text,   cause, dn) {
        down[slot] = t
        if (how != "new" && cutrun[slot] == nstart && t - cuttime[slot] <= 900) { dopen[slot, drops[slot]] = 1; return }   # nối tiếp lần bị cắt ngang
        drops[slot]++; seg[slot] = 0; segnote[slot] = ""
        cause = (how == "new" && lastpr != "" && t - lastpr <= 45) ? "phone_crash" : "radio"
        dc[slot, cause]++
        dlbase[slot] = ts " [" cause "] " text (how != "new" ? " [đang mất sẵn khi SimWatch bắt đầu ghi]" : "")
        dl[slot, drops[slot]] = dlbase[slot]
        # cho đầu ra kv: lúc bắt đầu, nguyên nhân, tín hiệu ngay trước khi mất (sigctx do nơi gọi đặt)
        dn = drops[slot]; dt0[slot, dn] = t; dcz[slot, dn] = cause; dinit[slot, dn] = (how != "new")
        dopen[slot, dn] = 1; dsec[slot, dn] = 0; dnote[slot, dn] = ""; dsig[slot, dn] = sigctx
    }
    function close_down(slot, t, note, nextrun,   d) {
        d = t - down[slot]; if (d < 0) d = 0
        seg[slot] += d; tot[slot] += d
        if (seg[slot] > mx[slot]) mx[slot] = seg[slot]
        if (note != "") { segnote[slot] = note; cutrun[slot] = nextrun; cuttime[slot] = t }
        dl[slot, drops[slot]] = dlbase[slot] "  (mất " (segnote[slot] != "" ? "ít nhất " fmt(seg[slot]) ", " segnote[slot] : fmt(seg[slot])) ")"
        dsec[slot, drops[slot]] = seg[slot]; dnote[slot, drops[slot]] = segnote[slot]; dopen[slot, drops[slot]] = 0
        delete down[slot]; delete pend[slot]
    }
    first=="" { first=$2; firstt=$1 }
    $3=="START" {
        nstart++
        isboot = ($4 ~ /boot=new/)
        if ($4 ~ /boot=/) hasboot = 1
        if (isboot) boots++
        seen = lastt
        if (match($4, /prev_tick=[0-9]+/)) { v = substr($4, RSTART+10, RLENGTH-10) + 0; if (v > seen && v <= $1) seen = v }
        for (s = 0; s < 2; s++) if (s in down) close_down(s, (s in pend) ? pend[s] : seen, (isboot ? "máy" : "SimWatch") " khởi động lại giữa chừng", nstart)
        for (k in imsdown) delete imsdown[k]
        laststart = $1; laststart_s = $2
    }
    $3=="STOP" { for (s = 0; s < 2; s++) if (s in down) close_down(s, (s in pend) ? pend[s] : $1, "SimWatch bị tắt giữa chừng", nstart + 1) }
    $3=="PHONE_RESTART" { pr++; lastpr=$1; prt[pr]=$2 }
    $3=="MODEM_CRASH" { mc++ }
    $3=="SIM_STATE" { ss++; sst[ss]=$2 " " $4 }
    $3 ~ /^SLOT[01]_INIT$/ {
        slot = substr($3,5,1)
        split($4, a, " "); split(a[2], b, "/")
        if (b[1] != "POWER_OFF" && !insvc(b[1], $5) && !(slot in down)) {
            sigctx = $5
            open_down(slot, $1, $2, "init", $4)
            if (b[1] == "IN_SERVICE") pend[slot] = $1
        }
    }
    $3 ~ /^SLOT[01]_STATE$/ {
        slot = substr($3,5,1)
        split($4, a, " "); split(a[2], o, "/"); split(a[4], b, "/")  # a[2]=old a[4]=new
        if (b[1] == "POWER_OFF") {
            if (slot in down) close_down(slot, (slot in pend) ? pend[slot] : $1, "", 0)
        } else {
            # log cũ không có SLOTn_INIT: SIM đã mất từ lúc SimWatch bắt đầu ghi
            if (!(slot in down) && o[1] != "IN_SERVICE" && o[1] != "POWER_OFF" && laststart != "") {
                sigctx = ""
                open_down(slot, laststart, laststart_s, "init", "SIM" (slot+1) " " a[2] " ")
            }
            sigctx = $6   # " before: RAT SIGTYPE ...": ô mà SIM đang bám ngay trước khi rớt
            if (insvc(b[1], $5)) {
                if (slot in down) close_down(slot, $1, "", 0)
            } else if (b[1] == "IN_SERVICE") {
                if ((slot in down) && !(slot in pend)) pend[slot] = $1
            } else if (slot in down) {
                if (slot in pend) {
                    split($6, sg, " ")   # " before: RAT SIGTYPE ...": mẫu ngay trước lần rớt này
                    if (sg[3] != "NONE" && sg[3] != "") { close_down(slot, pend[slot], "", 0); open_down(slot, $1, $2, "new", $4) }
                    else delete pend[slot]
                } else if (o[1] == "IN_SERVICE") {
                    close_down(slot, down[slot], "không ghi được lúc có sóng lại", 0); open_down(slot, $1, $2, "new", $4)
                }
            } else open_down(slot, $1, $2, "new", $4)
        }
    }
    $3 ~ /^SLOT[01]_RAT$/ {
        slot = substr($3,5,1); rc[slot]++
        if (slot in pend) { split($5, sg, " "); if (sg[2] != "NONE" && sg[2] != "") close_down(slot, $1, "", 0) }   # " RAT SIGTYPE ...": có tín hiệu ô thật
    }
    $3=="RESCAN" { rs++; lastrs=$1 }
    $3 ~ /^IMS[01]_UNREG$/ { k=substr($3,4,1)
        if (!(k in imsdown)) { imsdown[k]=$1; imsn[k]++ }
        if (match($4, /sip=-?[0-9]+/)) { c=substr($4, RSTART+4, RLENGTH-4); if (c!="0" && c!="999" && c!="4002") sip[k, c]++ } }
    $3 ~ /^IMS[01]_REG$/ { k=substr($3,4,1)
        if (k in imsdown) { d=$1-imsdown[k]; imstot[k]+=d; if (d>imsmx[k]) imsmx[k]=d; delete imsdown[k] }
        if ($4 ~ /Wi-Fi/) wifi[k]++ }
    $3 ~ /^IMS[01]_RECOVERY$/ { rec[substr($3,4,1)]++ }
    $3 ~ /^VOPS[01]$/ && $4 ~ /false/ { vops[substr($3,5,1)]++ }
    $3 ~ /^SLOT0_STATE$/ && $4 ~ /-> IN_SERVICE/ && lastrs != "" && $1 - lastrs <= 60 { rsok++; lastrs="" }
    { if ($1 + 0 > 0) lastt = $1 + 0 }
    END {
        for (s = 0; s < 2; s++) if (s in down) {
            if (running) {
                d = now - down[s]; if (d < 0) d = 0
                seg[s] += d; tot[s] += d; if (seg[s] > mx[s]) mx[s] = seg[s]
                dl[s, drops[s]] = dlbase[s] "  (đang mất, đã " fmt(seg[s]) ")"
                dsec[s, drops[s]] = seg[s]
            } else close_down(s, (s in pend) ? pend[s] : lastt, "SimWatch đang tắt", 0)
        }
        if (mode == "kv") {
            # Định dạng cho WebUI. Đổi thứ tự hay ý nghĩa cột thì sửa cả parseKv trong webroot/index.html.
            #   since|chuỗi thời gian|epoch      now|epoch|đang chạy 0/1
            #   sys|máy khởi động lại (- nếu log chưa có thông tin)|phone restart|modem crash|SIM state|rescan|rescan có sóng lại
            #   sim|slot|số lần mất|do phone crash|do sóng|tổng giây|lâu nhất giây|đổi RAT|IMS mất đăng ký|IMS tổng giây|IMS lâu nhất|IMS đang mất 0/1|MIUI khôi phục|VoPS=false|IMS qua Wi-Fi|mã SIP
            #   drop|slot|epoch bắt đầu|nguyên nhân|giây|cờ (o=đang mất, i=mất sẵn lúc bắt đầu ghi, c=bị cắt: ít nhất)|RAT|loại tín hiệu|rsrp|kênh|ghi chú
            print "v|1"
            print "since|" first "|" firstt
            print "now|" now "|" running
            print "sys|" (hasboot ? boots+0 : "-") "|" pr+0 "|" mc+0 "|" ss+0 "|" rs+0 "|" rsok+0
            for (s=0; s<2; s++) {
                ks = s ""
                codes = ""; for (x in sip) { split(x, kk, SUBSEP); if (kk[1]==ks) codes = codes " " kk[2] "x" sip[x] }
                print "sim|" s "|" drops[s]+0 "|" dc[s,"phone_crash"]+0 "|" dc[s,"radio"]+0 "|" tot[s]+0 "|" mx[s]+0 "|" rc[s]+0 "|" imsn[ks]+0 "|" imstot[ks]+0 "|" imsmx[ks]+0 \
                      "|" ((ks in imsdown) ? 1 : 0) "|" rec[ks]+0 "|" vops[ks]+0 "|" wifi[ks]+0 "|" substr(codes, 2)
                n = drops[s]; st = (n > 40 ? n - 39 : 1)
                for (i=st; i<=n; i++) {
                    cx = dsig[s, i]; rsrp = ""; chan = ""; sg[2] = ""; sg[3] = ""
                    if (cx != "") {
                        split(cx, sg, " ")
                        if (match(cx, /rsrp=-?[0-9]+/)) rsrp = substr(cx, RSTART+5, RLENGTH-5)
                        if (match(cx, /ch=-?[0-9]+/)) chan = substr(cx, RSTART+3, RLENGTH-3)
                    }
                    print "drop|" s "|" dt0[s,i] "|" dcz[s,i] "|" dsec[s,i]+0 "|" (dopen[s,i] ? "o" : "") (dinit[s,i] ? "i" : "") (dnote[s,i] != "" ? "c" : "") \
                          "|" sg[2] "|" sg[3] "|" rsrp "|" chan "|" dnote[s,i]
                }
            }
            exit
        }
        print "=== SimWatch tóm tắt (từ " first ") ==="
        if (hasboot) print "Máy khởi động lại (từ v1.3.3):   " boots+0 " lần"
        print "com.android.phone khởi động lại: " pr+0 " lần"
        print "Modem (esoc) crash:             " mc+0 " lần"
        print "Thay đổi trạng thái thẻ SIM:    " ss+0 " lần"
        print "Tự ép SIM1 dò lại mạng:         " rs+0 " lần (có sóng lại trong 60s: " rsok+0 ")"
        for (s=0; s<2; s++) {
            print ""
            print "--- SIM" s+1 " ---"
            print "Số lần mất sóng: " drops[s]+0 "  (do phone crash: " dc[s,"phone_crash"]+0 ", do sóng/modem: " dc[s,"radio"]+0 ")"
            print "Tổng thời gian mất: " fmt(tot[s]+0) ", lâu nhất: " fmt(mx[s]+0) "  (chỉ tính lúc SimWatch đang ghi)"
            print "Đổi công nghệ mạng (RAT): " rc[s]+0 " lần"
            ks = s ""
            codes = ""; for (x in sip) { split(x, kk, SUBSEP); if (kk[1]==ks) codes = codes " " kk[2] "x" sip[x] }
            print "IMS/VoLTE: mất đăng ký " imsn[ks]+0 " lần (tính cả lúc ở 3G), tổng " fmt(imstot[ks]+0) ", lâu nhất " fmt(imsmx[ks]+0) \
                  ((ks in imsdown) ? " (đang mất)" : "")
            print "  lỗi SIP từ mạng:" (codes=="" ? " không" : codes) " | MIUI tự khôi phục: " rec[ks]+0 \
                  " | VoPS=false: " vops[ks]+0 " | đăng ký qua Wi-Fi: " wifi[ks]+0
            n = drops[s]; st = (n > 15 ? n - 14 : 1)
            for (i=st; i<=n; i++) print "  " dl[s,i]
        }
        if (ss) { print ""; print "--- SIM state ---"; for (i=(ss>10?ss-9:1); i<=ss; i++) print "  " sst[i] }
    }' "$E"
}

day() { # [YYYYMMDD] -> mỗi SIM một dòng "day|slot|YYYYMMDD|ghi:mất,ghi:mất,..." cho WebUI:
        # 48 ô 30 phút trong ngày, mỗi ô là số giây có ghi log và số giây mất sóng trong ô đó
    d=${1:-$(date +%Y%m%d)}
    case "$d" in [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;; *) echo "day|-||"; return 1;; esac
    f="$OUT/state_$d.csv"
    [ -f "$f" ] || { echo "day|-|$d|"; return; }
    awk -F, -v d="$d" '
    NR > 1 && ($3 == "0" || $3 == "1") && $1 + 0 > 0 {
        s = $3
        if (s in prev) {
            dt = $1 - prev[s]
            if (dt > 0 && dt <= 60) {   # khoảng giữa hai mẫu liền nhau tính theo trạng thái của mẫu trước; xa hơn 60 giây là không ghi
                cov[s, pb[s]] += dt
                if (po[s]) out[s, pb[s]] += dt
            }
        }
        prev[s] = $1
        pb[s] = int((substr($2, 12, 2) * 60 + substr($2, 15, 2)) / 30)
        # cùng định nghĩa "mất sóng" với summary: không tính chế độ máy bay; IN_SERVICE mà không có ô nào thì vẫn là mất
        po[s] = ($17 != "1" && $4 != "POWER_OFF" && ($4 != "IN_SERVICE" || ($10 == "NONE" && ($6 == "IWLAN" || $6 == "Unknown"))))
    }
    END {
        for (s = 0; s < 2; s++) {
            line = ""
            for (b = 0; b < 48; b++) line = line (b ? "," : "") (cov[s, b] + 0) ":" (out[s, b] + 0)
            print "day|" s "|" d "|" line
        }
    }' "$f"
}

report() {
    f="/sdcard/Download/SimWatch_report_$(date +%Y%m%d_%H%M%S).tar.gz"
    summary > "$OUT/summary.txt"
    dumpsys telephony.registry > "$OUT/telephony_registry_now.txt" 2>&1
    getprop > "$OUT/getprop.txt"
    tar -czf "$f" -C /sdcard SimWatch 2>/dev/null
    echo "$f"
}

status() {
    if alive "$RUN/daemon.pid" "simwatch.sh daemon"; then
        echo "running pid=$(cat $RUN/daemon.pid)"
    else
        echo "stopped"
    fi
}

case "$1" in
    daemon) daemon ;;
    start)
        touch "$RUN/enabled"; rm -f "$RUN/disabled"
        if [ "$(status)" = stopped ]; then
            MODDIR="$MODDIR" nohup sh "$MODDIR/simwatch.sh" daemon > "$RUN/daemon.out" 2>&1 &
            sleep 1
        fi
        status ;;
    stop)
        rm -f "$RUN/enabled"; touch "$RUN/disabled"
        alive "$RUN/daemon.pid" "simwatch.sh daemon" && kill "$(cat "$RUN/daemon.pid")" 2>/dev/null
        stop_children; rm -f "$RUN/daemon.pid"
        event STOP "manual"
        status ;;
    restart) sh "$0" stop >/dev/null; sleep 1; sh "$0" start ;;   # sh: trong module gộp tệp này không có quyền chạy
    status) status ;;
    summary) summary "$2" ;;
    day) day "$2" ;;
    report) report ;;
    clear) sh "$0" stop >/dev/null; rm -rf "$OUT"; echo cleared ;;
    *) echo "usage: $0 start|stop|restart|status|summary [kv]|day [YYYYMMDD]|report|clear" ;;
esac

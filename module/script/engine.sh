#!/system/bin/sh
# 流光 · 性能调度 —— 单进程决策引擎
#
# 一个 3 秒节拍的守护进程负责全部调度决策，替代参考实现里
# game_watch + thermal_guard + 多个独立状态文件互相配合的结构：
#   * 状态：屏幕亮灭（需连续 3 拍确认灭屏）、前台包名、CPU 负载、SoC 温度、电量/充电；
#   * 决策优先级：熄屏规则 > 分应用规则 > 游戏默认(fast) > 自动调频/手动锁定；
#     低电量守护（非充电且电量 ≤ 阈值）会把非显式规则的档位压到省电；
#     启动爆发：切入游戏或性能向分应用规则时，短时间内高一档，到期自动回落；
#   * 温控闸门：按模式分档、3℃ 回差、降温需连续 3 拍确认，直接换算成
#     cpu_policy 的上限百分比起作用，不再单独保存一份会被模式切换污染的上限基线；
#   * 所有计数与状态落盘在 state/counters，control.sh 触发的一次性 tick 与
#     守护循环共用同一套状态，另外用 mkdir 锁保证不会两个 tick 同时跑。

. "$(dirname "$0")/common.sh"

CPU_POLICY=$LG_MODDIR/script/cpu_policy.sh
GPU_SCRIPT=$LG_MODDIR/script/gpu.sh
THREADS_SCRIPT=$LG_MODDIR/script/threads.sh
DISPLAY_SCRIPT=$LG_MODDIR/script/display.sh
MIT_SCRIPT=$(dirname "$0")/mi_thermal.sh
GAME_LIST=$LG_MODDIR/game.list
CUSTOM_GAMES=$CONF/custom_games.conf
PERAPP=$CONF/perapp.conf
PIDFILE=$RUN/engine.pid
CNT=$STATE/counters
TICK_TAG=engine

# ---------- 名单 / 规则查询 ----------
is_game() {
    ig=$1
    if [ -f "$GAME_LIST" ] && grep -F -q "$ig$TAB" "$GAME_LIST" 2>/dev/null; then
        return 0
    fi
    if [ -f "$CUSTOM_GAMES" ] && grep -F -q "$ig$TAB" "$CUSTOM_GAMES" 2>/dev/null; then
        return 0
    fi
    return 1
}

rule_for() {
    rf=$1
    [ -f "$PERAPP" ] || return 1
    while IFS="$TAB" read -r rf_p rf_m rf_n; do
        case "$rf_p" in ''|\#*) continue ;; esac
        if [ "$rf_p" = "$rf" ]; then
            printf '%s' "$rf_m"
            return 0
        fi
    done < "$PERAPP"
    return 1
}

# ---------- 采样 ----------
sample_screen() {
    for ss_f in "$SYSFS"/class/backlight/*/brightness "$SYSFS"/class/leds/lcd-backlight/brightness; do
        [ -r "$ss_f" ] || continue
        ss_v=$(cat "$ss_f" 2>/dev/null)
        case "$ss_v" in
            ''|*[!0-9]*) continue ;;
            0) printf 'asleep'; return 0 ;;
            *) printf 'awake'; return 0 ;;
        esac
    done
    ss_st=$(dumpsys power 2>/dev/null | tr ' ' '\n' | grep '^mWakefulness=' | head -n 1 | cut -d= -f2)
    case "$ss_st" in
        Dozing|Asleep|Dreaming) printf 'asleep' ;;
        *) printf 'awake' ;;
    esac
}

top_app_pkgs() {
    tp_file=
    for tp_f in "$DEV/cpuset/top-app/tasks" "$DEV/cpuset/top-app/cgroup.procs" \
                "$SYSFS/fs/cgroup/top-app/cgroup.procs" "$SYSFS/fs/cgroup/top-app/tasks"; do
        if [ -r "$tp_f" ]; then tp_file=$tp_f; break; fi
    done
    [ -n "$tp_file" ] || return 1
    tp_list=$(cat "$tp_file" 2>/dev/null)
    for tp_pid in $tp_list; do
        case "$tp_pid" in ''|*[!0-9]*) continue ;; esac
        [ -r "$PROC/$tp_pid/cmdline" ] || continue
        tp_cmd=$(tr '\0' '\n' < "$PROC/$tp_pid/cmdline" 2>/dev/null | head -n 1)
        tp_pkg=${tp_cmd%%:*}
        case "$tp_pkg" in *.*) ;; *) continue ;; esac
        case "$tp_pkg" in *[!A-Za-z0-9_.]*) continue ;; esac
        printf '%s\n' "$tp_pkg"
    done | sort -u
    return 0
}

foreground_via_dumpsys() {
    dumpsys activity activities 2>/dev/null | grep -E 'ResumedActivity' | head -n 3 | while read -r fv_line; do
        for fv_tok in $fv_line; do
            case "$fv_tok" in
                */*)
                    fv_p=${fv_tok%%/*}
                    case "$fv_p" in ''|.*|*[!A-Za-z0-9_.]*) continue ;; esac
                    case "$fv_p" in *.*) printf '%s' "$fv_p"; exit 0 ;; esac ;;
            esac
        done
    done
}

# 结果写入全局 FG / RESUMED_PKG / LAST_DUMP；必须直接调用（不可用 $(...) 包住）。
sample_foreground() {
    FG=
    sf_ok=1
    sf_pkgs=$(top_app_pkgs) || { sf_ok=0; sf_pkgs=; }
    if [ -n "$sf_pkgs" ]; then
        for sf_p in $sf_pkgs; do
            if is_game "$sf_p"; then FG=$sf_p; break; fi
        done
        if [ -z "$FG" ]; then
            for sf_p in $sf_pkgs; do
                if rule_for "$sf_p" >/dev/null 2>&1; then FG=$sf_p; break; fi
            done
        fi
        if [ -z "$FG" ] && [ -n "$LAST_FG" ]; then
            for sf_p in $sf_pkgs; do [ "$sf_p" = "$LAST_FG" ] && { FG=$sf_p; break; }; done
        fi
        if [ -z "$FG" ] && [ -n "$RESUMED_PKG" ]; then
            for sf_p in $sf_pkgs; do [ "$sf_p" = "$RESUMED_PKG" ] && { FG=$sf_p; break; }; done
        fi
        if [ -z "$FG" ]; then
            FG=$(printf '%s\n' "$sf_pkgs" | head -n 1)
        fi
    fi
    if [ "$sf_ok" = 0 ] || [ -z "$FG" ] || [ $((NOW - LAST_DUMP)) -ge 20 ] 2>/dev/null; then
        sf_r=$(foreground_via_dumpsys)
        LAST_DUMP=$NOW
        [ -n "$sf_r" ] && RESUMED_PKG=$sf_r
        if [ -z "$FG" ] && [ -n "$RESUMED_PKG" ]; then FG=$RESUMED_PKG; fi
    fi
    [ "$sf_ok" = 1 ] || TOP_OK=0
}

sample_load() {
    sl_line=$(grep '^cpu ' "$PROC/stat" 2>/dev/null | head -n 1)
    [ -n "$sl_line" ] || { printf '0'; return 0; }
    set -- $sl_line
    sl_i=2
    sl_busy=0
    sl_total=0
    while [ "$sl_i" -le 9 ]; do
        eval "sl_v=\${$sl_i}"
        case "$sl_v" in ''|*[!0-9]*) sl_v=0 ;; esac
        eval "sl_$sl_i=\$sl_v"
        sl_i=$((sl_i + 1))
    done
    sl_busy=$((sl_2 + sl_3 + sl_4 + sl_7 + sl_8 + sl_9))
    sl_total=$((sl_busy + sl_5 + sl_6))
    sl_prev=$(cat "$STATE/cpu_times" 2>/dev/null)
    printf '%s %s\n' "$sl_busy" "$sl_total" > "$STATE/cpu_times.tmp" 2>/dev/null &&
        mv -f "$STATE/cpu_times.tmp" "$STATE/cpu_times" 2>/dev/null
    case "$sl_prev" in ''|*[!0-9' ']*) printf '0'; return 0 ;; esac
    sl_pb=${sl_prev% *}
    sl_pt=${sl_prev#* }
    sl_db=$((sl_busy - sl_pb))
    sl_dt=$((sl_total - sl_pt))
    [ "$sl_db" -lt 0 ] && sl_db=0
    [ "$sl_dt" -le 0 ] && { printf '0'; return 0; }
    sl_load=$((sl_db * 100 / sl_dt))
    [ "$sl_load" -gt 100 ] && sl_load=100
    printf '%s' "$sl_load"
}

sample_temp() {
    st_max=0
    st_fb=0
    st_seen=0
    for st_z in "$SYSFS"/class/thermal/thermal_zone*; do
        [ -r "$st_z/type" ] && [ -r "$st_z/temp" ] || continue
        st_ty=$(cat "$st_z/type" 2>/dev/null)
        case "$st_ty" in
            *[Gg][Pp][Uu]*|*battery*|*BATTERY*|*charger*|*CHARGE*) continue ;;
        esac
        st_c=$(norm_temp "$(cat "$st_z/temp" 2>/dev/null)")
        [ "$st_c" -gt "$st_fb" ] && st_fb=$st_c
        case "$st_ty" in
            *cpu*|*CPU*|*soc*|*SOC*|*tsens*|*cluster*|*big*|*little*|*ap*|*mtkts*|*core*)
                [ "$st_c" -gt "$st_max" ] && st_max=$st_c
                st_seen=1 ;;
        esac
    done
    if [ "$st_max" -gt 0 ]; then
        printf '%s' "$st_max"
    elif [ "$st_seen" = 1 ]; then
        printf '%s' "$st_max"
    else
        printf '%s' "$st_fb"
    fi
}

# 结果写入全局 BATT_LEVEL / CHARGING / BTEMP。
sample_battery() {
    BATT_LEVEL=0
    CHARGING=0
    BTEMP=0
    sb_cap=$(cat "$SYSFS"/class/power_supply/battery/capacity 2>/dev/null)
    sb_st=$(cat "$SYSFS"/class/power_supply/battery/status 2>/dev/null)
    sb_t=$(cat "$SYSFS"/class/power_supply/battery/temp 2>/dev/null)
    case "$sb_cap" in ''|*[!0-9]*) sb_cap= ;; esac
    sb_st=$(printf '%s' "$sb_st" | tr -d '\r\n')
    if [ -z "$sb_cap" ] || [ -z "$sb_st" ]; then
        sb_d=$(dumpsys battery 2>/dev/null | tr -d '\r')
        if [ -z "$sb_cap" ]; then
            sb_cap=$(printf '%s\n' "$sb_d" | grep -E '^[[:space:]]*level:' | head -n 1 | tr -dc '0-9')
        fi
        if [ -z "$sb_st" ]; then
            sb_st=$(printf '%s\n' "$sb_d" | grep -E '^[[:space:]]*status:' | head -n 1 | cut -d: -f2)
        fi
    fi
    case "$sb_cap" in ''|*[!0-9]*) sb_cap=0 ;; esac
    [ "$sb_cap" -gt 100 ] && sb_cap=100
    BATT_LEVEL=$sb_cap
    case "$sb_st" in
        *Not*|*not*) CHARGING=0 ;;
        *Charging*|*Full*|*CHARGING*|*FULL*) CHARGING=1 ;;
        *) CHARGING=0 ;;
    esac
    if [ -n "$sb_t" ]; then
        BTEMP=$(norm_temp "$sb_t")
    fi
}

# ---------- 计数器状态 ----------
cnt_load() {
    ASLEEP_CNT=0 HI_CNT=0 MID_CNT=0 LOW_CNT=0 COOL=0 LEVEL=0 HOLD=0 APPLY_FAIL=0
    LAST_FG= LAST_SRC= BURST_PKG= BURST_UNTIL=0 BURST_MODE= RESUMED_PKG= LAST_DUMP=0 LAST_TICK=0 LAST_SCREEN=
    [ -f "$CNT" ] || return 0
    while IFS='=' read -r cl_k cl_v; do
        case "$cl_k" in
            asleep) ASLEEP_CNT=$cl_v ;;
            hi) HI_CNT=$cl_v ;;
            mid) MID_CNT=$cl_v ;;
            low) LOW_CNT=$cl_v ;;
            cool) COOL=$cl_v ;;
            level) LEVEL=$cl_v ;;
            hold) HOLD=$cl_v ;;
            fail) APPLY_FAIL=$cl_v ;;
            last_fg) LAST_FG=$cl_v ;;
            last_src) LAST_SRC=$cl_v ;;
            burst_pkg) BURST_PKG=$cl_v ;;
            burst_until) BURST_UNTIL=$cl_v ;;
            burst_mode) BURST_MODE=$cl_v ;;
            resumed) RESUMED_PKG=$cl_v ;;
            last_dump) LAST_DUMP=$cl_v ;;
            last_tick) LAST_TICK=$cl_v ;;
            last_screen) LAST_SCREEN=$cl_v ;;
        esac
    done < "$CNT"
    for cl_n in ASLEEP_CNT HI_CNT MID_CNT LOW_CNT COOL LEVEL HOLD APPLY_FAIL BURST_UNTIL LAST_DUMP LAST_TICK; do
        eval "cl_tmp=\$$cl_n"
        case "$cl_tmp" in ''|*[!0-9]*) eval "$cl_n=0" ;; esac
    done
}

cnt_save() {
    {
        printf 'asleep=%s\n' "$ASLEEP_CNT"
        printf 'hi=%s\n' "$HI_CNT"
        printf 'mid=%s\n' "$MID_CNT"
        printf 'low=%s\n' "$LOW_CNT"
        printf 'cool=%s\n' "$COOL"
        printf 'level=%s\n' "$LEVEL"
        printf 'hold=%s\n' "$HOLD"
        printf 'fail=%s\n' "$APPLY_FAIL"
        printf 'last_fg=%s\n' "$LAST_FG"
        printf 'last_src=%s\n' "$LAST_SRC"
        printf 'burst_pkg=%s\n' "$BURST_PKG"
        printf 'burst_until=%s\n' "$BURST_UNTIL"
        printf 'burst_mode=%s\n' "$BURST_MODE"
        printf 'resumed=%s\n' "$RESUMED_PKG"
        printf 'last_dump=%s\n' "$LAST_DUMP"
        printf 'last_tick=%s\n' "$LAST_TICK"
        printf 'last_screen=%s\n' "$LAST_SCREEN"
    } > "$CNT.tmp" 2>/dev/null && mv -f "$CNT.tmp" "$CNT" 2>/dev/null
    return 0
}

append_history() { # now load temp batt mode level
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "$6" >> "$HISTORY" 2>/dev/null
    lg_hn=$(wc -l < "$HISTORY" 2>/dev/null | tr -dc '0-9')
    case "$lg_hn" in ''|*[!0-9]*) return 0 ;; esac
    if [ "$lg_hn" -gt 240 ] 2>/dev/null; then
        tail -n 200 "$HISTORY" > "$HISTORY.tmp" 2>/dev/null &&
            cat "$HISTORY.tmp" > "$HISTORY" 2>/dev/null
        rm -f "$HISTORY.tmp" 2>/dev/null
    fi
    return 0
}

# ---------- 单拍决策 ----------
do_tick() {
    lg_ensure_dirs
    lock_acquire engine 15 || return 0
    NOW=$(now_epoch)
    case "$NOW" in ''|*[!0-9]*) NOW=0 ;; esac

    cnt_load

    TUNE_HI=$(tune_get load_hi)
    TUNE_MID=$(tune_get load_mid)
    TUNE_LOW=$(tune_get load_low)
    TUNE_IDLE=$(tune_get idle_ticks)
    TUNE_BATT=$(tune_get batt_low)
    TUNE_BURST=$(tune_get burst_sec)

    # ---- 采样 ----
    SCREEN=$(sample_screen)
    if [ "$SCREEN" = asleep ]; then
        ASLEEP_CNT=$((ASLEEP_CNT + 1))
        [ "$ASLEEP_CNT" -gt 99 ] && ASLEEP_CNT=99
    else
        ASLEEP_CNT=0
    fi
    LOAD=$(sample_load)
    TEMP=$(sample_temp)
    sample_battery
    TOP_OK=1
    sample_foreground

    if [ "$LOAD" -ge "$TUNE_HI" ] 2>/dev/null; then
        HI_CNT=$((HI_CNT + 1))
        [ "$HI_CNT" -gt 5 ] && HI_CNT=5
    else
        HI_CNT=0
    fi
    if [ "$LOAD" -ge "$TUNE_MID" ] 2>/dev/null; then
        MID_CNT=$((MID_CNT + 1))
        [ "$MID_CNT" -gt 5 ] && MID_CNT=5
    else
        MID_CNT=0
    fi
    if [ "$LOAD" -lt "$TUNE_LOW" ] 2>/dev/null; then
        LOW_CNT=$((LOW_CNT + 1))
        [ "$LOW_CNT" -gt 60 ] && LOW_CNT=60
    else
        LOW_CNT=0
    fi

    # ---- 启动爆发触发（前台变化时）----
    if [ "$SCREEN" = awake ] && [ -n "$FG" ] && [ "$FG" != "$LAST_FG" ] && flag_on burst; then
        if [ "$TUNE_BURST" -gt 0 ] 2>/dev/null; then
            bt_base=
            bt_rule=$(rule_for "$FG" 2>/dev/null)
            if valid_mode "$bt_rule"; then
                bt_base=$bt_rule
            elif is_game "$FG"; then
                bt_base=fast
            fi
            if valid_mode "$bt_base"; then
                bt_rank=$(mode_rank "$bt_base")
                if [ "$bt_rank" -ge 2 ] && [ "$bt_rank" -lt 4 ]; then
                    if [ "$bt_rank" -eq 2 ]; then bt_mode=fast; else bt_mode=crazy; fi
                    BURST_PKG=$FG
                    BURST_MODE=$bt_mode
                    BURST_UNTIL=$((NOW + TUNE_BURST))
                    lg_log info "$TICK_TAG" "启动爆发：$FG 先用 $(mode_cn "$bt_mode") ${TUNE_BURST} 秒（基础 $(mode_cn "$bt_base")）"
                fi
            fi
        fi
    fi
    if [ -n "$BURST_PKG" ] && { [ "$FG" != "$BURST_PKG" ] || [ "$SCREEN" != awake ] || [ "$NOW" -ge "$BURST_UNTIL" ]; }; then
        if [ "$FG" != "$BURST_PKG" ]; then
            BURST_PKG=
            BURST_MODE=
            BURST_UNTIL=0
        fi
    fi

    # ---- 目标档位 ----
    WANT=
    REASON=
    SRC=
    if [ "$ASLEEP_CNT" -ge 3 ]; then
        WANT=$(conf_get screen_off_mode powersave)
        valid_mode "$WANT" || WANT=powersave
        SRC=sleep
        REASON="熄屏规则"
    else
        if [ -n "$FG" ]; then
            tk_rule=$(rule_for "$FG" 2>/dev/null)
            if valid_mode "$tk_rule"; then
                WANT=$tk_rule
                SRC=rule
                REASON="分应用规则($FG)"
            elif is_game "$FG"; then
                WANT=fast
                SRC=game
                REASON="游戏默认($FG)"
            fi
        fi
        if [ -z "$WANT" ]; then
            if flag_on auto; then
                if [ "$HI_CNT" -ge 2 ]; then
                    WANT=fast
                elif [ "$MID_CNT" -ge 1 ]; then
                    WANT=performance
                elif [ "$LOW_CNT" -ge "$TUNE_IDLE" ] 2>/dev/null; then
                    WANT=balance
                else
                    WANT=performance
                fi
                SRC=auto
                REASON="自动调频(负载 ${LOAD}%)"
            else
                WANT=$(conf_get manual_mode performance)
                valid_mode "$WANT" || WANT=performance
                SRC=manual
                REASON="手动锁定"
            fi
        fi
        # 低电量守护：显式分应用规则优先；非充电且 ≤ 阈值时压到省电
        if flag_on battery_guard && [ "$CHARGING" != 1 ] && [ "$BATT_LEVEL" -gt 0 ] 2>/dev/null && [ "$BATT_LEVEL" -le "$TUNE_BATT" ] 2>/dev/null && [ "$SRC" != rule ]; then
            WANT=powersave
            SRC=battery
            REASON="低电量守护(${BATT_LEVEL}%)"
        fi
        # 启动爆发：只在游戏默认 / 性能向分应用规则上生效，取比基础档高一档
        if [ -n "$BURST_PKG" ] && [ "$FG" = "$BURST_PKG" ] && [ "$SCREEN" = awake ] && [ "$NOW" -lt "$BURST_UNTIL" ] 2>/dev/null; then
            if [ "$SRC" = game ] || [ "$SRC" = rule ]; then
                if [ "$(mode_rank "$BURST_MODE")" -gt "$(mode_rank "$WANT")" ] 2>/dev/null; then
                    WANT=$BURST_MODE
                    REASON="$REASON → 启动爆发"
                fi
            fi
        fi
    fi

    # ---- 温控闸门 ----
    CUR=$(cat "$STATE/cur_mode" 2>/dev/null)
    valid_mode "$CUR" || CUR=
    OLD_PCT=$(cat "$STATE/applied_pct" 2>/dev/null)
    case "$OLD_PCT" in ''|*[!0-9]*) OLD_PCT=100 ;; esac
    if [ -n "$CUR" ] && [ "$CUR" != "$WANT" ]; then
        LEVEL=0
        COOL=0
    fi
    if flag_on thermal_guard && [ "$TEMP" -gt 0 ] 2>/dev/null; then
        # 温度墙：自定义阈值仅作用于性能系（性能 / 极速 / 狂暴）；均衡 / 省电保持内置阈值
        tk_custom=0
        case "$WANT" in performance|fast|crazy) tempwall_on && tk_custom=1 ;; esac
        if [ "$tk_custom" = 1 ]; then
            tk_tgt=$(tempwall_target "$TEMP")
        else
            tk_tgt=$(target_level "$WANT" "$TEMP")
        fi
        if [ "$tk_tgt" -gt "$LEVEL" ] 2>/dev/null; then
            if [ "$TEMP" -ge 90 ] 2>/dev/null; then
                LEVEL=$((LEVEL + 2))
            else
                LEVEL=$((LEVEL + 1))
            fi
            [ "$LEVEL" -gt 4 ] && LEVEL=4
            COOL=0
        elif [ "$tk_tgt" -lt "$LEVEL" ] 2>/dev/null; then
            if [ "$tk_custom" = 1 ]; then
                tk_trig=$(tempwall_trigger "$LEVEL")
            else
                tk_trig=$(level_trigger "$WANT" "$LEVEL")
            fi
            if [ "$TEMP" -le $((tk_trig - 3)) ] 2>/dev/null; then
                COOL=$((COOL + 1))
                if [ "$COOL" -ge 3 ]; then
                    LEVEL=$((LEVEL - 1))
                    [ "$LEVEL" -lt 0 ] && LEVEL=0
                    COOL=0
                fi
            else
                COOL=0
            fi
        else
            COOL=0
        fi
    else
        LEVEL=0
        COOL=0
    fi
    if [ "$LEVEL" -gt 0 ] 2>/dev/null; then
        PCT=$(level_pct "$WANT" "$LEVEL")
    else
        PCT=100
    fi

    # ---- 小米 mi_thermald CPU 限频接管（K90 等 HyperOS：thermal_message/cpu_limits → freq_qos） ----
    MIT_CHANGED=0
    if [ -f "$MIT_SCRIPT" ]; then
        MIT_RES=$(sh "$MIT_SCRIPT" tick "$TEMP" 2>/dev/null)
        case "$MIT_RES" in
            engaged) MIT_CHANGED=1 ;;
        esac
    fi

    # ---- 应用 ----
    NEED_APPLY=0
    # OPLUS CFB 看护：系统每次亮屏 / 唤醒都会重新启用 cpufreq_bouncing，本拍重新关闭并强制重写上限
    cfb_prepare
    if [ $? -eq 2 ]; then NEED_APPLY=1; fi
    # 小米限频组件看护：仅当此前已接管过（state/mi_active）时，系统重新打开 migt / FEAS 后本拍重关并强制重写上限
    mi_guard
    if [ $? -eq 2 ]; then NEED_APPLY=1; fi
    if [ "$MIT_CHANGED" = 1 ]; then NEED_APPLY=1; fi
    if [ -z "$CUR" ] || [ "$WANT" != "$CUR" ] || [ "$PCT" != "$OLD_PCT" ]; then
        NEED_APPLY=1
    fi
    # 自动调频的档位抖动保护：只有连续两次都由 auto 决策时才等待两拍
    if [ "$NEED_APPLY" = 1 ] && [ -n "$CUR" ] && [ "$WANT" != "$CUR" ] &&
       [ "$SRC" = auto ] && [ "$LAST_SRC" = auto ] && [ "$HOLD" -gt 0 ] 2>/dev/null; then
        NEED_APPLY=0
        HOLD=$((HOLD - 1))
    fi

    if [ "$NEED_APPLY" = 0 ] && [ "$WANT" = "$CUR" ] && [ "$HOLD" -gt 0 ] 2>/dev/null; then
        HOLD=0
    fi
    APPLY_OK=1
    if [ "$NEED_APPLY" = 1 ]; then
        APPLY_OK=0
        if sh "$CPU_POLICY" apply "$WANT" "$PCT" >/dev/null 2>&1; then
            APPLY_OK=1
            APPLY_FAIL=0
            if [ "$WANT" != "$CUR" ]; then
                if [ -n "$CUR" ]; then
                    lg_log info "$TICK_TAG" "模式切换 $CUR -> $WANT（${REASON}；前台 ${FG:-无}，负载 ${LOAD}%，温度 ${TEMP}℃，温控 L${LEVEL}）"
                else
                    lg_log info "$TICK_TAG" "引擎启动：应用 $WANT（${REASON}；前台 ${FG:-无}，温度 ${TEMP}℃，温控 L${LEVEL}）"
                fi
                [ -f "$GPU_SCRIPT" ] && sh "$GPU_SCRIPT" "$WANT" >/dev/null 2>&1
                if [ "$SRC" = auto ] && [ "$LAST_SRC" = auto ]; then
                    HOLD=2
                else
                    HOLD=0
                fi
            elif [ "$PCT" != "$OLD_PCT" ]; then
                lg_log info "$TICK_TAG" "温控档位 L${LEVEL}：$WANT 上限系数 ${PCT}%（温度 ${TEMP}℃）"
            fi
            CUR=$WANT
        else
            APPLY_FAIL=$((APPLY_FAIL + 1))
            if [ "$APPLY_FAIL" -eq 1 ] || [ $((APPLY_FAIL % 20)) -eq 0 ]; then
                lg_log warn "$TICK_TAG" "cpu_policy 应用 $WANT（${PCT}%）失败（连续 ${APPLY_FAIL} 次）"
            fi
        fi
    fi

    # ---- 扩展：线程调度（前台关键线程绑核）与屏幕刷新率（亮屏边沿补写）----
    if [ "$ASLEEP_CNT" -ge 3 ]; then ETSCR=asleep; else ETSCR=awake; fi
    if flag_on threads && [ -f "$THREADS_SCRIPT" ]; then
        sh "$THREADS_SCRIPT" tick "$ETSCR" "${FG:-none}" "$NOW" "$ASLEEP_CNT" >/dev/null 2>&1
    fi
    if [ "$ETSCR" = awake ] && [ "$LAST_SCREEN" != awake ] && flag_on display_oc && [ -f "$DISPLAY_SCRIPT" ]; then
        sh "$DISPLAY_SCRIPT" ensure >/dev/null 2>&1
    fi
    LAST_SCREEN=$ETSCR

    LAST_FG=$FG
    LAST_SRC=$SRC
    LAST_TICK=$NOW
    printf '%s\n' "$NOW" > "$STATE/heartbeat" 2>/dev/null
    printf '%s\n' "$WANT" > "$STATE/want_mode" 2>/dev/null
    printf '%s\n' "$LEVEL" > "$STATE/thermal_level" 2>/dev/null
    printf '%s\n' "${FG:-none}" > "$STATE/fg_pkg" 2>/dev/null
    # live：快照命令直接读这一行，避免每次轮询重复采样 /proc/stat 与热区。
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$LOAD" "$TEMP" "$BATT_LEVEL" "$CHARGING" "$SCREEN" "${FG:-none}" "$LEVEL" "$WANT" "$NOW" "$BTEMP" \
        > "$STATE/live.tmp" 2>/dev/null && mv -f "$STATE/live.tmp" "$STATE/live" 2>/dev/null
    append_history "$NOW" "$LOAD" "$TEMP" "$BATT_LEVEL" "$WANT" "$LEVEL"
    cnt_save
    lock_release engine
    [ "$APPLY_OK" = 1 ] && return 0 || return 1
}

# ---------- 守护循环 / 进程管理 ----------
run_loop() {
    lg_ensure_dirs
    rl_old=$(cat "$PIDFILE" 2>/dev/null)
    case "$rl_old" in
        ''|*[!0-9]*) ;;
        *)
            if [ "$rl_old" != "$$" ] && kill -0 "$rl_old" 2>/dev/null; then
                exit 0
            fi
            ;;
    esac
    printf '%s\n' "$$" > "$PIDFILE" 2>/dev/null
    trap 'rm -f "$PIDFILE" 2>/dev/null; [ -f "$MIT_SCRIPT" ] && sh "$MIT_SCRIPT" cleanup >/dev/null 2>&1; exit 0' TERM INT
    while :; do
        [ -f "$MODDIR/disable" ] && break
        [ -f "$MODDIR/remove" ] && break
        do_tick >/dev/null 2>&1
        sleep "${LG_LOOP_SLEEP:-3}"
    done
    rm -f "$PIDFILE" 2>/dev/null
    [ -f "$MIT_SCRIPT" ] && sh "$MIT_SCRIPT" cleanup >/dev/null 2>&1
    exit 0
}

do_start() {
    lg_ensure_dirs
    ds_keep=
    if [ -f "$PIDFILE" ]; then
        ds_old=$(cat "$PIDFILE" 2>/dev/null)
        case "$ds_old" in
            ''|*[!0-9]*) ;;
            *)
                if kill -0 "$ds_old" 2>/dev/null; then ds_keep=$ds_old; fi
                ;;
        esac
    fi
    # 兜底清理未被 PIDFILE 记录（或 PIDFILE 已被覆盖）的旧 loop：重复运行 service.sh / 升级模块后可能遗留多个决策引擎
    for ds_d in /proc/[0-9]*; do
        ds_pid=${ds_d#/proc/}
        [ "$ds_pid" = "$$" ] && continue
        [ -n "$ds_keep" ] && [ "$ds_pid" = "$ds_keep" ] && continue
        ds_cmd=$(tr '\0' ' ' < "$ds_d/cmdline" 2>/dev/null)
        case "$ds_cmd" in
            *"$MODDIR/script/engine.sh loop"*|*"/data/adb/modules/liuguang_perf/script/engine.sh loop"*)
                kill "$ds_pid" 2>/dev/null ;;
        esac
    done
    [ -n "$ds_keep" ] && return 0
    rm -f "$PIDFILE" 2>/dev/null
    ( cd "$RUNTIME" 2>/dev/null || cd /; nohup sh "$0" loop >/dev/null 2>&1 & )
    return 0
}

do_stop() {
    if [ -f "$PIDFILE" ]; then
        ds_old=$(cat "$PIDFILE" 2>/dev/null)
        case "$ds_old" in
            ''|*[!0-9]*) ;;
            *)
                kill "$ds_old" 2>/dev/null
                ds_i=0
                while kill -0 "$ds_old" 2>/dev/null && [ "$ds_i" -lt 5 ]; do
                    sleep 1
                    ds_i=$((ds_i + 1))
                done
                kill -9 "$ds_old" 2>/dev/null
                ;;
        esac
        rm -f "$PIDFILE" 2>/dev/null
    fi
    return 0
}

do_status() {
    ds_pid=$(cat "$PIDFILE" 2>/dev/null)
    ds_state=stopped
    if [ -n "$ds_pid" ] && [ "$ds_pid" != "$$" ] && kill -0 "$ds_pid" 2>/dev/null; then
        ds_state=running
    fi
    printf 'engine\t%s\n' "$ds_state"
    printf 'pid\t%s\n' "${ds_pid:-0}"
    printf 'heartbeat\t%s\n' "$(cat "$STATE/heartbeat" 2>/dev/null || printf 0)"
}

case "$1" in
    tick) do_tick ;;
    loop) run_loop ;;
    start) do_start ;;
    stop) do_stop ;;
    status) do_status ;;
    *) printf 'usage: %s tick|loop|start|stop|status\n' "$0" >&2; exit 1 ;;
esac

#!/system/bin/sh
# 流光 · 性能调度 —— 控制后端（WebUI 与命令行共用）
#
# 输出约定（纯文本、可选制表符 / 竖线分隔，前端 core.js 解析）：
#   status     key<TAB>value
#   snapshot   s|k=v|...  + c|policy|cur|min|max|hwmax|nr
#   history    h<TAB>ts<TAB>load<TAB>temp<TAB>batt<TAB>mode<TAB>level
#   rules      r<TAB>pkg<TAB>mode<TAB>label
#   games      g<TAB>pkg<TAB>name<TAB>builtin|custom
#   installed  i<TAB>pkg<TAB>label
#   caps       cap<TAB>mode<TAB>cluster<TAB>mhz<TAB>typical_mhz 或 gen<TAB>mode<TAB>pct
#   tunables   t<TAB>key<TAB>value
#   diag       d<TAB>ok|warn|fail<TAB>item<TAB>detail
#   logs       l<TAB>time<TAB>level<TAB>tag<TAB>message
#   device     kv<TAB>section<TAB>label<TAB>value
# 写操作成功打印 ok<TAB>...，失败写 stderr 并以非 0 退出。

. "$(dirname "$0")/common.sh"

ENGINE=$LG_MODDIR/script/engine.sh
CPU_POLICY=$LG_MODDIR/script/cpu_policy.sh
THREADS_SCRIPT=$LG_MODDIR/script/threads.sh
DISPLAY_SCRIPT=$LG_MODDIR/script/display.sh
TABLE=$LG_MODDIR/soc_profiles.tsv
INDEX=$LG_MODDIR/soc_index.tsv
ALIAS=$LG_MODDIR/soc_alias.tsv
GAME_LIST=$LG_MODDIR/game.list
PERAPP=$CONF/perapp.conf
CUSTOM=$CONF/custom_games.conf
BOOTCAP=$STATE/boot_caps.tsv

VERSION=$(grep '^version=' "$LG_MODDIR/module.prop" 2>/dev/null | head -n 1 | cut -d= -f2)
[ -n "$VERSION" ] || VERSION=v0.0.0

fail() {
    printf 'control: %s\n' "$*" >&2
    lg_log error control "$*"
    exit 1
}

state_kv_get() { # file key
    [ -f "$1" ] || return 0
    sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1
}

# ---------- 默认配置 ----------
ensure_defaults() {
    lg_ensure_dirs || return 1
    for k in enabled auto burst battery_guard thermal_guard; do
        [ -f "$CONF/$k" ] || conf_set "$k" on
    done
    [ -f "$CONF/threads" ] || conf_set threads off
    [ -f "$CONF/threads_strategy" ] || conf_set threads_strategy smart
    [ -f "$CONF/tempwall" ] || conf_set tempwall off
    [ -f "$CONF/tempwall.conf" ] || tempwall_write_all "$(tempwall_default l1)" "$(tempwall_default l2)" "$(tempwall_default l3)" "$(tempwall_default l4)"
    [ -f "$CONF/display_oc" ] || conf_set display_oc off
    [ -f "$CONF/display_hz" ] || conf_set display_hz auto
    [ -f "$CONF/display_pin" ] || conf_set display_pin on
    [ -f "$CONF/display_sf" ] || conf_set display_sf off
    [ -f "$CONF/manual_mode" ] || conf_set manual_mode performance
    [ -f "$CONF/screen_off_mode" ] || conf_set screen_off_mode powersave
    [ -f "$CONF/cfb_unlock" ] || conf_set cfb_unlock on
    [ -f "$CONF/mi_unlock" ] || conf_set mi_unlock on
    if [ ! -f "$CONF/tunables.conf" ]; then
        tune_write_all "$(tune_default load_hi)" "$(tune_default load_mid)" "$(tune_default load_low)" \
            "$(tune_default idle_ticks)" "$(tune_default batt_low)" "$(tune_default burst_sec)"
    fi
    if [ ! -f "$PERAPP" ]; then
        printf '# 流光 · 性能调度 分应用规则\n# 格式：包名<TAB>模式<TAB>显示名（可选）；留空显示名时自动匹配游戏名单\n' > "$PERAPP"
        chmod 0600 "$PERAPP" 2>/dev/null
    fi
    if [ ! -f "$CUSTOM" ]; then
        printf '# 手动添加的游戏名单（包名<TAB>显示名），按游戏默认规则调度\n' > "$CUSTOM"
        chmod 0600 "$CUSTOM" 2>/dev/null
    fi
    return 0
}

# ---------- 查询辅助 ----------
game_builtin_name() {
    gbn=$1
    [ -f "$GAME_LIST" ] || return 1
    while IFS="$TAB" read -r gbn_p gbn_n; do
        case "$gbn_p" in ''|\#*) continue ;; esac
        if [ "$gbn_p" = "$gbn" ]; then printf '%s' "$gbn_n"; return 0; fi
    done < "$GAME_LIST"
    return 1
}

lookup_label() {
    ll=$1
    ll_v=
    ll_v=$(game_builtin_name "$ll" 2>/dev/null) || ll_v=
    if [ -z "$ll_v" ] && [ -f "$CUSTOM" ]; then
        while IFS="$TAB" read -r ll_p ll_n; do
            case "$ll_p" in ''|\#*) continue ;; esac
            if [ "$ll_p" = "$ll" ]; then ll_v=$ll_n; break; fi
        done < "$CUSTOM"
    fi
    if [ -z "$ll_v" ] && [ -f "$PERAPP" ]; then
        while IFS="$TAB" read -r ll_p ll_m ll_n; do
            case "$ll_p" in ''|\#*) continue ;; esac
            if [ "$ll_p" = "$ll" ] && [ -n "$ll_n" ]; then ll_v=$ll_n; break; fi
        done < "$PERAPP"
    fi
    printf '%s' "$ll_v"
}

engine_running() {
    er_pid=$(cat "$RUN/engine.pid" 2>/dev/null)
    case "$er_pid" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$er_pid" 2>/dev/null
}

current_mode() {
    cm_v=$(cat "$STATE/cur_mode" 2>/dev/null)
    if valid_mode "$cm_v"; then
        printf '%s' "$cm_v"
    else
        cm_m=$(conf_get manual_mode performance)
        valid_mode "$cm_m" || cm_m=performance
        printf '%s' "$cm_m"
    fi
}

# ---------- init ----------
cmd_init() {
    ensure_defaults || fail "无法创建运行时目录 $RUNTIME"
    sh "$CPU_POLICY" snapshot >/dev/null 2>&1
    sh "$DISPLAY_SCRIPT" detect >/dev/null 2>&1 || :
    di=$(detect_soc)
    di_soc=${di%%"$TAB"*}
    di_src=${di#*"$TAB"}
    di_sig=$(soc_build_sig)
    conf_set soc "$di_soc"
    conf_set soc_source "$di_src"
    if [ -n "$di_sig" ]; then conf_set soc_sig "$di_sig"; else rm -f "$CONF/soc_sig" 2>/dev/null; fi
    di_rows=$(profile_rows "$di_soc")
    di_strat=$(soc_served_strategy "$di_soc" "$di_sig")
    lg_log info boot "初始化完成：SoC=${di_soc}（${di_src}），策略表 ${di_rows} 行，策略 ${di_strat}"
    printf 'soc\t%s\nsource\t%s\nrows\t%s\nstrategy\t%s\n' "$di_soc" "$di_src" "$di_rows" "$di_strat"
}

# 重新识别 SoC / 运行期 cpufreq policy 并立即按当前配置应用一次
cmd_redetect() {
    ensure_defaults || fail "无法创建运行时目录 $RUNTIME"
    rd_det=$(detect_soc)
    rd_soc=${rd_det%%"$TAB"*}
    rd_src=${rd_det#*"$TAB"}
    rd_sig=$(soc_build_sig)
    conf_set soc "$rd_soc"
    conf_set soc_source "$rd_src"
    if [ -n "$rd_sig" ]; then conf_set soc_sig "$rd_sig"; else rm -f "$CONF/soc_sig" 2>/dev/null; fi
    rd_rows=$(profile_rows "$rd_soc")
    rd_strat=$(soc_served_strategy "$rd_soc" "$rd_sig")
    lg_log info boot "重新识别 SoC=${rd_soc}（${rd_src}），策略表 ${rd_rows} 行，策略 ${rd_strat}"
    if flag_on enabled; then
        sh "$ENGINE" tick >/dev/null 2>&1 || :
    fi
    printf 'ok\tredetect\t%s\t%s\t%s\t%s\n' "$rd_soc" "$rd_src" "$rd_strat" "$rd_rows"
}

# ---------- status ----------
cmd_status() {
    cs_soc=$(conf_get soc __generic__)
    cs_src=$(conf_get soc_source generic)
    cs_rows=$(profile_rows "$cs_soc")
    cs_mode=$(current_mode)
    cs_daemon=stopped
    engine_running && cs_daemon=running
    cs_want=$(cat "$STATE/want_mode" 2>/dev/null)
    [ -n "$cs_want" ] || cs_want=$cs_mode
    cs_pct=$(cat "$STATE/applied_pct" 2>/dev/null)
    [ -n "$cs_pct" ] || cs_pct=100
    cs_lvl=$(cat "$STATE/thermal_level" 2>/dev/null)
    [ -n "$cs_lvl" ] || cs_lvl=0
    printf 'version\t%s\n' "$VERSION"
    printf 'soc\t%s\n' "$cs_soc"
    printf 'soc_source\t%s\n' "$cs_src"
    printf 'profile_rows\t%s\n' "$cs_rows"
    cs_plist=$(soc_probe_policies)
    cs_pn=0
    cs_sig=
    while IFS="$TAB" read -r cs_fc cs_pp cs_pnr cs_phw cs_pcs; do
        [ -n "$cs_fc" ] || continue
        cs_pn=$((cs_pn + 1))
        cs_sig="$cs_sig$cs_pnr:$cs_phw:"
    done <<EOF
$cs_plist
EOF
    [ -n "$cs_sig" ] || cs_sig=$(conf_get soc_sig '')
    cs_strat=$(soc_served_strategy "$cs_soc" "$cs_sig")
    printf 'soc_strategy\t%s\n' "$cs_strat"
    printf 'soc_topology\t%s\n' "$cs_sig"
    printf 'policy_count\t%s\n' "$cs_pn"
    printf 'daemon\t%s\n' "$cs_daemon"
    printf 'enabled\t%s\n' "$(conf_get enabled on)"
    printf 'mode\t%s\n' "$cs_mode"
    printf 'want\t%s\n' "$cs_want"
    printf 'applied_pct\t%s\n' "$cs_pct"
    printf 'thermal_level\t%s\n' "$cs_lvl"
    printf 'auto\t%s\n' "$(conf_get auto on)"
    printf 'burst\t%s\n' "$(conf_get burst on)"
    printf 'battery_guard\t%s\n' "$(conf_get battery_guard on)"
    printf 'thermal_guard\t%s\n' "$(conf_get thermal_guard on)"
    printf 'manual_mode\t%s\n' "$(conf_get manual_mode performance)"
    printf 'screen_off_mode\t%s\n' "$(conf_get screen_off_mode powersave)"
    cs_thr_pkg=- cs_thr_bound=0
    if [ -f "$STATE/thread_info" ]; then
        IFS="$TAB" read -r cs_thr_pkg cs_thr_strat cs_thr_bound cs_thr_ts < "$STATE/thread_info" 2>/dev/null
    fi
    [ -n "$cs_thr_pkg" ] || cs_thr_pkg=-
    case "$cs_thr_bound" in ''|*[!0-9]*) cs_thr_bound=0 ;; esac
    printf 'threads\t%s\n' "$(conf_get threads off)"
    printf 'threads_strategy\t%s\n' "$(conf_get threads_strategy smart)"
    printf 'threads_bound\t%s\n' "$cs_thr_bound"
    printf 'threads_pkg\t%s\n' "$cs_thr_pkg"
    printf 'threads_supported\t%s\n' "$(command -v taskset >/dev/null 2>&1 && printf 1 || printf 0)"
    printf 'tempwall\t%s\n' "$(conf_get tempwall off)"
    printf 'tempwall_l1\t%s\n' "$(tempwall_val l1)"
    printf 'tempwall_l2\t%s\n' "$(tempwall_val l2)"
    printf 'tempwall_l3\t%s\n' "$(tempwall_val l3)"
    printf 'tempwall_l4\t%s\n' "$(tempwall_val l4)"
    printf 'cfb_unlock\t%s\n' "$(conf_get cfb_unlock on)"
    printf 'cfb_present\t%s\n' "$(cfb_present && printf 1 || printf 0)"
    printf 'cfb_state\t%s\n' "$(cfb_read)"
    printf 'mi_unlock\t%s\n' "$(conf_get mi_unlock on)"
    printf 'mi_present\t%s\n' "$(mi_present && printf 1 || printf 0)"
    printf 'mi_migt\t%s\n' "$(mi_migt_present && printf 1 || printf 0)"
    printf 'mi_perfmgr\t%s\n' "$(mi_perfmgr_present && printf 1 || printf 0)"
    printf 'mi_pf_state\t%s\n' "$(mi_perfmgr_present && mi_read_raw "$(mi_perfmgr_node)" || printf '')"
    printf 'mi_active\t%s\n' "$(mi_active && printf 1 || printf 0)"
    printf 'mi_thermal_present\t%s\n' "$([ -e "$SYSFS/class/thermal/thermal_message/cpu_limits" ] && printf 1 || printf 0)"
    printf 'mi_thermal_state\t%s\n' "$(cat "$STATE/mi_thermal_state" 2>/dev/null || printf off)"
    printf 'display_oc\t%s\n' "$(conf_get display_oc off)"
    printf 'display_hz\t%s\n' "$(conf_get display_hz auto)"
    printf 'display_pin\t%s\n' "$(conf_get display_pin on)"
    printf 'display_sf\t%s\n' "$(conf_get display_sf off)"
    printf 'display_modes\t%s\n' "$(cat "$STATE/display_modes" 2>/dev/null)"
    printf 'display_stock_max\t%s\n' "$(state_kv_get "$STATE/display_info" stock)"
    printf 'display_target\t%s\n' "$(state_kv_get "$STATE/display_info" target)"
    printf 'display_peak\t%s\n' "$(state_kv_get "$STATE/display_info" peak)"
    printf 'display_min\t%s\n' "$(state_kv_get "$STATE/display_info" min)"
    printf 'display_oc_now\t%s\n' "$(state_kv_get "$STATE/display_info" oc)"
    printf 'display_sf_state\t%s\n' "$(state_kv_get "$STATE/display_info" sf)"
    printf 'heartbeat\t%s\n' "$(cat "$STATE/heartbeat" 2>/dev/null || printf 0)"
    printf 'now\t%s\n' "$(now_epoch)"
}

# ---------- snapshot ----------
cmd_snapshot() {
    sn_mode=$(current_mode)
    sn_want=$sn_mode sn_fg=none sn_screen=awake sn_load=0 sn_temp=0 sn_batt=0 sn_charging=0 sn_level=0 sn_btemp=0 sn_ts=0
    if [ -f "$STATE/live" ]; then
        IFS="$TAB" read -r sn_load sn_temp sn_batt sn_charging sn_screen sn_fg sn_level sn_want sn_ts sn_btemp < "$STATE/live" 2>/dev/null
    fi
    valid_mode "$sn_want" || sn_want=$sn_mode
    sn_daemon=stopped
    engine_running && sn_daemon=running
    printf 's|mode=%s|want=%s|fg=%s|screen=%s|load=%s|temp=%s|batt=%s|charging=%s|level=%s|btemp=%s|daemon=%s\n' \
        "$sn_mode" "$sn_want" "$sn_fg" "$sn_screen" "$sn_load" "$sn_temp" "$sn_batt" "$sn_charging" "$sn_level" "$sn_btemp" "$sn_daemon"
    for sn_p in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
        [ -d "$sn_p" ] || continue
        sn_cur=$(cat "$sn_p/scaling_cur_freq" 2>/dev/null)
        sn_min=$(cat "$sn_p/scaling_min_freq" 2>/dev/null)
        sn_max=$(cpu_max_read "$sn_p/scaling_max_freq")
        sn_hw=$(cat "$sn_p/cpuinfo_max_freq" 2>/dev/null)
        sn_nr=0
        for sn_c in $(cat "$sn_p/related_cpus" 2>/dev/null); do
            case "$sn_c" in ''|*[!0-9]*) continue ;; esac
            sn_nr=$((sn_nr + 1))
        done
        [ "$sn_nr" -le 0 ] && sn_nr=1
        case "$sn_cur" in ''|*[!0-9]*) sn_cur=0 ;; esac
        case "$sn_min" in ''|*[!0-9]*) sn_min=0 ;; esac
        case "$sn_max" in ''|*[!0-9]*) sn_max=0 ;; esac
        case "$sn_hw" in ''|*[!0-9]*) sn_hw=0 ;; esac
        printf 'c|%s|%s|%s|%s|%s|%s\n' "${sn_p##*/}" "$sn_cur" "$sn_min" "$sn_max" "$sn_hw" "$sn_nr"
    done
}

cmd_history() {
    ch_n=${1:-180}
    valid_uint "$ch_n" || ch_n=180
    [ "$ch_n" -le 240 ] || ch_n=240
    [ -f "$HISTORY" ] || return 0
    tail -n "$ch_n" "$HISTORY" 2>/dev/null | while IFS="$TAB" read -r ch_ts ch_load ch_temp ch_batt ch_mode ch_lvl; do
        [ -n "$ch_ts" ] || continue
        printf 'h\t%s\t%s\t%s\t%s\t%s\t%s\n' "$ch_ts" "$ch_load" "$ch_temp" "$ch_batt" "$ch_mode" "$ch_lvl"
    done
}

# ---------- 写操作 ----------
run_tick_quiet() {
    flag_on enabled || return 0
    sh "$ENGINE" tick >/dev/null 2>&1
}
require_enabled() {
    flag_on enabled || fail "调度服务已暂停，请先在总览页开启「调度服务」"
}

cmd_mode() {
    cm_m=$1
    valid_mode "$cm_m" || fail "无效模式：${cm_m:-空}"
    require_enabled
    conf_set manual_mode "$cm_m" || fail "写入 manual_mode 失败"
    conf_set auto off || fail "写入 auto 失败"
    lg_log info control "手动锁定模式 ${cm_m}（自动调频关闭）"
    if sh "$ENGINE" tick >/dev/null 2>&1; then
        printf 'ok\tmode\t%s\n' "$cm_m"
    else
        fail "已保存模式 ${cm_m}，但 CPU 策略应用失败，请查看诊断与日志"
    fi
}

cmd_screen_off() {
    cso_m=$1
    case "$cso_m" in
        powersave|balance|performance) ;;
        *) fail "熄屏规则仅支持 powersave / balance / performance" ;;
    esac
    conf_set screen_off_mode "$cso_m" || fail "写入 screen_off_mode 失败"
    lg_log info control "熄屏规则 $cso_m"
    run_tick_quiet
    printf 'ok\tscreen_off\t%s\n' "$cso_m"
}

cmd_auto() {
    case "$1" in
        on)
            conf_set auto on || fail "写入 auto 失败"
            lg_log info control "自动调频已开启"
            run_tick_quiet
            printf 'ok\tauto\ton\n' ;;
        off)
            ca_cur=$(current_mode)
            conf_set manual_mode "$ca_cur" || fail "写入 manual_mode 失败"
            conf_set auto off || fail "写入 auto 失败"
            lg_log info control "自动调频已关闭，保持当前模式 $(mode_cn "$ca_cur")"
            printf 'ok\tauto\toff\n' ;;
        *) fail "usage: auto on|off" ;;
    esac
}

cmd_set() {
    cs_k=$1
    cs_v=$2
    case "$cs_k" in burst|battery_guard|thermal_guard|threads|display_oc|display_pin|tempwall|cfb_unlock|mi_unlock) ;; *) fail "未知开关：${cs_k:-空}" ;; esac
    case "$cs_v" in on|off) ;; *) fail "开关值只能是 on/off" ;; esac
    conf_set "$cs_k" "$cs_v" || fail "写入 $cs_k 失败"
    case "$cs_k" in
        threads)
            if [ "$cs_v" = off ]; then sh "$THREADS_SCRIPT" clear >/dev/null 2>&1 || :; fi
            run_tick_quiet ;;
        display_oc)
            if [ "$cs_v" = on ]; then
                if ! sh "$DISPLAY_SCRIPT" apply >/dev/null 2>&1; then
                    conf_set display_oc off
                    lg_log warn control "开启屏幕超频失败：无法写入刷新率设置"
                    fail "开启屏幕超频失败：无法写入刷新率设置（请查看诊断与日志）"
                fi
            else
                sh "$DISPLAY_SCRIPT" restore >/dev/null 2>&1 || :
            fi ;;
        display_pin)
            if flag_on display_oc; then sh "$DISPLAY_SCRIPT" apply >/dev/null 2>&1 || :; fi ;;
        cfb_unlock)
            if [ "$cs_v" = off ]; then
                cfb_restore
            fi
            run_tick_quiet ;;
        mi_unlock)
            if [ "$cs_v" = off ]; then
                mi_restore
            fi
            run_tick_quiet ;;
        *) run_tick_quiet ;;
    esac
    lg_log info control "开关 $cs_k=$cs_v"
    printf 'ok\tset\t%s\t%s\n' "$cs_k" "$cs_v"
}

cmd_engine() {
    case "$1" in
        on)
            conf_set enabled on || fail "写入 enabled 失败"
            sh "$ENGINE" start >/dev/null 2>&1
            sh "$ENGINE" tick >/dev/null 2>&1
            ce_i=0
            while [ "$ce_i" -lt 3 ]; do
                engine_running && break
                sleep 1 2>/dev/null
                ce_i=$((ce_i + 1))
            done
            lg_log info control "调度服务已开启"
            if flag_on display_oc; then sh "$DISPLAY_SCRIPT" apply >/dev/null 2>&1 || :; fi
            printf 'ok\tengine\ton\n' ;;
        off)
            conf_set enabled off || fail "写入 enabled 失败"
            sh "$ENGINE" stop >/dev/null 2>&1
            sh "$CPU_POLICY" restore >/dev/null 2>&1
            sh "$THREADS_SCRIPT" clear >/dev/null 2>&1 || :
            sh "$DISPLAY_SCRIPT" restore >/dev/null 2>&1 || :
            lg_log info control "调度服务已暂停，CPU 频率已恢复开机边界，线程亲和性与屏幕刷新率已还原"
            printf 'ok\tengine\toff\n' ;;
        *) fail "usage: engine on|off" ;;
    esac
}

cmd_rule() {
    cr_pkg=$1
    cr_mode=$2
    cr_label=${3:-}
    valid_pkg "$cr_pkg" || fail "无效包名：${cr_pkg:-空}"
    case "$cr_mode" in delete|auto) cr_mode=auto ;; esac
    if [ "$cr_mode" != auto ]; then valid_mode "$cr_mode" || fail "无效模式：${cr_mode:-空}"; fi
    [ -f "$PERAPP" ] || ensure_defaults
    if [ -z "$cr_label" ]; then cr_label=$(lookup_label "$cr_pkg"); fi
    cr_tmp="$RUNTIME/.perapp.$$"
    cr_found=0
    {
        printf '# 流光 · 性能调度 分应用规则\n# 格式：包名<TAB>模式<TAB>显示名（可选）\n'
        while IFS="$TAB" read -r cr_p cr_m cr_n; do
            case "$cr_p" in ''|\#*) continue ;; esac
            valid_pkg "$cr_p" || continue
            if [ "$cr_p" = "$cr_pkg" ]; then
                cr_found=1
                [ "$cr_mode" = auto ] && continue
                printf '%s\t%s\t%s\n' "$cr_p" "$cr_mode" "$cr_label"
            else
                printf '%s\t%s\t%s\n' "$cr_p" "$cr_m" "$cr_n"
            fi
        done < "$PERAPP"
        if [ "$cr_found" = 0 ] && [ "$cr_mode" != auto ]; then
            printf '%s\t%s\t%s\n' "$cr_pkg" "$cr_mode" "$cr_label"
        fi
    } > "$cr_tmp" 2>/dev/null || { rm -f "$cr_tmp"; fail "写入规则失败"; }
    [ -f "$PERAPP" ] && cp -f "$PERAPP" "$PERAPP.bak" 2>/dev/null
    mv -f "$cr_tmp" "$PERAPP" 2>/dev/null || { rm -f "$cr_tmp"; fail "写入规则失败"; }
    chmod 0600 "$PERAPP" 2>/dev/null
    if [ "$cr_mode" = auto ]; then
        lg_log info control "移除分应用规则 $cr_pkg"
    else
        lg_log info control "分应用规则 $cr_pkg -> $cr_mode"
    fi
    run_tick_quiet
    printf 'ok\trule\t%s\t%s\n' "$cr_pkg" "$cr_mode"
}

cmd_rules() {
    [ -f "$PERAPP" ] || return 0
    while IFS="$TAB" read -r rr_p rr_m rr_n; do
        case "$rr_p" in ''|\#*) continue ;; esac
        valid_pkg "$rr_p" || continue
        valid_mode "$rr_m" || continue
        if [ -z "$rr_n" ]; then rr_n=$(lookup_label "$rr_p"); fi
        [ -n "$rr_n" ] || rr_n=$rr_p
        printf 'r\t%s\t%s\t%s\n' "$rr_p" "$rr_m" "$rr_n"
    done < "$PERAPP"
}

cmd_games() {
    if [ -f "$GAME_LIST" ]; then
        while IFS="$TAB" read -r gg_p gg_n; do
            case "$gg_p" in ''|\#*) continue ;; esac
            printf 'g\t%s\t%s\tbuiltin\n' "$gg_p" "$gg_n"
        done < "$GAME_LIST"
    fi
    if [ -f "$CUSTOM" ]; then
        while IFS="$TAB" read -r gg_p gg_n; do
            case "$gg_p" in ''|\#*) continue ;; esac
            [ -n "$gg_n" ] || gg_n=$gg_p
            printf 'g\t%s\t%s\tcustom\n' "$gg_p" "$gg_n"
        done < "$CUSTOM"
    fi
}

cmd_installed() {
    ci_out=$(pm list packages -3 2>/dev/null)
    [ -n "$ci_out" ] || ci_out=$(pm list packages 2>/dev/null)
    printf '%s\n' "$ci_out" | while IFS= read -r ci_line; do
        ci_pkg=${ci_line#package:}
        ci_pkg=$(printf '%s' "$ci_pkg" | tr -d '\r')
        valid_pkg "$ci_pkg" || continue
        ci_lbl=$(lookup_label "$ci_pkg")
        printf 'i\t%s\t%s\n' "$ci_pkg" "$ci_lbl"
    done
}

cmd_addgame() {
    cg_pkg=$1
    cg_name=${2:-}
    valid_pkg "$cg_pkg" || fail "无效包名：${cg_pkg:-空}"
    if game_builtin_name "$cg_pkg" >/dev/null 2>&1; then
        fail "内置游戏名单已收录 ${cg_pkg}"
    fi
    cg_name=$(printf '%s' "$cg_name" | tr '\t\r\n' '   ')
    [ -n "$cg_name" ] || cg_name=$cg_pkg
    [ "${#cg_name}" -le 48 ] || fail "显示名称过长（最多 48 个字符）"
    [ -f "$CUSTOM" ] || ensure_defaults
    cg_tmp="$RUNTIME/.custom.$$"
    {
        printf '# 手动添加的游戏名单（包名<TAB>显示名），按游戏默认规则调度\n'
        while IFS="$TAB" read -r cg_p cg_n; do
            case "$cg_p" in ''|\#*) continue ;; esac
            [ "$cg_p" = "$cg_pkg" ] && continue
            printf '%s\t%s\n' "$cg_p" "$cg_n"
        done < "$CUSTOM"
        printf '%s\t%s\n' "$cg_pkg" "$cg_name"
    } > "$cg_tmp" 2>/dev/null || { rm -f "$cg_tmp"; fail "写入自定义名单失败"; }
    mv -f "$cg_tmp" "$CUSTOM" 2>/dev/null || { rm -f "$cg_tmp"; fail "写入自定义名单失败"; }
    chmod 0600 "$CUSTOM" 2>/dev/null
    lg_log info control "手动添加游戏 $cg_pkg（$cg_name）"
    run_tick_quiet
    printf 'ok\taddgame\t%s\n' "$cg_pkg"
}

cmd_delgame() {
    dg_pkg=$1
    valid_pkg "$dg_pkg" || fail "无效包名：${dg_pkg:-空}"
    if game_builtin_name "$dg_pkg" >/dev/null 2>&1; then
        fail "内置游戏不可移除，可用分应用规则覆盖其模式"
    fi
    [ -f "$CUSTOM" ] || fail "自定义游戏名单为空"
    dg_tmp="$RUNTIME/.custom.$$"
    dg_found=0
    {
        printf '# 手动添加的游戏名单（包名<TAB>显示名），按游戏默认规则调度\n'
        while IFS="$TAB" read -r dg_p dg_n; do
            case "$dg_p" in ''|\#*) continue ;; esac
            if [ "$dg_p" = "$dg_pkg" ]; then dg_found=1; continue; fi
            printf '%s\t%s\n' "$dg_p" "$dg_n"
        done < "$CUSTOM"
    } > "$dg_tmp" 2>/dev/null || { rm -f "$dg_tmp"; fail "写入自定义名单失败"; }
    [ "$dg_found" = 1 ] || { rm -f "$dg_tmp"; fail "不在自定义游戏名单中：$dg_pkg"; }
    mv -f "$dg_tmp" "$CUSTOM" 2>/dev/null || { rm -f "$dg_tmp"; fail "写入自定义名单失败"; }
    lg_log info control "移出自定义游戏 $dg_pkg"
    run_tick_quiet
    printf 'ok\tdelgame\t%s\n' "$dg_pkg"
}

cmd_caps() {
    cc_soc=$(conf_get soc __generic__)
    cc_found=0
    if [ -f "$TABLE" ] && grep -q "^$cc_soc$TAB" "$TABLE" 2>/dev/null; then
        cc_found=1
        grep "^$cc_soc$TAB" "$TABLE" 2>/dev/null | while IFS="$TAB" read -r cc_s cc_m cc_c cc_f cc_cap cc_t; do
            printf 'cap\t%s\t%s\t%s\t%s\n' "$cc_m" "$cc_c" "$((cc_cap / 1000))" "$((cc_t / 1000))"
        done
    fi
    if [ "$cc_found" = 0 ]; then
        for cc_m in $LG_MODES; do
            printf 'gen\t%s\t%s\n' "$cc_m" "$(generic_pct "$cc_m")"
        done
    fi
}

cmd_tunables() {
    for ct_k in load_hi load_mid load_low idle_ticks batt_low burst_sec; do
        printf 't\t%s\t%s\n' "$ct_k" "$(tune_get "$ct_k")"
    done
}

tune_in_range() { # key value
    tr_k=$1 tr_v=$2
    valid_uint "$tr_v" || return 1
    case "$tr_k" in
        load_hi) [ "$tr_v" -ge 40 ] && [ "$tr_v" -le 95 ] ;;
        load_mid) [ "$tr_v" -ge 10 ] && [ "$tr_v" -le 80 ] ;;
        load_low) [ "$tr_v" -ge 5 ] && [ "$tr_v" -le 50 ] ;;
        idle_ticks) [ "$tr_v" -ge 2 ] && [ "$tr_v" -le 20 ] ;;
        batt_low) [ "$tr_v" -ge 5 ] && [ "$tr_v" -le 40 ] ;;
        burst_sec) [ "$tr_v" -ge 0 ] && [ "$tr_v" -le 30 ] ;;
        *) return 1 ;;
    esac
}

cmd_tune() {
    cu_k=$1
    cu_v=$2
    case "$cu_k" in load_hi|load_mid|load_low|idle_ticks|batt_low|burst_sec) ;; *) fail "未知参数：${cu_k:-空}" ;; esac
    tune_in_range "$cu_k" "$cu_v" || fail "参数 ${cu_k} 超出允许范围：${cu_v:-空}"
    cu_hi=$(tune_get load_hi); cu_mid=$(tune_get load_mid); cu_low=$(tune_get load_low)
    cu_idle=$(tune_get idle_ticks); cu_batt=$(tune_get batt_low); cu_burst=$(tune_get burst_sec)
    case "$cu_k" in
        load_hi) cu_hi=$cu_v ;;
        load_mid) cu_mid=$cu_v ;;
        load_low) cu_low=$cu_v ;;
        idle_ticks) cu_idle=$cu_v ;;
        batt_low) cu_batt=$cu_v ;;
        burst_sec) cu_burst=$cu_v ;;
    esac
    if [ "$cu_low" -ge "$cu_mid" ] || [ "$cu_mid" -gt "$cu_hi" ]; then
        fail "阈值需满足：轻载回落(${cu_low}) < 升性能(${cu_mid}) ≤ 升极速(${cu_hi})"
    fi
    tune_write_all "$cu_hi" "$cu_mid" "$cu_low" "$cu_idle" "$cu_batt" "$cu_burst" || fail "写入调参失败"
    lg_log info control "调参 $cu_k=$cu_v"
    run_tick_quiet
    printf 'ok\ttune\t%s\t%s\n' "$cu_k" "$cu_v"
}

# ---------- 线程调度 ----------
cmd_threads() {
    ct_act=${1:-info}
    case "$ct_act" in
        on|off)
            conf_set threads "$ct_act" || fail "写入 threads 失败"
            if [ "$ct_act" = off ]; then sh "$THREADS_SCRIPT" clear >/dev/null 2>&1 || :; fi
            lg_log info control "线程调度：$ct_act"
            run_tick_quiet
            printf 'ok\tthreads\t%s\n' "$ct_act" ;;
        strategy)
            ct_val=$2
            case "$ct_val" in smart|prime) ;; *) fail "线程策略仅支持 smart / prime" ;; esac
            conf_set threads_strategy "$ct_val" || fail "写入 threads_strategy 失败"
            lg_log info control "线程策略：$ct_val"
            run_tick_quiet
            printf 'ok\tthreads\tstrategy\t%s\n' "$ct_val" ;;
        clear)
            sh "$THREADS_SCRIPT" clear >/dev/null 2>&1 || :
            printf 'ok\tthreads\tclear\n' ;;
        info)
            sh "$THREADS_SCRIPT" info 2>/dev/null ;;
        *) fail "usage: threads on|off|strategy smart|prime|clear|info" ;;
    esac
}

# ---------- 屏幕超频 ----------
cmd_display() {
    cd_act=${1:-info}
    case "$cd_act" in
        info)
            sh "$DISPLAY_SCRIPT" info 2>/dev/null | while IFS="$TAB" read -r cdk cdv; do
                printf 'display_%s\t%s\n' "$cdk" "$cdv"
            done ;;
        hz)
            cd_v=$2
            case "$cd_v" in
                auto) ;;
                *)
                    valid_uint "$cd_v" && [ "$cd_v" -ge 24 ] && [ "$cd_v" -le 300 ] ||
                        fail "刷新率需为 auto 或 24–300 的整数 Hz" ;;
            esac
            conf_set display_hz "$cd_v" || fail "写入 display_hz 失败"
            if flag_on display_oc; then
                sh "$DISPLAY_SCRIPT" apply >/dev/null 2>&1 || fail "已保存目标 ${cd_v}Hz，但写入系统刷新率设置失败"
            fi
            lg_log info control "屏幕刷新率目标：$cd_v"
            printf 'ok\tdisplay\thz\t%s\n' "$cd_v" ;;
        sf)
            cd_sf=$2
            case "$cd_sf" in
                off) ;;
                *)
                    valid_uint "$cd_sf" && [ "$cd_sf" -le 31 ] ||
                        fail "SF 配置索引需为 off 或 0–31" ;;
            esac
            conf_set display_sf "$cd_sf" || fail "写入 display_sf 失败"
            if flag_on display_oc; then sh "$DISPLAY_SCRIPT" apply >/dev/null 2>&1 || :; fi
            lg_log info control "SurfaceFlinger backdoor 索引：$cd_sf"
            printf 'ok\tdisplay\tsf\t%s\n' "$cd_sf" ;;
        pin)
            cd_v=$2
            case "$cd_v" in on|off) ;; *) fail "开关值只能是 on/off" ;; esac
            conf_set display_pin "$cd_v" || fail "写入 display_pin 失败"
            if flag_on display_oc; then
                sh "$DISPLAY_SCRIPT" apply >/dev/null 2>&1 || fail "已保存，但写入系统刷新率设置失败"
            fi
            printf 'ok\tdisplay\tpin\t%s\n' "$cd_v" ;;
        detect)
            sh "$DISPLAY_SCRIPT" detect >/dev/null 2>&1 || fail "检测面板刷新率失败"
            printf 'ok\tdisplay\tdetect\n' ;;
        restore)
            conf_set display_oc off || fail "写入 display_oc 失败"
            sh "$DISPLAY_SCRIPT" restore >/dev/null 2>&1 || :
            lg_log info control "已恢复系统原始刷新率并关闭屏幕超频"
            printf 'ok\tdisplay\trestore\n' ;;
        *) fail "usage: display info|hz auto|24-300|sf off|0-31|pin on|off|detect|restore" ;;
    esac
}

# ---------- 温度墙调整 ----------
cmd_tempwall() {
    cw_k=${1:-}
    cw_v=${2:-}
    cw_1=$(tempwall_val l1); cw_2=$(tempwall_val l2); cw_3=$(tempwall_val l3); cw_4=$(tempwall_val l4)
    case "$cw_k" in
        reset)
            cw_1=$(tempwall_default l1); cw_2=$(tempwall_default l2)
            cw_3=$(tempwall_default l3); cw_4=$(tempwall_default l4)
            tempwall_write_all "$cw_1" "$cw_2" "$cw_3" "$cw_4" || fail "写入温度墙失败"
            lg_log info control "温度墙已恢复默认 ${cw_1}/${cw_2}/${cw_3}/${cw_4}℃"
            run_tick_quiet
            printf 'ok\ttempwall\treset\n'
            return 0 ;;
        l1|l2|l3|l4) ;;
        *) fail "usage: tempwall l1|l2|l3|l4 <℃> | reset" ;;
    esac
    case "$cw_v" in ''|*[!0-9]*) fail "温度必须是整数（℃）" ;; esac
    case "$cw_k" in
        l1) cw_1=$cw_v ;;
        l2) cw_2=$cw_v ;;
        l3) cw_3=$cw_v ;;
        l4) cw_4=$cw_v ;;
    esac
    if [ "$cw_1" -lt 30 ] 2>/dev/null || [ "$cw_4" -gt 110 ] 2>/dev/null; then
        fail "温度墙范围：30 ≤ L1 < L2 < L3 < L4 ≤ 110℃"
    fi
    if [ "$cw_1" -gt "$cw_2" ] || [ "$cw_2" -gt "$cw_3" ] || [ "$cw_3" -gt "$cw_4" ] ||
       [ $((cw_2 - cw_1)) -lt 2 ] || [ $((cw_3 - cw_2)) -lt 2 ] || [ $((cw_4 - cw_3)) -lt 2 ]; then
        fail "温度墙需递增且相邻档至少相差 2℃：L1=${cw_1} L2=${cw_2} L3=${cw_3} L4=${cw_4}"
    fi
    tempwall_write_all "$cw_1" "$cw_2" "$cw_3" "$cw_4" || fail "写入温度墙失败"
    lg_log info control "温度墙 L1/L2/L3/L4 = ${cw_1}/${cw_2}/${cw_3}/${cw_4}℃"
    run_tick_quiet
    printf 'ok\ttempwall\t%s\t%s\n' "$cw_k" "$cw_v"
}

# ---------- 诊断 ----------
cmd_diag() {
    di_now=$(now_epoch)
    # 引擎
    if flag_on enabled; then
        if engine_running; then
            di_hb=$(cat "$STATE/heartbeat" 2>/dev/null)
            case "$di_hb" in ''|*[!0-9]*) di_age=9999 ;; *) di_age=$((di_now - di_hb)); [ "$di_age" -lt 0 ] && di_age=0 ;; esac
            if [ "$di_age" -le 20 ] 2>/dev/null; then
                printf 'd\tok\t调度引擎\t守护进程运行中，心跳 ${di_age} 秒前\n'
            else
                printf 'd\twarn\t调度引擎\t守护进程在运行，但心跳已 ${di_age} 秒未更新（可能刚启动或卡住）\n'
            fi
        else
            printf 'd\twarn\t调度引擎\t守护进程未运行（刚开机时可能尚未就绪；若持续如此请重启）\n'
        fi
    else
        printf 'd\twarn\t调度引擎\t调度服务已暂停，CPU 频率保持开机边界\n'
    fi
    # SoC
    di_soc=$(conf_get soc __generic__)
    di_src=$(conf_get soc_source generic)
    di_rows=$(profile_rows "$di_soc")
    if [ "$di_rows" -gt 0 ] && [ "$di_soc" != __generic__ ]; then
        printf 'd\tok\tSoC 功耗模型\t%s（来源 %s，策略表 %s 行）\n' "$di_soc" "$di_src" "$di_rows"
    else
        printf 'd\twarn\tSoC 功耗模型\t未匹配到平台配置，使用通用百分比上限（55/75/90/95/100%%）\n'
    fi
    # cpufreq 节点（运行期自动探测 policy，兼容 policy* 与 cpuN/cpufreq）
    di_pinfo=$(soc_probe_policies)
    di_pn=0; di_pw=0; di_psum=
    while IFS="$TAB" read -r di_fc di_pp di_pnr di_phw di_pcs; do
        [ -n "$di_fc" ] || continue
        di_pn=$((di_pn + 1))
        di_mp=$(cpu_max_path "$di_pp/scaling_max_freq")
        [ -e "$di_mp" ] && [ -w "$di_mp" ] && di_pw=$((di_pw + 1))
        di_psum="${di_psum:+$di_psum、}${di_pnr}核@$((di_phw / 1000))MHz"
    done <<EOF
$di_pinfo
EOF
    di_sumtxt=
    [ -n "$di_psum" ] && di_sumtxt="（${di_psum}）"
    if [ "$di_pn" -eq 0 ]; then
        printf 'd\tfail\tCPUFreq 节点\t未发现 scaling_max_freq，模块无法限制频率\n'
    elif [ "$di_pw" -eq "$di_pn" ]; then
        printf 'd\tok\tCPUFreq 节点\t自动识别 %s 个 policy%s，上限节点全部可写\n' "$di_pn" "$di_sumtxt"
    else
        printf 'd\twarn\tCPUFreq 节点\t自动识别 %s 个 policy（%s/%s 个上限节点可写），其余可能依赖 MTK PPM 兜底\n' "$di_pn" "$di_pw" "$di_pn"
    fi
    # 自动策略来源
    di_strat=$(soc_served_strategy "$di_soc" "$(conf_get soc_sig '')")
    case "$di_strat" in
        table) printf 'd\tok\tCPU 策略\t策略表驱动（运行期簇布局与 %s 配置一致，按真实 OPP 选频）\n' "$di_soc" ;;
        adaptive) printf 'd\tok\tCPU 策略\t自适应模式（运行期簇布局与 %s 配置不同，按该模型各档比例 × 各 policy 真实最高频点折算）\n' "$di_soc" ;;
        *) printf 'd\twarn\tCPU 策略\t未匹配到平台功耗模型，使用通用百分比上限（55/75/90/95/100%%）\n' ;;
    esac
    # OPLUS cpufreq_bouncing（CFB）厂商限频兼容
    if cfb_present; then
        di_cfb=$(cfb_read)
        di_cfborig=$(cat "$STATE/cfb_orig" 2>/dev/null | tr -d ' \r\n')
        if flag_on cfb_unlock; then
            if [ "$di_cfb" = 0 ]; then
                printf 'd\tok\t厂商限频兼容\t检测到 OPLUS cpufreq_bouncing（CFB），已关闭限频（原值 %s）；系统亮屏唤醒会重新启用，由引擎每拍看护；暂停 / 卸载时恢复原值\n' "${di_cfborig:-1}"
            else
                printf 'd\twarn\t厂商限频兼容\t检测到 OPLUS cpufreq_bouncing（CFB）仍为 enable=%s；下一拍将重新关闭并重写上限\n' "${di_cfb:-?}"
            fi
        else
            printf 'd\twarn\t厂商限频兼容\t检测到 OPLUS cpufreq_bouncing（CFB），但 cfb_unlock=off；scaling_max_freq 可能被厂商限频覆盖\n'
        fi
    fi
    # 小米 HyperOS 限频组件兼容（migt / mi_game / FEAS perfmgr）
    if mi_present; then
        di_mi_comp=$(mi_component_text)
        di_mi_pf= di_mi_pf_present=0
        if mi_perfmgr_present; then
            di_mi_pf=$(mi_read_raw "$(mi_perfmgr_node)")
            di_mi_pf_present=1
        fi
        if ! flag_on mi_unlock; then
            printf 'd\twarn\t小米限频兼容\t检测到 %s，但 mi_unlock=off；scaling_max_freq 可能被厂商限频覆盖\n' "$di_mi_comp"
        elif mi_active; then
            printf 'd\tok\t小米限频兼容\t检测到 %s，已临时接管限频（原值已保存，暂停 / 卸载 / 关闭开关时恢复）；perfmgr_enable=%s\n' "$di_mi_comp" "${di_mi_pf:-无节点}"
        elif [ "$di_mi_pf_present" = 1 ] && [ "$di_mi_pf" != 0 ]; then
            printf 'd\twarn\t小米限频兼容\t检测到 %s（perfmgr_enable=%s）；尚未触发接管，仅当 scaling_max_freq 写入失败 / 回读被压低时自动关闭并重试\n' "$di_mi_comp" "${di_mi_pf:-?}"
        else
            printf 'd\tok\t小米限频兼容\t检测到 %s；尚未触发接管，仅当 scaling_max_freq 写入失败 / 回读被压低时自动关闭并重试\n' "$di_mi_comp"
        fi
    fi
    # 小米 mi_thermald CPU 限频（thermal_message/cpu_limits → freq_qos）
    if [ -e "$SYSFS/class/thermal/thermal_message/cpu_limits" ]; then
        di_mit=$(cat "$STATE/mi_thermal_state" 2>/dev/null)
        if ! flag_on mi_unlock; then
            printf 'd\twarn\t小米温控接管\t检测到 mi_thermald 的 thermal_message/cpu_limits，但 mi_unlock=off；mi_thermald 会持续压低 CPU 上限\n'
        elif [ "$di_mit" = active ]; then
            printf 'd\tok\t小米温控接管\t已接管 mi_thermald CPU 限频（拦截 thermal_message/cpu_limits 与 scaling_max_freq，保留 GPU / 充电 / 屏幕温控）；CPU 结温 ≥ 80℃ 自动归还\n'
        elif [ "$di_mit" = hot ]; then
            printf 'd\twarn\t小米温控接管\tCPU 温度较高，已归还 mi_thermald CPU 温控；回落至 ≤ 70℃ 后自动重新接管\n'
        else
            printf 'd\tok\t小米温控接管\t检测到 mi_thermald cpu_limits；引擎首拍将自动接管（CPU 结温 ≥ 80℃ 自动归还）\n'
        fi
    fi
    # 热区
    di_tz=0; di_tzy=0
    for di_z in "$SYSFS"/class/thermal/thermal_zone*; do
        [ -r "$di_z/type" ] || continue
        di_tzy=$((di_tzy + 1))
        di_ty=$(cat "$di_z/type" 2>/dev/null)
        case "$di_ty" in
            *[Gg][Pp][Uu]*|*battery*|*BATTERY*|*charger*|*CHARGE*) continue ;;
            *cpu*|*CPU*|*soc*|*SOC*|*tsens*|*cluster*|*big*|*little*|*mtkts*|*core*) di_tz=$((di_tz + 1)) ;;
        esac
    done
    if [ "$di_tz" -gt 0 ]; then
        printf 'd\tok\t温度热区\t匹配到 %s 个 CPU/SoC 热区（共 %s 个热区）\n' "$di_tz" "$di_tzy"
    else
        printf 'd\twarn\t温度热区\t未匹配到 CPU/SoC 热区（共 %s 个），温控闸门可能不会触发\n' "$di_tzy"
    fi
    di_tms=$(mi_thermal_summary)
    if [ -n "$di_tms" ]; then
        printf 'd\twarn\t系统温控\t检测到 CPU 温控 cooling_device 正在限频（%s）；内核温控与模块上限叠加，实际频率取更小值\n' "$di_tms"
    else
        printf 'd\tok\t系统温控\t未检测到活动的 CPU 温控 cooling_device\n'
    fi
    # 电池
    if [ -r "$SYSFS/class/power_supply/battery/capacity" ]; then
        printf 'd\tok\t电池节点\t电量 / 状态节点可读，低电量守护可用\n'
    else
        printf 'd\twarn\t电池节点\t未读取到 battery/capacity，将退回 dumpsys battery\n'
    fi
    # 前台识别
    di_top=0
    for di_f in "$DEV/cpuset/top-app/tasks" "$DEV/cpuset/top-app/cgroup.procs" \
                "$SYSFS/fs/cgroup/top-app/cgroup.procs" "$SYSFS/fs/cgroup/top-app/tasks"; do
        [ -r "$di_f" ] && { di_top=1; break; }
    done
    if [ "$di_top" = 1 ]; then
        printf 'd\tok\t前台识别\ttop-app cpuset 可读，3 秒级识别游戏与规则应用\n'
    else
        printf 'd\twarn\t前台识别\ttop-app cpuset 不可读，前台识别退化为 dumpsys（约 20 秒一次）\n'
    fi
    # 开机快照
    if [ -s "$BOOTCAP" ]; then
        di_bc=$(wc -l < "$BOOTCAP" 2>/dev/null | tr -dc '0-9')
        printf 'd\tok\t开机频率快照\t已记录 %s 个簇的开机边界，可随时还原\n' "${di_bc:-0}"
    else
        printf 'd\twarn\t开机频率快照\t尚未记录开机边界（首次应用策略前会自动记录）\n'
    fi
    # 配置完整性
    di_bad=0
    if [ -f "$PERAPP" ]; then
        while IFS="$TAB" read -r di_p di_m di_n; do
            case "$di_p" in ''|\#*) continue ;; esac
            valid_pkg "$di_p" && valid_mode "$di_m" || di_bad=$((di_bad + 1))
        done < "$PERAPP"
    fi
    if [ "$di_bad" -eq 0 ]; then
        printf 'd\tok\t配置文件\t规则与自定义名单格式正常\n'
    else
        printf 'd\twarn\t配置文件\t发现 %s 行无效分应用规则（将被忽略）\n' "$di_bad"
    fi
    # 备份目录
    if [ -d "$SDCARD/Download" ] || mkdir -p "$SDCARD/Download" 2>/dev/null; then
        printf 'd\tok\t备份目录\t%s 可写\n' "$SDCARD/Download"
    else
        printf 'd\twarn\t备份目录\t无法写入 %s/Download，导出 / 导入不可用\n' "$SDCARD"
    fi
    # 温度墙
    if flag_on tempwall; then
        printf 'd\tok\t温度墙\t自定义性能系 %s/%s/%s/%s℃（性能 / 极速 / 狂暴生效；均衡与省电保持内置阈值）\n' "$(tempwall_val l1)" "$(tempwall_val l2)" "$(tempwall_val l3)" "$(tempwall_val l4)"
    else
        printf 'd\tok\t温度墙\t内置分模式阈值：性能系 84/88/92/95℃，均衡 70/75/80/85℃，省电 66/70/75/80℃\n'
    fi
    # 线程调度
    di_tsup=0; command -v taskset >/dev/null 2>&1 && di_tsup=1
    di_tinfo=$(sh "$THREADS_SCRIPT" info 2>/dev/null)
    di_tcl=$(printf '%s\n' "$di_tinfo" | sed -n 's/^clusters\t//p' | head -n 1)
    di_ttop=$(printf '%s\n' "$di_tinfo" | sed -n 's/^top_mask\t//p' | head -n 1)
    di_tbound=$(printf '%s\n' "$di_tinfo" | sed -n 's/^bound\t//p' | head -n 1)
    if [ "$di_tsup" = 1 ] && valid_uint "$di_tcl"; then
        if flag_on threads; then
            printf 'd\tok\t线程调度\ttaskset 可用，%s 个簇，最高频簇掩码 0x%s；已开启（当前绑定 %s 个关键线程）\n' "$di_tcl" "${di_ttop:-?}" "${di_tbound:-0}"
        else
            printf 'd\tok\t线程调度\ttaskset 可用，%s 个簇，最高频簇掩码 0x%s（当前未开启）\n' "$di_tcl" "${di_ttop:-?}"
        fi
    else
        printf 'd\twarn\t线程调度\t缺少 taskset 或 cpufreq 拓扑，线程绑核不可用\n'
    fi
    # 屏幕超频
    di_dmodes=$(cat "$STATE/display_modes" 2>/dev/null)
    di_dstock=$(state_kv_get "$STATE/display_info" stock)
    di_dpeak=$(state_kv_get "$STATE/display_info" peak)
    di_dmin=$(state_kv_get "$STATE/display_info" min)
    if command -v settings >/dev/null 2>&1 && [ -n "$di_dmodes" ]; then
        printf 'd\tok\t屏幕超频\t面板档位 %s Hz（最高 %s Hz），当前 peak=%s Hz / min=%s Hz，%s\n' "$(printf '%s' "$di_dmodes" | tr ' ' '/')" "${di_dstock:-?}" "${di_dpeak:-?}" "${di_dmin:-?}" "$(flag_on display_oc && printf '屏幕超频已开启' || printf '未开启')"
    elif ! command -v settings >/dev/null 2>&1; then
        printf 'd\twarn\t屏幕超频\t缺少 settings 命令，无法写入系统刷新率设置\n'
    else
        printf 'd\twarn\t屏幕超频\t未检测到面板刷新率档位，可在屏幕超频卡片中手动填写 24–300 Hz 并应用\n'
    fi
}

# ---------- 日志 ----------
cmd_logs() {
    cl_n=${1:-80}
    valid_uint "$cl_n" || cl_n=80
    [ "$cl_n" -le 200 ] || cl_n=200
    [ -f "$LOG" ] || return 0
    tail -n "$cl_n" "$LOG" 2>/dev/null | while IFS="$TAB" read -r cl_ts cl_lv cl_tg cl_msg; do
        [ -n "$cl_ts" ] || continue
        printf 'l\t%s\t%s\t%s\t%s\n' "$cl_ts" "$cl_lv" "$cl_tg" "$cl_msg"
    done
}

cmd_logline() {
    cll_lv=$1 cll_tg=$2
    shift 2
    case "$cll_lv" in info|warn|error) ;; *) fail "无效日志级别" ;; esac
    case "$cll_tg" in ''|*[!a-z0-9_.-]*) fail "无效日志标签" ;; esac
    lg_log "$cll_lv" "$cll_tg" "$*"
    printf 'ok\tlogline\n'
}

# ---------- 导出日志（给用户反馈 / 排查用） ----------
cmd_exportlog() {
    mkdir -p "$SDCARD/Download" 2>/dev/null || fail "无法创建 $SDCARD/Download"
    el_ts=$(date '+%Y%m%d_%H%M%S' 2>/dev/null)
    [ -n "$el_ts" ] || el_ts=$(now_epoch)
    el_f="$SDCARD/Download/liuguang_perf_log_${el_ts}.txt"
    el_n=1
    while [ -e "$el_f" ]; do
        el_f="$SDCARD/Download/liuguang_perf_log_${el_ts}_${el_n}.txt"
        el_n=$((el_n + 1))
    done
    {
        printf '流光 · 性能调度 日志导出\n'
        printf '生成时间：%s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
        printf '模块版本：%s\n' "$VERSION"
        printf 'SoC：%s（%s）\n\n' "$(conf_get soc __generic__)" "$(conf_get soc_source generic)"
        printf '========== 运行日志（含历史环形缓冲） ==========\n'
        if [ -f "$LOG" ]; then cat "$LOG" 2>/dev/null; else printf '(暂无日志)\n'; fi
        printf '\n========== 诊断结果（原始 d/kv 行） ==========\n'
        cmd_diag
        printf '\n========== 状态（key<TAB>value） ==========\n'
        cmd_status
        printf '\n========== CPUFreq 快照 ==========\n'
        for el_p in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
            [ -d "$el_p" ] || continue
            printf '%s\tcpus=%s hw=%s max=%s min=%s cur=%s gov=%s\n' "${el_p##*/}" \
                "$(cat "$el_p/related_cpus" 2>/dev/null)" \
                "$(cat "$el_p/cpuinfo_max_freq" 2>/dev/null)" \
                "$(cpu_max_read "$el_p/scaling_max_freq")" \
                "$(cat "$el_p/scaling_min_freq" 2>/dev/null)" \
                "$(cat "$el_p/scaling_cur_freq" 2>/dev/null)" \
                "$(cat "$el_p/scaling_governor" 2>/dev/null)"
        done
        printf '\n========== 相关模块 ==========\n'
        ls "$SYSFS/module" 2>/dev/null | grep -Ei 'migt|mi_game|perfmgr|perf|boost|therm|cpufreq|msm|walt|sched|glk' || :
        printf '\n========== 厂商限频参数 ==========\n'
        for el_d in "$SYSFS"/module/perfmgr/parameters "$SYSFS"/module/migt/parameters \
                    "$SYSFS"/module/mi_game/parameters "$SYSFS"/module/msm_performance/parameters \
                    "$SYSFS"/module/cpu_boost/parameters "$PROC"/sys/glk "$PROC"/sys/migt; do
            [ -d "$el_d" ] || continue
            printf '\n-- %s --\n' "$el_d"
            for el_p in "$el_d"/*; do
                [ -f "$el_p" ] || continue
                el_v=$(cat "$el_p" 2>/dev/null | tr '\r\n\t' '   ' | cut -c1-240)
                printf '%s=%s\n' "${el_p##*/}" "$el_v"
            done
        done
        printf '\n========== 小米 thermal_message ==========\n'
        for el_p in "$SYSFS"/class/thermal/thermal_message/*; do
            [ -f "$el_p" ] || continue
            case "${el_p##*/}" in uevent|subsystem) continue ;; esac
            el_v=$(cat "$el_p" 2>/dev/null | tr '\r\n\t' '   ' | cut -c1-200)
            printf '%s=%s\n' "${el_p##*/}" "$el_v"
        done
        printf 'mi_thermal_state=%s\n' "$(cat "$STATE/mi_thermal_state" 2>/dev/null || printf off)"
        printf '\n========== 温控 cooling_device ==========\n'
        for el_c in "$SYSFS"/class/thermal/cooling_device*; do
            [ -d "$el_c" ] || continue
            printf '%s\ttype=%s cur=%s max=%s\n' "${el_c##*/}" \
                "$(cat "$el_c/type" 2>/dev/null)" \
                "$(cat "$el_c/cur_state" 2>/dev/null)" \
                "$(cat "$el_c/max_state" 2>/dev/null)"
        done
    } > "$el_f" 2>/dev/null || fail "写入导出日志失败：$el_f"
    chmod 0644 "$el_f" 2>/dev/null
    lg_log info control "已导出日志与诊断到 $el_f"
    printf 'ok\texportlog\t%s\n' "$el_f"
}

# ---------- 备份 / 导入 ----------
cmd_backup() {
    mkdir -p "$SDCARD/Download" 2>/dev/null || fail "无法创建 $SDCARD/Download"
    cb_tmp="$BACKUP.tmp.$$"
    {
        printf '# liuguang-perf backup v1\n'
        printf '[flags]\n'
        printf 'enabled=%s\n' "$(conf_get enabled on)"
        printf 'auto=%s\n' "$(conf_get auto on)"
        printf 'burst=%s\n' "$(conf_get burst on)"
        printf 'battery_guard=%s\n' "$(conf_get battery_guard on)"
        printf 'thermal_guard=%s\n' "$(conf_get thermal_guard on)"
        printf 'tempwall=%s\n' "$(conf_get tempwall off)"
        printf 'tempwall_l1=%s\n' "$(tempwall_val l1)"
        printf 'tempwall_l2=%s\n' "$(tempwall_val l2)"
        printf 'tempwall_l3=%s\n' "$(tempwall_val l3)"
        printf 'tempwall_l4=%s\n' "$(tempwall_val l4)"
        printf 'cfb_unlock=%s\n' "$(conf_get cfb_unlock on)"
        printf 'mi_unlock=%s\n' "$(conf_get mi_unlock on)"
        printf 'threads=%s\n' "$(conf_get threads off)"
        printf 'threads_strategy=%s\n' "$(conf_get threads_strategy smart)"
        printf 'display_oc=%s\n' "$(conf_get display_oc off)"
        printf 'display_hz=%s\n' "$(conf_get display_hz auto)"
        printf 'display_pin=%s\n' "$(conf_get display_pin on)"
        printf 'display_sf=%s\n' "$(conf_get display_sf off)"
        printf 'manual_mode=%s\n' "$(conf_get manual_mode performance)"
        printf 'screen_off_mode=%s\n' "$(conf_get screen_off_mode powersave)"
        printf '[tunables]\n'
        for cb_k in load_hi load_mid load_low idle_ticks batt_low burst_sec; do
            printf '%s=%s\n' "$cb_k" "$(tune_get "$cb_k")"
        done
        printf '[rules]\n'
        if [ -f "$PERAPP" ]; then
            while IFS="$TAB" read -r cb_p cb_m cb_n; do
                case "$cb_p" in ''|\#*) continue ;; esac
                printf '%s\t%s\t%s\n' "$cb_p" "$cb_m" "$cb_n"
            done < "$PERAPP"
        fi
        printf '[custom]\n'
        if [ -f "$CUSTOM" ]; then
            while IFS="$TAB" read -r cb_p cb_n; do
                case "$cb_p" in ''|\#*) continue ;; esac
                printf '%s\t%s\n' "$cb_p" "$cb_n"
            done < "$CUSTOM"
        fi
    } > "$cb_tmp" 2>/dev/null || { rm -f "$cb_tmp"; fail "写入备份失败"; }
    mv -f "$cb_tmp" "$BACKUP" 2>/dev/null || { rm -f "$cb_tmp"; fail "写入备份失败"; }
    chmod 0644 "$BACKUP" 2>/dev/null
    lg_log info control "已导出配置备份到 $BACKUP"
    printf 'ok\tbackup\t%s\n' "$BACKUP"
}

cmd_import() {
    ci_f=$BACKUP
    [ -f "$ci_f" ] || fail "未找到备份文件：$ci_f"
    ci_sec=
    ci_enabled= ci_auto= ci_burst= ci_bg= ci_tg= ci_manual= ci_screen=
    ci_threads= ci_tstrat= ci_doc= ci_dhz= ci_dpin= ci_dsf=
    ci_tw= ci_twl1= ci_twl2= ci_twl3= ci_twl4= ci_cfb= ci_mi=
    ci_hi= ci_mid= ci_low= ci_idle= ci_batt= ci_burst_sec=
    ci_rules="$RUNTIME/.import.rules.$$"
    ci_custom="$RUNTIME/.import.custom.$$"
    : > "$ci_rules"
    : > "$ci_custom"
    ci_has_rules=0
    ci_has_custom=0
    while IFS= read -r ci_line || [ -n "$ci_line" ]; do
        ci_line=$(printf '%s' "$ci_line" | tr -d '\r')
        case "$ci_line" in
            ''|\#*) continue ;;
            '['*']')
                ci_sec=${ci_line#[}
                ci_sec=${ci_sec%]}
                [ "$ci_sec" = rules ] && ci_has_rules=1
                [ "$ci_sec" = custom ] && ci_has_custom=1
                continue ;;
        esac
        case "$ci_sec" in
            flags)
                ci_k=${ci_line%%=*}; ci_v=${ci_line#*=}
                case "$ci_k" in
                    enabled|auto|burst|battery_guard|thermal_guard|threads|display_oc|display_pin|tempwall|cfb_unlock|mi_unlock)
                        case "$ci_v" in on|off) ;; *) fail "备份中的开关值无效：$ci_k=$ci_v" ;; esac ;;
                esac
                case "$ci_k" in
                    enabled) ci_enabled=$ci_v ;;
                    auto) ci_auto=$ci_v ;;
                    burst) ci_burst=$ci_v ;;
                    battery_guard) ci_bg=$ci_v ;;
                    thermal_guard) ci_tg=$ci_v ;;
                    threads) ci_threads=$ci_v ;;
                    tempwall) ci_tw=$ci_v ;;
                    cfb_unlock) ci_cfb=$ci_v ;;
                    mi_unlock) ci_mi=$ci_v ;;
                    tempwall_l1|tempwall_l2|tempwall_l3|tempwall_l4)
                        valid_uint "$ci_v" && [ "$ci_v" -ge 30 ] && [ "$ci_v" -le 110 ] || fail "备份中的温度墙无效：$ci_k=$ci_v"
                        case "$ci_k" in
                            tempwall_l1) ci_twl1=$ci_v ;;
                            tempwall_l2) ci_twl2=$ci_v ;;
                            tempwall_l3) ci_twl3=$ci_v ;;
                            tempwall_l4) ci_twl4=$ci_v ;;
                        esac ;;
                    threads_strategy)
                        case "$ci_v" in smart|prime) ;; *) fail "备份中的线程策略无效：$ci_v" ;; esac
                        ci_tstrat=$ci_v ;;
                    display_oc) ci_doc=$ci_v ;;
                    display_hz)
                        case "$ci_v" in
                            auto) ;;
                            *) valid_uint "$ci_v" && [ "$ci_v" -ge 24 ] && [ "$ci_v" -le 300 ] || fail "备份中的刷新率无效：$ci_v" ;;
                        esac
                        ci_dhz=$ci_v ;;
                    display_pin) ci_dpin=$ci_v ;;
                    display_sf)
                        case "$ci_v" in
                            off) ;;
                            *) valid_uint "$ci_v" && [ "$ci_v" -le 31 ] || fail "备份中的 SF 索引无效：$ci_v" ;;
                        esac
                        ci_dsf=$ci_v ;;
                    manual_mode) valid_mode "$ci_v" || fail "备份中的模式无效：$ci_v"; ci_manual=$ci_v ;;
                    screen_off_mode) valid_mode "$ci_v" || fail "备份中的熄屏模式无效：$ci_v"; ci_screen=$ci_v ;;
                esac ;;
            tunables)
                ci_k=${ci_line%%=*}; ci_v=${ci_line#*=}
                tune_in_range "$ci_k" "$ci_v" || fail "备份中的参数无效：$ci_k=$ci_v"
                case "$ci_k" in
                    load_hi) ci_hi=$ci_v ;;
                    load_mid) ci_mid=$ci_v ;;
                    load_low) ci_low=$ci_v ;;
                    idle_ticks) ci_idle=$ci_v ;;
                    batt_low) ci_batt=$ci_v ;;
                    burst_sec) ci_burst_sec=$ci_v ;;
                esac ;;
            rules)
                ci_p=${ci_line%%"$TAB"*}; ci_rest=${ci_line#*"$TAB"}
                ci_m=${ci_rest%%"$TAB"*}
                ci_n=; case "$ci_rest" in *"$TAB"*) ci_n=${ci_rest#*"$TAB"} ;; esac
                valid_pkg "$ci_p" && valid_mode "$ci_m" || fail "备份中的规则无效：$ci_line"
                ci_n=$(printf '%s' "$ci_n" | tr '\t\r\n' '   ')
                printf '%s\t%s\t%s\n' "$ci_p" "$ci_m" "$ci_n" >> "$ci_rules" ;;
            custom)
                ci_p=${ci_line%%"$TAB"*}; ci_n=; case "$ci_line" in *"$TAB"*) ci_n=${ci_line#*"$TAB"} ;; esac
                valid_pkg "$ci_p" || fail "备份中的自定义包名无效：$ci_p"
                ci_n=$(printf '%s' "$ci_n" | tr '\t\r\n' '   ')
                [ -n "$ci_n" ] || ci_n=$ci_p
                printf '%s\t%s\n' "$ci_p" "$ci_n" >> "$ci_custom" ;;
            *) fail "备份文件格式无法识别（缺少分节头）" ;;
        esac
    done < "$ci_f"

    # 参数交叉校验（未提供的沿用当前值）
    cur_hi=${ci_hi:-$(tune_get load_hi)}
    cur_mid=${ci_mid:-$(tune_get load_mid)}
    cur_low=${ci_low:-$(tune_get load_low)}
    if [ "$cur_low" -ge "$cur_mid" ] || [ "$cur_mid" -gt "$cur_hi" ]; then
        rm -f "$ci_rules" "$ci_custom"
        fail "备份中的阈值不满足：轻载回落(${cur_low}) < 升性能(${cur_mid}) ≤ 升极速(${cur_hi})"
    fi
    cur_tw1=${ci_twl1:-$(tempwall_val l1)}
    cur_tw2=${ci_twl2:-$(tempwall_val l2)}
    cur_tw3=${ci_twl3:-$(tempwall_val l3)}
    cur_tw4=${ci_twl4:-$(tempwall_val l4)}
    if [ "$cur_tw1" -lt 30 ] || [ "$cur_tw4" -gt 110 ] || [ "$cur_tw1" -ge "$cur_tw2" ] || [ "$cur_tw2" -ge "$cur_tw3" ] || [ "$cur_tw3" -ge "$cur_tw4" ] ||
       [ $((cur_tw2 - cur_tw1)) -lt 2 ] || [ $((cur_tw3 - cur_tw2)) -lt 2 ] || [ $((cur_tw4 - cur_tw3)) -lt 2 ]; then
        rm -f "$ci_rules" "$ci_custom"
        fail "备份中的温度墙需递增且相邻档至少相差 2℃：${cur_tw1}/${cur_tw2}/${cur_tw3}/${cur_tw4}"
    fi

    ensure_defaults
    [ -n "$ci_enabled" ] && conf_set enabled "$ci_enabled"
    [ -n "$ci_auto" ] && conf_set auto "$ci_auto"
    [ -n "$ci_burst" ] && conf_set burst "$ci_burst"
    [ -n "$ci_bg" ] && conf_set battery_guard "$ci_bg"
    [ -n "$ci_tg" ] && conf_set thermal_guard "$ci_tg"
    [ -n "$ci_manual" ] && conf_set manual_mode "$ci_manual"
    [ -n "$ci_screen" ] && conf_set screen_off_mode "$ci_screen"
    [ -n "$ci_threads" ] && conf_set threads "$ci_threads"
    [ -n "$ci_tstrat" ] && conf_set threads_strategy "$ci_tstrat"
    [ -n "$ci_doc" ] && conf_set display_oc "$ci_doc"
    [ -n "$ci_dhz" ] && conf_set display_hz "$ci_dhz"
    [ -n "$ci_dpin" ] && conf_set display_pin "$ci_dpin"
    [ -n "$ci_dsf" ] && conf_set display_sf "$ci_dsf"
    [ -n "$ci_tw" ] && conf_set tempwall "$ci_tw"
    [ -n "$ci_cfb" ] && conf_set cfb_unlock "$ci_cfb"
    [ -n "$ci_mi" ] && conf_set mi_unlock "$ci_mi"
    if ! flag_on cfb_unlock; then cfb_restore; fi
    if ! flag_on mi_unlock; then mi_restore; fi
    tempwall_write_all "$cur_tw1" "$cur_tw2" "$cur_tw3" "$cur_tw4" || :
    tune_write_all "$cur_hi" "$cur_mid" "$cur_low" "${ci_idle:-$(tune_get idle_ticks)}" \
        "${ci_batt:-$(tune_get batt_low)}" "${ci_burst_sec:-$(tune_get burst_sec)}"

    ci_rc=0
    if [ "$ci_has_rules" = 1 ]; then
        { printf '# 流光 · 性能调度 分应用规则（导入）\n'; cat "$ci_rules"; } > "$RUNTIME/.perapp.import.$$" &&
            mv -f "$RUNTIME/.perapp.import.$$" "$PERAPP"
        ci_rc=$(wc -l < "$PERAPP" 2>/dev/null | tr -dc '0-9')
    fi
    if [ "$ci_has_custom" = 1 ]; then
        { printf '# 手动添加的游戏名单（导入）\n'; cat "$ci_custom"; } > "$RUNTIME/.custom.import.$$" &&
            mv -f "$RUNTIME/.custom.import.$$" "$CUSTOM"
    fi
    rm -f "$ci_rules" "$ci_custom"
    sh "$CPU_POLICY" snapshot >/dev/null 2>&1
    if flag_on display_oc; then
        sh "$DISPLAY_SCRIPT" apply >/dev/null 2>&1 || :
    else
        sh "$DISPLAY_SCRIPT" restore >/dev/null 2>&1 || :
    fi
    if ! flag_on threads; then sh "$THREADS_SCRIPT" clear >/dev/null 2>&1 || :; fi
    lg_log info control "已从备份导入配置（$ci_f）"
    if flag_on enabled; then sh "$ENGINE" tick >/dev/null 2>&1; fi
    printf 'ok\timport\t%s\n' "${ci_rc:-0}"
}

# ---------- 设备信息 ----------
cmd_device() {
    dv_prop() { p=$(getprop "$1" 2>/dev/null); printf '%s' "$p"; }
    dv_soc=$(conf_get soc __generic__)
    dv_src=$(conf_get soc_source generic)
    dv_mem=
    if [ -r "$PROC/meminfo" ]; then
        while read -r dv_k dv_v dv_u; do
            if [ "$dv_k" = "MemTotal:" ]; then dv_mem=$((dv_v / 1024)); break; fi
        done < "$PROC/meminfo"
    fi
    printf 'kv\tdevice\t品牌\t%s\n' "$(dv_prop ro.product.brand)"
    printf 'kv\tdevice\t机型\t%s\n' "$(dv_prop ro.product.model)"
    printf 'kv\tdevice\t系统\tAndroid %s（SDK %s）\n' "$(dv_prop ro.build.version.release)" "$(dv_prop ro.build.version.sdk)"
    printf 'kv\tdevice\t内核\t%s\n' "$(uname -r 2>/dev/null)"
    printf 'kv\tdevice\t架构\t%s\n' "$(dv_prop ro.product.cpu.abi)"
    printf 'kv\tdevice\t平台\t%s / %s\n' "$(dv_prop ro.board.platform)" "$(dv_prop ro.soc.model)"
    printf 'kv\tdevice\tSoC 配置\t%s（%s）\n' "$dv_soc" "$dv_src"
    dv_strat=$(soc_served_strategy "$dv_soc" "$(conf_get soc_sig '')")
    case "$dv_strat" in
        table) dv_stxt='table（策略表）' ;;
        adaptive) dv_stxt='adaptive（自适应折算）' ;;
        *) dv_stxt='generic（通用百分比）' ;;
    esac
    printf 'kv\tdevice\t应用策略\t%s\n' "$dv_stxt"
    if cfb_present; then
        printf 'kv\tdevice\t厂商限频\tcpufreq_bouncing（CFB）enable=%s，兼容开关 %s\n' "$(cfb_read)" "$(conf_get cfb_unlock on)"
    fi
    if mi_present; then
        dv_mi_act=未接管
        mi_active && dv_mi_act=已接管
        dv_mi_pf=无节点
        if mi_perfmgr_present; then dv_mi_pf=$(mi_read_raw "$(mi_perfmgr_node)"); fi
        printf 'kv\tdevice\t小米限频\t%s，perfmgr_enable=%s，兼容开关 %s（%s）\n' "$(mi_component_text)" "${dv_mi_pf:-?}" "$(conf_get mi_unlock on)" "$dv_mi_act"
    fi
    printf 'kv\tdevice\t内存\t%s MB\n' "${dv_mem:-未知}"
    printf 'kv\tmodule\t版本\t%s\n' "$VERSION"
    printf 'kv\tmodule\t模块 ID\tliuguang_perf\n'
}

# ---------- 分发 ----------
case "$1" in
    init) cmd_init ;;
    redetect) cmd_redetect ;;
    status) cmd_status ;;
    snapshot) cmd_snapshot ;;
    history) cmd_history "${2:-180}" ;;
    mode) cmd_mode "${2:-}" ;;
    screen_off) cmd_screen_off "${2:-}" ;;
    auto) cmd_auto "${2:-}" ;;
    set) cmd_set "${2:-}" "${3:-}" ;;
    engine) cmd_engine "${2:-}" ;;
    rule) cmd_rule "${2:-}" "${3:-}" "${4:-}" ;;
    rules) cmd_rules ;;
    games) cmd_games ;;
    installed) cmd_installed ;;
    addgame) cmd_addgame "${2:-}" "${3:-}" ;;
    delgame) cmd_delgame "${2:-}" ;;
    caps) cmd_caps ;;
    tunables) cmd_tunables ;;
    tune) cmd_tune "${2:-}" "${3:-}" ;;
    threads) cmd_threads "${2:-info}" "${3:-}" ;;
    display) cmd_display "${2:-info}" "${3:-}" ;;
    tempwall) cmd_tempwall "${2:-}" "${3:-}" ;;
    diag) cmd_diag ;;
    logs) cmd_logs "${2:-80}" ;;
    logline) cmd_logline "${2:-}" "${3:-}" "${4:-}" ;;
    clearlog)
        : > "$LOG" 2>/dev/null
        printf 'ok\tclearlog\n' ;;
    exportlog) cmd_exportlog ;;
    backup) cmd_backup ;;
    import) cmd_import ;;
    device) cmd_device ;;
    restore_boot) cmd_engine off ;;
    *) fail "未知命令：${1:-空}" ;;
esac

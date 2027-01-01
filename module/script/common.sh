#!/system/bin/sh
# 流光 · 性能调度 —— 公共函数库
# 只依赖 Android 自带的 sh / toybox，不携带 busybox，不使用 awk / python。
# 所有路径都支持通过环境变量覆盖（LG_*），便于离线测试。

LG_MODDIR=${LG_MODDIR:-$(cd "$(dirname "$0")/.." 2>/dev/null && pwd)}
MODDIR=$LG_MODDIR

[ -n "${LG_RUNTIME:-}" ] || LG_RUNTIME=/data/adb/liuguang_perf
[ -n "${LG_SYSFS:-}" ] || LG_SYSFS=/sys
[ -n "${LG_PROC:-}" ] || LG_PROC=/proc
[ -n "${LG_DEV:-}" ] || LG_DEV=/dev
[ -n "${LG_SDCARD:-}" ] || LG_SDCARD=/sdcard

RUNTIME=$LG_RUNTIME
SYSFS=$LG_SYSFS
PROC=$LG_PROC
DEV=$LG_DEV
SDCARD=$LG_SDCARD
BACKUP=$SDCARD/Download/liuguang_perf_backup.conf
CONF=$RUNTIME/conf
STATE=$RUNTIME/state
LOGS=$RUNTIME/logs
RUN=$RUNTIME/run
LOG=$LOGS/control.log
HISTORY=$RUNTIME/history.tsv

TAB=$(printf '\t')
LG_MODES='powersave balance performance fast crazy'

lg_ensure_dirs() {
    mkdir -p "$CONF" "$STATE" "$LOGS" "$RUN" 2>/dev/null || return 1
    return 0
}

now_epoch() {
    if [ -n "${LG_NOW:-}" ]; then
        printf '%s' "$LG_NOW"
    else
        date +%s 2>/dev/null || printf '0'
    fi
}

# ---------- 日志 ----------
log_trim() { # file max_lines
    lt_file=$1 lt_max=$2
    lt_n=$(wc -l < "$lt_file" 2>/dev/null | tr -dc '0-9')
    case "$lt_n" in ''|*[!0-9]*) return 0;; esac
    if [ "$lt_n" -gt "$lt_max" ] 2>/dev/null; then
        tail -n $((lt_max - 60)) "$lt_file" > "$lt_file.tmp" 2>/dev/null &&
            cat "$lt_file.tmp" > "$lt_file" 2>/dev/null
        rm -f "$lt_file.tmp" 2>/dev/null
    fi
    return 0
}

lg_log() { # level tag message...
    ll_level=$1 ll_tag=$2
    shift 2
    [ -d "$LOGS" ] || return 0
    ll_ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)
    [ -n "$ll_ts" ] || ll_ts='1970-01-01 00:00:00'
    ll_msg=$(printf '%s' "$*" | tr '\n\r\t' '   ')
    printf '%s\t%s\t%s\t%s\n' "$ll_ts" "$ll_level" "$ll_tag" "$ll_msg" >> "$LOG" 2>/dev/null || return 0
    log_trim "$LOG" 360
    return 0
}

# ---------- 模式 ----------
valid_mode() {
    case "$1" in
        powersave|balance|performance|fast|crazy) return 0 ;;
        *) return 1 ;;
    esac
}

mode_rank() {
    case "$1" in
        powersave) printf '0' ;;
        balance) printf '1' ;;
        performance) printf '2' ;;
        fast) printf '3' ;;
        crazy) printf '4' ;;
        *) printf '%s' '-1' ;;
    esac
}

mode_cn() {
    case "$1" in
        powersave) printf '省电' ;;
        balance) printf '均衡' ;;
        performance) printf '性能' ;;
        fast) printf '极速' ;;
        crazy) printf '狂暴' ;;
        *) printf '%s' "$1" ;;
    esac
}

valid_uint() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

valid_pkg() {
    case "$1" in
        ''|*[!A-Za-z0-9_.]*) return 1 ;;
        *.*) ;;
        *) return 1 ;;
    esac
    case "$1" in
        .*|*.|*..*) return 1 ;;
    esac
    [ "${#1}" -le 128 ] || return 1
    return 0
}

# ---------- 配置读写 ----------
conf_get() { # key default
    cg_v=
    if [ -f "$CONF/$1" ]; then
        cg_v=$(head -n 1 "$CONF/$1" 2>/dev/null)
    fi
    cg_v=$(printf '%s' "$cg_v" | tr -d '\r\n')
    if [ -n "$cg_v" ]; then printf '%s' "$cg_v"; else printf '%s' "$2"; fi
}

conf_set() { # key value
    [ -d "$CONF" ] || mkdir -p "$CONF" 2>/dev/null || return 1
    printf '%s\n' "$2" > "$CONF/.$1.tmp" 2>/dev/null || { rm -f "$CONF/.$1.tmp" 2>/dev/null; return 1; }
    mv -f "$CONF/.$1.tmp" "$CONF/$1" 2>/dev/null || { rm -f "$CONF/.$1.tmp" 2>/dev/null; return 1; }
    chmod 0600 "$CONF/$1" 2>/dev/null
    return 0
}

# 开关类配置：缺省视为 on，只有显式 off 才关闭（自动调频/爆发/电量/温控/调度均适用）。
flag_on() { # flag
    fo_v=$(conf_get "$1" on)
    case "$fo_v" in off|0|false|no) return 1 ;; *) return 0 ;; esac
}

tune_default() {
    case "$1" in
        load_hi) printf '75' ;;
        load_mid) printf '40' ;;
        load_low) printf '25' ;;
        idle_ticks) printf '6' ;;
        batt_low) printf '15' ;;
        burst_sec) printf '8' ;;
        *) printf '0' ;;
    esac
}

tune_get() { # key
    tg_key=$1 tg_val=
    if [ -f "$CONF/tunables.conf" ]; then
        while IFS='=' read -r tg_k tg_v; do
            [ "$tg_k" = "$tg_key" ] && { tg_val=$tg_v; break; }
        done < "$CONF/tunables.conf"
    fi
    case "$tg_val" in ''|*[!0-9]*) tg_val=$(tune_default "$tg_key");; esac
    printf '%s' "$tg_val"
}

tune_write_all() { # load_hi load_mid load_low idle_ticks batt_low burst_sec
    {
        printf 'load_hi=%s\n' "$1"
        printf 'load_mid=%s\n' "$2"
        printf 'load_low=%s\n' "$3"
        printf 'idle_ticks=%s\n' "$4"
        printf 'batt_low=%s\n' "$5"
        printf 'burst_sec=%s\n' "$6"
    } > "$CONF/.tunables.tmp" 2>/dev/null || return 1
    mv -f "$CONF/.tunables.tmp" "$CONF/tunables.conf" 2>/dev/null || return 1
    chmod 0600 "$CONF/tunables.conf" 2>/dev/null
    return 0
}

# ---------- 锁 ----------
lock_acquire() { # name [tries]
    la_dir="$RUN/.$1.lock"
    la_tries=${2:-20}
    la_i=0
    mkdir -p "$RUN" 2>/dev/null
    while [ "$la_i" -lt "$la_tries" ]; do
        if mkdir "$la_dir" 2>/dev/null; then
            printf '%s\n' "$$" > "$la_dir/pid" 2>/dev/null
            return 0
        fi
        la_old=$(cat "$la_dir/pid" 2>/dev/null)
        case "$la_old" in
            ''|*[!0-9]*) ;;
            *) kill -0 "$la_old" 2>/dev/null || { rm -rf "$la_dir" 2>/dev/null; continue; } ;;
        esac
        sleep 1
        la_i=$((la_i + 1))
    done
    return 1
}

lock_release() { # name
    rm -rf "$RUN/.$1.lock" 2>/dev/null
    return 0
}

# ---------- 温度 / 档位 ----------
# 原始温度统一成摄氏度：常见 45000（毫度）、4500（0.1 度）、450（旧 0.1 度节点）。
norm_temp() {
    nt_v=$1
    case "$nt_v" in ''|*[!0-9]*) printf '0'; return ;; esac
    if [ "$nt_v" -ge 10000 ] 2>/dev/null; then
        printf '%s' "$((nt_v / 1000))"
    elif [ "$nt_v" -ge 1000 ] 2>/dev/null; then
        printf '%s' "$((nt_v / 100))"
    elif [ "$nt_v" -ge 200 ] 2>/dev/null; then
        printf '%s' "$((nt_v / 10))"
    else
        printf '%s' "$nt_v"
    fi
}

# 当前模式、温度对应的温控目标档位（0 无限制，1..4 逐级压频）。
target_level() { # mode temp
    tl_m=$1 tl_t=$2
    case "$tl_m" in
        performance|fast|crazy)
            if [ "$tl_t" -ge 95 ]; then printf '4'
            elif [ "$tl_t" -ge 92 ]; then printf '3'
            elif [ "$tl_t" -ge 88 ]; then printf '2'
            elif [ "$tl_t" -ge 84 ]; then printf '1'
            else printf '0'; fi ;;
        balance)
            if [ "$tl_t" -ge 85 ]; then printf '4'
            elif [ "$tl_t" -ge 80 ]; then printf '3'
            elif [ "$tl_t" -ge 75 ]; then printf '2'
            elif [ "$tl_t" -ge 70 ]; then printf '1'
            else printf '0'; fi ;;
        powersave)
            if [ "$tl_t" -ge 80 ]; then printf '4'
            elif [ "$tl_t" -ge 75 ]; then printf '3'
            elif [ "$tl_t" -ge 70 ]; then printf '2'
            elif [ "$tl_t" -ge 66 ]; then printf '1'
            else printf '0'; fi ;;
        *) printf '0' ;;
    esac
}

# 温控档位触发温度（用于 3℃ 回差）。
level_trigger() { # mode level
    case "$1" in
        performance|fast|crazy)
            case "$2" in 1) printf '84';; 2) printf '88';; 3) printf '92';; 4) printf '95';; *) printf '999';; esac ;;
        balance)
            case "$2" in 1) printf '70';; 2) printf '75';; 3) printf '80';; 4) printf '85';; *) printf '999';; esac ;;
        powersave)
            case "$2" in 1) printf '66';; 2) printf '70';; 3) printf '75';; 4) printf '80';; *) printf '999';; esac ;;
        *) printf '999' ;;
    esac
}

# 温控档位对应的 CPU 上限百分比（作用在硬件峰值上，且不会超过当前模式上限）。
level_pct() { # mode level
    case "$1" in
        crazy)
            case "$2" in 1) printf '95';; 2) printf '88';; 3) printf '78';; 4) printf '60';; *) printf '100';; esac ;;
        performance|fast)
            case "$2" in 1) printf '90';; 2) printf '80';; 3) printf '70';; 4) printf '55';; *) printf '100';; esac ;;
        balance|powersave)
            case "$2" in 1) printf '85';; 2) printf '70';; 3) printf '55';; 4) printf '40';; *) printf '100';; esac ;;
        *) printf '100' ;;
    esac
}

# ---------- 温度墙（性能系自定义阈值） ----------
# conf/tempwall = on/off；conf/tempwall.conf = l1..l4（℃）。仅对 performance / fast / crazy 生效，
# 均衡与省电始终使用内置分模式阈值（70/75/80/85 与 66/70/75/80）。
tempwall_default() {
    case "$1" in
        l1) printf '84' ;;
        l2) printf '88' ;;
        l3) printf '92' ;;
        l4) printf '95' ;;
        *) printf '0' ;;
    esac
}

tempwall_get() { # key
    twg_v=
    if [ -f "$CONF/tempwall.conf" ]; then
        while IFS='=' read -r twg_k twg_v2; do
            if [ "$twg_k" = "$1" ]; then twg_v=$twg_v2; break; fi
        done < "$CONF/tempwall.conf"
    fi
    printf '%s' "$twg_v"
}

tempwall_val() { # key → 合法整数（缺失回退默认）
    twv=$(tempwall_get "$1")
    case "$twv" in ''|*[!0-9]*) twv=$(tempwall_default "$1") ;; esac
    printf '%s' "$twv"
}

tempwall_write_all() { # l1 l2 l3 l4
    [ -d "$CONF" ] || mkdir -p "$CONF" 2>/dev/null || return 1
    printf 'l1=%s\nl2=%s\nl3=%s\nl4=%s\n' "$1" "$2" "$3" "$4" > "$CONF/.tempwall.conf.tmp" 2>/dev/null || return 1
    mv -f "$CONF/.tempwall.conf.tmp" "$CONF/tempwall.conf" 2>/dev/null || return 1
    chmod 0600 "$CONF/tempwall.conf" 2>/dev/null
    return 0
}

tempwall_on() { flag_on tempwall; }

# 温度 → 自定义档位 0..4
tempwall_target() { # temp
    tw_t=$1
    tw_l1=$(tempwall_val l1) tw_l2=$(tempwall_val l2) tw_l3=$(tempwall_val l3) tw_l4=$(tempwall_val l4)
    if [ "$tw_t" -ge "$tw_l4" ] 2>/dev/null; then printf '4'
    elif [ "$tw_t" -ge "$tw_l3" ] 2>/dev/null; then printf '3'
    elif [ "$tw_t" -ge "$tw_l2" ] 2>/dev/null; then printf '2'
    elif [ "$tw_t" -ge "$tw_l1" ] 2>/dev/null; then printf '1'
    else printf '0'; fi
}

tempwall_trigger() { # level → 触发温度（用于 3℃ 回差）
    case "$1" in
        1|2|3|4) tempwall_val "l$1" ;;
        *) printf '999' ;;
    esac
}

# 没有 SoC 功耗模型时的通用百分比上限。
generic_pct() {
    case "$1" in
        powersave) printf '55' ;;
        balance) printf '75' ;;
        performance) printf '90' ;;
        fast) printf '95' ;;
        crazy) printf '100' ;;
        *) printf '100' ;;
    esac
}

# ---------- 设备节点 ----------
# 写内核节点并回读校验；失败返回 1，绝不伪造成功。
node_write() { # path value
    [ -e "$1" ] || return 1
    [ -L "$1" ] && return 1
    chmod 0666 "$1" 2>/dev/null
    printf '%s\n' "$2" > "$1" 2>/dev/null || return 1
    nw_rv=$(cat "$1" 2>/dev/null)
    [ "$nw_rv" = "$2" ]
}

read_boot_id() {
    rb=$(cat "$PROC/sys/kernel/random/boot_id" 2>/dev/null | tr -d '-\r\n')
    case "$rb" in ''|*[!0-9A-Fa-f]*) rb=current ;; esac
    printf '%s' "$rb"
}

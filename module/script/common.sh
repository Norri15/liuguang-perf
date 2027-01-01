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
            ''|*[!0-9]*)
                # 持锁进程在 mkdir 与写 pid 之间被杀会留下无 pid 的空锁目录；最多等 1 秒后清理
                if [ "$la_i" -ge 1 ]; then
                    rm -rf "$la_dir" 2>/dev/null
                    continue
                fi
                ;;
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

# 小米 mi_thermald 接管期间 scaling_max_freq 原路径被 dummy 挂载覆盖；mi_thermal.sh 会把
# 真实节点 bind 到 $RUN/mi_thermal_alias/*.max，这里按映射返回已挂载的别名路径。
cpu_max_path() {
    cmp_in=$1
    case "$cmp_in" in
        */scaling_max_freq)
            if [ "$(cat "$STATE/mi_thermal_state" 2>/dev/null)" = active ]; then
                if [ -f "$RUN/mi_thermal_fds.tsv" ]; then
                    while IFS="$TAB" read -r cmp_p cmp_alias; do
                        if [ "$cmp_p" = "$cmp_in" ] && [ -n "$cmp_alias" ] && [ -e "$cmp_alias" ]; then
                            if mount 2>/dev/null | grep -F "$cmp_alias" >/dev/null 2>&1; then
                                printf '%s' "$cmp_alias"
                                return 0
                            fi
                        fi
                    done < "$RUN/mi_thermal_fds.tsv"
                fi
                # 接管状态但别名映射丢失 / 未挂载：返回不存在的路径，绝不退回被 dummy 覆盖的原路径
                printf '/nonexistent/liuguang_mi_thermal_unavailable'
                return 0
            fi
            ;;
    esac
    printf '%s' "$cmp_in"
}

cpu_max_read() { # 原 sysfs 路径 → 输出当前 scaling_max_freq（接管时经真实节点别名）
    cat "$(cpu_max_path "$1")" 2>/dev/null
}

# ---------- 设备节点 ----------
# 写内核节点并回读校验；失败返回 1，绝不伪造成功。
# NW_REASON 记录最近一次结果：ok / missing / symlink / write_fail / readback
# NW_READBACK 记录失败后实际回读值（空表示节点不可读），用于区分权限问题与厂商限频压低。
node_write() { # path value
    NW_REASON=ok
    NW_READBACK=
    nw_path=$(cpu_max_path "$1")
    nw_mapped=0
    [ "$nw_path" = "$1" ] || nw_mapped=1
    [ -e "$nw_path" ] || { NW_REASON=missing; return 1; }
    if [ "$nw_mapped" = 0 ]; then
        [ -L "$nw_path" ] && { NW_REASON=symlink; return 1; }
        chmod 0666 "$nw_path" 2>/dev/null
    fi
    if ! printf '%s\n' "$2" > "$nw_path" 2>/dev/null; then
        NW_REASON=write_fail
        NW_READBACK=$(cat "$nw_path" 2>/dev/null | tr -d ' \r\n')
        return 1
    fi
    nw_rv=$(cat "$nw_path" 2>/dev/null)
    if [ "$nw_rv" = "$2" ]; then
        return 0
    fi
    NW_REASON=readback
    NW_READBACK=$(printf '%s' "$nw_rv" | tr -d ' \r\n')
    return 1
}

read_boot_id() {
    rb=$(cat "$PROC/sys/kernel/random/boot_id" 2>/dev/null | tr -d '-\r\n')
    case "$rb" in ''|*[!0-9A-Fa-f]*) rb=current ;; esac
    printf '%s' "$rb"
}

# ---------- SoC / cpufreq policy 自动探测 ----------
# 探测运行期全部 cpufreq policy，按首核数字升序输出 TSV：
#   first_cpu<TAB>policy_path<TAB>nr<TAB>hw_max<TAB>cpus
# 兼容标准 policy*（related_cpus / affected_cpus）以及只暴露 cpuN/cpufreq 的旧内核。
soc_probe_policies() {
    mkdir -p "$RUNTIME/state" 2>/dev/null
    sp_list="$RUNTIME/state/.soc_probe.$$"
    : > "$sp_list" 2>/dev/null || return 1
    sp_any=0
    for sp_p in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
        [ -d "$sp_p" ] || continue
        sp_hw=$(cat "$sp_p/cpuinfo_max_freq" 2>/dev/null)
        case "$sp_hw" in ''|*[!0-9]*) continue ;; esac
        sp_rel=$(cat "$sp_p/related_cpus" 2>/dev/null)
        [ -n "$sp_rel" ] || sp_rel=$(cat "$sp_p/affected_cpus" 2>/dev/null)
        sp_nr=0 sp_first=-1 sp_cpus=
        for sp_c in $sp_rel; do
            case "$sp_c" in ''|*[!0-9]*) continue ;; esac
            sp_nr=$((sp_nr + 1))
            sp_cpus="$sp_cpus $sp_c"
            if [ "$sp_first" -lt 0 ] || [ "$sp_c" -lt "$sp_first" ]; then sp_first=$sp_c; fi
        done
        if [ "$sp_nr" -le 0 ]; then
            sp_nr=1
            sp_base=${sp_p##*/policy}
            case "$sp_base" in ''|*[!0-9]*) sp_first=0 ;; *) sp_first=$sp_base ;; esac
            sp_cpus=$sp_first
        fi
        sp_cpus=$(printf '%s' "$sp_cpus" | sed 's/^ *//')
        printf '%s\t%s\t%s\t%s\t%s\n' "$sp_first" "$sp_p" "$sp_nr" "$sp_hw" "$sp_cpus" >> "$sp_list"
        sp_any=1
    done
    if [ "$sp_any" = 0 ]; then
        sp_c=0
        while [ "$sp_c" -le 31 ]; do
            sp_p="$SYSFS/devices/system/cpu/cpu$sp_c/cpufreq"
            if [ -r "$sp_p/cpuinfo_max_freq" ]; then
                sp_hw=$(cat "$sp_p/cpuinfo_max_freq" 2>/dev/null)
                case "$sp_hw" in ''|*[!0-9]*) sp_c=$((sp_c + 1)); continue ;; esac
                sp_rel=$(cat "$sp_p/related_cpus" 2>/dev/null)
                sp_nr=0 sp_first=-1 sp_cpus=
                for sp_x in $sp_rel; do
                    case "$sp_x" in ''|*[!0-9]*) continue ;; esac
                    sp_nr=$((sp_nr + 1))
                    sp_cpus="$sp_cpus $sp_x"
                    if [ "$sp_first" -lt 0 ] || [ "$sp_x" -lt "$sp_first" ]; then sp_first=$sp_x; fi
                done
                if [ "$sp_nr" -le 0 ]; then
                    sp_nr=1 sp_first=$sp_c sp_cpus=$sp_c
                elif [ "$sp_first" != "$sp_c" ]; then
                    sp_c=$((sp_c + 1)); continue
                fi
                sp_cpus=$(printf '%s' "$sp_cpus" | sed 's/^ *//')
                sp_canon="$SYSFS/devices/system/cpu/cpufreq/policy$sp_first"
                [ -d "$sp_canon" ] || sp_canon="$sp_p"
                printf '%s\t%s\t%s\t%s\t%s\n' "$sp_first" "$sp_canon" "$sp_nr" "$sp_hw" "$sp_cpus" >> "$sp_list"
            fi
            sp_c=$((sp_c + 1))
        done
    fi
    if [ -s "$sp_list" ]; then
        # policy* 通配符是字典序（policy10 会排在 policy2 前），这里按首核数字排序
        LC_ALL=C sort -t "$TAB" -k1,1n "$sp_list" 2>/dev/null || cat "$sp_list"
    fi
    rm -f "$sp_list" 2>/dev/null
    return 0
}

# 运行期拓扑指纹：簇核数:最高频: 依次拼接（按首核升序）
soc_build_sig() {
    soc_probe_policies | {
        sbs_out=
        while IFS="$TAB" read -r sbs_fc sbs_p sbs_nr sbs_hw sbs_cpus; do
            [ -n "$sbs_nr" ] || continue
            case "$sbs_hw" in ''|*[!0-9]*) continue ;; esac
            sbs_out="$sbs_out$sbs_nr:$sbs_hw:"
        done
        printf '%s' "$sbs_out"
    }
}

# 从已探测的 policy 列表文件生成拓扑指纹（避免重复探测）
soc_sig_from_file() { # probe_file
    ssf_out=
    if [ -f "$1" ]; then
        while IFS="$TAB" read -r ssf_fc ssf_p ssf_nr ssf_hw ssf_cpus; do
            [ -n "$ssf_fc" ] || continue
            case "$ssf_hw" in ''|*[!0-9]*) continue ;; esac
            ssf_out="$ssf_out$ssf_nr:$ssf_hw:"
        done < "$1"
    fi
    printf '%s' "$ssf_out"
}

profile_rows() { # soc
    pr_n=0
    if [ -f "$LG_MODDIR/soc_profiles.tsv" ]; then
        pr_n=$(grep -c "^$1$TAB" "$LG_MODDIR/soc_profiles.tsv" 2>/dev/null)
    fi
    case "$pr_n" in ''|*[!0-9]*) pr_n=0 ;; esac
    printf '%s' "$pr_n"
}

# 取出拓扑指纹里的簇核数序列（空格分隔）
soc_sig_nrs() {
    ssn_in=$1 ssn_out=
    while [ -n "$ssn_in" ]; do
        ssn_nr=${ssn_in%%:*}
        case "$ssn_in" in
            *:*) ssn_in=${ssn_in#*:} ;;
            *) ssn_in= ;;
        esac
        case "$ssn_in" in
            *:*) ssn_in=${ssn_in#*:} ;;
            *) ssn_in= ;;
        esac
        [ -n "$ssn_nr" ] || break
        ssn_out="$ssn_out $ssn_nr"
    done
    printf '%s' "$ssn_out"
}

# 运行期 policy 布局是否与 SoC 策略表一致（簇数量 + 每簇核数都相同）
soc_layout_matches() { # soc [runtime_sig]
    slm_file="$LG_MODDIR/soc_index.tsv"
    [ -f "$slm_file" ] || return 1
    slm_prof=$(grep "^$1$TAB" "$slm_file" 2>/dev/null | head -n 1 | cut -f2)
    [ -n "$slm_prof" ] || return 1
    slm_sig=${2:-$(soc_build_sig)}
    [ -n "$slm_sig" ] || return 1
    slm_a=$(soc_sig_nrs "$slm_prof")
    slm_b=$(soc_sig_nrs "$slm_sig")
    [ -n "$slm_a" ] && [ "$slm_a" = "$slm_b" ]
}

# 由策略表推算某模式相对硬件峰值的平均上限比例（百分比），用于自适应兜底
soc_profile_ratio() { # soc mode
    spr_soc=$1 spr_mode=$2
    if [ "$spr_mode" = crazy ]; then printf '100'; return 0; fi
    [ -f "$LG_MODDIR/soc_profiles.tsv" ] || { printf '0'; return 0; }
    spr_sumc=0 spr_sumt=0
    while IFS="$TAB" read -r sp_s sp_m sp_c sp_f sp_cap sp_typ; do
        [ "$sp_s" = "$spr_soc" ] && [ "$sp_m" = "$spr_mode" ] || continue
        case "$sp_cap" in ''|*[!0-9]*) continue ;; esac
        case "$sp_typ" in ''|*[!0-9]*) continue ;; esac
        [ "$sp_cap" -gt 0 ] && spr_sumc=$((spr_sumc + sp_cap))
        spr_sumt=$((spr_sumt + sp_typ))
    done <<EOF
$(grep "^$spr_soc$TAB$spr_mode$TAB" "$LG_MODDIR/soc_profiles.tsv" 2>/dev/null)
EOF
    if [ "$spr_sumc" -le 0 ] || [ "$spr_sumt" -le 0 ]; then printf '0'; return 0; fi
    printf '%s' "$(( (spr_sumc * 100 + spr_sumt / 2) / spr_sumt ))"
}

# 当前 SoC 实际会采用的策略来源：table（策略表）/ adaptive（按模型比例自适应）/ generic
soc_served_strategy() { # soc [runtime_sig]
    if [ "$1" = __generic__ ] || [ "$1" = "-" ] || [ -z "$1" ]; then printf 'generic'; return 0; fi
    [ "$(profile_rows "$1")" -gt 0 ] || { printf 'generic'; return 0; }
    scs_sig=${2:-$(soc_build_sig)}
    [ -n "$scs_sig" ] || { printf 'generic'; return 0; }
    if soc_layout_matches "$1" "$scs_sig"; then printf 'table'; else printf 'adaptive'; fi
}

# SoC 识别：属性别名 + 真实簇拓扑指纹（允许频点小偏差与属性伪装）
detect_soc() {
    dsp=$( { getprop ro.board.platform; getprop ro.soc.model; getprop ro.product.board; getprop ro.hardware; } 2>/dev/null | tr 'A-Z' 'a-z' | tr '\n' ' ')
    ds_alias=
    if [ -f "$LG_MODDIR/soc_alias.tsv" ]; then
        while IFS="$TAB" read -r dak dasoc; do
            case "$dak" in ''|\#*) continue ;; esac
            case "$dsp" in *"$dak"*) ds_alias=$dasoc; break ;; esac
        done < "$LG_MODDIR/soc_alias.tsv"
    fi
    ds_rt=$(soc_build_sig)
    ds_best=
    ds_bestscore=999999
    if [ -n "$ds_rt" ] && [ -f "$LG_MODDIR/soc_index.tsv" ]; then
        while IFS="$TAB" read -r dname dsig; do
            case "$dname" in ''|\#*) continue ;; esac
            ds_score=0
            ds_ok=1
            ds_rest=$dsig
            ds_rtrest=$ds_rt
            ds_pairs=0
            while [ -n "$ds_rest" ] || [ -n "$ds_rtrest" ]; do
                case "$ds_rest" in
                    '') ds_cnr=; ds_cfreq= ;;
                    *:*) ds_cnr=${ds_rest%%:*}; ds_rest=${ds_rest#*:}
                         case "$ds_rest" in
                             '') ds_cfreq= ;;
                             *:*) ds_cfreq=${ds_rest%%:*}; ds_rest=${ds_rest#*:} ;;
                             *) ds_cfreq=$ds_rest; ds_rest= ;;
                         esac ;;
                    *) ds_ok=0; break ;;
                esac
                case "$ds_rtrest" in
                    '') ds_rnr=; ds_rfreq= ;;
                    *:*) ds_rnr=${ds_rtrest%%:*}; ds_rtrest=${ds_rtrest#*:}
                         case "$ds_rtrest" in
                             '') ds_rfreq= ;;
                             *:*) ds_rfreq=${ds_rtrest%%:*}; ds_rtrest=${ds_rtrest#*:} ;;
                             *) ds_rfreq=$ds_rtrest; ds_rtrest= ;;
                         esac ;;
                    *) ds_ok=0; break ;;
                esac
                [ -n "$ds_cnr" ] && [ -n "$ds_rnr" ] || { ds_ok=0; break; }
                [ "$ds_cnr" = "$ds_rnr" ] || { ds_ok=0; break; }
                case "$ds_cfreq" in ''|*[!0-9]*) ds_ok=0; break ;; esac
                case "$ds_rfreq" in ''|*[!0-9]*) ds_ok=0; break ;; esac
                [ "$ds_cfreq" -gt 0 ] 2>/dev/null || { ds_ok=0; break; }
                ds_diff=$((ds_rfreq - ds_cfreq))
                [ "$ds_diff" -lt 0 ] && ds_diff=$((0 - ds_diff))
                ds_score=$((ds_score + ds_diff * 1000 / ds_cfreq))
                ds_pairs=$((ds_pairs + 1))
            done
            [ "$ds_ok" = 1 ] && [ "$ds_pairs" -gt 0 ] || continue
            [ "$ds_score" -le 80 ] || continue
            case "$dsp" in *"$dname"*) ds_score=$((ds_score - 500)) ;; esac
            [ -n "$ds_alias" ] && [ "$ds_alias" = "$dname" ] && ds_score=$((ds_score - 5000))
            if [ "$ds_score" -lt "$ds_bestscore" ]; then
                ds_best=$dname
                ds_bestscore=$ds_score
            fi
        done < "$LG_MODDIR/soc_index.tsv"
    fi
    if [ -n "$ds_best" ]; then
        if [ -n "$ds_alias" ] && [ "$ds_alias" = "$ds_best" ]; then
            printf '%s\talias' "$ds_best"
        else
            printf '%s\ttopology' "$ds_best"
        fi
    elif [ -n "$ds_alias" ] && [ -f "$LG_MODDIR/soc_profiles.tsv" ] && grep -q "^$ds_alias$TAB" "$LG_MODDIR/soc_profiles.tsv" 2>/dev/null; then
        printf '%s\talias' "$ds_alias"
    else
        printf '__generic__\tgeneric'
    fi
}


# ---------- OPLUS cpufreq_bouncing（CFB）厂商限频兼容 ----------
# 一加 / OPPO / realme 部分骁龙 8 Elite 机型的内核模块 cpufreq_bouncing 通过 freq_qos
# 压住频率，root 写 scaling_max_freq 后回读不变（表现为上限写入失败）。节点存在且
# conf/cfb_unlock 未关闭时：写入 enable=0 释放限制；系统每次亮屏 / 唤醒会重新置 1，
# 由引擎每拍看护重关并强制重写上限；暂停 / 卸载 / 关闭开关时恢复首次接管前的原值。
cfb_node() { printf '%s' "$SYSFS/module/cpufreq_bouncing/parameters/enable"; }
cfb_present() { [ -e "$(cfb_node)" ]; }
cfb_read() {
    cfb_v=
    if [ -r "$(cfb_node)" ]; then
        cfb_v=$(cat "$(cfb_node)" 2>/dev/null | tr -d ' \r\n')
    fi
    printf '%s' "$cfb_v"
}

# 返回值：0 无节点 / 兼容开关关闭 / 原本已关闭；2 原本启用并已关闭（调用方应重写上限）；1 关闭失败
cfb_prepare() {
    cfb_present || return 0
    flag_on cfb_unlock || return 0
    cfb_cur=$(cfb_read)
    case "$cfb_cur" in 0|1) ;; *) return 1 ;; esac
    if [ ! -f "$STATE/cfb_orig" ]; then
        printf '%s\n' "$cfb_cur" > "$STATE/cfb_orig" 2>/dev/null
    fi
    if [ "$cfb_cur" = 0 ]; then
        [ -f "$STATE/cfb_active" ] || printf '1\n' > "$STATE/cfb_active" 2>/dev/null
        return 0
    fi
    chmod 0666 "$(cfb_node)" 2>/dev/null
    printf '0\n' > "$(cfb_node)" 2>/dev/null || return 1
    [ "$(cfb_read)" = 0 ] || return 1
    printf '1\n' > "$STATE/cfb_active" 2>/dev/null
    if [ ! -f "$STATE/cfb_logged" ]; then
        printf '1\n' > "$STATE/cfb_logged" 2>/dev/null
        lg_log info cpu "检测到 OPLUS cpufreq_bouncing（CFB）厂商限频：已临时关闭 enable=0 以应用本模块上限（暂停 / 卸载 / 关闭兼容开关时恢复）"
    fi
    return 2
}

cfb_restore() {
    if cfb_present && { [ -f "$STATE/cfb_active" ] || [ -f "$STATE/cfb_orig" ]; }; then
        cfb_orig=$(cat "$STATE/cfb_orig" 2>/dev/null | tr -d ' \r\n')
        case "$cfb_orig" in 0|1) ;; *) cfb_orig=1 ;; esac
        chmod 0666 "$(cfb_node)" 2>/dev/null
        if printf '%s\n' "$cfb_orig" > "$(cfb_node)" 2>/dev/null; then
            lg_log info cpu "已恢复 cpufreq_bouncing enable=${cfb_orig}"
        fi
    fi
    rm -f "$STATE/cfb_active" "$STATE/cfb_logged" "$STATE/cfb_orig" 2>/dev/null
    return 0
}

# ---------- 小米 HyperOS 限频组件兼容（migt / mi_game / FEAS perfmgr） ----------
# 小米 / Redmi HyperOS 的 migt（mi_game 狂暴引擎）与 FEAS perfmgr 通过 freq_qos 给 CPU
# 设置 max 约束；约束生效时 root 写 scaling_max_freq 会被内核压回（回读低于目标）。
# 平时不主动修改这些参数：只有 cpu_policy 写上限失败时才由 mi_prepare 临时把已知限频
# 参数置为中性值并重试；引擎每拍只对已接管的状态做看护；暂停 / 卸载 / 关闭 mi_unlock
# 时按首次接管前的原值恢复。
mi_migt_dir() {
    if [ -d "$SYSFS/module/migt/parameters" ]; then
        printf '%s' "$SYSFS/module/migt/parameters"
    elif [ -d "$SYSFS/module/mi_game/parameters" ]; then
        printf '%s' "$SYSFS/module/mi_game/parameters"
    fi
}
mi_perfmgr_params_dir() {
    if [ -d "$SYSFS/module/perfmgr/parameters" ]; then
        printf '%s' "$SYSFS/module/perfmgr/parameters"
        return 0
    fi
    for mpd_d in "$SYSFS"/module/*perfmgr*/parameters; do
        [ -d "$mpd_d" ] && { printf '%s' "$mpd_d"; return 0; }
    done
    return 0
}
mi_perfmgr_node() {
    mpd_p=$(mi_perfmgr_params_dir)
    [ -n "$mpd_p" ] && printf '%s' "$mpd_p/perfmgr_enable"
}
mi_msm_node() {
    for msm_p in "$SYSFS/module/msm_performance/parameters/cpu_max_freq" "$SYSFS"/module/*msm_performance*/parameters/cpu_max_freq; do
        [ -e "$msm_p" ] && { printf '%s' "$msm_p"; return 0; }
    done
    return 0
}
mi_msm_present() { [ -n "$(mi_msm_node)" ]; }
mi_glk_dir() { printf '%s' "$PROC/sys/glk"; }
mi_migt_present() {
    [ -n "$(mi_migt_dir)" ] && return 0
    [ -d "$(mi_glk_dir)" ] && return 0
    [ -e "$SYSFS/module/migt" ] && return 0
    [ -e "$SYSFS/module/mi_game" ] && return 0
    return 1
}
mi_perfmgr_present() { [ -n "$(mi_perfmgr_params_dir)" ]; }
mi_present() { mi_migt_present || mi_perfmgr_present || mi_msm_present; }
mi_state_file() { printf '%s/mi_orig.tsv' "$STATE"; }
mi_active() { [ -f "$STATE/mi_active" ]; }

mi_read_raw() { # path -> 单行并压缩空白
    if [ -r "$1" ]; then
        cat "$1" 2>/dev/null | tr '\r\n\t' '   ' | sed 's/  */ /g; s/^ //; s/ $//'
    fi
}
mi_norm() { printf '%s' "$1" | tr -d ' \t\r\n'; }

# "0:3500000 1:0 ..." -> "0:0 1:0 ..."；纯数字或空格式返回 "0"
mi_zero_like() {
    case "$1" in
        *:*)
            mzl_out=
            for mzl_t in $1; do
                mzl_k=${mzl_t%%:*}
                case "$mzl_k" in ''|*[!0-9]*) continue ;; esac
                mzl_out="$mzl_out $mzl_k:0"
            done
            mzl_out=${mzl_out# }
            [ -n "$mzl_out" ] || mzl_out=0
            printf '%s' "$mzl_out" ;;
        *) printf '0' ;;
    esac
}
# 每核 ceiling 抬到 INT_MAX（无约束）；纯数字或空格式返回 2147483647
mi_max_like() {
    case "$1" in
        *:*)
            mml_out=
            for mml_t in $1; do
                mml_k=${mml_t%%:*}
                case "$mml_k" in ''|*[!0-9]*) continue ;; esac
                mml_out="$mml_out $mml_k:2147483647"
            done
            mml_out=${mml_out# }
            [ -n "$mml_out" ] || mml_out=2147483647
            printf '%s' "$mml_out" ;;
        *) printf '2147483647' ;;
    esac
}
mi_zero_tokens() {
    mzt_out=
    for mzt_t in $1; do mzt_out="$mzt_out 0"; done
    mzt_out=${mzt_out# }
    [ -n "$mzt_out" ] || mzt_out=0
    printf '%s' "$mzt_out"
}
# msm_performance cpu_max_freq："0:1996800 4:1996800 7:1958400" -> 每项改为 9999000（解除上限）
mi_high_map() {
    case "$1" in
        *:*)
            mhm_out=
            for mhm_t in $1; do
                mhm_k=${mhm_t%%:*}
                case "$mhm_k" in ''|*[!0-9]*) continue ;; esac
                mhm_out="$mhm_out $mhm_k:9999000"
            done
            mhm_out=${mhm_out# }
            [ -n "$mhm_out" ] && printf '%s' "$mhm_out" ;;
    esac
}

# 读取之前保存的原值（没有则输出空）
mi_orig_get() {
    mog_f=$(mi_state_file)
    [ -f "$mog_f" ] || return 0
    while IFS="$TAB" read -r mog_p mog_v; do
        if [ "$mog_p" = "$1" ]; then
            printf '%s' "$mog_v"
            return 0
        fi
    done < "$mog_f"
}

# 系统温控 cooling_device 是否正在限制 CPU（返回活动项摘要，空表示未检测到）
mi_thermal_summary() {
    mts_out=
    for mts_d in "$SYSFS"/class/thermal/cooling_device*; do
        [ -r "$mts_d/type" ] || continue
        mts_t=$(cat "$mts_d/type" 2>/dev/null)
        case "$mts_t" in
            *cpu*|*CPU*|*cpufreq*|*CPUFREQ*|*core*|*CORE*|*soc*|*SOC*) ;;
            *) continue ;;
        esac
        mts_s=$(cat "$mts_d/cur_state" 2>/dev/null)
        case "$mts_s" in ''|*[!0-9]*) continue ;; esac
        [ "$mts_s" -gt 0 ] 2>/dev/null || continue
        mts_m=$(cat "$mts_d/max_state" 2>/dev/null)
        mts_out="${mts_out:+$mts_out、}${mts_t}=${mts_s}${mts_m:+/$mts_m}"
    done
    printf '%s' "$mts_out"
}

mi_orig_save() { # path orig
    mi_f=$(mi_state_file)
    [ -d "$STATE" ] || mkdir -p "$STATE" 2>/dev/null
    if ! grep -F -q "$1$TAB" "$mi_f" 2>/dev/null; then
        printf '%s\t%s\n' "$1" "$2" >> "$mi_f" 2>/dev/null
    fi
    return 0
}

# 需要时写入并回读；有实际修改时设置 mi_changed=1。不直接写日志，由 mi_prepare 汇总。
mi_write_if_changed() { # path desired
    [ -e "$1" ] || return 0
    mwc_cur=$(mi_read_raw "$1")
    [ "$(mi_norm "$mwc_cur")" = "$(mi_norm "$2")" ] && return 0
    mi_orig_save "$1" "$mwc_cur"
    chmod 0666 "$1" 2>/dev/null
    printf '%s\n' "$2" > "$1" 2>/dev/null || return 0
    mwc_rv=$(mi_read_raw "$1")
    [ "$(mi_norm "$mwc_rv")" = "$(mi_norm "$2")" ] || return 0
    mi_changed=1
    mwc_pd=$(mi_perfmgr_params_dir)
    if [ -n "$mwc_pd" ]; then
        case "$1" in "$mwc_pd"/*) mi_pf_changed=1 ;; esac
    fi
    return 0
}

# 主动接管：把已知的小米限频参数置为中性值并保存原值。
# 返回 2 表示本次有修改（调用方应重写 CPU 上限）；0 无变更 / 未检测到 / 开关关闭。
mi_prepare() {
    mi_present || return 0
    flag_on mi_unlock || return 0
    mi_changed=0
    mi_pf_changed=0
    mi_d=$(mi_migt_dir)
    if [ -n "$mi_d" ]; then
        if [ -e "$mi_d/migt_freq" ]; then
            mi_c=$(mi_read_raw "$mi_d/migt_freq")
            mi_write_if_changed "$mi_d/migt_freq" "$(mi_zero_like "$mi_c")"
        fi
        if [ -e "$mi_d/migt_ceiling_freq" ]; then
            mi_c=$(mi_read_raw "$mi_d/migt_ceiling_freq")
            mi_write_if_changed "$mi_d/migt_ceiling_freq" "$(mi_max_like "$mi_c")"
        fi
        [ -e "$mi_d/glk_disable" ] && mi_write_if_changed "$mi_d/glk_disable" 1
        [ -e "$mi_d/glk_fbreak_enable" ] && mi_write_if_changed "$mi_d/glk_fbreak_enable" 0
        [ -e "$mi_d/glk_freq_limit_start" ] && mi_write_if_changed "$mi_d/glk_freq_limit_start" 0
        [ -e "$mi_d/glk_freq_limit_walt" ] && mi_write_if_changed "$mi_d/glk_freq_limit_walt" 0
    fi
    mi_gd=$(mi_glk_dir)
    if [ -d "$mi_gd" ]; then
        [ -e "$mi_gd/glk_disable" ] && mi_write_if_changed "$mi_gd/glk_disable" 1
        [ -e "$mi_gd/freq_break_enable" ] && mi_write_if_changed "$mi_gd/freq_break_enable" 0
        if [ -e "$mi_gd/game_maxfreq_limit" ]; then
            mi_c=$(mi_read_raw "$mi_gd/game_maxfreq_limit")
            mi_write_if_changed "$mi_gd/game_maxfreq_limit" "$(mi_zero_tokens "$mi_c")"
        fi
    fi
    if mi_msm_present; then
        mi_c=$(mi_read_raw "$(mi_msm_node)")
        mi_want=$(mi_high_map "$mi_c")
        [ -n "$mi_want" ] && mi_write_if_changed "$(mi_msm_node)" "$mi_want"
    fi
    mi_pd=$(mi_perfmgr_params_dir)
    if [ -n "$mi_pd" ]; then
        # FEAS perfmgr：不关闭 perfmgr_enable（关闭会冻结已存在的 freq_qos 上限），
        # 改为把 cpu5_offset / cpu7_offset 抬高到 9000000，使下一次更新时 qos max 被
        # clamp 到 cpuinfo_max_freq（等于无约束）。若旧版 v1.3.2 曾把 perfmgr_enable 写成 0，
        # 这里恢复为接管前原值，让 perfmgr 继续运行以刷新 qos 请求。
        mi_offs=0
        for mi_op in "$mi_pd"/cpu*_offset; do
            [ -e "$mi_op" ] || continue
            mi_offs=1
            mi_write_if_changed "$mi_op" 9000000
        done
        if [ "$mi_offs" = 1 ]; then
            mi_pfn=$(mi_perfmgr_node)
            if [ -n "$mi_pfn" ] && [ -e "$mi_pfn" ]; then
                mi_po=$(mi_orig_get "$mi_pfn")
                if [ -z "$mi_po" ] && [ "$(mi_norm "$(mi_read_raw "$mi_pfn")")" = "0" ]; then
                    # v1.3.2 在 K90 上没记录原值就把 perfmgr_enable 写成了 0，导致 qos 上限冻结；
                    # 新内核有 cpu*_offset 时按默认启用（1）恢复并记录，便于卸载时还原。
                    mi_po=1
                    mi_orig_save "$mi_pfn" "$mi_po"
                fi
                if [ -n "$mi_po" ] && [ "$(mi_norm "$(mi_read_raw "$mi_pfn")")" != "$(mi_norm "$mi_po")" ]; then
                    mi_write_if_changed "$mi_pfn" "$mi_po"
                fi
            fi
        else
            mi_write_if_changed "$(mi_perfmgr_node)" 0
        fi
        [ "$mi_pf_changed" = 1 ] && sleep 0.2 2>/dev/null
    fi
    if [ "$mi_changed" = 1 ]; then
        printf '1\n' > "$STATE/mi_active" 2>/dev/null
        if [ ! -f "$STATE/mi_logged" ]; then
            printf '1\n' > "$STATE/mi_logged" 2>/dev/null
            lg_log info cpu "检测到小米限频组件（migt / FEAS perfmgr）覆盖 CPU 上限：已临时关闭限频参数并重试（暂停 / 卸载 / 关闭兼容开关时恢复）"
        fi
        return 2
    fi
    return 0
}

# 引擎每拍看护：只在已经接管过（state/mi_active）时重新确认，避免对正常小米设备无条件改动。
mi_guard() {
    mi_active || return 0
    mi_prepare
}

mi_restore() {
    if [ -f "$LG_MODDIR/script/mi_thermal.sh" ]; then
        sh "$LG_MODDIR/script/mi_thermal.sh" cleanup >/dev/null 2>&1
    fi
    rm -f "$STATE/mi_thermal_logged" 2>/dev/null
    mi_f=$(mi_state_file)
    mi_n=0
    if [ -f "$mi_f" ]; then
        while IFS="$TAB" read -r mo_p mo_v; do
            [ -n "$mo_p" ] || continue
            [ -e "$mo_p" ] || continue
            chmod 0666 "$mo_p" 2>/dev/null
            if printf '%s\n' "$mo_v" > "$mo_p" 2>/dev/null; then
                mi_n=$((mi_n + 1))
            fi
        done < "$mi_f"
        [ "$mi_n" -gt 0 ] && lg_log info cpu "已恢复小米限频组件参数（${mi_n} 项）"
    fi
    rm -f "$mi_f" "$STATE/mi_active" "$STATE/mi_logged" 2>/dev/null
    return 0
}

# 诊断 / 设备信息用摘要
mi_component_text() {
    mi_ct=
    if mi_migt_present; then mi_ct="migt（狂暴引擎）"; fi
    if mi_perfmgr_present; then
        [ -n "$mi_ct" ] && mi_ct="$mi_ct + "
        mi_ct="${mi_ct}FEAS perfmgr"
    fi
    if mi_msm_present; then
        [ -n "$mi_ct" ] && mi_ct="$mi_ct + "
        mi_ct="${mi_ct}msm_performance"
    fi
    printf '%s' "$mi_ct"
}

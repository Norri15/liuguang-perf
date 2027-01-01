#!/system/bin/sh
# 流光 · 性能调度 —— 线程调度（前台游戏 / 性能向应用的渲染线程 CPU 亲和性）
#
# 纯 Android sh + toybox taskset，不携带任何原生二进制。
# 只改关键线程的 CPU 亲和性（不碰普通线程，不改 nice / 调度类）：
#   RenderThread* / UnityGfxDevice* / RHIThread* / GLThread* / GPUThread* / VulkanThread*
#       → 渲染线程
#   UnityMain* / GameThread*
#       → 主逻辑线程
# 策略：
#   smart（智能，默认）：渲染线程 → 性能簇（除最低频簇外的全部核心）；
#                        主逻辑线程 → 最高频簇
#   prime（激进）       ：渲染线程 → 最高频簇；
#                        主逻辑线程 → 最高频簇最后一颗（同频单簇平台仍用整簇）
# 生效范围：内置 / 手动游戏名单，或分应用规则为 performance / fast / crazy 的前台应用。
# 失效 / 退出前台 / 熄屏 / 关闭开关时恢复被改线程的原始亲和性；记录首次改前的掩码。

. "$(dirname "$0")/common.sh"

GAME_LIST=$LG_MODDIR/game.list
CUSTOM_GAMES=$CONF/custom_games.conf
PERAPP=$CONF/perapp.conf
THREADS_LAST=$STATE/thread_last
THREADS_APPLIED=$STATE/thread_applied.tsv
THREADS_ORIG=$STATE/thread_orig.tsv
THREADS_INFO=$STATE/thread_info
THREADS_TOP=$STATE/thread_topo

threads_supported() { command -v taskset >/dev/null 2>&1; }

rule_mode_of() {
    [ -f "$PERAPP" ] || return 1
    while IFS="$TAB" read -r rm_p rm_m rm_n; do
        case "$rm_p" in ''|\#*) continue ;; esac
        if [ "$rm_p" = "$1" ]; then printf '%s' "$rm_m"; return 0; fi
    done < "$PERAPP"
    return 1
}

# 前台包是否符合线程调度条件：显式性能向规则 > 游戏名单（内置 / 手动）
threads_eligible() {
    te_pkg=$1
    case "$te_pkg" in ''|none) return 1 ;; esac
    te_rule=$(rule_mode_of "$te_pkg" 2>/dev/null)
    if [ -n "$te_rule" ]; then
        case "$te_rule" in
            performance|fast|crazy) return 0 ;;
            *) return 1 ;;
        esac
    fi
    if [ -f "$GAME_LIST" ] && grep -F -q "$te_pkg$TAB" "$GAME_LIST" 2>/dev/null; then return 0; fi
    if [ -f "$CUSTOM_GAMES" ] && grep -F -q "$te_pkg$TAB" "$CUSTOM_GAMES" 2>/dev/null; then return 0; fi
    return 1
}

# CPU 位掩码累加：mask_add <mask> <cpu> → 新掩码
mask_add() {
    ma_m=$1 ma_c=$2
    case "$ma_c" in ''|*[!0-9]*) printf '%s' "$ma_m"; return ;; esac
    [ "$ma_c" -lt 32 ] 2>/dev/null || { printf '%s' "$ma_m"; return; }
    printf '%s' "$(( ma_m | (1 << ma_c) ))"
}

# related_cpus 展开（支持 "0 1 2" 与 "0-3 5" 两种写法），升序去重
cpu_range() {
    for cr_t in $1; do
        case "$cr_t" in
            *-*)
                cr_a=${cr_t%-*}; cr_b=${cr_t#*-}
                case "$cr_a" in ''|*[!0-9]*) continue ;; esac
                case "$cr_b" in ''|*[!0-9]*) continue ;; esac
                while [ "$cr_a" -le "$cr_b" ] && [ "$cr_a" -lt 64 ]; do
                    printf '%s\n' "$cr_a"
                    cr_a=$((cr_a + 1))
                done ;;
            *)
                case "$cr_t" in ''|*[!0-9]*) continue ;; esac
                printf '%s\n' "$cr_t" ;;
        esac
    done | sort -n -u
}

# 计算拓扑掩码，结果放入全局变量：
#   THREADS_R_SMART / THREADS_M_SMART / THREADS_R_PRIME / THREADS_M_PRIME（十六进制）
#   THREADS_CLUSTERS / THREADS_TOP_CNT / THREADS_TOP_MASK / THREADS_PERF_MASK
threads_topo() {
    tt_min=0 tt_max=0 tt_seen=0 tt_clusters=0
    for tt_p in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
        [ -d "$tt_p" ] || continue
        tt_f=$(cat "$tt_p/cpuinfo_max_freq" 2>/dev/null)
        case "$tt_f" in ''|*[!0-9]*) continue ;; esac
        [ "$tt_f" -gt 0 ] 2>/dev/null || continue
        tt_seen=1
        tt_clusters=$((tt_clusters + 1))
        if [ "$tt_min" -eq 0 ] || [ "$tt_f" -lt "$tt_min" ]; then tt_min=$tt_f; fi
        if [ "$tt_f" -gt "$tt_max" ]; then tt_max=$tt_f; fi
    done
    [ "$tt_seen" = 1 ] || return 1

    tt_all=0 tt_perf=0 tt_top=0 tt_top_cnt=0 tt_top1=-1
    for tt_p in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
        [ -d "$tt_p" ] || continue
        tt_f=$(cat "$tt_p/cpuinfo_max_freq" 2>/dev/null)
        case "$tt_f" in ''|*[!0-9]*) continue ;; esac
        [ "$tt_f" -gt 0 ] 2>/dev/null || continue
        for tt_c in $(cpu_range "$(cat "$tt_p/related_cpus" 2>/dev/null)"); do
            tt_all=$(mask_add "$tt_all" "$tt_c")
            if [ "$tt_f" -gt "$tt_min" ]; then tt_perf=$(mask_add "$tt_perf" "$tt_c"); fi
            if [ "$tt_f" -eq "$tt_max" ]; then
                tt_top=$(mask_add "$tt_top" "$tt_c")
                tt_top_cnt=$((tt_top_cnt + 1))
                # tt_c 升序：持续右移得到最高号 CPU
                tt_top1=$tt_c
            fi
        done
    done

    # 单簇 / 同频平台：没有独立小核，性能簇与高频簇都是全部核心，不把主线程钉死在单核
    if [ "$tt_min" -eq "$tt_max" ] || [ "$tt_perf" -eq 0 ]; then tt_perf=$tt_all; fi
    if [ "$tt_top" -eq 0 ]; then tt_top=$tt_all; fi
    if [ "$tt_min" -eq "$tt_max" ] || [ "$tt_top1" -lt 0 ] || [ "$tt_top_cnt" -le 1 ]; then
        tt_main_prime=$tt_top
    else
        tt_main_prime=$(mask_add 0 "$tt_top1")
    fi

    THREADS_CLUSTERS=$tt_clusters
    THREADS_TOP_CNT=$tt_top_cnt
    THREADS_TOP_MASK=$(printf '%x' "$tt_top")
    THREADS_PERF_MASK=$(printf '%x' "$tt_perf")
    THREADS_R_SMART=$THREADS_PERF_MASK
    THREADS_M_SMART=$THREADS_TOP_MASK
    THREADS_R_PRIME=$THREADS_TOP_MASK
    THREADS_M_PRIME=$(printf '%x' "$tt_main_prime")
    return 0
}

# 查找包名对应的进程（pidof 优先，缺失时扫描 $PROC/*/cmdline 的包名段）
threads_find_pids() {
    tfp_pkg=$1
    tfp_out=
    if command -v pidof >/dev/null 2>&1; then
        tfp_out=$(pidof "$tfp_pkg" 2>/dev/null)
    fi
    if [ -n "$tfp_out" ]; then printf '%s' "$tfp_out"; return 0; fi
    for tfp_d in "$PROC"/[0-9]*; do
        [ -r "$tfp_d/cmdline" ] || continue
        tfp_c=$(tr '\0' '\n' < "$tfp_d/cmdline" 2>/dev/null | head -n 1)
        tfp_c=${tfp_c%%:*}
        if [ "$tfp_c" = "$tfp_pkg" ]; then
            printf '%s ' "${tfp_d##*/}"
        fi
    done
    return 0
}

# 为 pkg 绑定关键线程；strategy = smart | prime
threads_apply_for() {
    ta_pkg=$1 ta_strategy=$2
    case "$ta_strategy" in prime) ;; *) ta_strategy=smart ;; esac
    threads_topo || return 1
    if [ "$ta_strategy" = prime ]; then
        ta_rmask=$THREADS_R_PRIME ta_mmask=$THREADS_M_PRIME
    else
        ta_rmask=$THREADS_R_SMART ta_mmask=$THREADS_M_SMART
    fi
    ta_pids=$(threads_find_pids "$ta_pkg")
    ta_bound=0 ta_new=0 ta_fail=0
    for ta_pid in $ta_pids; do
        case "$ta_pid" in ''|*[!0-9]*) continue ;; esac
        ta_dir="$PROC/$ta_pid/task"
        [ -d "$ta_dir" ] || continue
        for ta_cf in "$ta_dir"/*/comm; do
            [ -r "$ta_cf" ] || continue
            ta_tid=${ta_cf%/comm}; ta_tid=${ta_tid##*/}
            case "$ta_tid" in ''|*[!0-9]*) continue ;; esac
            ta_comm=
            IFS= read -r ta_comm < "$ta_cf" 2>/dev/null || :
            ta_comm=${ta_comm%"$TAB"}
            ta_mask=
            case "$ta_comm" in
                RenderThread*|UnityGfxDevice*|UnityGfxThread*|RHIThread*|GLThread*|GPUThread*|VulkanThread*|vulkan*)
                    ta_mask=$ta_rmask ;;
                UnityMain*|GameThread*)
                    ta_mask=$ta_mmask ;;
            esac
            [ -n "$ta_mask" ] || continue
            ta_bound=$((ta_bound + 1))
            if grep -q "^${ta_tid}${TAB}${ta_mask}${TAB}" "$THREADS_APPLIED" 2>/dev/null; then continue; fi

            # 首次改前记录原始亲和性掩码，用于恢复
            if ! grep -q "^${ta_tid}${TAB}" "$THREADS_ORIG" 2>/dev/null; then
                ta_orig=$(taskset -p "$ta_tid" 2>/dev/null | sed -n 's/.*mask:[[:space:]]*//p' | tr -d ' \r\n' | sed 's/^0x//')
                case "$ta_orig" in
                    ''|*[!0-9a-fA-F]*) : ;;
                    *) printf '%s\t%s\t%s\n' "$ta_tid" "$ta_orig" "$ta_pkg" >> "$THREADS_ORIG" ;;
                esac
            fi

            if taskset -p "$ta_mask" "$ta_tid" >/dev/null 2>&1; then
                printf '%s\t%s\t%s\n' "$ta_tid" "$ta_mask" "$ta_pkg" >> "$THREADS_APPLIED"
                ta_new=$((ta_new + 1))
            else
                ta_fail=$((ta_fail + 1))
            fi
        done
    done
    printf '%s\t%s\t%s\t%s\n' "$ta_pkg" "$ta_strategy" "$ta_bound" "$(now_epoch)" > "$THREADS_INFO" 2>/dev/null
    if [ "$ta_new" -gt 0 ] || [ "$ta_fail" -gt 0 ]; then
        lg_log info threads "线程绑定：$ta_pkg [$ta_strategy] 命中 ${ta_bound} 个关键线程，新绑定 ${ta_new}，失败 ${ta_fail}（渲染 0x${ta_rmask} / 主逻辑 0x${ta_mmask}）"
    fi
    return 0
}

# 恢复被改线程的原始亲和性并清理线程状态
threads_restore() {
    tr_n=0
    if [ -f "$THREADS_ORIG" ] && threads_supported; then
        while IFS="$TAB" read -r tr_tid tr_mask tr_pkg; do
            case "$tr_tid" in ''|*[!0-9]*) continue ;; esac
            case "$tr_mask" in ''|*[!0-9a-fA-F]*) continue ;; esac
            if taskset -p "$tr_mask" "$tr_tid" >/dev/null 2>&1; then tr_n=$((tr_n + 1)); fi
        done < "$THREADS_ORIG"
    fi
    if [ "$tr_n" -gt 0 ]; then
        lg_log info threads "已恢复 ${tr_n} 个线程的原始 CPU 亲和性"
    fi
    rm -f "$THREADS_ORIG" "$THREADS_APPLIED" "$THREADS_INFO" "$THREADS_LAST" 2>/dev/null
    return 0
}

# 每拍调用：tick <screen> <fg_pkg> <now> <asleep_cnt>
threads_tick() {
    tk_scr=$1 tk_fg=$2 tk_now=$3 tk_asleep=${4:-0}
    case "$tk_now" in ''|*[!0-9]*) tk_now=$(now_epoch) ;; esac
    case "$tk_asleep" in ''|*[!0-9]*) tk_asleep=0 ;; esac
    tk_last_pkg= tk_last_strategy= tk_last_ts=0
    if [ -f "$THREADS_LAST" ]; then
        IFS="$TAB" read -r tk_last_pkg tk_last_strategy tk_last_ts < "$THREADS_LAST" 2>/dev/null
    fi
    case "$tk_last_ts" in ''|*[!0-9]*) tk_last_ts=0 ;; esac
    tk_strategy=$(conf_get threads_strategy smart)
    case "$tk_strategy" in prime|smart) ;; *) tk_strategy=smart ;; esac

    if [ "$tk_scr" != awake ] || [ "$tk_asleep" -ge 3 ] || [ -z "$tk_fg" ] || [ "$tk_fg" = none ] || ! threads_eligible "$tk_fg"; then
        if [ -n "$tk_last_pkg" ] || [ -s "$THREADS_ORIG" ]; then threads_restore; fi
        return 0
    fi
    if ! threads_supported; then
        if [ "$(cat "$STATE/thread_nosupport" 2>/dev/null)" != 1 ]; then
            printf '1\n' > "$STATE/thread_nosupport" 2>/dev/null
            lg_log warn threads "未找到 taskset 命令，线程调度不可用"
        fi
        return 0
    fi
    rm -f "$STATE/thread_nosupport" 2>/dev/null

    # 同应用同策略：每 12 拍（约 36 秒）重扫一次，捕获运行中新建的线程
    if [ "$tk_fg" = "$tk_last_pkg" ] && [ "$tk_strategy" = "$tk_last_strategy" ] && [ "$tk_last_ts" -gt 0 ] && [ "$tk_now" -ge "$tk_last_ts" ]; then
        if [ $((tk_now - tk_last_ts)) -lt 12 ]; then return 0; fi
    fi
    if [ -n "$tk_last_pkg" ] && [ "$tk_last_pkg" != "$tk_fg" ]; then
        threads_restore
    fi
    printf '%s\t%s\t%s\n' "$tk_fg" "$tk_strategy" "$tk_now" > "$THREADS_LAST" 2>/dev/null
    threads_apply_for "$tk_fg" "$tk_strategy" || :
    return 0
}

threads_info() {
    ti_sup=0; threads_supported && ti_sup=1
    printf 'supported\t%s\n' "$ti_sup"
    ti_strategy=$(conf_get threads_strategy smart)
    case "$ti_strategy" in prime|smart) ;; *) ti_strategy=smart ;; esac
    printf 'strategy\t%s\n' "$ti_strategy"
    if threads_topo; then
        printf 'clusters\t%s\n' "$THREADS_CLUSTERS"
        printf 'top_count\t%s\n' "$THREADS_TOP_CNT"
        printf 'top_mask\t%s\n' "$THREADS_TOP_MASK"
        printf 'perf_mask\t%s\n' "$THREADS_PERF_MASK"
        printf 'render_smart\t%s\n' "$THREADS_R_SMART"
        printf 'main_smart\t%s\n' "$THREADS_M_SMART"
        printf 'render_prime\t%s\n' "$THREADS_R_PRIME"
        printf 'main_prime\t%s\n' "$THREADS_M_PRIME"
    fi
    if [ -f "$THREADS_INFO" ]; then
        IFS="$TAB" read -r ti_pkg ti_strat ti_bound ti_ts < "$THREADS_INFO" 2>/dev/null
        printf 'pkg\t%s\n' "${ti_pkg:--}"
        printf 'bound\t%s\n' "${ti_bound:-0}"
    else
        printf 'pkg\t-\nbound\t0\n'
    fi
}

lg_ensure_dirs
case "$1" in
    tick) threads_tick "${2:-asleep}" "${3:-none}" "${4:-$(now_epoch)}" "${5:-0}" ;;
    clear) threads_restore ;;
    info) threads_info ;;
    *) printf 'usage: %s tick <screen> <fg> <now> <asleep_cnt> | clear | info\n' "$0" >&2; exit 1 ;;
esac

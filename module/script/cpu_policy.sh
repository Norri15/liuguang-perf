#!/system/bin/sh
# 流光 · 性能调度 —— 表驱动 CPU 策略层
#
# 读取构建期生成的 soc_profiles.tsv，把每个簇的 scaling_max_freq 限制到当前
# 模式（可选再乘温控系数）对应的真实 OPP：
#   1. 优先写标准 cpufreq 节点并回读校验；
#   2. 标准节点被厂商拒绝时，按 MTK PPM / cpufreq_limits 用户上限兜底；
#   3. 没有任何可用节点时如实返回失败，不伪造成功；
#   4. cap_khz=0（crazy 档）表示运行期取 cpuinfo_max_freq。
#
# 与参考实现相比：温控系数直接作为 apply 的第二参数参与 OPP 选择，
# 不再由独立的 thermal_guard 进程另写一份 thermal_base 基线，也就没有
# “温控写回旧模式上限 / 两个进程互抢节点”的竞争。

. "$(dirname "$0")/common.sh"

TABLE=$LG_MODDIR/soc_profiles.tsv
BOOTCAP=$STATE/boot_caps.tsv
BOOTIDF=$STATE/boot_id
PPM_STATE=$STATE/ppm_clusters
PPM_MAX=$PROC/ppm/policy/hard_userlimit_max_cpu_freq
CPUFREQ_LIMITS=$PROC/cpufreq/cpufreq_limits

cpu_log() { lg_log info cpu "$*"; }

snapshot_boot() {
    sb_bid=$(read_boot_id)
    sb_old=$(cat "$BOOTIDF" 2>/dev/null)
    if [ "$sb_bid" = "$sb_old" ] && [ -s "$BOOTCAP" ]; then
        return 0
    fi
    : > "$BOOTCAP.tmp" 2>/dev/null || return 1
    for sb_p in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
        [ -d "$sb_p" ] || continue
        [ -r "$sb_p/scaling_max_freq" ] || continue
        sb_max=$(cpu_max_read "$sb_p/scaling_max_freq")
        sb_min=$(cat "$sb_p/scaling_min_freq" 2>/dev/null)
        case "$sb_max" in ''|*[!0-9]*) continue ;; esac
        case "$sb_min" in ''|*[!0-9]*) sb_min=0 ;; esac
        printf '%s\t%s\t%s\n' "$sb_p" "$sb_min" "$sb_max" >> "$BOOTCAP.tmp" 2>/dev/null || return 1
    done
    mv -f "$BOOTCAP.tmp" "$BOOTCAP" 2>/dev/null || return 1
    printf '%s\n' "$sb_bid" > "$BOOTIDF" 2>/dev/null
    return 0
}

find_policy() { # cluster_idx first_cpu
    fp_idx=$1 fp_fc=$2
    fp_list=${LG_POLICY_LIST:-}
    fp_tmp=
    if [ -z "$fp_list" ] || [ ! -f "$fp_list" ]; then
        fp_tmp="$RUNTIME/.findpolicy.$$"
        soc_probe_policies > "$fp_tmp" 2>/dev/null
        fp_list=$fp_tmp
    fi
    # 运行期自动探测：按首核数字匹配（兼容 policy* 与 cpuN/cpufreq，不受 policy10 字典序影响）
    while IFS="$TAB" read -r fp_xfc fp_xp fp_xnr fp_xhw fp_xcpus; do
        [ -n "$fp_xfc" ] || continue
        if [ "$fp_fc" -ge 0 ] 2>/dev/null && [ "$fp_xfc" = "$fp_fc" ]; then
            printf '%s' "$fp_xp"
            [ -n "$fp_tmp" ] && rm -f "$fp_tmp" 2>/dev/null
            return 0
        fi
    done < "$fp_list"
    if [ "$fp_fc" -ge 0 ] 2>/dev/null; then
        for fp_p in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
            [ -d "$fp_p" ] || continue
            fp_rel=$(cat "$fp_p/related_cpus" 2>/dev/null)
            case " $fp_rel " in
                *" $fp_fc "*)
                    printf '%s' "$fp_p"
                    [ -n "$fp_tmp" ] && rm -f "$fp_tmp" 2>/dev/null
                    return 0 ;;
            esac
        done
    fi
    fp_n=0
    while IFS="$TAB" read -r fp_xfc fp_xp fp_xnr fp_xhw fp_xcpus; do
        [ -n "$fp_xfc" ] || continue
        if [ "$fp_n" = "$fp_idx" ]; then
            printf '%s' "$fp_xp"
            [ -n "$fp_tmp" ] && rm -f "$fp_tmp" 2>/dev/null
            return 0
        fi
        fp_n=$((fp_n + 1))
    done < "$fp_list"
    [ -n "$fp_tmp" ] && rm -f "$fp_tmp" 2>/dev/null
    return 1
}

# 在 scaling_available_frequencies 中选不高于目标值的最高真实 OPP；
# 没有可用表时退回目标值或 cpuinfo_max_freq。
pick_opp() { # policy_dir target_khz
    po_p=$1 po_t=$2 po_best=0
    po_f=$po_p/scaling_available_frequencies
    if [ -r "$po_f" ]; then
        for po_v in $(cat "$po_f" 2>/dev/null); do
            case "$po_v" in ''|*[!0-9]*) continue ;; esac
            if [ "$po_t" -le 0 ] || [ "$po_v" -le "$po_t" ]; then
                [ "$po_v" -gt "$po_best" ] && po_best=$po_v
            fi
        done
        if [ "$po_best" -gt 0 ]; then printf '%s' "$po_best"; return 0; fi
    fi
    po_hw=$(cat "$po_p/cpuinfo_max_freq" 2>/dev/null)
    case "$po_hw" in ''|*[!0-9]*) return 1 ;; esac
    if [ "$po_t" -le 0 ] || [ "$po_t" -ge "$po_hw" ]; then
        printf '%s' "$po_hw"
    else
        printf '%s' "$po_t"
    fi
}

ppm_clear() {
    [ -f "$PPM_STATE" ] || return 0
    while read -r pc; do
        case "$pc" in ''|*[!0-9]*) continue ;; esac
        for pn in "$PPM_MAX" "$CPUFREQ_LIMITS"; do
            [ -e "$pn" ] || continue
            chmod 0666 "$pn" 2>/dev/null
            printf '%s 0\n' "$pc" > "$pn" 2>/dev/null
        done
    done < "$PPM_STATE"
    rm -f "$PPM_STATE" 2>/dev/null
    return 0
}

ppm_write() { # cluster target_khz policy_dir
    pw_cl=$1 pw_t=$2 pw_p=$3
    for pn in "$PPM_MAX" "$CPUFREQ_LIMITS"; do
        [ -e "$pn" ] || continue
        chmod 0666 "$pn" 2>/dev/null
        printf '%s %s\n' "$pw_cl" "$pw_t" > "$pn" 2>/dev/null || continue
        pw_rv=$(cpu_max_read "$pw_p/scaling_max_freq")
        [ "$pw_rv" = "$pw_t" ] || continue
        printf '%s\n' "$pw_cl" >> "$PPM_STATE" 2>/dev/null
        return 0
    done
    return 1
}

apply_limit() { # policy_dir target_khz cluster_idx
    al_p=$1 al_t=$2 al_ci=$3
    al_min=$(cat "$al_p/scaling_min_freq" 2>/dev/null)
    case "$al_min" in ''|*[!0-9]*) al_min=0 ;; esac
    if [ "$al_min" -gt "$al_t" ] 2>/dev/null; then
        al_low=$(pick_opp "$al_p" "$al_t") || al_low=$al_t
        node_write "$al_p/scaling_min_freq" "$al_low" 2>/dev/null
    fi
    if node_write "$al_p/scaling_max_freq" "$al_t"; then
        return 0
    fi
    if ppm_write "$al_ci" "$al_t" "$al_p"; then
        cpu_log "簇 $al_ci 标准节点写 ${al_t}kHz 被拒，已走 MTK PPM 兜底"
        return 0
    fi
    return 1
}

# top-app / foreground 的 uclamp.min：温和的软下限，不锁死频率；节点缺失则跳过。
apply_uclamp() {
    case "$1" in
        powersave) au_v=0 ;;
        balance) au_v=0 ;;
        performance) au_v=64 ;;
        fast) au_v=128 ;;
        crazy) au_v=220 ;;
        *) au_v=0 ;;
    esac
    for au_d in "$DEV/cpuctl/top-app" "$DEV/cpuctl/foreground"; do
        [ -e "$au_d/cpu.uclamp.min" ] || continue
        node_write "$au_d/cpu.uclamp.min" "$au_v" 2>/dev/null && return 0
    done
    return 0
}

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

# 把 node_write 的失败分类转成日志说明（区分权限问题与厂商 freq_qos 压低回读）
cpu_fail_why() {
    case "$NW_REASON" in
        readback) printf '写后回读 %s，疑似被厂商限频 / QoS 压住' "${NW_READBACK:-空}" ;;
        write_fail) printf '写节点失败（权限 / 只读），回读 %s' "${NW_READBACK:-空}" ;;
        missing) printf '节点不存在' ;;
        symlink) printf '节点是符号链接，已跳过' ;;
        *) printf '标准节点与 PPM 均被拒' ;;
    esac
}

# 执行一轮完整策略（table / adaptive / generic 兜底），结果写入全局 aa_ok / aa_fail / aa_src。
# 独立成函数以便小米限频兼容接管后整轮重试，不复制三套选频逻辑。
cpu_apply_strategy() {
    aa_ok=0
    aa_fail=0
    aa_strat=generic
    if [ -s "$aa_rows" ]; then
        if soc_layout_matches "$aa_soc" "$aa_sig"; then aa_strat=table; else aa_strat=adaptive; fi
    fi
    aa_src=$aa_strat
    if [ "$aa_strat" = table ]; then
        LG_POLICY_LIST="$aa_plist"
        while IFS="$TAB" read -r ci fc cap typ; do
            aa_policy=$(find_policy "$ci" "$fc") || { cpu_log "找不到簇 $ci（首核 $fc）的 cpufreq policy"; aa_fail=$((aa_fail + 1)); continue; }
            aa_hw=$(cat "$aa_policy/cpuinfo_max_freq" 2>/dev/null)
            case "$aa_hw" in ''|*[!0-9]*) aa_fail=$((aa_fail + 1)); continue ;; esac
            aa_cap=$cap
            if [ "$aa_cap" -gt 0 ] 2>/dev/null && [ "$typ" -gt 0 ] 2>/dev/null; then
                # 频点自适应：真实最高频与模型典型频偏差超过 2%（如 for Galaxy 超频版）时等比校正上限
                aa_dd=$((aa_hw - typ))
                [ "$aa_dd" -lt 0 ] && aa_dd=$((0 - aa_dd))
                if [ $((aa_dd * 100)) -gt $((typ * 2)) ]; then
                    aa_cap=$((cap * aa_hw / typ))
                    [ "$aa_cap" -le 0 ] && aa_cap=$cap
                fi
            fi
            [ "$aa_cap" -le 0 ] 2>/dev/null && aa_cap=$aa_hw
            if [ "$aa_pct" -lt 100 ] 2>/dev/null; then
                aa_th=$((aa_hw * aa_pct / 100))
                [ "$aa_th" -lt "$aa_cap" ] && aa_cap=$aa_th
            fi
            [ "$aa_cap" -gt "$aa_hw" ] && aa_cap=$aa_hw
            aa_target=$(pick_opp "$aa_policy" "$aa_cap") || { aa_fail=$((aa_fail + 1)); continue; }
            if apply_limit "$aa_policy" "$aa_target" "$ci"; then
                aa_ok=$((aa_ok + 1))
            else
                aa_fail=$((aa_fail + 1))
                cpu_log "簇 $ci 写上限失败：目标 ${aa_cap}kHz，选中 ${aa_target}kHz（$(cpu_fail_why)）"
            fi
        done < "$aa_rows"
    elif [ "$aa_strat" = adaptive ]; then
        # 运行期 policy 布局与该 SoC 策略表不同（例如 for Galaxy 把两档 A720 合并成 5 核 policy、
        # 或厂商屏蔽了部分核心）：用模型各档平均上限比例 × 每个真实 policy 的最高频点自适应折算。
        aa_ratio=$(soc_profile_ratio "$aa_soc" "$aa_mode")
        case "$aa_ratio" in ''|*[!0-9]*|0) aa_ratio=0 ;; esac
        if [ "$aa_ratio" -gt 0 ]; then
            aa_ci=0
            while IFS="$TAB" read -r af_fc af_p af_nr af_hw af_cpus; do
                [ -n "$af_fc" ] || continue
                case "$af_hw" in ''|*[!0-9]*) af_hw=0 ;; esac
                [ "$af_hw" -gt 0 ] || { aa_ci=$((aa_ci + 1)); continue; }
                aa_cap=$((af_hw * aa_ratio * aa_pct / 10000))
                [ "$aa_cap" -le 0 ] && aa_cap=$af_hw
                [ "$aa_cap" -gt "$af_hw" ] && aa_cap=$af_hw
                aa_target=$(pick_opp "$af_p" "$aa_cap") || { aa_fail=$((aa_fail + 1)); aa_ci=$((aa_ci + 1)); continue; }
                if apply_limit "$af_p" "$aa_target" "$aa_ci"; then
                    aa_ok=$((aa_ok + 1))
                else
                    aa_fail=$((aa_fail + 1))
                    cpu_log "自适应写上限失败：policy $af_p 目标 ${aa_cap}kHz，选中 ${aa_target}kHz（$(cpu_fail_why)）"
                fi
                aa_ci=$((aa_ci + 1))
            done < "$aa_plist"
        fi
    fi
    if [ "$aa_ok" -le 0 ]; then
        aa_src=generic
        aa_ok=0
        aa_fail=0
        aa_pmode=$(generic_pct "$aa_mode")
        aa_eff=$((aa_pmode * aa_pct / 100))
        aa_idx=0
        while IFS="$TAB" read -r ag_fc ag_p ag_nr ag_hw ag_cpus; do
            [ -n "$ag_fc" ] || continue
            aa_ci=$aa_idx
            aa_idx=$((aa_idx + 1))
            case "$ag_hw" in ''|*[!0-9]*) continue ;; esac
            aa_cap=$((ag_hw * aa_eff / 100))
            [ "$aa_cap" -le 0 ] && aa_cap=$ag_hw
            aa_target=$(pick_opp "$ag_p" "$aa_cap") || continue
            if apply_limit "$ag_p" "$aa_target" "$aa_ci"; then
                aa_ok=$((aa_ok + 1))
            else
                aa_fail=$((aa_fail + 1))
                cpu_log "通用兜底写上限失败：policy $ag_p 目标 ${aa_cap}kHz，选中 ${aa_target}kHz（$(cpu_fail_why)）"
            fi
        done < "$aa_plist"
    fi
}

do_apply() { # mode [thermal_pct]
    aa_mode=$1
    aa_pct=${2:-100}
    valid_mode "$aa_mode" || { printf 'invalid mode: %s\n' "$aa_mode" >&2; return 1; }
    valid_uint "$aa_pct" || aa_pct=100
    [ "$aa_pct" -gt 100 ] 2>/dev/null && aa_pct=100
    [ "$aa_pct" -lt 20 ] 2>/dev/null && aa_pct=20
    lg_ensure_dirs
    lock_acquire cpu_policy 20 || { cpu_log "另一个 CPU 策略实例正在运行，跳过模式 $aa_mode"; return 1; }
    ppm_clear
    snapshot_boot || :
    # OPLUS CFB 厂商限频兼容：写上限前先临时关闭 cpufreq_bouncing，否则 scaling_max_freq 回读不变
    cfb_prepare
    cfb_rc=$?
    if [ "$cfb_rc" = 1 ]; then
        cpu_log "检测到 OPLUS cpufreq_bouncing（CFB）但写入 enable=0 失败，scaling_max_freq 可能被厂商限频覆盖"
    fi
    # 小米限频兼容只在已接管过时先重新确认，首次接管延迟到实际写入失败后（避免误关正常设备的 FEAS）
    if mi_active; then mi_prepare >/dev/null 2>&1; fi
    # 每拍只探测一次运行期 cpufreq policy，后续自动识别 / 策略表 / 自适应 / 通用兜底共用
    aa_plist="$RUNTIME/.policies.$$"
    soc_probe_policies > "$aa_plist" 2>/dev/null
    aa_sig=$(soc_sig_from_file "$aa_plist")
    aa_soc=$(conf_get soc '')
    aa_saved_sig=$(conf_get soc_sig '')
    # 自动识别：首次升级（无 soc_sig）、拓扑变化（系统更新 / 换机恢复）或旧 SoC 无策略表时重新匹配
    if [ -n "$aa_sig" ]; then
        if [ -z "$aa_saved_sig" ] || [ "$aa_sig" != "$aa_saved_sig" ] || [ -z "$aa_soc" ] ||
           { [ "$aa_soc" != __generic__ ] && [ "$(profile_rows "$aa_soc")" -le 0 ]; }; then
            aa_det=$(detect_soc)
            aa_dsoc=${aa_det%%"$TAB"*}
            aa_dsrc=${aa_det#*"$TAB"}
            conf_set soc "$aa_dsoc"
            conf_set soc_source "$aa_dsrc"
            conf_set soc_sig "$aa_sig"
            cpu_log "自动识别 SoC=${aa_dsoc}（${aa_dsrc}），运行期拓扑 ${aa_sig}"
            aa_soc=$aa_dsoc
        fi
    elif [ -z "$aa_soc" ]; then
        aa_soc=__generic__
    fi
    aa_rows="$RUNTIME/.rows.$$"
    : > "$aa_rows" 2>/dev/null
    if [ -f "$TABLE" ] && [ "$aa_soc" != __generic__ ]; then
        # 用 grep 先筛出本 SoC + 模式的几行，避免在 shell 里逐行扫全表
        grep "^$aa_soc$TAB$aa_mode$TAB" "$TABLE" 2>/dev/null | cut -f3-6 > "$aa_rows"
    fi
    cpu_apply_strategy
    if [ "$aa_fail" -gt 0 ]; then
        aa_tms=$(mi_thermal_summary)
        [ -n "$aa_tms" ] && cpu_log "注意：系统温控 cooling_device 正在限制 CPU（${aa_tms}），实际频率会取系统温控与本模块上限中较小值"
    fi
    # 小米 HyperOS：标准节点写失败且检测到 migt / mi_game / FEAS perfmgr / msm_performance 时，临时关闭厂商限频参数后整轮重试一次
    if [ "$aa_fail" -gt 0 ] && mi_present && flag_on mi_unlock; then
        cpu_log "上限写入失败（$(cpu_fail_why)），尝试接管小米限频组件（$(mi_component_text)）后重试"
        mi_prepare >/dev/null 2>&1
        cpu_apply_strategy
    fi
    rm -f "$aa_rows" 2>/dev/null
    rm -f "$aa_plist" 2>/dev/null
    LG_POLICY_LIST=
    if [ "$aa_ok" -gt 0 ]; then
        apply_uclamp "$aa_mode"
        printf '%s\n' "$aa_mode" > "$STATE/cur_mode.tmp" 2>/dev/null && mv -f "$STATE/cur_mode.tmp" "$STATE/cur_mode" 2>/dev/null
        printf '%s\n' "$aa_pct" > "$STATE/applied_pct.tmp" 2>/dev/null && mv -f "$STATE/applied_pct.tmp" "$STATE/applied_pct" 2>/dev/null
        printf '%s\n' "$aa_src" > "$STATE/applied_source.tmp" 2>/dev/null && mv -f "$STATE/applied_source.tmp" "$STATE/applied_source" 2>/dev/null
        cpu_log "已应用 $aa_mode（温控系数 ${aa_pct}%，来源 ${aa_src}）：${aa_ok} 簇成功 / ${aa_fail} 簇失败（SoC ${aa_soc}）"
        lock_release cpu_policy
        printf 'ok\tpolicy\t%s\t%s\t%s\t%s\n' "$aa_mode" "$aa_pct" "$aa_soc" "$aa_src"
        return 0
    fi
    cpu_log "模式 $aa_mode 应用失败：没有可写的 cpufreq 节点（SoC ${aa_soc}）"
    lock_release cpu_policy
    return 1
}

do_restore() {
    lg_ensure_dirs
    lock_acquire cpu_policy 20 || return 1
    ppm_clear
    # 先归还 mi_thermald 接管（卸载 dummy 与真实别名 / 恢复 mi 参数），
    # 再写回开机边界，避免把上限写进 dummy 文件。
    mi_restore
    if [ -s "$BOOTCAP" ]; then
        while IFS="$TAB" read -r rp rmin rmax; do
            [ -n "$rp" ] || continue
            [ -e "$rp/scaling_max_freq" ] || continue
            case "$rmin" in ''|*[!0-9]*) rmin=0 ;; esac
            case "$rmax" in ''|*[!0-9]*) continue ;; esac
            [ "$rmin" -gt 0 ] 2>/dev/null && node_write "$rp/scaling_min_freq" "$rmin" 2>/dev/null
            node_write "$rp/scaling_max_freq" "$rmax" 2>/dev/null
        done < "$BOOTCAP"
    fi
    for rd in "$DEV/cpuctl/top-app" "$DEV/cpuctl/foreground"; do
        [ -e "$rd/cpu.uclamp.min" ] && node_write "$rd/cpu.uclamp.min" 0 2>/dev/null
    done
    # 恢复 OPLUS CFB 厂商限频原值（通常恢复为系统默认启用）
    cfb_restore
    rm -f "$STATE/cur_mode" "$STATE/applied_pct" "$STATE/applied_source" "$STATE/counters" 2>/dev/null
    lock_release cpu_policy
    printf 'ok\trestore\n'
    return 0
}

do_status() {
    ds_soc=$(conf_get soc __generic__)
    ds_mode=$(cat "$STATE/cur_mode" 2>/dev/null)
    [ -n "$ds_mode" ] || ds_mode=$(conf_get manual_mode performance)
    ds_rows=0
    if [ -f "$TABLE" ]; then
        while IFS="$TAB" read -r s m ci fc cap typ; do
            case "$s" in ''|\#*) continue ;; esac
            [ "$s" = "$ds_soc" ] && ds_rows=$((ds_rows + 1))
        done < "$TABLE"
    fi
    printf 'mode\t%s\n' "$ds_mode"
    printf 'soc\t%s\n' "$ds_soc"
    printf 'rows\t%s\n' "$ds_rows"
    printf 'pct\t%s\n' "$(cat "$STATE/applied_pct" 2>/dev/null || printf 100)"
    printf 'source\t%s\n' "$(cat "$STATE/applied_source" 2>/dev/null || printf none)"
}

case "$1" in
    apply) do_apply "$2" "${3:-100}" ;;
    snapshot) lg_ensure_dirs; snapshot_boot && printf 'ok\tsnapshot\n' ;;
    restore) do_restore ;;
    status) do_status ;;
    current) cat "$STATE/cur_mode" 2>/dev/null ;;
    *) printf 'usage: %s apply MODE [PCT] | snapshot | restore | status | current\n' "$0" >&2; exit 1 ;;
esac

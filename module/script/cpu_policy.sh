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
        sb_max=$(cat "$sb_p/scaling_max_freq" 2>/dev/null)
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
    if [ "$fp_fc" -ge 0 ] 2>/dev/null; then
        for fp_p in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
            [ -d "$fp_p" ] || continue
            fp_rel=$(cat "$fp_p/related_cpus" 2>/dev/null)
            case " $fp_rel " in
                *" $fp_fc "*) printf '%s' "$fp_p"; return 0 ;;
            esac
        done
    fi
    fp_n=0
    for fp_p in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
        [ -d "$fp_p" ] || continue
        if [ "$fp_n" = "$fp_idx" ]; then printf '%s' "$fp_p"; return 0; fi
        fp_n=$((fp_n + 1))
    done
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
        pw_rv=$(cat "$pw_p/scaling_max_freq" 2>/dev/null)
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
    aa_soc=$(conf_get soc __generic__)
    aa_ok=0
    aa_fail=0
    aa_rows="$RUNTIME/.rows.$$"
    : > "$aa_rows" 2>/dev/null
    if [ -f "$TABLE" ]; then
        # 用 grep 先筛出本 SoC + 模式的几行，避免在 shell 里逐行扫 1400 行全表
        grep "^$aa_soc$TAB$aa_mode$TAB" "$TABLE" 2>/dev/null | cut -f3-6 > "$aa_rows"
    fi
    aa_src=generic
    if [ -s "$aa_rows" ]; then
        aa_src=table
        while IFS="$TAB" read -r ci fc cap typ; do
            aa_policy=$(find_policy "$ci" "$fc") || { cpu_log "找不到簇 $ci（首核 $fc）的 cpufreq policy"; aa_fail=$((aa_fail + 1)); continue; }
            aa_hw=$(cat "$aa_policy/cpuinfo_max_freq" 2>/dev/null)
            case "$aa_hw" in ''|*[!0-9]*) aa_fail=$((aa_fail + 1)); continue ;; esac
            aa_cap=$cap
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
                cpu_log "簇 $ci 写上限失败：目标 ${aa_cap}kHz，选中 ${aa_target}kHz（标准节点与 PPM 均被拒）"
            fi
        done < "$aa_rows"
    fi
    rm -f "$aa_rows" 2>/dev/null
    if [ "$aa_ok" -le 0 ]; then
        aa_src=generic
        aa_ok=0
        aa_fail=0
        aa_pmode=$(generic_pct "$aa_mode")
        aa_eff=$((aa_pmode * aa_pct / 100))
        aa_idx=0
        for aa_policy in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
            [ -d "$aa_policy" ] || continue
            aa_ci=$aa_idx
            aa_idx=$((aa_idx + 1))
            aa_hw=$(cat "$aa_policy/cpuinfo_max_freq" 2>/dev/null)
            case "$aa_hw" in ''|*[!0-9]*) continue ;; esac
            aa_cap=$((aa_hw * aa_eff / 100))
            [ "$aa_cap" -le 0 ] && aa_cap=$aa_hw
            aa_target=$(pick_opp "$aa_policy" "$aa_cap") || continue
            if apply_limit "$aa_policy" "$aa_target" "$aa_ci"; then
                aa_ok=$((aa_ok + 1))
            else
                aa_fail=$((aa_fail + 1))
            fi
        done
    fi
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

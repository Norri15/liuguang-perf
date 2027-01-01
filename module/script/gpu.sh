#!/system/bin/sh
# 流光 · 性能调度 —— GPU 分模式频率窗口
#
# 只使用设备真实 OPP 表与已有节点，不写死频点、不升压、不关闭内核热控：
#   * 高通 kgsl：performance/fast/crazy 按真实 OPP 设置 min_freq/max_freq 窗口，
#     powersave/balance 还原开机原值；
#   * Mali / MTK devfreq：performance/fast/crazy 抬高表内下限并收紧阈值，
#     powersave/balance 还原开机原值。

. "$(dirname "$0")/common.sh"

MODE=${1:-balance}
valid_mode "$MODE" || { printf 'usage: %s MODE\n' "$0" >&2; exit 1; }

GPU_ORIG=$STATE/gpu_orig
GPU_BOOT=$STATE/gpu_boot
gpu_log() { lg_log info gpu "$*"; }

gpu_state_init() {
    gsi_bid=$(read_boot_id)
    gsi_old=$(cat "$GPU_BOOT" 2>/dev/null)
    if [ "$gsi_bid" != "$gsi_old" ]; then
        rm -rf "$GPU_ORIG" 2>/dev/null
        mkdir -p "$GPU_ORIG" 2>/dev/null
        printf '%s\n' "$gsi_bid" > "$GPU_BOOT" 2>/dev/null
    fi
    mkdir -p "$GPU_ORIG" 2>/dev/null
}

save_orig() { # key path
    [ -e "$GPU_ORIG/$1" ] && return 0
    if [ -f "$2" ]; then
        cat "$2" 2>/dev/null > "$GPU_ORIG/$1" || printf '__missing__\n' > "$GPU_ORIG/$1"
    else
        printf '__missing__\n' > "$GPU_ORIG/$1"
    fi
}

restore_orig() { # key path
    [ -f "$GPU_ORIG/$1" ] || return 0
    ro_v=$(cat "$GPU_ORIG/$1" 2>/dev/null)
    case "$ro_v" in ''|'__missing__') return 0 ;; esac
    node_write "$2" "$ro_v" 2>/dev/null || :
}

# 表格中选不高于 pct 的最高 OPP；表为空时退回 ceiling*pct/100。
gpu_pick_max() { # file ceiling pct
    gp_best=0
    if [ -r "$1" ]; then
        for gp_v in $(cat "$1" 2>/dev/null); do
            case "$gp_v" in ''|*[!0-9]*) continue ;; esac
            [ "$gp_v" -gt "$2" ] && continue
            [ "$gp_v" -le $(( $2 * $3 / 100 )) ] || continue
            [ "$gp_v" -gt "$gp_best" ] && gp_best=$gp_v
        done
    fi
    if [ "$gp_best" -le 0 ]; then
        gp_best=$(( $2 * $3 / 100 ))
        [ "$gp_best" -le 0 ] && gp_best=$2
    fi
    printf '%s' "$gp_best"
}

# 选不低于 pct 的最低 OPP（给 min_freq 当频率地板用）。
gpu_pick_floor() { # file ceiling pct
    gp_t=$(( $2 * $3 / 100 ))
    gp_pick=0
    if [ -r "$1" ]; then
        for gp_v in $(cat "$1" 2>/dev/null); do
            case "$gp_v" in ''|*[!0-9]*) continue ;; esac
            [ "$gp_v" -gt "$2" ] && continue
            if [ "$gp_v" -ge "$gp_t" ]; then
                if [ "$gp_pick" -eq 0 ] || [ "$gp_v" -lt "$gp_pick" ]; then gp_pick=$gp_v; fi
            fi
        done
    fi
    if [ "$gp_pick" -le 0 ]; then
        gp_pick=$gp_t
        [ "$gp_pick" -le 0 ] && gp_pick=$2
    fi
    printf '%s' "$gp_pick"
}

apply_kgsl() {
    ak_dev=$SYSFS/class/kgsl/kgsl-3d0
    ak_df=$ak_dev/devfreq
    [ -d "$ak_dev" ] || return 1
    [ -r "$ak_df/available_frequencies" ] || [ -r "$ak_df/max_freq" ] || return 1
    ak_avail=$ak_df/available_frequencies
    ak_ceil=$(cat "$ak_df/max_freq" 2>/dev/null)
    case "$ak_ceil" in ''|*[!0-9]*) ak_ceil=0 ;; esac
    if [ "$ak_ceil" -le 0 ] && [ -r "$ak_avail" ]; then
        for ak_v in $(cat "$ak_avail" 2>/dev/null); do
            case "$ak_v" in ''|*[!0-9]*) continue ;; esac
            [ "$ak_v" -gt "$ak_ceil" ] && ak_ceil=$ak_v
        done
    fi
    [ "$ak_ceil" -gt 0 ] || return 0

    if [ "$MODE" = powersave ] || [ "$MODE" = balance ]; then
        restore_orig kgsl_min_freq "$ak_df/min_freq"
        restore_orig kgsl_max_freq "$ak_df/max_freq"
        gpu_log "高通 GPU($MODE)：已还原开机窗口"
        return 0
    fi

    save_orig kgsl_min_freq "$ak_df/min_freq"
    save_orig kgsl_max_freq "$ak_df/max_freq"
    case "$MODE" in
        performance) ak_maxp=80; ak_minp=45 ;;
        fast) ak_maxp=90; ak_minp=60 ;;
        crazy) ak_maxp=100; ak_minp=80 ;;
        *) return 0 ;;
    esac
    ak_max=$(gpu_pick_max "$ak_avail" "$ak_ceil" "$ak_maxp")
    ak_min=$(gpu_pick_floor "$ak_avail" "$ak_ceil" "$ak_minp")
    [ "$ak_min" -gt "$ak_max" ] && ak_min=$ak_max
    node_write "$ak_df/min_freq" "$ak_min" 2>/dev/null || :
    node_write "$ak_df/max_freq" "$ak_max" 2>/dev/null || :
    gpu_log "高通 GPU($MODE)：min=${ak_min} max=${ak_max}（上限 ${ak_ceil}）"
    return 0
}

apply_mali_dev() { # dev_dir index
    am_dev=$1 am_idx=$2
    [ -d "$am_dev" ] || return 0
    am_avail=$am_dev/available_frequencies
    am_ceil=$(cat "$am_dev/max_freq" 2>/dev/null)
    case "$am_ceil" in ''|*[!0-9]*) am_ceil=0 ;; esac
    if [ "$am_ceil" -le 0 ] && [ -r "$am_avail" ]; then
        for am_v in $(cat "$am_avail" 2>/dev/null); do
            case "$am_v" in ''|*[!0-9]*) continue ;; esac
            [ "$am_v" -gt "$am_ceil" ] && am_ceil=$am_v
        done
    fi
    [ "$am_ceil" -gt 0 ] || return 0
    am_key="mali${am_idx}"

    if [ "$MODE" = powersave ] || [ "$MODE" = balance ]; then
        restore_orig "$am_key.min_freq" "$am_dev/min_freq"
        restore_orig "$am_key.upthreshold" "$am_dev/upthreshold"
        restore_orig "$am_key.downdifferential" "$am_dev/downdifferential"
        gpu_log "Mali GPU$am_idx($MODE)：已还原开机下限与阈值"
        return 0
    fi

    save_orig "$am_key.min_freq" "$am_dev/min_freq"
    save_orig "$am_key.upthreshold" "$am_dev/upthreshold"
    save_orig "$am_key.downdifferential" "$am_dev/downdifferential"
    case "$MODE" in
        performance) am_pct=50; am_up=85; am_down=15 ;;
        fast) am_pct=65; am_up=90; am_down=10 ;;
        crazy) am_pct=80; am_up=95; am_down=5 ;;
        *) return 0 ;;
    esac
    am_min=$(gpu_pick_floor "$am_avail" "$am_ceil" "$am_pct")
    if node_write "$am_dev/min_freq" "$am_min" 2>/dev/null; then
        gpu_log "Mali GPU$am_idx($MODE)：min_freq 抬到 ${am_min}（上限 ${am_ceil}）"
    else
        gpu_log "Mali GPU$am_idx($MODE)：min_freq 不可写，已跳过"
    fi
    node_write "$am_dev/upthreshold" "$am_up" 2>/dev/null || :
    node_write "$am_dev/downdifferential" "$am_down" 2>/dev/null || :
    return 0
}

lg_ensure_dirs
gpu_state_init

if [ -d "$SYSFS/class/kgsl/kgsl-3d0" ]; then
    apply_kgsl
    exit 0
fi

am_idx=0
for am_dev in "$SYSFS"/class/devfreq/*; do
    [ -d "$am_dev" ] || continue
    [ -r "$am_dev/available_frequencies" ] || [ -r "$am_dev/max_freq" ] || continue
    am_real=$(readlink -f "$am_dev" 2>/dev/null)
    case "$am_dev $am_real" in
        *mali*|*Mali*|*gpufreq*|*mtk*gpu*|*gpu*mali*)
            apply_mali_dev "$am_dev" "$am_idx"
            am_idx=$((am_idx + 1)) ;;
    esac
done
exit 0

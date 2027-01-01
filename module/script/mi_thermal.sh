#!/system/bin/sh
# 流光 · 性能调度 —— 小米 mi_thermald CPU 限频接管
#
# Redmi K90（HyperOS 4 / 骁龙 8 Elite）上，mi_thermald 同时通过两条路压低 CPU 上限：
#   1) 向 /sys/class/thermal/thermal_message/cpu_limits 写 "cpu0 <kHz>" / "cpu6 <kHz>"；
#   2) 直接向 cpufreq/policy*/scaling_max_freq 写入更低上限（进程启动时打开多份 fd）。
# 两条路最终都让 root 写 scaling_max_freq 的回读被压回，表现为「写后回读 …，疑似被厂商限频」。
#
# 本脚本不关闭 mi_thermald：它仍然管理 GPU / 充电 / 屏幕 / 电池温控，只做三件事：
#   1) 用 bind mount 把真实 cpu_limits 与各 policy 的 scaling_max_freq 先「复制」到
#      $RUN/mi_thermal_alias/ 下的别名文件（同一 kernfs 节点，读写等价于真实节点）；
#   2) 再用空文件 dummy bind-mount 覆盖原路径，拦截 mi_thermald 后续写入，并重启
#      mi_thermald 让它打开被覆盖后的路径；同时经别名把 cpu_limits 抬到各簇硬件最高频；
#   3) 模块自己的 cpu_policy 通过 common.sh 的 cpu_max_path() 走别名读写 scaling_max_freq。
# 不依赖持有 fd 的后台进程，没有进程继承 adb/WebUI 的 socket 导致调用挂起的问题。
#
# 引擎每拍调用 `tick <TEMP>`：
#   * TEMP ≥ 80℃：卸载全部 dummy/别名、重启 mi_thermald 归还温控；
#   * 回落 ≤ 70℃：重新接管；
#   * 关闭 mi_unlock / 暂停 / 卸载：cleanup 恢复原状。
# 接管期间本模块自己的温控闸门 / 温度墙 / 内核 LMH 仍在工作。

. "$(dirname "$0")/common.sh"

MIT_TM="$SYSFS/class/thermal/thermal_message"
MIT_NODE="$MIT_TM/cpu_limits"
MIT_DUMMY="$RUN/thermal_cpu_limits.dummy"
MIT_ALIAS="$RUN/mi_thermal_alias"
MIT_MAP="$RUN/mi_thermal_fds.tsv"
MIT_STATE="$STATE/mi_thermal_state"
MIT_LOGGED="$STATE/mi_thermal_logged"
MIT_MAX_TEMP=80
MIT_RESUME_TEMP=70
MIT_BB=

# toybox mount 不支持 --make-private，需借用 KSU / Magisk / APatch 自带的 busybox。
# 如果不把真实节点别名设为私有，mount --bind dummy 到原路径时会被 sysfs 共享挂载组
# 传播到别名上，把别名也盖住，模块写入就会写进 dummy 文件而不是真实节点。
mit_find_busybox() {
    [ -n "$MIT_BB" ] && return 0
    for mit_b in busybox /data/adb/ksu/bin/busybox /data/adb/magisk/busybox /data/adb/ap/bin/busybox /data/adb/modules/busybox-ndk/system/bin/busybox; do
        if [ -x "$mit_b" ] || command -v "$mit_b" >/dev/null 2>&1; then
            MIT_BB=$mit_b
            return 0
        fi
    done
    return 1
}

mit_make_private() {
    mit_find_busybox || return 1
    "$MIT_BB" mount --make-private "$1" 2>/dev/null
}

mit_umount_all_of() { # 逐层卸载同一挂载点（防止异常退出留下堆叠挂载）
    mit_uo=0
    while [ "$mit_uo" -lt 4 ]; do
        umount "$1" 2>/dev/null || break
        mit_uo=$((mit_uo + 1))
    done
}

mit_unmount_all() {
    for mit_u in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
        [ -e "$mit_u" ] || continue
        mit_umount_all_of "$mit_u/scaling_max_freq"
    done
    mit_umount_all_of "$MIT_NODE"
    if [ -d "$MIT_ALIAS" ]; then
        for mit_ua in "$MIT_ALIAS"/*; do
            [ -e "$mit_ua" ] || [ -L "$mit_ua" ] || continue
            mit_umount_all_of "$mit_ua"
        done
        rm -rf "$MIT_ALIAS" 2>/dev/null
    fi
    rm -f "$MIT_DUMMY" "$MIT_MAP" 2>/dev/null
}

mit_mounted() {
    mit_mnt=$(mount 2>/dev/null)
    printf '%s\n' "$mit_mnt" | grep -F "thermal_message/cpu_limits" >/dev/null 2>&1 || return 1
    printf '%s\n' "$mit_mnt" | grep -F "$MIT_ALIAS/cpu_limits" >/dev/null 2>&1 || return 1
    for mit_m in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
        [ -e "$mit_m" ] || continue
        printf '%s\n' "$mit_mnt" | grep -F "$mit_m/scaling_max_freq" >/dev/null 2>&1 || return 1
        printf '%s\n' "$mit_mnt" | grep -F "$MIT_ALIAS/policy${mit_m##*/policy}.max" >/dev/null 2>&1 || return 1
    done
    return 0
}

mit_service_running() {
    case "$(getprop init.svc.mi_thermald 2>/dev/null)" in
        running|starting|restarting) return 0 ;;
        *) return 1 ;;
    esac
}

# 停止 mi_thermald → 卸载全部 dummy/别名并清理 → 再启动，让它重新打开真实节点。
mit_restore_service() {
    setprop ctl.stop mi_thermald 2>/dev/null
    sleep 0.3 2>/dev/null
    mit_unmount_all
    setprop ctl.start mi_thermald 2>/dev/null
    sleep 0.5 2>/dev/null
}

mit_release() {
    mit_r_state=$(cat "$MIT_STATE" 2>/dev/null)
    if [ "$mit_r_state" = active ] || [ -d "$MIT_ALIAS" ] || mount 2>/dev/null | grep -F "thermal_message/cpu_limits" >/dev/null 2>&1; then
        mit_restore_service
        return 0
    fi
    return 1
}

mit_engage() {
    rm -f "$MIT_STATE" 2>/dev/null
    mit_unmount_all
    mkdir -p "$MIT_ALIAS" "$RUN" "$STATE" 2>/dev/null || return 1
    : > "$MIT_DUMMY" 2>/dev/null || { mit_unmount_all; return 1; }
    : > "$MIT_MAP" 2>/dev/null || { mit_unmount_all; return 1; }
    [ -e "$MIT_NODE" ] || { mit_unmount_all; return 1; }

    # 1) 把真实节点 bind 到 /data 下的别名文件（同一 kernfs 文件，读写等价），并设私有防传播
    : > "$MIT_ALIAS/cpu_limits" 2>/dev/null || { mit_unmount_all; return 1; }
    if ! mount --bind "$MIT_NODE" "$MIT_ALIAS/cpu_limits" >/dev/null 2>&1; then
        mit_unmount_all
        return 1
    fi
    if ! mit_make_private "$MIT_ALIAS/cpu_limits"; then
        mit_restore_service
        return 1
    fi
    mit_pol=0
    for mit_p in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
        [ -r "$mit_p/cpuinfo_max_freq" ] || continue
        [ -e "$mit_p/scaling_max_freq" ] || continue
        mit_alias="$MIT_ALIAS/policy${mit_p##*/policy}.max"
        : > "$mit_alias" 2>/dev/null || continue
        if mount --bind "$mit_p/scaling_max_freq" "$mit_alias" >/dev/null 2>&1; then
            if mit_make_private "$mit_alias"; then
                printf '%s\t%s\n' "$mit_p/scaling_max_freq" "$mit_alias" >> "$MIT_MAP"
                mit_pol=$((mit_pol + 1))
            else
                umount "$mit_alias" 2>/dev/null
            fi
        fi
    done
    if [ "$mit_pol" -le 0 ]; then
        mit_restore_service
        return 1
    fi

    # 2) 用 dummy 覆盖原路径，阻挡 mi_thermald 后续写入
    if ! mount --bind "$MIT_DUMMY" "$MIT_NODE" >/dev/null 2>&1; then
        mit_restore_service
        return 1
    fi
    mit_bind_fail=0
    while IFS="$TAB" read -r mit_mp mit_ma; do
        [ -n "$mit_mp" ] || continue
        if ! mount --bind "$MIT_DUMMY" "$mit_mp" >/dev/null 2>&1; then
            mit_bind_fail=1
            break
        fi
    done < "$MIT_MAP"
    if [ "$mit_bind_fail" = 1 ]; then
        mit_restore_service
        return 1
    fi
    # 校验别名仍指向真实 scaling_max_freq（防止挂载传播 / 误挂 dummy 导致后续写进空文件）
    mit_alias_ok=1
    while IFS="$TAB" read -r mit_mp mit_ma; do
        [ -n "$mit_ma" ] || continue
        case "$(cat "$mit_ma" 2>/dev/null)" in
            ''|*[!0-9]*) mit_alias_ok=0; break ;;
        esac
    done < "$MIT_MAP"
    if [ "$mit_alias_ok" != 1 ]; then
        mit_restore_service
        return 1
    fi

    # 3) 重启 mi_thermald，让它后续打开的是被 dummy 覆盖的路径
    setprop ctl.stop mi_thermald 2>/dev/null
    sleep 0.3 2>/dev/null
    setprop ctl.start mi_thermald 2>/dev/null
    sleep 0.5 2>/dev/null

    # 4) 经真实 cpu_limits 别名把 QoS 上限抬到各簇硬件最高频（一次打开连续写，兼容只写节点）
    mit_wrote=0
    if exec 3>"$MIT_ALIAS/cpu_limits" 2>/dev/null; then
        for mit_p in "$SYSFS"/devices/system/cpu/cpufreq/policy*; do
            [ -r "$mit_p/cpuinfo_max_freq" ] || continue
            mit_cpu=${mit_p##*/policy}
            case "$mit_cpu" in ''|*[!0-9]*) continue ;; esac
            mit_hw=$(cat "$mit_p/cpuinfo_max_freq" 2>/dev/null)
            case "$mit_hw" in ''|*[!0-9]*) continue ;; esac
            if printf 'cpu%s %s\n' "$mit_cpu" "$mit_hw" >&3 2>/dev/null; then
                mit_wrote=$((mit_wrote + 1))
            fi
        done
        exec 3>&-
    fi
    if [ "$mit_wrote" -le 0 ] || [ -s "$MIT_DUMMY" ]; then
        mit_restore_service
        return 1
    fi
    printf 'active\n' > "$MIT_STATE" 2>/dev/null
    return 0
}

cmd_tick() {
    mt_temp=${1:-0}
    case "$mt_temp" in ''|*[!0-9]*) mt_temp=0 ;; esac
    lg_ensure_dirs
    mt_state=$(cat "$MIT_STATE" 2>/dev/null)

    if ! flag_on mi_unlock || [ ! -e "$MIT_NODE" ]; then
        if [ "$mt_state" = active ] || [ -d "$MIT_ALIAS" ] || mit_mounted; then
            mit_release
        fi
        rm -f "$MIT_STATE" "$MIT_LOGGED" 2>/dev/null
        return 0
    fi

    if [ "$mt_state" = active ]; then
        if ! mit_mounted; then
            if mit_engage; then
                lg_log info mi_thermal "检测到 mi_thermald 接管挂载丢失，已重新接管"
                printf 'engaged\n'
            else
                mit_restore_service
                rm -f "$MIT_STATE" 2>/dev/null
                lg_log warn mi_thermal "接管挂载丢失且重新接管失败，已归还 mi_thermald 温控"
            fi
            return 0
        fi
        if [ "$mt_temp" -gt 0 ] && [ "$mt_temp" -ge "$MIT_MAX_TEMP" ]; then
            mit_release
            printf 'hot\n' > "$MIT_STATE" 2>/dev/null
            lg_log warn mi_thermal "CPU 温度 ${mt_temp}℃ 达到阈值 ${MIT_MAX_TEMP}℃，已归还 mi_thermald CPU 温控（本模块温控闸门 / 温度墙仍生效）"
            printf 'released\n'
        fi
        return 0
    fi

    if [ "$mt_state" = hot ]; then
        if [ "$mt_temp" -gt 0 ] && [ "$mt_temp" -le "$MIT_RESUME_TEMP" ] && mit_service_running; then
            if mit_engage; then
                lg_log info mi_thermal "CPU 温度 ${mt_temp}℃ 已回落，重新接管 mi_thermald CPU 限频"
                printf 'engaged\n'
            fi
        fi
        return 0
    fi

    if ! mit_service_running; then
        return 0
    fi
    if [ "$mt_temp" -gt 0 ] && [ "$mt_temp" -ge "$MIT_MAX_TEMP" ]; then
        return 0
    fi
    if mit_engage; then
        if [ ! -f "$MIT_LOGGED" ]; then
            printf '1\n' > "$MIT_LOGGED" 2>/dev/null
            lg_log info mi_thermal "已接管 mi_thermald CPU 限频（拦截 thermal_message/cpu_limits 与 scaling_max_freq，保留 GPU / 充电 / 屏幕温控；CPU 结温 ≥ ${MIT_MAX_TEMP}℃ 自动归还）"
        fi
        printf 'engaged\n'
    else
        lg_log warn mi_thermal "接管 mi_thermald CPU 限频失败（bind mount 或节点写入失败）"
    fi
}

cmd_cleanup() {
    lg_ensure_dirs
    mt_state=$(cat "$MIT_STATE" 2>/dev/null)
    if [ "$mt_state" = active ] || [ -d "$MIT_ALIAS" ] || mount 2>/dev/null | grep -F "thermal_message/cpu_limits" >/dev/null 2>&1; then
        mit_release
        rm -f "$MIT_STATE" "$MIT_LOGGED" 2>/dev/null
        lg_log info mi_thermal "已归还 mi_thermald CPU 温控并恢复原状"
        return 0
    fi
    mit_unmount_all
    rm -f "$MIT_STATE" 2>/dev/null
    return 0
}

case "${1:-}" in
    tick) cmd_tick "${2:-0}" ;;
    cleanup) cmd_cleanup ;;
    *) printf 'usage: %s tick <temp_c> | cleanup\n' "$0" >&2; exit 1 ;;
esac

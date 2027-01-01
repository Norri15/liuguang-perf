#!/system/bin/sh
# 流光 · 性能调度 —— 开机服务
# 等待开机完成 → 初始化（SoC 检测 / 开机频率快照 / 默认配置）→ 守护循环。
# 守护循环兼任监督者：engine 意外退出会被自动拉起；模块被停用或标记删除时
# 退出循环并还原本次开机的频率边界。

MODDIR=${0%/*}
RROOT=/data/adb/liuguang_perf
RUN=$RROOT/run
SPIDFILE=$RUN/service.pid
mkdir -p "$RUN" 2>/dev/null

KO_ANC=" $$ $PPID "
ko_p=$PPID
ko_n=0
while [ -n "$ko_p" ] && [ "$ko_p" != 0 ] && [ "$ko_n" -lt 8 ]; do
    ko_next=
    while read -r ko_k ko_v _; do
        [ "$ko_k" = "PPid:" ] && { ko_next=$ko_v; break; }
    done < "/proc/$ko_p/status" 2>/dev/null
    [ -n "$ko_next" ] || break
    case "$KO_ANC" in *" $ko_next "*) break ;; esac
    KO_ANC="$KO_ANC$ko_next "
    ko_p=$ko_next
    ko_n=$((ko_n + 1))
done

# 单实例：结束旧的 service.sh / engine.sh loop（重复安装或管理器重复执行 service.sh
# 会遗留多个守护循环与决策引擎，它们互相切档、重复写节点，必须先清理干净）。
kill_old_instance() {
    ko_sig=$1
    for ko_d in /proc/[0-9]*; do
        ko_pid=${ko_d#/proc/}
        [ "$ko_pid" = "$$" ] && continue
        case "$KO_ANC" in *" $ko_pid "*) continue ;; esac
        ko_cmd=$(tr '\0' ' ' < "$ko_d/cmdline" 2>/dev/null)
        case "$ko_cmd" in
            *"$MODDIR/service.sh"*|*"/data/adb/modules/liuguang_perf/service.sh"*|*"$MODDIR/script/engine.sh loop"*|*"/data/adb/modules/liuguang_perf/script/engine.sh loop"*)
                kill "-$ko_sig" "$ko_pid" 2>/dev/null ;;
        esac
    done
}
kill_old_instance TERM
sleep 1
kill_old_instance KILL
rm -f "$RUN/engine.pid" 2>/dev/null
printf '%s\n' "$$" > "$SPIDFILE" 2>/dev/null

# 有的管理器解包不保留可执行位，启动前统一修复一次
chmod 0755 "$MODDIR"/script/*.sh "$MODDIR"/*.sh 2>/dev/null

# 等待开机完成（最多 180 秒）
i=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$i" -lt 180 ]; do
    sleep 1
    i=$((i + 1))
done

# 初始化：检测 SoC（拓扑指纹）、记录本次开机原始频率边界、补齐缺失的默认配置
sh "$MODDIR/script/control.sh" init >/dev/null 2>&1

# 清理旧实例可能遗留的 mi_thermald 接管挂载
[ -f "$MODDIR/script/mi_thermal.sh" ] && sh "$MODDIR/script/mi_thermal.sh" cleanup >/dev/null 2>&1

# 用户在 WebUI 暂停了调度服务：本次开机不启动引擎
if [ "$(cat "$RROOT/conf/enabled" 2>/dev/null)" = "off" ]; then
    rm -f "$SPIDFILE" 2>/dev/null
    exit 0
fi

# 屏幕超频：开机后按配置应用一次（未开启时脚本自身直接返回）
if [ "$(cat "$RROOT/conf/display_oc" 2>/dev/null)" = "on" ]; then
    sh "$MODDIR/script/display.sh" apply >/dev/null 2>&1 || :
fi

while [ -d "$MODDIR" ] && [ ! -f "$MODDIR/disable" ] && [ ! -f "$MODDIR/remove" ]; do
    if [ "$(cat "$RROOT/conf/enabled" 2>/dev/null)" = "off" ]; then
        break
    fi
    sh "$MODDIR/script/engine.sh" loop
    sleep 2
done

sh "$MODDIR/script/engine.sh" stop >/dev/null 2>&1
[ -f "$MODDIR/script/mi_thermal.sh" ] && sh "$MODDIR/script/mi_thermal.sh" cleanup >/dev/null 2>&1
rm -f "$SPIDFILE" 2>/dev/null

# 模块被停用 / 删除时还原开机频率边界（用户主动暂停时 cmd_engine off 已经还原过）
if [ ! -f "$RROOT/conf/enabled" ] || [ "$(cat "$RROOT/conf/enabled" 2>/dev/null)" != "off" ]; then
    sh "$MODDIR/script/cpu_policy.sh" restore >/dev/null 2>&1
    sh "$MODDIR/script/threads.sh" clear >/dev/null 2>&1
    sh "$MODDIR/script/display.sh" restore >/dev/null 2>&1
fi
exit 0

#!/system/bin/sh
# 流光 · 性能调度 —— 开机服务
# 等待开机完成 → 初始化（SoC 检测 / 开机频率快照 / 默认配置）→ 守护循环。
# 守护循环兼任监督者：engine 意外退出会被自动拉起；模块被停用或标记删除时
# 退出循环并还原本次开机的频率边界。

MODDIR=${0%/*}
RROOT=/data/adb/liuguang_perf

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

# 用户在 WebUI 暂停了调度服务：本次开机不启动引擎
if [ "$(cat "$RROOT/conf/enabled" 2>/dev/null)" = "off" ]; then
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

# 模块被停用 / 删除时还原开机频率边界（用户主动暂停时 cmd_engine off 已经还原过）
if [ ! -f "$RROOT/conf/enabled" ] || [ "$(cat "$RROOT/conf/enabled" 2>/dev/null)" != "off" ]; then
    sh "$MODDIR/script/cpu_policy.sh" restore >/dev/null 2>&1
    sh "$MODDIR/script/threads.sh" clear >/dev/null 2>&1
    sh "$MODDIR/script/display.sh" restore >/dev/null 2>&1
fi
exit 0

#!/system/bin/sh
# 流光 · 性能调度 —— 安装脚本（Magisk / KernelSU / APatch 通用）
#
# 纯脚本模块：不携带 busybox / 可执行文件，不依赖设备 ABI。
# 安装阶段完成：权限修复、完整性校验、开关与默认配置落盘、SoC 识别与开机频率快照。

SKIPUNZIP=0
MODPATH="${MODPATH:-$MODDIR}"
RROOT=/data/adb/liuguang_perf

type ui_print >/dev/null 2>&1 || ui_print() { echo "$1"; }
type abort >/dev/null 2>&1 || abort() { ui_print "$1"; exit 1; }

VERSION="$(grep '^version=' "$MODPATH/module.prop" 2>/dev/null | head -n 1 | cut -d= -f2)"
note() { ui_print "- $1"; }

ui_print "* 流光 · 性能调度 ${VERSION}"
ui_print "* 表驱动 CPU 策略：cpufreq policy 自动识别（骁龙 8 Gen 3 及以上自适应），五档独立上限"
ui_print "* 单进程决策引擎：自动调频 / 温控闸门 / 低电量守护 / 启动爆发 / 全应用规则"
ui_print "* 扩展能力：温度墙调整（性能系 L1–L4 自定义）· 线程调度（关键线程绑核）· 屏幕超频（高刷解锁 / 自定义 Hz）"
ui_print ""
if [ "$(id -u 2>/dev/null)" != "0" ]; then
    ui_print "! 当前不是 root 环境，模块初始化可能不完整（请在管理器中刷入）"
fi

# ---- 架构说明：本模块无原生二进制，不强制 arm64 ----
ABI="$(getprop ro.product.cpu.abi 2>/dev/null)"
case "$ABI" in
    arm64*) note "架构 ${ABI}（arm64）" ;;
    '') note "未读取到 ro.product.cpu.abi，继续安装" ;;
    *) note "架构 ${ABI}：模块为纯脚本实现，不依赖 arm64 二进制，可继续使用" ;;
esac

# ---- 权限标准化：先授权，再校验 ----
fix_perms() {
    for f in "$MODPATH"/customize.sh "$MODPATH"/*.sh "$MODPATH"/script/*.sh; do
        [ -f "$f" ] || continue
        chown 0:0 "$f" 2>/dev/null
        chmod 0755 "$f" 2>/dev/null
    done
    [ -f "$MODPATH/module.prop" ] && chmod 0644 "$MODPATH/module.prop" 2>/dev/null
    for f in "$MODPATH"/webroot/* "$MODPATH"/webroot/img/* "$MODPATH"/*.tsv "$MODPATH"/game.list; do
        [ -f "$f" ] && chmod 0644 "$f" 2>/dev/null
    done
    return 0
}
fix_perms

# ---- 完整性校验 ----
for req in module.prop service.sh soc_profiles.tsv soc_index.tsv soc_alias.tsv game.list \
           script/common.sh script/cpu_policy.sh script/engine.sh script/control.sh script/gpu.sh \
           script/threads.sh script/display.sh \
           webroot/index.html webroot/style.css webroot/core.js webroot/app.js \
           webroot/img/nahida.png webroot/img/nahida-avatar.png; do
    [ -s "$MODPATH/$req" ] || abort "! 安装包不完整：缺少 ${req}，请重新下载完整 zip"
done
sh -n "$MODPATH/script/control.sh" 2>/dev/null || abort "! script/control.sh 语法检查失败"
sh -n "$MODPATH/script/engine.sh" 2>/dev/null || abort "! script/engine.sh 语法检查失败"
sh -n "$MODPATH/script/cpu_policy.sh" 2>/dev/null || abort "! script/cpu_policy.sh 语法检查失败"
sh -n "$MODPATH/script/threads.sh" 2>/dev/null || abort "! script/threads.sh 语法检查失败"
sh -n "$MODPATH/script/display.sh" 2>/dev/null || abort "! script/display.sh 语法检查失败"

# ---- 其它调度模块提示（只提示，不删除、不修改）----
for other in /data/adb/modules/uperf /data/adb/modules/nanhe_ovo /data/adb/modules/nanhe_ovo_thread; do
    [ -d "$other" ] && ui_print "! 检测到其它调度模块 ${other}：多套策略同时写 CPU 上限可能互相覆盖"
done

# ---- 初始化运行时并保留既有配置（升级不覆盖用户规则）----
INIT_OUT=$(sh "$MODPATH/script/control.sh" init 2>&1)
if [ $? -ne 0 ]; then
    ui_print "! 运行时初始化失败：${INIT_OUT}"
    abort "! 无法创建 ${RROOT}，请确认 /data 已挂载且有 root 权限"
fi
INIT_SOC=$(printf '%s\n' "$INIT_OUT" | grep '^soc' | head -n 1 | cut -f2)
INIT_SRC=$(printf '%s\n' "$INIT_OUT" | grep '^source' | head -n 1 | cut -f2)
INIT_ROWS=$(printf '%s\n' "$INIT_OUT" | grep '^rows' | head -n 1 | cut -f2)
INIT_STRAT=$(printf '%s\n' "$INIT_OUT" | grep '^strategy' | head -n 1 | cut -f2)
case "$INIT_STRAT" in
    adaptive) INIT_STXT="自适应折算" ;;
    table) INIT_STXT="策略表" ;;
    *) INIT_STXT="通用百分比" ;;
esac
if [ -n "$INIT_SOC" ] && [ "$INIT_SOC" != "__generic__" ]; then
    note "SoC 自动识别：${INIT_SOC}（来源 ${INIT_SRC}，策略表 ${INIT_ROWS:-0} 行，应用方式 ${INIT_STXT}）"
else
    ui_print "! 未匹配到本机 SoC 功耗模型，将使用通用百分比上限（55/75/90/95/100%）；"
    ui_print "  可在刷入后把 ro.board.platform / ro.soc.model 反馈给我们补充配置"
fi

# 运行时目录权限收紧（只有 root 可读写）
chmod 0700 "$RROOT" 2>/dev/null
for d in "$RROOT/conf" "$RROOT/state" "$RROOT/logs" "$RROOT/run"; do
    chmod 0700 "$d" 2>/dev/null
done
chmod 0600 "$RROOT"/conf/* 2>/dev/null

# ---- SELinux 上下文（有 chcon 才执行）----
if type chcon >/dev/null 2>&1; then
    find "$MODPATH/script" "$MODPATH/webroot" -type f 2>/dev/null | while read -r f; do
        chcon u:object_r:system_file:s0 "$f" 2>/dev/null
    done
fi

ui_print ""
ui_print "* 安装完成，重启后自动接管 CPU 频率上限"
ui_print "* 默认：自动调频开启（性能档基线 / 高负载升极速 / 轻载回落均衡）"
ui_print "* 点选模式会手动锁定并关闭自动调频，可在总览页重新开启"
ui_print "* 打开 WebUI：KernelSU / APatch 管理器 → 模块 → 流光 · 性能调度 → 打开 WebUI"
ui_print "* 也可在终端使用：sh /data/adb/modules/liuguang_perf/script/control.sh status"
ui_print "* 所有配置保存在 ${RROOT}/conf，支持在 WebUI 中导出 / 导入备份"
ui_print "* 首次重启后请打开 WebUI 的「诊断」页确认 SoC、节点与引擎状态"

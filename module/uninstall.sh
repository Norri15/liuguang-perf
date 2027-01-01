#!/system/bin/sh
# 流光 · 性能调度 —— 卸载清理
# 1. 标记 remove 让 service.sh 的守护循环退出，并停止 engine；
# 2. 还原本次开机的原始 CPU 频率边界与 uclamp；
# 3. 把用户的分应用规则 / 自定义游戏名单备份到 Download，再删除运行时目录。

MODDIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
RROOT=/data/adb/liuguang_perf

[ -n "$MODDIR" ] && touch "$MODDIR/remove" 2>/dev/null

if [ -f "$RROOT/run/engine.pid" ]; then
    pid=$(cat "$RROOT/run/engine.pid" 2>/dev/null)
    case "$pid" in
        ''|*[!0-9]*) ;;
        *)
            kill "$pid" 2>/dev/null
            sleep 1
            kill -9 "$pid" 2>/dev/null
            ;;
    esac
fi

if [ -f "$MODDIR/script/cpu_policy.sh" ]; then
    sh "$MODDIR/script/cpu_policy.sh" restore >/dev/null 2>&1
elif [ -f "$RROOT/state/boot_caps.tsv" ]; then
    # 模块脚本已不可用时，按快照直接还原
    TAB=$(printf '\t')
    while IFS="$TAB" read -r p min max; do
        [ -n "$p" ] && [ -e "$p/scaling_max_freq" ] || continue
        case "$min" in ''|*[!0-9]*) min=0 ;; esac
        case "$max" in ''|*[!0-9]*) continue ;; esac
        [ "$min" -gt 0 ] 2>/dev/null && { chmod 0666 "$p/scaling_min_freq" 2>/dev/null; printf '%s\n' "$min" > "$p/scaling_min_freq" 2>/dev/null; }
        chmod 0666 "$p/scaling_max_freq" 2>/dev/null
        printf '%s\n' "$max" > "$p/scaling_max_freq" 2>/dev/null
    done < "$RROOT/state/boot_caps.tsv"
fi

mkdir -p /sdcard/Download 2>/dev/null
[ -f "$RROOT/conf/perapp.conf" ] && cp -f "$RROOT/conf/perapp.conf" /sdcard/Download/liuguang_perf_perapp.conf.bak 2>/dev/null
[ -f "$RROOT/conf/custom_games.conf" ] && cp -f "$RROOT/conf/custom_games.conf" /sdcard/Download/liuguang_perf_custom_games.conf.bak 2>/dev/null

# 还原线程亲和性与系统原始刷新率设置（脚本仍在时优先用脚本，否则按快照尽力还原）
[ -n "$MODDIR" ] && [ -f "$MODDIR/script/threads.sh" ] && sh "$MODDIR/script/threads.sh" clear >/dev/null 2>&1
[ -n "$MODDIR" ] && [ -f "$MODDIR/script/display.sh" ] && sh "$MODDIR/script/display.sh" restore >/dev/null 2>&1

rm -rf "$RROOT"
exit 0

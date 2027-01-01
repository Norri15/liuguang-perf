#!/system/bin/sh
# 流光 · 性能调度 —— 启动早期钩子：只修复权限，不做任何策略写入。
MODDIR=${0%/*}

chmod 0755 "$MODDIR"/script/*.sh "$MODDIR"/*.sh 2>/dev/null
chmod 0644 "$MODDIR"/webroot/* 2>/dev/null
chmod 0644 "$MODDIR"/*.tsv "$MODDIR"/game.list 2>/dev/null
exit 0

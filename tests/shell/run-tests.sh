#!/system/bin/sh
# 流光 · 性能调度 —— 离线行为回归测试（不需要真机 / root）
#
# 用法（任选其一）：
#   busybox sh tests/shell/run-tests.sh
#   bash tests/shell/run-tests.sh
#
# 原理：在临时目录伪造 /sys、/proc、/dev 以及 getprop / dumpsys / pm 命令，用
# LG_MODDIR / LG_RUNTIME / LG_SYSFS / LG_PROC / LG_DEV / LG_SDCARD / LG_NOW
# 把模块脚本重定向到夹具，逐拍调用 engine.sh tick 验证决策与写入结果。

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
MOD=$ROOT/module
WORK=${LG_TEST_DIR:-$ROOT/.test-tmp}
PASS=0
FAIL=0
TAB=$(printf '\t')

ck() { # name expected actual
    if [ "$2" = "$3" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL: %s\n  expect: [%s]\n  actual: [%s]\n' "$1" "$2" "$3"
    fi
}

ck_contains() { # name haystack needle
    case "$2" in
        *"$3"*) PASS=$((PASS + 1)) ;;
        *) FAIL=$((FAIL + 1)); printf 'FAIL: %s\n  expect contains: [%s]\n  actual: [%s]\n' "$1" "$3" "$2" ;;
    esac
}

ck_not_contains() { # name haystack needle
    case "$2" in
        *"$3"*) FAIL=$((FAIL + 1)); printf 'FAIL: %s\n  expect NOT contains: [%s]\n  actual: [%s]\n' "$1" "$3" "$2" ;;
        *) PASS=$((PASS + 1)) ;;
    esac
}

ck_ok() { # name — 上一条命令应成功
    if [ "$1" -eq 0 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL: %s (expected success)\n' "$2"; fi
}

ck_fail() { # status name — 上一条命令应失败
    if [ "$1" -ne 0 ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL: %s (expected failure)\n' "$2"; fi
}

stat_set() { # busy_delta idle_delta —— 累计并写入假 /proc/stat
    STAT_BUSY=$((STAT_BUSY + $1))
    STAT_IDLE=$((STAT_IDLE + $2))
    printf 'cpu  %s 0 0 %s 0 0 0 0 0 0\n' "$STAT_BUSY" "$STAT_IDLE" > "$FX/proc/stat"
}

mk_policy() { # name related_cpus hwmax opp-list
    mp_dir="$FX/sys/devices/system/cpu/cpufreq/$1"
    mkdir -p "$mp_dir"
    printf '%s\n' "$2" > "$mp_dir/related_cpus"
    printf '%s\n' "$3" > "$mp_dir/cpuinfo_max_freq"
    printf '%s\n' "$4" > "$mp_dir/scaling_available_frequencies"
    mp_first=${4%% *}
    printf '%s\n' "$mp_first" > "$mp_dir/scaling_min_freq"
    printf '%s\n' "$3" > "$mp_dir/scaling_max_freq"
    printf '%s\n' "$3" > "$mp_dir/scaling_cur_freq"
}

mk_zone() { # idx type temp_raw
    mkdir -p "$FX/sys/class/thermal/thermal_zone$1"
    printf '%s\n' "$2" > "$FX/sys/class/thermal/thermal_zone$1/type"
    printf '%s\n' "$3" > "$FX/sys/class/thermal/thermal_zone$1/temp"
}

set_temp() { # celsius —— 同步写 cpu-0-0 与 soc-thermal
    printf '%s\n' "$(( $1 * 1000 ))" > "$FX/sys/class/thermal/thermal_zone0/temp"
    printf '%s\n' "$(( $1 * 1000 ))" > "$FX/sys/class/thermal/thermal_zone2/temp"
}

tick() { # [advance_seconds]
    T=$((T + ${1:-1}))
    LG_NOW=$T sh "$MOD/script/engine.sh" tick
}

tick_quiet() {
    tick "$@" >/dev/null 2>&1
}

ctrl() {
    LG_NOW=$T sh "$MOD/script/control.sh" "$@"
}

caps_now() {
    printf '%s %s %s %s' \
        "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq" 2>/dev/null)" \
        "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy2/scaling_max_freq" 2>/dev/null)" \
        "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy5/scaling_max_freq" 2>/dev/null)" \
        "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq" 2>/dev/null)"
}

cur_mode() { cat "$WORK/rt/state/cur_mode" 2>/dev/null; }

fg_tasks() { # pid...
    printf '%s\n' "$@" > "$FX/dev/cpuset/top-app/tasks"
}

fresh() {
    rm -rf "$WORK"
    mkdir -p "$WORK/bin" "$WORK/rt" "$WORK/sd/Download"
    FX="$WORK/fx"
    mkdir -p "$FX/sys/devices/system/cpu/cpufreq" "$FX/sys/class/thermal" \
        "$FX/sys/class/backlight/panel0-backlight" "$FX/sys/class/power_supply/battery" \
        "$FX/proc/sys/kernel/random" "$FX/dev/cpuset/top-app" "$FX/sys/fs/cgroup" \
        "$FX/proc/101" "$FX/proc/102" "$FX/proc/103" "$FX/proc/201"

    mk_policy policy0 "0 1" 2270000 "300000 500000 700000 800000 900000 1100000 1300000 1500000 1700000 1800000 1900000 2000000 2100000 2270000"
    mk_policy policy2 "2 3 4" 3150000 "400000 600000 800000 1000000 1200000 1400000 1600000 1800000 2000000 2200000 2400000 2600000 2800000 3000000 3150000"
    mk_policy policy5 "5 6" 2960000 "400000 600000 800000 1000000 1200000 1400000 1600000 1800000 2000000 2200000 2400000 2600000 2800000 2960000"
    mk_policy policy7 "7" 3300000 "500000 700000 900000 1100000 1300000 1500000 1700000 1900000 2100000 2300000 2500000 2700000 2900000 3100000 3300000"

    mk_zone 0 "cpu-0-0" 45000
    mk_zone 1 "gpu-0-0" 80000
    mk_zone 2 "soc-thermal" 47000
    printf '128\n' > "$FX/sys/class/backlight/panel0-backlight/brightness"
    printf '80\n' > "$FX/sys/class/power_supply/battery/capacity"
    printf 'Discharging\n' > "$FX/sys/class/power_supply/battery/status"
    printf '300\n' > "$FX/sys/class/power_supply/battery/temp"

    STAT_BUSY=1000
    STAT_IDLE=1000
    printf 'cpu  1000 0 0 1000 0 0 0 0 0 0\n' > "$FX/proc/stat"
    printf 'MemTotal:        8192000 kB\nMemFree:         1000000 kB\n' > "$FX/proc/meminfo"
    printf '11111111-2222-3333-4444-555555555555\n' > "$FX/proc/sys/kernel/random/boot_id"

    printf 'com.android.launcher3\n' > "$FX/proc/101/cmdline"
    printf 'com.tencent.tmgp.sgame\n' > "$FX/proc/102/cmdline"
    printf 'com.example.reader\n' > "$FX/proc/103/cmdline"
    printf 'com.example.customgame\n' > "$FX/proc/201/cmdline"
    fg_tasks 101

    cat > "$FX/props" <<'EOF'
ro.product.brand=TestBrand
ro.product.model=TestPhone
ro.build.version.release=16
ro.build.version.sdk=36
ro.product.cpu.abi=arm64-v8a
ro.board.platform=testboard
ro.soc.model=testmodel
ro.hardware=testhw
EOF
    printf '  mResumedActivity: ActivityRecord{abc u0 com.android.launcher3/.Launcher t1}\n' > "$FX/dumpsys.txt"
    printf '' > "$FX/dumpsys_battery.txt"
    printf 'package:com.example.reader\npackage:com.tencent.tmgp.sgame\npackage:bad\n' > "$FX/packages.txt"

    cat > "$WORK/bin/getprop" <<'EOF'
#!/bin/sh
grep "^${1}=" "$LG_TEST_PROPS" 2>/dev/null | head -n 1 | cut -d= -f2-
EOF
    cat > "$WORK/bin/dumpsys" <<'EOF'
#!/bin/sh
case "$1" in
    activity) cat "$LG_TEST_DUMPSYS" 2>/dev/null ;;
    battery) cat "$LG_TEST_DUMPSYS_BATTERY" 2>/dev/null ;;
    power) printf 'mWakefulness=Awake\n' ;;
esac
EOF
    cat > "$WORK/bin/pm" <<'EOF'
#!/bin/sh
cat "$LG_TEST_PACKAGES" 2>/dev/null
EOF
    chmod 0755 "$WORK/bin/getprop" "$WORK/bin/dumpsys" "$WORK/bin/pm" 2>/dev/null

    T=1000
    export LG_MODDIR="$MOD"
    export LG_RUNTIME="$WORK/rt"
    export LG_SYSFS="$FX/sys"
    export LG_PROC="$FX/proc"
    export LG_DEV="$FX/dev"
    export LG_SDCARD="$WORK/sd"
    export LG_TEST_PROPS="$FX/props"
    export LG_TEST_DUMPSYS="$FX/dumpsys.txt"
    export LG_TEST_DUMPSYS_BATTERY="$FX/dumpsys_battery.txt"
    export LG_TEST_PACKAGES="$FX/packages.txt"
    export PATH="$WORK/bin:$PATH"
}

fresh_init() {
    fresh
    LG_NOW=$T sh "$MOD/script/control.sh" init >/dev/null 2>&1
}

# =====================================================================
# 1. SoC 识别：拓扑指纹 / 属性别名 / 通用兜底
# =====================================================================
printf '== 1. SoC 识别 ==\n'
fresh
out=$(LG_NOW=$T sh "$MOD/script/control.sh" init 2>&1)
ck_contains "init 拓扑识别 sdm8g3" "$out" "soc${TAB}sdm8g3"
ck_contains "init 拓扑来源 topology" "$out" "source${TAB}topology"

fresh
printf 'ro.soc.model=SM8650\nro.board.platform=pineapple\n' > "$FX/props"
out=$(LG_NOW=$T sh "$MOD/script/control.sh" init 2>&1)
ck_contains "属性别名识别 sdm8g3" "$out" "soc${TAB}sdm8g3"
ck_contains "属性别名来源 alias" "$out" "source${TAB}alias"

fresh
rm -rf "$FX/sys/devices/system/cpu/cpufreq"
mkdir -p "$FX/sys/devices/system/cpu/cpufreq"
out=$(LG_NOW=$T sh "$MOD/script/control.sh" init 2>&1)
ck_contains "无节点时通用兜底" "$out" "soc${TAB}__generic__"
ck_contains "通用来源 generic" "$out" "source${TAB}generic"

# =====================================================================
# 2. cpu_policy：五档上限 / 温控系数 / OPP 选择 / min 钳制 / 还原 / 通用百分比
# =====================================================================
printf '== 2. CPU 策略 ==\n'
fresh_init
ck "开机快照 4 个簇" "4" "$(wc -l < "$WORK/rt/state/boot_caps.tsv" | tr -d ' ')"

sh "$MOD/script/cpu_policy.sh" apply balance 100 >/dev/null 2>&1
ck "balance 上限" "700000 1000000 1000000 1100000" "$(caps_now)"

sh "$MOD/script/cpu_policy.sh" apply powersave 100 >/dev/null 2>&1
ck "powersave 上限" "500000 800000 800000 900000" "$(caps_now)"

sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "performance 上限" "1500000 2200000 2000000 2300000" "$(caps_now)"

sh "$MOD/script/cpu_policy.sh" apply fast 100 >/dev/null 2>&1
ck "fast 上限（插值后高于 performance）" "2000000 2600000 2600000 2900000" "$(caps_now)"

sh "$MOD/script/cpu_policy.sh" apply crazy 100 >/dev/null 2>&1
ck "crazy 不限制（取硬件峰值）" "2270000 3150000 2960000 3300000" "$(caps_now)"

sh "$MOD/script/cpu_policy.sh" apply performance 55 >/dev/null 2>&1
ck "performance 55% 温控系数" "1100000 1600000 1600000 1700000" "$(caps_now)"

printf '1500000\n' > "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_min_freq"
sh "$MOD/script/cpu_policy.sh" apply balance 100 >/dev/null 2>&1
ck "min 高于上限时被下调" "700000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_min_freq")"

sh "$MOD/script/cpu_policy.sh" restore >/dev/null 2>&1
ck "restore 还原开机上限" "2270000 3150000 2960000 3300000" "$(caps_now)"
ck "restore 还原开机下限" "300000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_min_freq")"
ck "restore 清掉 cur_mode" "" "$(cur_mode)"

echo "__generic__" > "$WORK/rt/conf/soc"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "通用百分比 performance 90%" "2000000 2800000 2600000 2900000" "$(caps_now)"
echo "sdm8g3" > "$WORK/rt/conf/soc"

# =====================================================================
# 3. engine：自动调频 / 熄屏 / 游戏 + 启动爆发 / 分应用规则 / 电量守护 / 温控 / 手动
# =====================================================================
printf '== 3. 决策引擎 ==\n'
fresh_init
tick_quiet
ck "首拍应用 performance" "performance" "$(cur_mode)"
ck "首拍 performance 上限" "1500000 2200000 2000000 2300000" "$(caps_now)"

stat_set 80 20
tick_quiet
ck "高负载第 1 拍保持 performance" "performance" "$(cur_mode)"
stat_set 80 20
tick_quiet
ck "高负载连续 2 拍升 fast" "fast" "$(cur_mode)"
ck "fast 上限" "2000000 2600000 2600000 2900000" "$(caps_now)"

# 低负载回落
fresh_init
tick_quiet
for _i in 1 2 3 4 5 6 7; do
    stat_set 5 95
    tick_quiet
done
ck "轻载持续 6 拍回落 balance" "balance" "$(cur_mode)"
ck "balance 上限" "700000 1000000 1000000 1100000" "$(caps_now)"

# 熄屏三拍确认
fresh_init
tick_quiet
printf '0\n' > "$FX/sys/class/backlight/panel0-backlight/brightness"
tick_quiet
tick_quiet
ck "灭屏不足 3 拍不切省电" "performance" "$(cur_mode)"
tick_quiet
ck "灭屏 3 拍切 powersave" "powersave" "$(cur_mode)"
ck "powersave 上限" "500000 800000 800000 900000" "$(caps_now)"
printf '128\n' > "$FX/sys/class/backlight/panel0-backlight/brightness"
stat_set 50 50
tick_quiet
ck "亮屏后按负载恢复 performance" "performance" "$(cur_mode)"

# 游戏默认 fast + 启动爆发 crazy -> 到期回落 fast
fresh_init
tick_quiet
fg_tasks 102
tick_quiet
ck "进入游戏启动爆发 crazy" "crazy" "$(cur_mode)"
ck "crazy 上限" "2270000 3150000 2960000 3300000" "$(caps_now)"
tick_quiet
ck "爆发期内保持 crazy" "crazy" "$(cur_mode)"
T=1010
LG_NOW=$T sh "$MOD/script/engine.sh" tick >/dev/null 2>&1
ck "爆发生效期结束回落 fast" "fast" "$(cur_mode)"

# 分应用规则覆盖游戏默认
out=$(ctrl rule com.tencent.tmgp.sgame balance 2>&1)
ck_contains "规则写入 ok" "$out" "ok${TAB}rule${TAB}com.tencent.tmgp.sgame${TAB}balance"
ck "游戏被规则改为 balance" "balance" "$(cur_mode)"
out=$(ctrl rule com.tencent.tmgp.sgame auto 2>&1)
ck_contains "规则移除 ok" "$out" "ok${TAB}rule${TAB}com.tencent.tmgp.sgame${TAB}auto"
ck "移除规则后回游戏默认 fast" "fast" "$(cur_mode)"

# 非游戏应用的分应用规则（参考实现只对游戏生效，这里任何前台应用都生效）
fresh_init
ctrl rule com.example.reader balance >/dev/null 2>&1
fg_tasks 103
tick_quiet
ck "普通应用按规则 balance" "balance" "$(cur_mode)"
ctrl rule com.example.reader performance >/dev/null 2>&1
ck "普通应用改规则 performance" "performance" "$(cur_mode)"

# 低电量守护 + 充电豁免 + 显式规则优先
fresh_init
tick_quiet
printf '10\n' > "$FX/sys/class/power_supply/battery/capacity"
stat_set 50 50
tick_quiet
ck "低电量非充电 -> powersave" "powersave" "$(cur_mode)"
printf 'Charging\n' > "$FX/sys/class/power_supply/battery/status"
stat_set 50 50
tick_quiet
ck "充电时不算低电量" "performance" "$(cur_mode)"

fresh_init
ctrl rule com.example.reader balance >/dev/null 2>&1
fg_tasks 103
printf '10\n' > "$FX/sys/class/power_supply/battery/capacity"
tick_quiet
ck "显式分应用规则不被低电量覆盖" "balance" "$(cur_mode)"

# 温控闸门：升温分级（≥90℃ 一次两档）、降温 3 拍回差确认、关闭即恢复
fresh_init
tick_quiet
set_temp 95
stat_set 50 50
tick_quiet
ck "温控首次升到 L2" "2" "$(cat "$WORK/rt/state/thermal_level" 2>/dev/null)"
stat_set 50 50
tick_quiet
ck "温控升到 L4" "4" "$(cat "$WORK/rt/state/thermal_level" 2>/dev/null)"
ck "温控 L4 上限（55%）" "1100000 1600000 1600000 1700000" "$(caps_now)"
ck_contains "温控 L4 系数写入" "$(ctrl status)" "applied_pct${TAB}55"
set_temp 80
stat_set 50 50
tick_quiet
stat_set 50 50
tick_quiet
stat_set 50 50
tick_quiet
ck "降温 3 拍回落到 L3" "3" "$(cat "$WORK/rt/state/thermal_level" 2>/dev/null)"
ck_contains "温控 L3 系数写入" "$(ctrl status)" "applied_pct${TAB}70"
ctrl set thermal_guard off >/dev/null 2>&1
ck "关闭温控后 L0" "0" "$(cat "$WORK/rt/state/thermal_level" 2>/dev/null)"
ck_contains "关闭温控后系数 100" "$(ctrl status)" "applied_pct${TAB}100"
ck "关闭温控后上限回到 performance" "1500000 2200000 2000000 2300000" "$(caps_now)"

# 手动锁定与自动调频开关
fresh_init
tick_quiet
out=$(ctrl mode fast 2>&1)
ck_contains "手动模式写入 ok" "$out" "ok${TAB}mode${TAB}fast"
ck "手动模式生效" "fast" "$(cur_mode)"
ck_contains "手动模式关闭 auto" "$(ctrl status)" "auto${TAB}off"
ck "手动 fast 上限" "2000000 2600000 2600000 2900000" "$(caps_now)"
ctrl auto on >/dev/null 2>&1
ck_contains "重新开启 auto" "$(ctrl status)" "auto${TAB}on"
ck "auto 恢复 performance" "performance" "$(cur_mode)"

# 暂停调度：还原频率并拒绝切换模式
out=$(ctrl engine off 2>&1)
ck_contains "engine off ok" "$out" "ok${TAB}engine${TAB}off"
ck_contains "enabled=off" "$(ctrl status)" "enabled${TAB}off"
ck "暂停后频率还原" "2270000 3150000 2960000 3300000" "$(caps_now)"
ctrl mode fast >/dev/null 2>&1
ck_fail $? "暂停时拒绝切换模式"

# =====================================================================
# 4. control：名单 / 规则 / 参数 / 快照 / 诊断 / 备份
# =====================================================================
printf '== 4. 控制后端 ==\n'
fresh_init
games_out=$(ctrl games)
ck "内置游戏数 105" "105" "$(printf '%s\n' "$games_out" | grep -c "^g${TAB}")"

ctrl addgame com.example.newgame "新游戏" >/dev/null 2>&1
ck_ok $? "手动添加游戏"
ck_contains "games 输出含自定义" "$(ctrl games)" "g${TAB}com.example.newgame${TAB}新游戏${TAB}custom"
ctrl addgame com.tencent.tmgp.sgame x >/dev/null 2>&1
ck_fail $? "拒绝重复添加内置游戏"
ctrl addgame "bad pkg" x >/dev/null 2>&1
ck_fail $? "拒绝非法包名"
ctrl delgame com.example.newgame >/dev/null 2>&1
ck_ok $? "移出自定义游戏"
ck_not_contains "移出后名单不含它" "$(ctrl games)" "com.example.newgame"
ctrl delgame com.tencent.tmgp.sgame >/dev/null 2>&1
ck_fail $? "拒绝移除内置游戏"

ctrl rule com.example.reader fast >/dev/null 2>&1
ck_contains "rules 输出" "$(ctrl rules)" "r${TAB}com.example.reader${TAB}fast${TAB}com.example.reader"
ctrl rule com.example.reader auto >/dev/null 2>&1
ck "rules 清空" "" "$(ctrl rules)"
ctrl rule "bad.pkg..x" fast >/dev/null 2>&1
ck_fail $? "拒绝非法规则包名"

ctrl screen_off balance >/dev/null 2>&1
ck_ok $? "设置熄屏规则 balance"
ck_contains "status 含熄屏规则" "$(ctrl status)" "screen_off_mode${TAB}balance"
ctrl screen_off crazy >/dev/null 2>&1
ck_fail $? "拒绝非法熄屏规则"

inst=$(ctrl installed)
ck_contains "installed 带游戏中文名" "$inst" "i${TAB}com.tencent.tmgp.sgame${TAB}王者荣耀"
ck_contains "installed 含普通应用" "$inst" "i${TAB}com.example.reader"
ck_not_contains "installed 过滤非法包名" "$inst" "package:bad"

ck_contains "tunables 默认 load_hi" "$(ctrl tunables)" "t${TAB}load_hi${TAB}75"
ck_contains "tunables 默认 burst_sec" "$(ctrl tunables)" "t${TAB}burst_sec${TAB}8"
ctrl tune load_hi 80 >/dev/null 2>&1
ck_ok $? "调参 load_hi=80"
ck_contains "调参生效" "$(ctrl tunables)" "t${TAB}load_hi${TAB}80"
ctrl tune load_mid 20 >/dev/null 2>&1
ck_fail $? "拒绝交叉非法的 load_mid"
ctrl tune burst_sec 31 >/dev/null 2>&1
ck_fail $? "拒绝越界的 burst_sec"
ctrl tune no_such 1 >/dev/null 2>&1
ck_fail $? "拒绝未知调参键"

caps=$(ctrl caps)
ck_contains "caps balance 行" "$caps" "cap${TAB}balance${TAB}0${TAB}792${TAB}2270"
ck_contains "caps crazy 行" "$caps" "cap${TAB}crazy${TAB}3${TAB}0${TAB}3300"

fresh_init
tick_quiet
snap=$(ctrl snapshot)
ck_contains "snapshot 状态行" "$snap" "s|mode=performance|"
ck_contains "snapshot 簇行" "$snap" "c|policy0|2270000|300000|1500000|2270000|2"
ck_contains "history 行" "$(ctrl history 5)" "h${TAB}"
ck_contains "logs 行" "$(ctrl logs 20)" "l${TAB}"
d_out=$(ctrl diag)
ck_contains "diag SoC 检查" "$d_out" "d${TAB}ok${TAB}SoC 功耗模型"
ck "diag 行数 >= 8" "1" "$([ "$(printf '%s\n' "$d_out" | grep -c "^d${TAB}")" -ge 8 ] && echo 1 || echo 0)"
ck_contains "device 版本" "$(ctrl device)" "kv${TAB}module${TAB}版本${TAB}v1.0.1"
ck_contains "device 内存" "$(ctrl device)" "kv${TAB}device${TAB}内存${TAB}8000 MB"

# 备份 / 导入
fresh_init
ctrl rule com.example.reader balance >/dev/null 2>&1
ctrl tune load_hi 82 >/dev/null 2>&1
out=$(ctrl backup 2>&1)
ck_contains "backup ok" "$out" "ok${TAB}backup${TAB}"
ck "备份文件存在" "1" "$([ -f "$WORK/sd/Download/liuguang_perf_backup.conf" ] && echo 1 || echo 0)"
ctrl rule com.example.reader auto >/dev/null 2>&1
ctrl tune load_hi 70 >/dev/null 2>&1
out=$(ctrl import 2>&1)
ck_contains "import ok" "$out" "ok${TAB}import"
ck_contains "导入恢复规则" "$(ctrl rules)" "com.example.reader${TAB}balance"
ck_contains "导入恢复调参" "$(ctrl tunables)" "t${TAB}load_hi${TAB}82"
printf '[tunables]\nload_hi=999\n' > "$WORK/sd/Download/liuguang_perf_backup.conf"
ctrl import >/dev/null 2>&1
ck_fail $? "拒绝非法备份"
ck_contains "非法导入不改配置" "$(ctrl tunables)" "t${TAB}load_hi${TAB}82"

# =====================================================================
# 5. GPU 窗口（kgsl）与恢复
# =====================================================================
printf '== 5. GPU 窗口 ==\n'
fresh_init
mkdir -p "$FX/sys/class/kgsl/kgsl-3d0/devfreq"
printf '300000000 400000000 500000000 600000000 700000000 800000000\n' > "$FX/sys/class/kgsl/kgsl-3d0/devfreq/available_frequencies"
printf '800000000\n' > "$FX/sys/class/kgsl/kgsl-3d0/devfreq/max_freq"
printf '300000000\n' > "$FX/sys/class/kgsl/kgsl-3d0/devfreq/min_freq"
sh "$MOD/script/gpu.sh" performance >/dev/null 2>&1
ck "GPU performance max 80%" "600000000" "$(cat "$FX/sys/class/kgsl/kgsl-3d0/devfreq/max_freq")"
ck "GPU performance min 45%" "400000000" "$(cat "$FX/sys/class/kgsl/kgsl-3d0/devfreq/min_freq")"
sh "$MOD/script/gpu.sh" balance >/dev/null 2>&1
ck "GPU balance 还原 max" "800000000" "$(cat "$FX/sys/class/kgsl/kgsl-3d0/devfreq/max_freq")"
ck "GPU balance 还原 min" "300000000" "$(cat "$FX/sys/class/kgsl/kgsl-3d0/devfreq/min_freq")"

# =====================================================================
# 汇总
# =====================================================================
printf '\n流光 · 性能调度 离线测试：通过 %s 项，失败 %s 项\n' "$PASS" "$FAIL"
if [ "$FAIL" -eq 0 ]; then
    [ -n "${LG_KEEP:-}" ] || rm -rf "$WORK"
    exit 0
fi
exit 1

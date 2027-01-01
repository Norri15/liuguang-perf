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
    mkdir -p "$WORK/bin" "$WORK/rt" "$WORK/sd/Download" "$WORK/settings" "$WORK/taskset" "$WORK/pidof"
    FX="$WORK/fx"
    mkdir -p "$FX/sys/devices/system/cpu/cpufreq" "$FX/sys/class/thermal" \
        "$FX/sys/class/backlight/panel0-backlight" "$FX/sys/class/power_supply/battery" \
        "$FX/sys/class/graphics/fb0" \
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

    # 线程夹具：pid 102（王者荣耀）含关键渲染/主逻辑线程与普通线程；pid 103（阅读器）为普通应用
    for tid in 102 110 111 112 113; do mkdir -p "$FX/proc/102/task/$tid"; done
    mkdir -p "$FX/proc/103/task/103"
    printf 'sgame\n' > "$FX/proc/102/task/102/comm"
    printf 'RenderThread\n' > "$FX/proc/102/task/110/comm"
    printf 'UnityGfxDeviceW\n' > "$FX/proc/102/task/111/comm"
    printf 'UnityMain\n' > "$FX/proc/102/task/112/comm"
    printf 'Binder:102_1\n' > "$FX/proc/102/task/113/comm"
    printf 'reader\n' > "$FX/proc/103/task/103/comm"
    for tid in 110 111 112 113; do printf 'ff\n' > "$WORK/taskset/$tid"; done
    printf '102\n' > "$WORK/pidof/com.tencent.tmgp.sgame"
    printf '103\n' > "$WORK/pidof/com.example.reader"
    printf '201\n' > "$WORK/pidof/com.example.customgame"

    # 屏幕夹具：面板声明 60/90/120Hz，系统初始 peak/min 均为 60
    printf 'U:1080x2400p-60\nU:1080x2400p-90\nU:1080x2400p-120\n' > "$FX/sys/class/graphics/fb0/modes"
    printf '  DisplayDeviceInfo{"Built-in Screen": uniqueId="local:0", supportedModes=[{id=1, width=1080, height=2400, fps=60.000004}, {id=2, width=1080, height=2400, fps=90.0}, {id=3, width=1080, height=2400, fps=120.0}]}\n' > "$FX/dumpsys_display.txt"
    printf 'Display 0 HWC layers:\n  refresh-rate: 60.00 Hz\n' > "$FX/dumpsys_sf.txt"
    printf '60\n' > "$WORK/settings/peak_refresh_rate"
    printf '60\n' > "$WORK/settings/min_refresh_rate"
    : > "$WORK/service.log"
    : > "$WORK/taskset.log"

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
    display) cat "$LG_TEST_DUMPSYS_DISPLAY" 2>/dev/null ;;
    SurfaceFlinger) cat "$LG_TEST_DUMPSYS_SF" 2>/dev/null ;;
esac
EOF
    cat > "$WORK/bin/pm" <<'EOF'
#!/bin/sh
cat "$LG_TEST_PACKAGES" 2>/dev/null
EOF
    cat > "$WORK/bin/settings" <<'EOF'
#!/bin/sh
# settings get system KEY | put system KEY VAL | delete system KEY
[ -d "$LG_TEST_SETTINGS" ] || mkdir -p "$LG_TEST_SETTINGS" 2>/dev/null
case "$1" in
    get)
        if [ -f "$LG_TEST_SETTINGS/$3" ]; then cat "$LG_TEST_SETTINGS/$3"; else printf 'null\n'; fi ;;
    put)
        printf '%s\n' "$4" > "$LG_TEST_SETTINGS/$3" ;;
    delete)
        rm -f "$LG_TEST_SETTINGS/$3" ;;
    *) exit 1 ;;
esac
EOF
    cat > "$WORK/bin/service" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$LG_TEST_SERVICE_LOG"
exit 0
EOF
    cat > "$WORK/bin/taskset" <<'EOF'
#!/bin/sh
# taskset -p TID（查询）| taskset -p MASK TID（设置）
[ "$1" = "-p" ] || exit 1
if [ $# -eq 2 ]; then
    if [ -f "$LG_TEST_TASKSET_DIR/$2" ]; then
        printf "pid %s's current affinity mask: %s\n" "$2" "$(cat "$LG_TEST_TASKSET_DIR/$2")"
        exit 0
    fi
    exit 1
fi
[ $# -eq 3 ] || exit 1
printf '%s\t%s\n' "$3" "$2" >> "$LG_TEST_TASKSET_LOG"
if [ -f "$LG_TEST_TASKSET_DIR/$3" ]; then
    printf '%s\n' "$2" > "$LG_TEST_TASKSET_DIR/$3"
    exit 0
fi
exit 1
EOF
    cat > "$WORK/bin/pidof" <<'EOF'
#!/bin/sh
[ -f "$LG_TEST_PIDOF/$1" ] && cat "$LG_TEST_PIDOF/$1"
exit 0
EOF
    cat > "$WORK/bin/setprop" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$LG_TEST_SETPROP_LOG"
exit 0
EOF
    cat > "$WORK/bin/busybox" <<'EOF'
#!/bin/sh
if [ "$1" = "mount" ] && [ "$2" = "--make-private" ]; then
    printf 'private %s\n' "$3" >> "$LG_TEST_MOUNT_LOG"
    exit 0
fi
exit 0
EOF
    cat > "$WORK/bin/mount" <<'EOF'
#!/bin/sh
if [ "$1" = "--bind" ]; then
    printf '%s\n' "$3" >> "$LG_TEST_MOUNT_STATE"
    printf 'bind %s %s\n' "$2" "$3" >> "$LG_TEST_MOUNT_LOG"
    case "$3" in
        */mi_thermal_alias/*)
            rm -f "$3"
            ln -s "$2" "$3" 2>/dev/null || :
            ;;
    esac
    exit 0
fi
if [ -s "$LG_TEST_MOUNT_STATE" ]; then
    while IFS= read -r mt_t; do
        [ -n "$mt_t" ] && printf 'dummy on %s type none (rw,bind)\n' "$mt_t"
    done < "$LG_TEST_MOUNT_STATE"
fi
exit 0
EOF
    cat > "$WORK/bin/umount" <<'EOF'
#!/bin/sh
if [ -s "$LG_TEST_MOUNT_STATE" ]; then
    grep -Fvx -- "$1" "$LG_TEST_MOUNT_STATE" > "$LG_TEST_MOUNT_STATE.tmp" 2>/dev/null
    mv -f "$LG_TEST_MOUNT_STATE.tmp" "$LG_TEST_MOUNT_STATE" 2>/dev/null
fi
printf 'umount %s\n' "$1" >> "$LG_TEST_MOUNT_LOG"
exit 0
EOF
    chmod 0755 "$WORK/bin/getprop" "$WORK/bin/dumpsys" "$WORK/bin/pm" "$WORK/bin/settings" \
        "$WORK/bin/service" "$WORK/bin/taskset" "$WORK/bin/pidof" \
        "$WORK/bin/setprop" "$WORK/bin/mount" "$WORK/bin/umount" "$WORK/bin/busybox" 2>/dev/null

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
    export LG_TEST_DUMPSYS_DISPLAY="$FX/dumpsys_display.txt"
    export LG_TEST_DUMPSYS_SF="$FX/dumpsys_sf.txt"
    export LG_TEST_SETTINGS="$WORK/settings"
    export LG_TEST_SERVICE_LOG="$WORK/service.log"
    export LG_TEST_TASKSET_DIR="$WORK/taskset"
    export LG_TEST_TASKSET_LOG="$WORK/taskset.log"
    export LG_TEST_PIDOF="$WORK/pidof"
    : > "$WORK/setprop.log"
    : > "$WORK/mount.log"
    export LG_TEST_SETPROP_LOG="$WORK/setprop.log"
    export LG_TEST_MOUNT_LOG="$WORK/mount.log"
    export LG_TEST_MOUNT_STATE="$WORK/mount.state"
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
ck_contains "device 版本" "$(ctrl device)" "kv${TAB}module${TAB}版本${TAB}v1.3.4"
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
# 6. 线程调度（taskset 亲和性绑定 / 策略 / 恢复）
# =====================================================================
printf '== 6. 线程调度 ==\n'
fresh_init
st=$(ctrl status)
ck_contains "threads 默认关闭" "$st" "threads${TAB}off"
ck_contains "threads 策略默认 smart" "$st" "threads_strategy${TAB}smart"
tinfo=$(sh "$MOD/script/threads.sh" info)
ck_contains "线程拓扑 4 簇" "$tinfo" "clusters${TAB}4"
ck_contains "智能渲染掩码 fc" "$tinfo" "render_smart${TAB}fc"
ck_contains "智能主逻辑掩码 80" "$tinfo" "main_smart${TAB}80"
ck_contains "激进渲染掩码 80" "$tinfo" "render_prime${TAB}80"
ck_contains "激进主逻辑掩码 80" "$tinfo" "main_prime${TAB}80"
ck_contains "diag 线程调度项" "$(ctrl diag)" "d${TAB}ok${TAB}线程调度"

fg_tasks 102
ctrl threads on >/dev/null 2>&1
ck_ok $? "threads on"
ck_contains "线程已开启状态" "$(ctrl status)" "threads${TAB}on"
ck "RenderThread 绑到性能簇 fc" "fc" "$(cat "$WORK/taskset/110")"
ck "UnityGfxDeviceW 绑到性能簇 fc" "fc" "$(cat "$WORK/taskset/111")"
ck "UnityMain 绑到最高频簇 80" "80" "$(cat "$WORK/taskset/112")"
ck "普通线程未改" "ff" "$(cat "$WORK/taskset/113")"
ck_contains "状态显示绑定 3 个线程" "$(ctrl status)" "threads_bound${TAB}3"
ck_contains "状态显示线程所属包" "$(ctrl status)" "threads_pkg${TAB}com.tencent.tmgp.sgame"
ck_contains "日志记录线程绑定" "$(ctrl logs 40)" "线程绑定：com.tencent.tmgp.sgame"

before=$(wc -l < "$WORK/taskset.log" | tr -dc '0-9')
tick_quiet; tick_quiet
after=$(wc -l < "$WORK/taskset.log" | tr -dc '0-9')
ck "12 拍内不重复绑定" "$before" "$after"

ctrl threads strategy prime >/dev/null 2>&1
ck_ok $? "threads strategy prime"
ck "激进：RenderThread 改绑 80" "80" "$(cat "$WORK/taskset/110")"
ck "激进：UnityGfxDeviceW 改绑 80" "80" "$(cat "$WORK/taskset/111")"
ck "激进：UnityMain 保持 80" "80" "$(cat "$WORK/taskset/112")"
ck_contains "策略已保存" "$(ctrl status)" "threads_strategy${TAB}prime"

fg_tasks 103
tick_quiet
ck "离开游戏后 RenderThread 恢复 ff" "ff" "$(cat "$WORK/taskset/110")"
ck "离开游戏后 UnityGfxDeviceW 恢复 ff" "ff" "$(cat "$WORK/taskset/111")"
ck "离开游戏后 UnityMain 恢复 ff" "ff" "$(cat "$WORK/taskset/112")"
ck_contains "恢复后 bound=0" "$(ctrl status)" "threads_bound${TAB}0"

fg_tasks 102
tick_quiet
ck "重新进入游戏后再次绑定" "80" "$(cat "$WORK/taskset/110")"
printf '0\n' > "$FX/sys/class/backlight/panel0-backlight/brightness"
tick_quiet; tick_quiet; tick_quiet
ck "熄屏确认后恢复 RenderThread" "ff" "$(cat "$WORK/taskset/110")"
ck "熄屏确认后恢复 UnityMain" "ff" "$(cat "$WORK/taskset/112")"
printf '128\n' > "$FX/sys/class/backlight/panel0-backlight/brightness"
tick_quiet
ck "亮屏后重新绑定 RenderThread" "80" "$(cat "$WORK/taskset/110")"

ctrl threads off >/dev/null 2>&1
ck_ok $? "threads off"
ck_contains "threads off 状态" "$(ctrl status)" "threads${TAB}off"
ck "关闭后 RenderThread 恢复 ff" "ff" "$(cat "$WORK/taskset/110")"
ctrl threads strategy turbo >/dev/null 2>&1
ck_fail $? "拒绝非法线程策略"

# =====================================================================
# 7. 屏幕超频（刷新率检测 / 写入 / 回读 / backdoor / 恢复）
# =====================================================================
printf '== 7. 屏幕超频 ==\n'
fresh_init
st=$(ctrl status)
ck_contains "display_oc 默认关闭" "$st" "display_oc${TAB}off"
ck_contains "display_hz 默认 auto" "$st" "display_hz${TAB}auto"
ck_contains "display_pin 默认 on" "$st" "display_pin${TAB}on"
ck_contains "面板档位检测 60 90 120" "$st" "display_modes${TAB}60 90 120"
ck_contains "面板最高 120" "$st" "display_stock_max${TAB}120"
ck_contains "初始 peak 60" "$st" "display_peak${TAB}60"
dinfo=$(ctrl display info)
ck_contains "display info 档位" "$dinfo" "display_modes${TAB}60 90 120"
ck_contains "diag 屏幕超频项" "$(ctrl diag)" "d${TAB}ok${TAB}屏幕超频"

out=$(ctrl set display_oc on 2>&1)
ck_contains "display_oc on ok" "$out" "ok${TAB}set${TAB}display_oc${TAB}on"
ck "auto 目标写 peak=120" "120" "$(cat "$WORK/settings/peak_refresh_rate")"
ck "pin 同时写 min=120" "120" "$(cat "$WORK/settings/min_refresh_rate")"
ck_contains "status target=120" "$(ctrl status)" "display_target${TAB}120"
ck_contains "status peak=120" "$(ctrl status)" "display_peak${TAB}120"
ck_contains "日志记录刷新率" "$(ctrl logs 40)" "屏幕刷新率：目标 120Hz"

ctrl display hz 144 >/dev/null 2>&1
ck_ok $? "display hz 144"
ck "超频后 peak=144" "144" "$(cat "$WORK/settings/peak_refresh_rate")"
ck "超频后 min=144" "144" "$(cat "$WORK/settings/min_refresh_rate")"
ck_contains "状态标记 oc=1" "$(ctrl status)" "display_oc_now${TAB}1"
ck_contains "日志提示超频 +24" "$(ctrl logs 40)" "面板声明最高 120Hz，+24Hz"

ctrl set display_pin off >/dev/null 2>&1
ck_ok $? "display_pin off"
ck "关闭 pin 后 min 还原 60" "60" "$(cat "$WORK/settings/min_refresh_rate")"
ck "关闭 pin 后 peak 仍 144" "144" "$(cat "$WORK/settings/peak_refresh_rate")"
ctrl set display_pin on >/dev/null 2>&1
ck "重新 pin 后 min=144" "144" "$(cat "$WORK/settings/min_refresh_rate")"

ctrl display sf 2 >/dev/null 2>&1
ck_ok $? "display sf 2"
ck_contains "SF backdoor 已调用" "$(cat "$WORK/service.log")" "call SurfaceFlinger 1035 i32 2"
ck_contains "状态 SF ok" "$(ctrl status)" "display_sf_state${TAB}ok"
ctrl display sf 99 >/dev/null 2>&1
ck_fail $? "拒绝非法 SF 索引"
ctrl display hz 400 >/dev/null 2>&1
ck_fail $? "拒绝越界刷新率 400"
ctrl display hz 23 >/dev/null 2>&1
ck_fail $? "拒绝过低刷新率 23"
ctrl display hz abc >/dev/null 2>&1
ck_fail $? "拒绝非数字刷新率"

# 系统把设置改回 60：模拟熄屏确认再亮屏，engine 亮屏边沿 ensure 补写
printf '60\n' > "$WORK/settings/peak_refresh_rate"
printf '60\n' > "$WORK/settings/min_refresh_rate"
printf '0\n' > "$FX/sys/class/backlight/panel0-backlight/brightness"
tick_quiet; tick_quiet; tick_quiet
printf '128\n' > "$FX/sys/class/backlight/panel0-backlight/brightness"
tick_quiet
ck "亮屏边沿 ensure 补写 peak=144" "144" "$(cat "$WORK/settings/peak_refresh_rate")"
ck "亮屏边沿 ensure 补写 min=144" "144" "$(cat "$WORK/settings/min_refresh_rate")"

out=$(ctrl set display_oc off 2>&1)
ck_contains "display_oc off ok" "$out" "ok${TAB}set${TAB}display_oc${TAB}off"
ck "关闭后 peak 还原 60" "60" "$(cat "$WORK/settings/peak_refresh_rate")"
ck "关闭后 min 还原 60" "60" "$(cat "$WORK/settings/min_refresh_rate")"
ck_contains "关闭后状态 off" "$(ctrl status)" "display_oc${TAB}off"

ctrl display hz 90 >/dev/null 2>&1
ctrl set display_oc on >/dev/null 2>&1
ck "开启后 peak=90" "90" "$(cat "$WORK/settings/peak_refresh_rate")"
out=$(ctrl display restore 2>&1)
ck_contains "display restore ok" "$out" "ok${TAB}display${TAB}restore"
ck "restore 后 peak 60" "60" "$(cat "$WORK/settings/peak_refresh_rate")"
ck "restore 后 min 60" "60" "$(cat "$WORK/settings/min_refresh_rate")"
ck_contains "restore 后 display_oc=off" "$(ctrl status)" "display_oc${TAB}off"

# 备份 / 导入包含线程与屏幕配置
fresh_init
ctrl set threads on >/dev/null 2>&1
ctrl threads strategy prime >/dev/null 2>&1
ctrl display hz 144 >/dev/null 2>&1
ctrl set display_oc on >/dev/null 2>&1
ctrl set display_pin off >/dev/null 2>&1
ctrl backup >/dev/null 2>&1
ck_ok $? "含新配置备份"
bk=$(cat "$WORK/sd/Download/liuguang_perf_backup.conf" 2>/dev/null)
ck_contains "备份含 threads=on" "$bk" "threads=on"
ck_contains "备份含 threads_strategy=prime" "$bk" "threads_strategy=prime"
ck_contains "备份含 display_hz=144" "$bk" "display_hz=144"
ck_contains "备份含 display_oc=on" "$bk" "display_oc=on"
ck_contains "备份含 display_pin=off" "$bk" "display_pin=off"
ctrl threads off >/dev/null 2>&1
ctrl threads strategy smart >/dev/null 2>&1
ctrl display restore >/dev/null 2>&1
ctrl display hz auto >/dev/null 2>&1
ctrl set display_pin on >/dev/null 2>&1
out=$(ctrl import 2>&1)
ck_contains "导入新配置 ok" "$out" "ok${TAB}import"
st=$(ctrl status)
ck_contains "导入恢复 threads=on" "$st" "threads${TAB}on"
ck_contains "导入恢复 strategy=prime" "$st" "threads_strategy${TAB}prime"
ck_contains "导入恢复 display_hz=144" "$st" "display_hz${TAB}144"
ck_contains "导入恢复 display_oc=on" "$st" "display_oc${TAB}on"
ck_contains "导入恢复 display_pin=off" "$st" "display_pin${TAB}off"
ck "导入后 peak=144" "144" "$(cat "$WORK/settings/peak_refresh_rate")"
ck "导入后 pin off 使 min 还原 60" "60" "$(cat "$WORK/settings/min_refresh_rate")"
# 非法新字段整体拒绝且不改现有配置
ctrl threads strategy smart >/dev/null 2>&1
cp "$WORK/sd/Download/liuguang_perf_backup.conf" "$WORK/good_backup.conf"
sed 's/^threads_strategy=.*/threads_strategy=turbo/' "$WORK/good_backup.conf" > "$WORK/sd/Download/liuguang_perf_backup.conf"
ctrl import >/dev/null 2>&1
ck_fail $? "拒绝非法线程策略备份"
ck_contains "非法备份不改线程策略" "$(ctrl status)" "threads_strategy${TAB}smart"

# =====================================================================
# 8. 温度墙调整（自定义性能系阈值）
# =====================================================================
printf '== 8. 温度墙调整 ==\n'
fresh_init
st=$(ctrl status)
ck_contains "tempwall 默认关闭" "$st" "tempwall${TAB}off"
ck_contains "温度墙默认 L1=84" "$st" "tempwall_l1${TAB}84"
ck_contains "温度墙默认 L2=88" "$st" "tempwall_l2${TAB}88"
ck_contains "温度墙默认 L3=92" "$st" "tempwall_l3${TAB}92"
ck_contains "温度墙默认 L4=95" "$st" "tempwall_l4${TAB}95"
ck_contains "diag 温度墙项" "$(ctrl diag)" "d${TAB}ok${TAB}温度墙${TAB}内置分模式阈值"

ctrl tempwall l1 80 >/dev/null 2>&1
ck_ok $? "tempwall l1 80"
ck_contains "L1 已更新为 80" "$(ctrl status)" "tempwall_l1${TAB}80"
ctrl tempwall l2 82 >/dev/null 2>&1
ck_ok $? "tempwall l2 82（与 L1 差 2℃）"
ck_contains "L2 已更新为 82" "$(ctrl status)" "tempwall_l2${TAB}82"
ctrl tempwall l2 81 >/dev/null 2>&1
ck_fail $? "拒绝与 L1 差距不足 2℃ 的 L2"
ck_contains "非法 L2 不改配置" "$(ctrl status)" "tempwall_l2${TAB}82"
ctrl tempwall l1 29 >/dev/null 2>&1
ck_fail $? "拒绝低于 30℃ 的 L1"
ctrl tempwall l4 111 >/dev/null 2>&1
ck_fail $? "拒绝高于 110℃ 的 L4"
ctrl tempwall l3 96 >/dev/null 2>&1
ck_fail $? "拒绝超过 L4 的 L3"
ctrl tempwall l9 80 >/dev/null 2>&1
ck_fail $? "拒绝未知温度墙档位"
ctrl tempwall l1 abc >/dev/null 2>&1
ck_fail $? "拒绝非数字温度"
out=$(ctrl tempwall reset 2>&1)
ck_contains "tempwall reset ok" "$out" "ok${TAB}tempwall${TAB}reset"
st=$(ctrl status)
ck_contains "reset 后 L1=84" "$st" "tempwall_l1${TAB}84"
ck_contains "reset 后 L4=95" "$st" "tempwall_l4${TAB}95"

# 自定义 70/74/78/82 在性能档生效（逐级收紧 + 3℃ 回差）
fresh_init
ctrl tempwall l1 70 >/dev/null 2>&1
ctrl tempwall l2 74 >/dev/null 2>&1
ctrl tempwall l3 78 >/dev/null 2>&1
ctrl tempwall l4 82 >/dev/null 2>&1
ctrl set tempwall on >/dev/null 2>&1
ck_ok $? "tempwall on"
ck_contains "status tempwall=on" "$(ctrl status)" "tempwall${TAB}on"
ctrl mode performance >/dev/null 2>&1
set_temp 69; tick_quiet
ck_contains "69℃ 未触发温度墙" "$(ctrl status)" "thermal_level${TAB}0"
ck_contains "69℃ 系数 100" "$(ctrl status)" "applied_pct${TAB}100"
set_temp 70; tick_quiet
ck_contains "70℃ 触发 L1" "$(ctrl status)" "thermal_level${TAB}1"
ck_contains "L1 系数 90" "$(ctrl status)" "applied_pct${TAB}90"
set_temp 74; tick_quiet
ck_contains "74℃ 触发 L2" "$(ctrl status)" "thermal_level${TAB}2"
ck_contains "L2 系数 80" "$(ctrl status)" "applied_pct${TAB}80"
set_temp 78; tick_quiet
ck_contains "78℃ 触发 L3" "$(ctrl status)" "thermal_level${TAB}3"
ck_contains "L3 系数 70" "$(ctrl status)" "applied_pct${TAB}70"
set_temp 82; tick_quiet
ck_contains "82℃ 触发 L4" "$(ctrl status)" "thermal_level${TAB}4"
ck_contains "L4 系数 55" "$(ctrl status)" "applied_pct${TAB}55"
set_temp 79; tick_quiet; tick_quiet
ck_contains "回差未满 3 拍保持 L4" "$(ctrl status)" "thermal_level${TAB}4"
tick_quiet
ck_contains "3 拍后回落到 L3" "$(ctrl status)" "thermal_level${TAB}3"
ck_contains "回落 L3 系数 70" "$(ctrl status)" "applied_pct${TAB}70"

# 自定义温度墙不影响均衡 / 省电的内置阈值
fresh_init
ctrl tempwall l1 70 >/dev/null 2>&1
ctrl tempwall l2 74 >/dev/null 2>&1
ctrl tempwall l3 78 >/dev/null 2>&1
ctrl tempwall l4 82 >/dev/null 2>&1
ctrl set tempwall on >/dev/null 2>&1
ctrl mode balance >/dev/null 2>&1
set_temp 83; tick_quiet; tick_quiet; tick_quiet
ck_contains "均衡 83℃ 按内置阈值只到 L3" "$(ctrl status)" "thermal_level${TAB}3"
ck_contains "均衡 L3 系数 55" "$(ctrl status)" "applied_pct${TAB}55"
ctrl mode performance >/dev/null 2>&1
tick_quiet; tick_quiet; tick_quiet
ck_contains "性能档 83℃ 命中自定义 L4" "$(ctrl status)" "thermal_level${TAB}4"

# 备份 / 导入温度墙
fresh_init
ctrl tempwall l1 76 >/dev/null 2>&1
ctrl tempwall l2 80 >/dev/null 2>&1
ctrl tempwall l3 84 >/dev/null 2>&1
ctrl tempwall l4 88 >/dev/null 2>&1
ctrl set tempwall on >/dev/null 2>&1
ctrl backup >/dev/null 2>&1
bk=$(cat "$WORK/sd/Download/liuguang_perf_backup.conf" 2>/dev/null)
ck_contains "备份含 tempwall=on" "$bk" "tempwall=on"
ck_contains "备份含 tempwall_l1=76" "$bk" "tempwall_l1=76"
ck_contains "备份含 tempwall_l4=88" "$bk" "tempwall_l4=88"
ctrl tempwall reset >/dev/null 2>&1
ctrl set tempwall off >/dev/null 2>&1
out=$(ctrl import 2>&1)
ck_contains "导入温度墙 ok" "$out" "ok${TAB}import"
st=$(ctrl status)
ck_contains "导入恢复 tempwall=on" "$st" "tempwall${TAB}on"
ck_contains "导入恢复 L1=76" "$st" "tempwall_l1${TAB}76"
ck_contains "导入恢复 L4=88" "$st" "tempwall_l4${TAB}88"
cp "$WORK/sd/Download/liuguang_perf_backup.conf" "$WORK/tw_good.conf"
sed 's/^tempwall_l4=.*/tempwall_l4=120/' "$WORK/tw_good.conf" > "$WORK/sd/Download/liuguang_perf_backup.conf"
ctrl import >/dev/null 2>&1
ck_fail $? "拒绝越界温度墙备份"
ck_contains "非法温度墙备份不改配置" "$(ctrl status)" "tempwall_l4${TAB}88"
sed 's/^tempwall_l2=.*/tempwall_l2=85/' "$WORK/tw_good.conf" > "$WORK/sd/Download/liuguang_perf_backup.conf"
ctrl import >/dev/null 2>&1
ck_fail $? "拒绝打乱顺序的温度墙备份"
ck_contains "乱序温度墙备份不改配置" "$(ctrl status)" "tempwall_l2${TAB}80"

# =====================================================================
# 9. 骁龙 8 Gen 3 及以上：policy 自动识别 / 策略表 / 自适应折算 / 频点校正
# =====================================================================
printf '== 9. 骁龙8 Gen 3+ 自动识别策略 ==\n'

# 9.1 骁龙 8 Elite（SM8750，6×3.53 + 2×4.32）：拓扑指纹自动识别 + 策略表
fresh
rm -rf "$FX/sys/devices/system/cpu/cpufreq"
mkdir -p "$FX/sys/devices/system/cpu/cpufreq"
mk_policy policy0 "0 1 2 3 4 5" 3530000 "1000000 2000000 2496087 3064739 3530000"
mk_policy policy6 "6 7" 4320000 "1000000 2000000 3054701 3750616 4320000"
out=$(LG_NOW=$T sh "$MOD/script/control.sh" init 2>&1)
ck_contains "8 Elite 拓扑识别" "$out" "soc${TAB}sdm8elite"
ck_contains "8 Elite 来源 topology" "$out" "source${TAB}topology"
ck_contains "8 Elite 策略表" "$out" "strategy${TAB}table"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "8 Elite performance 簇0" "2496087" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
ck "8 Elite performance 簇1" "3054701" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy6/scaling_max_freq")"
ck "8 Elite 来源 table" "table" "$(cat "$WORK/rt/state/applied_source" 2>/dev/null)"
sh "$MOD/script/cpu_policy.sh" apply crazy 100 >/dev/null 2>&1
ck "8 Elite crazy 簇1 硬件峰值" "4320000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy6/scaling_max_freq")"

# 9.2 骁龙 8 Elite Gen 5（SM8850，6×3.62 + 2×4.60）：新平台配置 + 拓扑识别
fresh
rm -rf "$FX/sys/devices/system/cpu/cpufreq"
mkdir -p "$FX/sys/devices/system/cpu/cpufreq"
mk_policy policy0 "0 1 2 3 4 5" 3620000 "1100000 2760224 3620000"
mk_policy policy6 "6 7" 4600000 "1400000 3507467 4600000"
out=$(LG_NOW=$T sh "$MOD/script/control.sh" init 2>&1)
ck_contains "8 Elite Gen 5 拓扑识别" "$out" "soc${TAB}sdm8e5"
ck_contains "8 Elite Gen 5 策略表" "$out" "strategy${TAB}table"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "8 Elite Gen 5 performance 簇0" "2760224" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
ck "8 Elite Gen 5 performance 簇1" "3507467" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy6/scaling_max_freq")"

# 9.3 骁龙 8 Gen 5（SM8845，6×3.32 + 2×3.80）：属性别名 + 拓扑识别
fresh
rm -rf "$FX/sys/devices/system/cpu/cpufreq"
mkdir -p "$FX/sys/devices/system/cpu/cpufreq"
printf 'ro.soc.model=SM8845\nro.board.platform=canoe\nro.hardware=alor\n' > "$FX/props"
out=$(LG_NOW=$T sh "$MOD/script/control.sh" init 2>&1)
ck_contains "8 Gen 5 属性别名识别" "$out" "soc${TAB}sdm8g5"
ck_contains "8 Gen 5 来源 alias" "$out" "source${TAB}alias"
mk_policy policy0 "0 1 2 3 4 5" 3320000 "1000000 2465467 3320000"
mk_policy policy6 "6 7" 3800000 "1200000 2821920 3800000"
out=$(LG_NOW=$T sh "$MOD/script/control.sh" init 2>&1)
ck_contains "8 Gen 5 拓扑识别" "$out" "soc${TAB}sdm8g5"
ck_contains "8 Gen 5 策略表" "$out" "strategy${TAB}table"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "8 Gen 5 performance 簇0" "2465467" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
ck "8 Gen 5 performance 簇1" "2821920" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy6/scaling_max_freq")"

# 9.4 for Galaxy 变体：3 簇（2+5+1，两档 A720 合并）→ 自动转自适应折算
fresh
rm -rf "$FX/sys/devices/system/cpu/cpufreq"
mkdir -p "$FX/sys/devices/system/cpu/cpufreq"
printf 'ro.soc.model=SM8650\nro.board.platform=pineapple\n' > "$FX/props"
mk_policy policy0 "0 1" 2270000 "500000 681000 794500 1679800 1997600 2270000"
mk_policy policy2 "2 3 4 5 6" 3150000 "500000 945000 1102500 2331000 2772000 3150000"
mk_policy policy7 "7" 3390000 "500000 1017000 1186500 2508600 2983200 3390000"
out=$(LG_NOW=$T sh "$MOD/script/control.sh" init 2>&1)
ck_contains "合并簇别名识别 sdm8g3" "$out" "soc${TAB}sdm8g3"
ck_contains "合并簇识别为自适应" "$out" "strategy${TAB}adaptive"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "自适应 performance 簇0 74%" "1679800" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
ck "自适应 performance 簇1 74%" "2331000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy2/scaling_max_freq")"
ck "自适应 performance 簇2 74%" "2508600" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq")"
ck "自适应来源 adaptive" "adaptive" "$(cat "$WORK/rt/state/applied_source" 2>/dev/null)"
sh "$MOD/script/cpu_policy.sh" apply balance 100 >/dev/null 2>&1
ck "自适应 balance 35% 簇0" "794500" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
ck "自适应 balance 35% 簇1" "1102500" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy2/scaling_max_freq")"
ck "自适应 balance 35% 簇2" "1186500" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq")"
sh "$MOD/script/cpu_policy.sh" apply powersave 100 >/dev/null 2>&1
ck "自适应 powersave 30% 簇0" "681000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
sh "$MOD/script/cpu_policy.sh" apply fast 100 >/dev/null 2>&1
ck "自适应 fast 88% 簇2" "2983200" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq")"
sh "$MOD/script/cpu_policy.sh" apply crazy 100 >/dev/null 2>&1
ck "自适应 crazy 簇2 峰值" "3390000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq")"
ck_contains "状态 soc_strategy=adaptive" "$(ctrl status)" "soc_strategy${TAB}adaptive"
ck_contains "诊断 CPU 策略 自适应" "$(ctrl diag)" "自适应模式"
ck_contains "诊断 CPUFreq 自动识别 3 个 policy" "$(ctrl diag)" "自动识别 3 个 policy"
out=$(ctrl redetect 2>&1)
ck_contains "redetect 返回自适应" "$out" "ok${TAB}redetect${TAB}sdm8g3${TAB}alias${TAB}adaptive${TAB}20"

# 9.5 频点自适应：8 Elite for Galaxy（超大核 4.47GHz）table 模式按 4.47/4.32 等比放大上限
fresh
rm -rf "$FX/sys/devices/system/cpu/cpufreq"
mkdir -p "$FX/sys/devices/system/cpu/cpufreq"
mk_policy policy0 "0 1 2 3 4 5" 3530000 "1000000 2000000 2496087 3530000"
mk_policy policy6 "6 7" 4470000 "1000000 2000000 3160767 4470000"
out=$(LG_NOW=$T sh "$MOD/script/control.sh" init 2>&1)
ck_contains "8 Elite 超频版拓扑识别" "$out" "soc${TAB}sdm8elite"
ck_contains "8 Elite 超频版仍为策略表" "$out" "strategy${TAB}table"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "超频版簇0 不缩放" "2496087" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
ck "超频版簇1 按频点等比校正" "3160767" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy6/scaling_max_freq")"

# 9.6 拓扑变化后自动重新识别并应用（无需重新 init）
fresh_init
rm -rf "$FX/sys/devices/system/cpu/cpufreq"
mkdir -p "$FX/sys/devices/system/cpu/cpufreq"
mk_policy policy0 "0 1 2 3 4 5" 3620000 "1100000 2760224 3620000"
mk_policy policy6 "6 7" 4600000 "1400000 3507467 4600000"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck_contains "拓扑变化自动改识别 sdm8e5" "$(ctrl status)" "soc${TAB}sdm8e5"
ck_contains "拓扑变化后策略 table" "$(ctrl status)" "soc_strategy${TAB}table"
ck "拓扑变化后自动应用簇0" "2760224" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
ck "拓扑变化后自动应用簇1" "3507467" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy6/scaling_max_freq")"

# 9.7 旧内核仅暴露 cpuN/cpufreq 时的 policy 回退识别
fresh
rm -rf "$FX/sys/devices/system/cpu/cpufreq"
mkdir -p "$FX/sys/devices/system/cpu/cpufreq"
for spec in "0|0 1|2270000|300000 700000 792718 2270000" "2|2 3 4|3150000|400000 1000000 1100028 3150000" "5|5 6|2960000|400000 1000000 1033677 2960000" "7|7|3300000|500000 1100000 1152410 3300000"; do
    c=${spec%%|*}; rest=${spec#*|}
    rel=${rest%%|*}; rest=${rest#*|}
    hw=${rest%%|*}; opp=${rest#*|}
    d="$FX/sys/devices/system/cpu/cpu$c/cpufreq"
    mkdir -p "$d"
    printf '%s\n' "$rel" > "$d/related_cpus"
    printf '%s\n' "$hw" > "$d/cpuinfo_max_freq"
    printf '%s\n' "$opp" > "$d/scaling_available_frequencies"
    min=${opp%% *}
    printf '%s\n' "$min" > "$d/scaling_min_freq"
    printf '%s\n' "$hw" > "$d/scaling_max_freq"
    printf '%s\n' "$hw" > "$d/scaling_cur_freq"
done
out=$(LG_NOW=$T sh "$MOD/script/control.sh" init 2>&1)
ck_contains "cpuN/cpufreq 回退识别 sdm8g3" "$out" "soc${TAB}sdm8g3"
ck_contains "cpuN/cpufreq 回退 strategy table" "$out" "strategy${TAB}table"
sh "$MOD/script/cpu_policy.sh" apply balance 100 >/dev/null 2>&1
ck "cpuN/cpufreq 回退写入簇0" "792718" "$(cat "$FX/sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq")"
ck "cpuN/cpufreq 回退写入簇2" "1033677" "$(cat "$FX/sys/devices/system/cpu/cpu5/cpufreq/scaling_max_freq")"
ck "cpuN/cpufreq 回退来源 table" "table" "$(cat "$WORK/rt/state/applied_source" 2>/dev/null)"
ck_contains "cpuN/cpufreq 回退 status 策略 table" "$(ctrl status)" "soc_strategy${TAB}table"

# =====================================================================
# 10. OPLUS cpufreq_bouncing（CFB）厂商限频兼容
# =====================================================================
printf '== 10. CFB 厂商限频兼容 ==\n'

fresh_init
ck_contains "无 CFB 节点时 cfb_present=0" "$(ctrl status)" "cfb_present${TAB}0"

# 模拟 OnePlus 13 的 CFB 节点初始 enable=1：应用策略前临时关闭并记录原值
CFB="$FX/sys/module/cpufreq_bouncing/parameters/enable"
mkdir -p "$FX/sys/module/cpufreq_bouncing/parameters"
printf '1\n' > "$CFB"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "apply 自动关闭 CFB" "0" "$(cat "$CFB")"
ck "记录 CFB 原值 1" "1" "$(cat "$WORK/rt/state/cfb_orig" 2>/dev/null)"
ck_contains "日志记录 CFB 兼容" "$(ctrl logs 20)" "cpufreq_bouncing（CFB）厂商限频"
ck_contains "status cfb_present=1" "$(ctrl status)" "cfb_present${TAB}1"
ck_contains "status cfb_state=0" "$(ctrl status)" "cfb_state${TAB}0"
ck_contains "status cfb_unlock=on" "$(ctrl status)" "cfb_unlock${TAB}on"
ck_contains "diag CFB 已关闭" "$(ctrl diag)" "厂商限频兼容${TAB}检测到 OPLUS cpufreq_bouncing（CFB），已关闭限频"
ck_contains "diag CFB 原值 1" "$(ctrl diag)" "原值 1"
ck_contains "device 厂商限频行" "$(ctrl device)" "厂商限频${TAB}cpufreq_bouncing（CFB）enable=0"

# 模拟系统亮屏 / 唤醒重新 enable=1 并把上限重置为硬件峰值：引擎下一拍重关 CFB 并重写上限
printf '1\n' > "$CFB"
printf '2270000\n' > "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq"
printf '3300000\n' > "$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq"
tick_quiet
ck "引擎看护重关 CFB" "0" "$(cat "$CFB")"
ck "引擎重写 performance 簇0" "1500000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
ck "引擎重写 performance 簇3" "2300000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq")"

# 关闭兼容开关：恢复 CFB 原值、不再接管；重新开启后立即接管
ctrl set cfb_unlock off >/dev/null 2>&1
ck "关闭兼容恢复 CFB 原值" "1" "$(cat "$CFB")"
ck_contains "status cfb_unlock=off" "$(ctrl status)" "cfb_unlock${TAB}off"
ck_contains "diag CFB 兼容关闭告警" "$(ctrl diag)" "cfb_unlock=off"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "兼容关闭后 apply 不改 CFB" "1" "$(cat "$CFB")"
ctrl set cfb_unlock on >/dev/null 2>&1
ck "重新开启兼容关闭 CFB" "0" "$(cat "$CFB")"

# 暂停调度 / 恢复开机频率：恢复 CFB 原值并清理状态
ctrl engine off >/dev/null 2>&1
ck "暂停调度恢复 CFB 原值" "1" "$(cat "$CFB")"
ck "暂停调度清理 cfb_orig" "0" "$([ -f "$WORK/rt/state/cfb_orig" ] && echo 1 || echo 0)"
ck "暂停调度清理 cfb_active" "0" "$([ -f "$WORK/rt/state/cfb_active" ] && echo 1 || echo 0)"
ck "暂停调度还原簇0 开机上限" "2270000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"

# 备份 / 导入 cfb_unlock
fresh_init
mkdir -p "$FX/sys/module/cpufreq_bouncing/parameters"
printf '1\n' > "$CFB"
ctrl set cfb_unlock off >/dev/null 2>&1
ctrl backup >/dev/null 2>&1
ck_contains "备份含 cfb_unlock=off" "$(cat "$WORK/sd/Download/liuguang_perf_backup.conf" 2>/dev/null)" "cfb_unlock=off"
ctrl set cfb_unlock on >/dev/null 2>&1
ck "导入前兼容开启已关 CFB" "0" "$(cat "$CFB")"
ctrl import >/dev/null 2>&1
ck_contains "导入恢复 cfb_unlock=off" "$(ctrl status)" "cfb_unlock${TAB}off"
ck "导入关闭兼容后恢复 CFB 原值" "1" "$(cat "$CFB")"

# =====================================================================
# 11. 小米限频兼容（migt / mi_game 狂暴引擎 + FEAS perfmgr）
# =====================================================================
printf '== 11. 小米限频兼容 ==\n'
fresh_init
ck_contains "无小米节点时 status mi_present=0" "$(ctrl status)" "mi_present${TAB}0"
ck_contains "无小米节点时 status mi_unlock=on" "$(ctrl status)" "mi_unlock${TAB}on"

# 构造 Redmi K90 / HyperOS 类似节点：mi_game 参数 + /proc/sys/glk + FEAS perfmgr
MI="$FX/sys/module/mi_game/parameters"
mkdir -p "$MI" "$FX/sys/module/perfmgr/parameters" "$FX/proc/sys/glk"
printf '0:3500000 1:0 2:0 3:0 4:0 5:0 6:0 7:0\n' > "$MI/migt_freq"
printf '0:2000000 1:2000000 2:0 3:0 4:0 5:0 6:2500000 7:2500000\n' > "$MI/migt_ceiling_freq"
printf '0\n' > "$MI/glk_disable"
printf '1\n' > "$MI/glk_fbreak_enable"
printf '1\n' > "$MI/glk_freq_limit_start"
printf '1\n' > "$MI/glk_freq_limit_walt"
printf '0\n' > "$FX/proc/sys/glk/glk_disable"
printf '1\n' > "$FX/proc/sys/glk/freq_break_enable"
printf '2400000 2400000 2400000\n' > "$FX/proc/sys/glk/game_maxfreq_limit"
printf '1\n' > "$FX/sys/module/perfmgr/parameters/perfmgr_enable"
ck_contains "status 检测到小米组件" "$(ctrl status)" "mi_present${TAB}1"
ck_contains "status 检测到 mi_game" "$(ctrl status)" "mi_migt${TAB}1"
ck_contains "status 检测到 perfmgr" "$(ctrl status)" "mi_perfmgr${TAB}1"
ck_contains "status perfmgr_enable=1" "$(ctrl status)" "mi_pf_state${TAB}1"
ck_contains "diag 小米限频待命" "$(ctrl diag)" "小米限频兼容${TAB}检测到 migt（狂暴引擎） + FEAS perfmgr"
ck_contains "device 小米限频行" "$(ctrl device)" "kv${TAB}device${TAB}小米限频${TAB}migt（狂暴引擎） + FEAS perfmgr"
ck_contains "diag 显示未接管前 perfmgr=1" "$(ctrl diag)" "perfmgr_enable=1"

# 首次正常 apply 不触发接管：避免对没有限频冲突的小米设备无条件关闭 FEAS / 狂暴引擎
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "正常写入不触发小米接管" "0" "$([ -f "$WORK/rt/state/mi_active" ] && echo 1 || echo 0)"
ck "正常写入保持 perfmgr_enable=1" "1" "$(cat "$FX/sys/module/perfmgr/parameters/perfmgr_enable")"
ck "正常写入保持 migt_freq 原值" "0:3500000 1:0 2:0 3:0 4:0 5:0 6:0 7:0" "$(cat "$MI/migt_freq")"

# 模拟 K90 写上限被厂商限频压住：把 policy7/scaling_max_freq 变成目录使写入必然失败
P7="$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq"
printf '1\n' > "$FX/sys/module/perfmgr/parameters/perfmgr_enable"
rm -f "$P7"; mkdir -p "$P7"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "写上限失败触发小米接管标记" "1" "$([ -f "$WORK/rt/state/mi_active" ] && echo 1 || echo 0)"
ck "接管关闭 perfmgr_enable=0" "0" "$(cat "$FX/sys/module/perfmgr/parameters/perfmgr_enable")"
ck "接管清零 migt_freq" "0:0 1:0 2:0 3:0 4:0 5:0 6:0 7:0" "$(cat "$MI/migt_freq")"
ck "接管抬高 migt_ceiling_freq" "0:2147483647 1:2147483647 2:2147483647 3:2147483647 4:2147483647 5:2147483647 6:2147483647 7:2147483647" "$(cat "$MI/migt_ceiling_freq")"
ck "接管 glk_disable=1" "1" "$(cat "$MI/glk_disable")"
ck "接管 glk_fbreak_enable=0" "0" "$(cat "$MI/glk_fbreak_enable")"
ck "接管 glk_freq_limit_start=0" "0" "$(cat "$MI/glk_freq_limit_start")"
ck "接管 glk_freq_limit_walt=0" "0" "$(cat "$MI/glk_freq_limit_walt")"
ck "接管 /proc glk_disable=1" "1" "$(cat "$FX/proc/sys/glk/glk_disable")"
ck "接管 /proc game_maxfreq_limit 清零" "0 0 0" "$(cat "$FX/proc/sys/glk/game_maxfreq_limit")"
ck_contains "日志记录小米限频接管" "$(ctrl logs 30)" "小米限频组件（migt / FEAS perfmgr）"
ck_contains "status mi_active=1" "$(ctrl status)" "mi_active${TAB}1"
ck_contains "diag 显示已接管" "$(ctrl diag)" "已临时接管限频"
ck_contains "失败日志含回读原因" "$(ctrl logs 30)" "写节点失败（权限 / 只读）"

# 恢复 policy7 为文件，再次 apply 应成功并按目标限制所有簇
rmdir "$P7"; printf '3300000\n' > "$P7"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "恢复节点后 performance 写入成功" "1500000 2200000 2000000 2300000" "$(caps_now)"
ck_contains "恢复后仍为已接管" "$(ctrl status)" "mi_active${TAB}1"

# 系统重新启用 perfmgr + migt 参数并把上限重置为硬件峰值：引擎下一拍看护重关并重写当前模式
printf '1\n' > "$FX/sys/module/perfmgr/parameters/perfmgr_enable"
printf '0:3500000 1:0 2:0 3:0 4:0 5:0 6:0 7:0\n' > "$MI/migt_freq"
printf '2270000\n' > "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq"
printf '3150000\n' > "$FX/sys/devices/system/cpu/cpufreq/policy2/scaling_max_freq"
printf '2960000\n' > "$FX/sys/devices/system/cpu/cpufreq/policy5/scaling_max_freq"
printf '3300000\n' > "$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq"
tick_quiet
ck "引擎看护重关 perfmgr" "0" "$(cat "$FX/sys/module/perfmgr/parameters/perfmgr_enable")"
ck "引擎看护清零 migt_freq" "0:0 1:0 2:0 3:0 4:0 5:0 6:0 7:0" "$(cat "$MI/migt_freq")"
ck "引擎重写 performance 簇0" "1500000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"
ck "引擎重写 performance 簇3" "2300000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq")"

# 关闭兼容开关：恢复首次接管前的原值并清理状态
ctrl set mi_unlock off >/dev/null 2>&1
ck "关闭兼容恢复 perfmgr_enable=1" "1" "$(cat "$FX/sys/module/perfmgr/parameters/perfmgr_enable")"
ck "关闭兼容恢复 migt_freq 原值" "0:3500000 1:0 2:0 3:0 4:0 5:0 6:0 7:0" "$(cat "$MI/migt_freq")"
ck "关闭兼容恢复 migt_ceiling_freq 原值" "0:2000000 1:2000000 2:0 3:0 4:0 5:0 6:2500000 7:2500000" "$(cat "$MI/migt_ceiling_freq")"
ck "关闭兼容恢复 glk_disable 原值" "0" "$(cat "$MI/glk_disable")"
ck "关闭兼容清理 mi_orig.tsv" "0" "$([ -f "$WORK/rt/state/mi_orig.tsv" ] && echo 1 || echo 0)"
ck "关闭兼容清理 mi_active" "0" "$([ -f "$WORK/rt/state/mi_active" ] && echo 1 || echo 0)"
ck_contains "status mi_unlock=off" "$(ctrl status)" "mi_unlock${TAB}off"
ck_contains "diag 小米兼容关闭告警" "$(ctrl diag)" "mi_unlock=off"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "兼容关闭后 apply 不改 migt_freq" "0:3500000 1:0 2:0 3:0 4:0 5:0 6:0 7:0" "$(cat "$MI/migt_freq")"
ctrl set mi_unlock on >/dev/null 2>&1

# 暂停调度 / 恢复开机频率：再次接管后暂停，应恢复小米限频原值并清理状态
rm -f "$P7"; mkdir -p "$P7"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
rmdir "$P7"; printf '3300000\n' > "$P7"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "暂停前已接管 perfmgr=0" "0" "$(cat "$FX/sys/module/perfmgr/parameters/perfmgr_enable")"
ctrl engine off >/dev/null 2>&1
ck "暂停调度恢复 perfmgr_enable=1" "1" "$(cat "$FX/sys/module/perfmgr/parameters/perfmgr_enable")"
ck "暂停调度恢复 migt_freq 原值" "0:3500000 1:0 2:0 3:0 4:0 5:0 6:0 7:0" "$(cat "$MI/migt_freq")"
ck "暂停调度清理 mi_orig.tsv" "0" "$([ -f "$WORK/rt/state/mi_orig.tsv" ] && echo 1 || echo 0)"

# 备份 / 导入 mi_unlock
fresh_init
mkdir -p "$FX/sys/module/mi_game/parameters" "$FX/sys/module/perfmgr/parameters"
printf '0:1000000 1:0\n' > "$FX/sys/module/mi_game/parameters/migt_freq"
printf '1\n' > "$FX/sys/module/perfmgr/parameters/perfmgr_enable"
ctrl set mi_unlock off >/dev/null 2>&1
ctrl backup >/dev/null 2>&1
ck_contains "备份含 mi_unlock=off" "$(cat "$WORK/sd/Download/liuguang_perf_backup.conf" 2>/dev/null)" "mi_unlock=off"
ctrl set mi_unlock on >/dev/null 2>&1
P0="$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq"
rm -f "$P0"; mkdir -p "$P0"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "导入前兼容开启已接管" "0" "$(cat "$FX/sys/module/perfmgr/parameters/perfmgr_enable")"
ctrl import >/dev/null 2>&1
ck_contains "导入恢复 mi_unlock=off" "$(ctrl status)" "mi_unlock${TAB}off"
ck "导入关闭兼容恢复 perfmgr_enable=1" "1" "$(cat "$FX/sys/module/perfmgr/parameters/perfmgr_enable")"
ck "导入关闭兼容恢复 migt_freq" "0:1000000 1:0" "$(cat "$FX/sys/module/mi_game/parameters/migt_freq")"

# =====================================================================
# 12. 日志导出 / 系统温控识别 / 小米 FEAS offset 与 msm_performance 兼容
# =====================================================================
printf '== 12. 日志导出与增强兼容 ==\n'
fresh_init
tick_quiet
# 日志导出：包含运行日志、诊断、状态、CPUFreq 快照、厂商限频参数、温控 cooling_device
EXP_OUT=$(ctrl exportlog 2>&1)
EXP_PATH=${EXP_OUT#ok${TAB}exportlog${TAB}}
ck "exportlog 返回 ok 与路径" "1" "$(printf '%s' "$EXP_OUT" | grep -q "^ok${TAB}exportlog${TAB}" && echo 1 || echo 0)"
ck "exportlog 文件存在" "1" "$([ -s "$EXP_PATH" ] && echo 1 || echo 0)"
EXP_TXT=$(cat "$EXP_PATH" 2>/dev/null)
ck_contains "导出含运行日志段" "$EXP_TXT" "========== 运行日志"
ck_contains "导出含诊断段" "$EXP_TXT" "========== 诊断结果"
ck_contains "导出含状态段" "$EXP_TXT" "========== 状态"
ck_contains "导出含 CPUFreq 快照" "$EXP_TXT" "========== CPUFreq 快照"
ck_contains "导出含厂商限频参数段" "$EXP_TXT" "========== 厂商限频参数"
ck_contains "导出含温控段" "$EXP_TXT" "========== 温控 cooling_device"
ck_contains "导出含版本号" "$EXP_TXT" "模块版本：v1.3.4"
ck_contains "导出含 SoC 行" "$EXP_TXT" "SoC：sdm8g3（topology）"
ck_contains "status 含 mi_active" "$(ctrl status)" "mi_active${TAB}"

# 系统温控 cooling_device 活动识别：diag 告警 + 导出中可见
mkdir -p "$FX/sys/class/thermal/cooling_device0"
printf 'thermal-cpufreq-0\n' > "$FX/sys/class/thermal/cooling_device0/type"
printf '1\n' > "$FX/sys/class/thermal/cooling_device0/cur_state"
printf '5\n' > "$FX/sys/class/thermal/cooling_device0/max_state"
ck_contains "diag 检测到系统温控活动" "$(ctrl diag)" "系统温控${TAB}检测到 CPU 温控 cooling_device 正在限频（thermal-cpufreq-0=1/5）"
EXP_PATH2=$(ctrl exportlog 2>&1)
EXP_PATH2=${EXP_PATH2#ok${TAB}exportlog${TAB}}
ck_contains "导出含温控 cooling_device 明细" "$(cat "$EXP_PATH2" 2>/dev/null)" "thermal-cpufreq-0"

# 小米 FEAS perfmgr 新策略：有 cpu*_offset 时不再关闭 perfmgr_enable，而是抬高 offset 解除 qos 上限
fresh_init
PF="$FX/sys/module/perfmgr/parameters"
mkdir -p "$PF"
printf '1\n' > "$PF/perfmgr_enable"
printf '0\n' > "$PF/cpu5_offset"
printf '0\n' > "$PF/cpu7_offset"
P0="$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq"
rm -f "$P0"; mkdir -p "$P0"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "FEAS offset：触发接管标记" "1" "$([ -f "$WORK/rt/state/mi_active" ] && echo 1 || echo 0)"
ck "FEAS offset：perfmgr_enable 保持 1" "1" "$(cat "$PF/perfmgr_enable")"
ck "FEAS offset：cpu5_offset=9000000" "9000000" "$(cat "$PF/cpu5_offset")"
ck "FEAS offset：cpu7_offset=9000000" "9000000" "$(cat "$PF/cpu7_offset")"
ck_contains "FEAS offset：日志记录接管" "$(ctrl logs 20)" "尝试接管小米限频组件"
ck_contains "status 小米 perfmgr=1" "$(ctrl status)" "mi_perfmgr${TAB}1"
ck_contains "diag 已接管" "$(ctrl diag)" "已临时接管限频"
# 恢复原值
ctrl set mi_unlock off >/dev/null 2>&1
ck "FEAS offset：关闭兼容恢复 perfmgr_enable=1" "1" "$(cat "$PF/perfmgr_enable")"
ck "FEAS offset：关闭兼容恢复 cpu5_offset=0" "0" "$(cat "$PF/cpu5_offset")"
ck "FEAS offset：关闭兼容恢复 cpu7_offset=0" "0" "$(cat "$PF/cpu7_offset")"

# 升级场景：v1.3.2 把 perfmgr_enable 写成了 0，v1.3.3 遇到 offset 节点应恢复原值并接管
fresh_init
mkdir -p "$PF"
printf '0\n' > "$PF/perfmgr_enable"
printf '0\n' > "$PF/cpu5_offset"
printf '0\n' > "$PF/cpu7_offset"
printf '%s\t1\n' "$PF/perfmgr_enable" > "$WORK/rt/state/mi_orig.tsv"
rm -f "$P0"; mkdir -p "$P0"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "升级恢复：perfmgr_enable 从旧版 0 恢复为 1" "1" "$(cat "$PF/perfmgr_enable")"
ck "升级恢复：cpu5_offset 设为 9000000" "9000000" "$(cat "$PF/cpu5_offset")"
ck "升级恢复：cpu7_offset 设为 9000000" "9000000" "$(cat "$PF/cpu7_offset")"

# msm_performance cpu_max_freq：识别并改写为 9999000 解除上限
fresh_init
MSM="$FX/sys/module/msm_performance/parameters"
mkdir -p "$MSM"
printf '0:1996800 4:1996800 7:1958400\n' > "$MSM/cpu_max_freq"
ck_contains "status 检测到 msm_performance 组件" "$(ctrl device)" "msm_performance"
rm -f "$P0"; mkdir -p "$P0"
sh "$MOD/script/cpu_policy.sh" apply performance 100 >/dev/null 2>&1
ck "msm_performance：cpu_max_freq 全部抬到 9999000" "0:9999000 4:9999000 7:9999000" "$(cat "$MSM/cpu_max_freq")"
ck_contains "msm_performance：原值已保存" "$(cat "$WORK/rt/state/mi_orig.tsv" 2>/dev/null)" "0:1996800 4:1996800 7:1958400"
ctrl set mi_unlock off >/dev/null 2>&1
ck "msm_performance：关闭兼容恢复原值" "0:1996800 4:1996800 7:1958400" "$(cat "$MSM/cpu_max_freq")"

# =====================================================================
# 13. mi_thermald CPU 限频接管 / 单实例 / 导出
# =====================================================================
printf '== 13. mi_thermald 接管与单实例 ==\n'

# 单实例：已有存活 engine loop 时 run_loop 直接退出，不覆盖 PID、不执行 tick
fresh_init
sleep 30 &
SG_PID=$!
printf '%s\n' "$SG_PID" > "$WORK/rt/run/engine.pid"
LG_NOW=$T sh "$MOD/script/engine.sh" loop
SG_RC=$?
ck "engine loop 单实例：已有存活 pid 时直接退出" "0" "$SG_RC"
ck "engine loop 单实例：不覆盖 PIDFILE" "$SG_PID" "$(cat "$WORK/rt/run/engine.pid")"
ck "engine loop 单实例：不执行 tick" "0" "$([ -f "$WORK/rt/state/heartbeat" ] && echo 1 || echo 0)"
kill "$SG_PID" 2>/dev/null
wait "$SG_PID" 2>/dev/null

# 不支持（无 mi_thermald 服务）：不接管
fresh_init
mkdir -p "$FX/sys/class/thermal/thermal_message"
: > "$FX/sys/class/thermal/thermal_message/cpu_limits"
tick_quiet
ck "无 mi_thermald 服务：不创建接管挂载" "0" "$([ -s "$WORK/mount.state" ] && echo 1 || echo 0)"
ck "无 mi_thermald 服务：状态为 off" "off" "$(ctrl status | grep '^mi_thermal_state' | cut -f2)"

# 支持：属性 running + cpu_limits 节点 → 首拍接管
fresh_init
printf 'init.svc.mi_thermald=running\n' >> "$FX/props"
mkdir -p "$FX/sys/class/thermal/thermal_message"
: > "$FX/sys/class/thermal/thermal_message/cpu_limits"
ck_contains "status 识别 mi_thermal_present" "$(ctrl status)" "mi_thermal_present${TAB}1"
ck_contains "接管前 diag 提示等待首拍" "$(ctrl diag)" "小米温控接管${TAB}检测到 mi_thermald cpu_limits"
tick_quiet
ck "首拍接管后状态 active" "active" "$(cat "$WORK/rt/state/mi_thermal_state" 2>/dev/null)"
ck_contains "挂载 dummy 到 cpu_limits" "$(cat "$WORK/mount.state" 2>/dev/null)" "$FX/sys/class/thermal/thermal_message/cpu_limits"
ck_contains "挂载 dummy 到 policy0 scaling_max_freq" "$(cat "$WORK/mount.state" 2>/dev/null)" "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq"
ck_contains "挂载 dummy 到 policy7 scaling_max_freq" "$(cat "$WORK/mount.state" 2>/dev/null)" "$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq"
ck_contains "挂载真实别名的 cpu_limits" "$(cat "$WORK/mount.state" 2>/dev/null)" "$WORK/rt/run/mi_thermal_alias/cpu_limits"
ck_contains "挂载真实别名的 policy0" "$(cat "$WORK/mount.state" 2>/dev/null)" "$WORK/rt/run/mi_thermal_alias/policy0.max"
ck_contains "挂载真实别名的 policy7" "$(cat "$WORK/mount.state" 2>/dev/null)" "$WORK/rt/run/mi_thermal_alias/policy7.max"
ck_contains "mount --bind 参数正确" "$(cat "$WORK/mount.log")" "bind $WORK/rt/run/thermal_cpu_limits.dummy $FX/sys/class/thermal/thermal_message/cpu_limits"
ck_contains "别名映射记录 policy0" "$(cat "$WORK/rt/run/mi_thermal_fds.tsv" 2>/dev/null)" "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq${TAB}$WORK/rt/run/mi_thermal_alias/policy0.max"
ck_contains "别名映射记录 policy7" "$(cat "$WORK/rt/run/mi_thermal_fds.tsv" 2>/dev/null)" "$FX/sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq${TAB}$WORK/rt/run/mi_thermal_alias/policy7.max"
ck_contains "接管日志" "$(cat "$WORK/rt/logs/control.log")" "拦截 thermal_message/cpu_limits 与 scaling_max_freq"
ck_contains "重启 mi_thermald：stop 后 start" "$(cat "$WORK/setprop.log")" "ctl.stop mi_thermald
ctl.start mi_thermald"
ck_contains "cpu_limits 写入 cpu0 hwmax" "$(cat "$FX/sys/class/thermal/thermal_message/cpu_limits")" "cpu0 2270000"
ck_contains "cpu_limits 写入 cpu2 hwmax" "$(cat "$FX/sys/class/thermal/thermal_message/cpu_limits")" "cpu2 3150000"
ck_contains "cpu_limits 写入 cpu5 hwmax" "$(cat "$FX/sys/class/thermal/thermal_message/cpu_limits")" "cpu5 2960000"
ck_contains "cpu_limits 写入 cpu7 hwmax" "$(cat "$FX/sys/class/thermal/thermal_message/cpu_limits")" "cpu7 3300000"
ck_contains "接管日志" "$(ctrl logs 30)" "已接管 mi_thermald CPU 限频"
ck_contains "status mi_thermal_state=active" "$(ctrl status)" "mi_thermal_state${TAB}active"
ck_contains "diag 显示已接管 mi_thermald" "$(ctrl diag)" "已接管 mi_thermald CPU 限频"
ck "接管后引擎正常应用 performance" "performance" "$(cur_mode)"
sh "$MOD/script/cpu_policy.sh" apply fast 100 >/dev/null 2>&1
ck "接管后 fast 上限正常写入" "2000000 2600000 2600000 2900000" "$(caps_now)"

# 高温 ≥80℃：归还 mi_thermald；回落 ≤70℃ 重新接管
: > "$WORK/setprop.log"
set_temp 82
tick_quiet
ck "82℃ 归还后状态 hot" "hot" "$(cat "$WORK/rt/state/mi_thermal_state" 2>/dev/null)"
ck "82℃ 卸载 dummy 与别名" "0" "$([ -s "$WORK/mount.state" ] && echo 1 || echo 0)"
ck "82℃ 清理别名目录" "0" "$([ -d "$WORK/rt/run/mi_thermal_alias" ] && echo 1 || echo 0)"
ck_contains "82℃ 归还日志" "$(ctrl logs 30)" "达到阈值 80℃，已归还 mi_thermald"
ck_contains "82℃ 后 mi_thermald 重启" "$(cat "$WORK/setprop.log")" "ctl.start mi_thermald"
ck_contains "diag 显示已归还" "$(ctrl diag)" "已归还 mi_thermald CPU 温控"
set_temp 74
tick_quiet
ck "74℃ 未到回差保持 hot" "hot" "$(cat "$WORK/rt/state/mi_thermal_state" 2>/dev/null)"
ck "74℃ 不重新挂载" "0" "$([ -s "$WORK/mount.state" ] && echo 1 || echo 0)"
set_temp 68
tick_quiet
ck "68℃ 回落重新接管 active" "active" "$(cat "$WORK/rt/state/mi_thermal_state" 2>/dev/null)"
ck_contains "68℃ 重新挂载 dummy" "$(cat "$WORK/mount.state" 2>/dev/null)" "$FX/sys/class/thermal/thermal_message/cpu_limits"
ck_contains "68℃ 重新挂载别名" "$(cat "$WORK/mount.state" 2>/dev/null)" "$WORK/rt/run/mi_thermal_alias/policy7.max"
ck_contains "68℃ 重新接管日志" "$(ctrl logs 30)" "已回落，重新接管 mi_thermald"
ck_contains "重新接管后 cpu_limits 写入 cpu7" "$(cat "$FX/sys/class/thermal/thermal_message/cpu_limits")" "cpu7 3300000"
ck_contains "diag 重新显示已接管" "$(ctrl diag)" "已接管 mi_thermald CPU 限频"

# 挂载丢失：下一拍自动重新接管
rm -f "$WORK/mount.state"
: > "$WORK/setprop.log"
tick_quiet
ck_contains "挂载丢失后重新挂载" "$(cat "$WORK/mount.state" 2>/dev/null)" "$FX/sys/class/thermal/thermal_message/cpu_limits"
ck_contains "挂载丢失后重建别名" "$(cat "$WORK/mount.state" 2>/dev/null)" "$WORK/rt/run/mi_thermal_alias/policy0.max"
ck_contains "挂载丢失后重接管日志" "$(ctrl logs 30)" "接管挂载丢失，已重新接管"
# 接管期间 cpu_policy 经别名写入真实节点
sh "$MOD/script/cpu_policy.sh" apply fast 100 >/dev/null 2>&1
ck "别名接管期间 fast 上限写入" "2000000 2600000 2600000 2900000" "$(caps_now)"
ck "接管期间 scaling_max_freq 实际值" "2000000" "$(cat "$FX/sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq")"

# 关闭 mi_unlock：立即清理挂载 / 恢复服务并清空状态
: > "$WORK/setprop.log"
ctrl set mi_unlock off >/dev/null 2>&1
ck "关闭 mi_unlock 清理挂载" "0" "$([ -s "$WORK/mount.state" ] && echo 1 || echo 0)"
ck "关闭 mi_unlock 清空状态" "" "$(cat "$WORK/rt/state/mi_thermal_state" 2>/dev/null)"
ck "关闭 mi_unlock 清理别名目录" "0" "$([ -d "$WORK/rt/run/mi_thermal_alias" ] && echo 1 || echo 0)"
ck_contains "关闭 mi_unlock 已重启 mi_thermald" "$(cat "$WORK/setprop.log")" "ctl.start mi_thermald"
ck_contains "关闭 mi_unlock diag 警告" "$(ctrl diag)" "小米温控接管${TAB}检测到 mi_thermald 的 thermal_message/cpu_limits，但 mi_unlock=off"
tick_quiet
ck "关闭 mi_unlock 后 tick 不挂载" "0" "$([ -s "$WORK/mount.state" ] && echo 1 || echo 0)"
ctrl set mi_unlock on >/dev/null 2>&1
tick_quiet
ck "重新开启 mi_unlock 后恢复接管" "active" "$(cat "$WORK/rt/state/mi_thermal_state" 2>/dev/null)"

# 导出日志包含 thermal_message 与接管状态
EXP3=$(ctrl exportlog 2>&1)
EXP3_PATH=${EXP3#ok${TAB}exportlog${TAB}}
EXP3_TXT=$(cat "$EXP3_PATH" 2>/dev/null)
ck_contains "导出含 thermal_message 段" "$EXP3_TXT" "========== 小米 thermal_message =========="
ck_contains "导出含 cpu_limits 值" "$EXP3_TXT" "cpu_limits=cpu0 2270000"
ck_contains "导出含 mi_thermal_state" "$EXP3_TXT" "mi_thermal_state=active"

# cleanup 子命令：卸载 / 恢复服务 / 清理状态 / 日志
: > "$WORK/setprop.log"
sh "$MOD/script/mi_thermal.sh" cleanup >/dev/null 2>&1
ck "cleanup 后状态清空" "" "$(cat "$WORK/rt/state/mi_thermal_state" 2>/dev/null)"
ck "cleanup 后无挂载" "0" "$([ -s "$WORK/mount.state" ] && echo 1 || echo 0)"
ck "cleanup 后别名目录已删除" "0" "$([ -d "$WORK/rt/run/mi_thermal_alias" ] && echo 1 || echo 0)"
ck_contains "cleanup 重启 mi_thermald" "$(cat "$WORK/setprop.log")" "ctl.start mi_thermald"
ck_contains "cleanup 日志" "$(ctrl logs 20)" "已归还 mi_thermald CPU 温控并恢复原状"

# =====================================================================
# 汇总
# =====================================================================
printf '\n流光 · 性能调度 离线测试：通过 %s 项，失败 %s 项\n' "$PASS" "$FAIL"
if [ "$FAIL" -eq 0 ]; then
    [ -n "${LG_KEEP:-}" ] || rm -rf "$WORK"
    exit 0
fi
exit 1

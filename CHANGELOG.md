# 更新日志

## v1.3.4（2027-01-02，versionCode 202701018）

针对 Redmi K90 真机实测发现的「`fast` 写入成功但滑动屏幕后被 `mi_thermald` 压回 1996800 / 1958400 kHz」问题，重做小米温控接管为 **cpu_limits + scaling_max_freq 双路拦截**；同时修复多次安装残留多实例 / 进程、陈旧引擎锁卡住同步操作，以及恢复流程把开机上限写进 dummy 的问题。

### Redmi K90 真机根因与修复

- **真机根因**：v1.3.3 只用 dummy bind-mount 拦截 `/sys/class/thermal/thermal_message/cpu_limits` 时，`fast` 当拍可写入 policy0 2918400 / policy6 3513600 kHz，但 `mi_thermald` 除了写 `cpu_limits`（`cpu0 2400000` / `cpu6 2246400`），还直接向 `cpufreq/policy*/scaling_max_freq` 写入更低上限（进程启动时已打开多份 fd）。真机 kprobe 跟踪 `freq_qos_update_request` 与 `/proc/<mi_thermald>/fd` 确认了这两条写路径，因此只拦 `cpu_limits` 后一滑动屏幕即被改回 1996800 / 1958400。
- **双路接管（`module/script/mi_thermal.sh`）**：
  1. 将真实 `cpu_limits` 与各簇 `scaling_max_freq` 先 `mount --bind` 到 `$RUN/mi_thermal_alias/` 下的别名文件，再调用系统 busybox 的 `mount --make-private` 把别名设为私有挂载——否则 sysfs 共享挂载组会把随后对原路径的 dummy 挂载传播到别名上，模块会写进 dummy 文件而假成功；
  2. 用空文件 `thermal_cpu_limits.dummy` bind-mount 覆盖原 `cpu_limits` 与各簇原 `scaling_max_freq`，然后 `setprop ctl.stop/start mi_thermald` 重启它，使其后续打开被覆盖的路径；同时通过真实 `cpu_limits` 别名把各簇上限抬到 `cpuinfo_max_freq`；
  3. 挂载 dummy 前后校验别名仍能读到纯数字频率、写 `cpu_limits` 后校验 dummy 仍为 0 字节，失败则 `mit_restore_service` 卸载全部挂载并归还，绝不留下半接管或伪造成功。
- **模块读写映射（`common.sh`）**：新增 `cpu_max_path()` / `cpu_max_read()`，接管期间把 `*/scaling_max_freq` 映射到已挂载的真实别名（并校验挂载仍在）；接管状态但别名映射异常时返回不存在的路径，`node_write()` 报告「节点不存在」，不会回退写入被 dummy 覆盖的原路径。`cpu_policy.sh`（`snapshot_boot` / `ppm_write` / `apply_limit` 经 `node_write`）、`control.sh`（`status snapshot` / `diag` 可写检查 / `exportlog` CPUFreq 快照）全部改用映射读写。
- **归还顺序（`cpu_policy.sh do_restore`）**：恢复开机频率时先调用 `mi_restore`（内部先执行 `mi_thermal.sh cleanup`：停止 mi_thermald → 逐层卸载原路径 dummy 与别名 → 删除别名目录 / 映射 / dummy → 重启 mi_thermald），再写回 `BOOTCAP`，避免把开机上限写进 dummy 文件。
- **温度保险**：接管期间 CPU 结温 ≥ 80℃ 归还 `mi_thermald` CPU 温控（保留本模块温控闸门 / 温度墙与内核 LMH；`mi_thermald` 继续管理 GPU / 充电 / 屏幕 / 电池温控），回落到 ≤ 70℃ 且服务运行时自动重新接管；每拍检查 6 个挂载点是否齐全，挂载丢失自动重接管，重接管失败则归还并记日志；`cleanup` / 暂停 / 卸载 / 关闭 `mi_unlock` 逐层卸载所有挂载并清理状态。
- **busybox 检测**：依次查找 PATH 中的 `busybox`、`/data/adb/ksu/bin/busybox`、`/data/adb/magisk/busybox`、`/data/adb/ap/bin/busybox`、`/data/adb/modules/busybox-ndk/system/bin/busybox`；找不到时无法把别名设为私有，接管会安全失败并记日志（不会覆盖别名导致假成功）。
- **诊断 / 导出 / WebUI**：`control.sh diag`「小米温控接管」文案改为「已接管 mi_thermald CPU 限频（拦截 thermal_message/cpu_limits 与 scaling_max_freq，保留 GPU / 充电 / 屏幕温控）；CPU 结温 ≥ 80℃ 自动归还」；`exportlog` 保留 `thermal_message` 节点快照段与 `mi_thermal_state`；WebUI 调校页小米卡片 hint 与状态文案（`app.js`）同步说明双路拦截、别名与私有挂载 / busybox 依赖，并修复「mi_thermal 文案为空时与 mi_active 文案之间缺少分号」的拼接问题。

### 单实例、旧进程与陈旧锁修复

- **`service.sh`**：启动时先终止旧的 `service.sh`（排除自身及祖先进程链）与旧 `engine.sh loop`，清理旧 `engine.pid` / `service.pid`；退出或收到 TERM 时调用 `mi_thermal.sh cleanup` 归还温控挂载，模块停用时清掉服务标记。
- **`engine.sh`**：`run_loop` 用 `engine.pid` 做单实例保护（已有存活 loop 时直接退出）；`do_start` 扫描 `/proc/*/cmdline` 清理未被 PIDFILE 记录的旧 `engine.sh loop`；`do_start`/`run_loop` 的 TERM/INT/退出路径调用 `mi_thermal.sh cleanup`，避免卸载后残留 dummy / 别名挂载。
- **陈旧锁（`common.sh lock_acquire`）**：持锁进程在 `mkdir` 锁目录与写入 `pid` 文件之间被杀会留下无 pid 的空锁目录；原先会一直等到锁超时（最长约 20 秒，导致真机 `control.sh engine on` 同步 tick 超时），现最多等待 1 秒后自动清理该空锁目录并重新抢锁。
- **`do_tick` 顺序**：在应用 CPU 策略前调用 `mi_thermal.sh tick <TEMP>`，返回 `engaged` 时强制本拍 `NEED_APPLY=1`，确保首次接管 / 温度回落后立即写入当前模式上限。

### 测试与版本

- shell 回归 400 → **462 项**（第 13 节改为适配双挂载 + 私有别名：新增 `setprop` / `mount` / `umount` / `busybox` 桩，`mount` 桩校验 `--make-private` 日志并把别名仿真为指向真实夹具节点的符号链接；覆盖别名映射 TSV、6 个挂载点、`cpu_limits` 写入、引擎接管、82℃ 卸载 / 别名目录清理、68℃ 重建、挂载丢失后重接管、接管期间 `cpu_policy apply fast` 经别名写入真实节点、关闭 `mi_unlock` 清理与重启记录、`cleanup` 清空及 `exportlog` 含 thermal_message；其余断言与版本号更新为 v1.3.4），bash 与 dash 均通过；`core.js` 单测 **82 项**通过；`shellcheck -S error` 无错；`python tools/build.py` 构建门禁通过。
- 真机验证（Redmi K90 / 2510DRK44C / annibale / HyperOS OS4.0 / V816 / SM8750 / Android 17 / KernelSU，USB ADB）：接管后 6 个挂载点与真实别名齐全、`dummy` 0 字节；经别名读取 policy0 = 2918400、policy6 = 3513600，熄屏唤醒 + 连续滑动并等待 22 秒（心跳推进、`fast` 100%）仍保持且无写上限失败日志；模拟 82℃ 归还（`state=hot`、挂载 0、别名目录删除）后下一拍 51℃ 自动重接管并成功应用 `fast`；`control.sh engine on` 返回 `ok` 且仅 1 个 `engine.sh loop`；`diag` / `exportlog` 显示接管与 `thermal_message` 快照。
- 版本：`module.prop` v1.3.4（versionCode 202701018）；README / CHANGELOG 更新为 v1.3.4 内容；重新生成 `docs/screenshots/tuning.png`、`diag.png`、`about.png`。

## v1.3.3（2027-01-02，versionCode 202701017）

针对 Redmi K90（HyperOS 3 / 骁龙 8 Elite，SM8750）在 v1.3.2 上 `fast` 仍被压回 1996800 / 1958400 kHz 的问题，重做小米 FEAS perfmgr 兼容策略并补齐 `msm_performance` 与系统温控诊断；同时新增**日志导出**功能。

### 日志导出（`exportlog`）

- **后端**：`control.sh` 新增 `cmd_exportlog` / `exportlog` 命令，在 `/sdcard/Download/liuguang_perf_log_<YYYYmmdd_HHMMSS>.txt` 生成完整报告（同秒重名自动加 `_1`、`_2` 后缀）：生成时间、模块版本、SoC、全部运行日志（360 行环形缓冲）、原始 `cmd_diag` 诊断行、`cmd_status` 状态字段、每个 cpufreq policy 的 `related_cpus / cpuinfo_max_freq / scaling_max_freq / scaling_min_freq / scaling_cur_freq / scaling_governor` 快照、含 `migt|mi_game|perfmgr|perf|boost|therm|cpufreq|msm|walt|sched|glk` 的模块列表、perfmgr / migt / mi_game / msm_performance / cpu_boost / `/proc/sys/glk` / `/proc/sys/migt` 参数目录完整 dump、全部 thermal cooling_device 的 `type / cur_state / max_state`；成功返回 `ok<TAB>exportlog<TAB>路径`。
- **WebUI**：诊断页运行日志标题栏新增「导出」按钮（位于「清空」前）；`core.js` 固定命令白名单加入 `exportlog`；`app.js` 点击后调用后端并 toast 显示 `日志已导出：Download/<文件名>`；只读演示模式与其它操作一样禁止写入。
- **用途**：真机仍出现回读被压时，直接导出这份 txt 即可同时看到是 perfmgr、migt、msm_performance 还是内核温控 cooling_device 在限频。

### 小米 HyperOS 限频兼容增强（`mi_unlock`）

- **FEAS perfmgr 新机制**：v1.3.2 把 `perfmgr_enable` 写成 0 会令 perfmgr 通知回调提前返回，已存在的 `freq_qos` max 上限被冻结在 1,996,800 / 1,958,400 kHz 附近，导致接管后仍永远回读失败。v1.3.3 改为：检测 perfmgr 参数目录（`/sys/module/perfmgr/parameters` 或 `/sys/module/*perfmgr*/parameters`）中的 `cpu*_offset`（如 `cpu5_offset` / `cpu7_offset`），接管时写 `9000000` 而**不再关闭 `perfmgr_enable`**；若 `state/mi_orig.tsv` 记录过旧版写入前的原值且当前 `perfmgr_enable` 不一致（例如 v1.3.2 留下的 0），先恢复为原值（通常 1），让 perfmgr 继续运行，在下一次界面帧更新时把 qos max clamp 到 `cpuinfo_max_freq`（等于无约束）；仍等待 0.2 秒并整轮重试。只有不存在任何 `cpu*_offset` 节点的老内核才回退到 `perfmgr_enable=0`。
- **新增 `msm_performance`**：识别 `/sys/module/msm_performance/parameters/cpu_max_freq`（含通配目录），把 `0:1996800 4:1996800 7:1958400` 这类 `cpu:频率` 映射逐项改写为 `cpu:9999000` 并保存原值，恢复时写回；`mi_present` / `mi_component_text` / `status mi_present` / 诊断日志同步纳入。
- **系统温控识别**：`common.sh` 新增 `mi_thermal_summary`，扫描 `/sys/class/thermal/cooling_device*` 中类型含 `cpu / cpufreq / core / soc` 且 `cur_state > 0` 的项；`cpu_policy.sh apply` 首次失败后记录「系统温控 cooling_device 正在限制 CPU（…）」日志，诊断页新增「系统温控」项（活动时 warn，否则 ok）。
- **诊断**：`cmd_diag` 保留原有小米限频兼容项，并显示最新接管参数；`mi_component_text` 增加 `msm_performance`；WebUI 调校页「小米限频兼容」卡片说明更新为 offset / msm 新机制。`state/mi_orig.tsv` 仍统一保存全部接管前原值，关闭开关 / 暂停 / 卸载恢复。
- **边界**：若实际限频来自内核温控 `cooling_device`，模块无法也不会绕过；若 v1.3.3 在你机器上仍显示回读被压，导出日志会给出 `cpu*_offset` 是否存在、perfmgr/migt 参数实际值、cooling_device 状态与完整模块列表，可据此继续定位。**当前没有 Redmi K90 真机实测，属于基于已发布日志与小米 15（同 SM8750）perfmgr 源码的修复。**

### 测试与版本

- shell 回归 370 → **400 项**（新增第 12 节：`exportlog` 返回值 / 文件存在 / 七段报告内容与版本 SoC 断言；活动 cooling_device 的 diag 与导出明细；FEAS offsets 接管、保持 `perfmgr_enable=1`、原值落盘、日志 / status / diag、关闭兼容还原；v1.3.2 旧状态恢复 `perfmgr_enable=1`；`msm_performance cpu_max_freq` 改写、原值保存与关闭还原），bash 与 dash 均通过；`core.js` 单测 81 → **82 项**（新增 `exportlog` 固定命令）；`python tools/build.py` 构建门禁通过；`shellcheck -S error` 无错。
- 版本：`module.prop` v1.3.3（versionCode 202701017）；README / CHANGELOG 更新；重新生成 `docs/screenshots/about.png` 与 `docs/screenshots/tuning.png`。

## v1.3.2（2027-01-01，versionCode 202701016）

针对 Redmi K90（HyperOS 3 / 骁龙 8 Elite）等小米机型上 `scaling_max_freq` 写入被厂商限频覆盖、日志报「标准节点与 PPM 均被拒」的问题，新增**小米 HyperOS 限频组件兼容**（migt / mi_game 狂暴引擎 + FEAS perfmgr），并增强写入失败诊断。

### 小米 HyperOS 限频组件兼容（`mi_unlock`，默认开启）

- **原因**：小米 / Redmi HyperOS 的 migt（mi_game 狂暴引擎）与 FEAS perfmgr 通过 `freq_qos` 设置 CPU max 约束；约束生效时 root 写 `scaling_max_freq` 后回读会被内核压到更低值。原 `node_write` 只报统一失败，无法区分权限拒绝与回读被压低；v1.3.1 的 OPLUS CFB 兼容针对 `cpufreq_bouncing`，没有该节点的小米机型不会触发。
- **延迟接管**：常规写入成功时不改动任何小米节点；只有当一次策略应用出现簇写入失败（`aa_fail > 0`）且检测到 `/sys/module/migt/parameters`、`/sys/module/mi_game/parameters`、`/proc/sys/glk` 或 `/sys/module/perfmgr/parameters/perfmgr_enable` 时，`common.sh` 的 `mi_prepare` 才把原值保存到 `state/mi_orig.tsv`，并把 `migt_freq` 清零、`migt_ceiling_freq` 抬到 `2147483647`（无约束）、`glk_disable=1` / `glk_fbreak_enable=0` / `glk_freq_limit_start=0` / `glk_freq_limit_walt=0`、`/proc/sys/glk/game_maxfreq_limit` 清零、`perfmgr_enable=0`，随后整轮重试策略写入一次。
- **看护**：`engine.sh tick` 对已接管状态（`state/mi_active`）调用 `mi_guard`，系统重新打开 perfmgr / migt 时自动重关并强制重写当前上限；`cpu_policy.sh apply` 在已接管时先确认参数再应用策略。
- **恢复**：暂停调度 / 恢复开机频率 / 模块停用 / 卸载 / `set mi_unlock off` / 导入为 off 时，`mi_restore` 按 `state/mi_orig.tsv` 写回首次接管前原值并清理状态；备份 / 导入新增 `mi_unlock`。
- **诊断增强**：`node_write` 记录 `NW_REASON` / `NW_READBACK`，失败日志区分「写后回读 X，疑似被厂商限频 / QoS 压住」「写节点失败（权限 / 只读）」「节点不存在 / 节点是符号链接」；`status` 新增 `mi_unlock` / `mi_present` / `mi_migt` / `mi_perfmgr` / `mi_pf_state` / `mi_active`，`diag` 新增「小米限频兼容」项，`device` 新增「小米限频」行；WebUI 调校页新增「小米限频兼容（狂暴引擎 / FEAS）」卡片（仅检测到相关节点时显示），含接管开关与状态说明。
- **安全边界**：只处理上述已知限频参数，不触碰温控 / 降压 / 调度类；没有写入冲突的小米设备不会修改 FEAS；关闭兼容可还原全部参数。当前没有 Redmi K90 真机实测；更新后的日志会显示实际回读值，可据此继续适配。
- **测试**：shell 回归 320 → **370 项**（新增第 11 节：小米节点检测、正常写入不接管、写失败触发接管并检查所有参数 / 原值 / 日志 / status / diag / device、恢复节点后重写、引擎看护重关并重写上限、关闭兼容恢复原值、暂停调度恢复原值、备份导入 `mi_unlock`），`core.js` 单测 80 → **81 项**；bash 与 dash 均通过，`shellcheck -S error` 无错。
- **版本**：`module.prop` v1.3.2（versionCode 202701016），README 新增小米兼容章节与 Redmi K90 性能 / 温度平衡建议，`docs/screenshots/about.png` 更新为 v1.3.2。

## v1.3.1（2027-01-01，versionCode 202701015）

修复 OnePlus 13 / OPLUS 骁龙 8 Elite 机型上 `scaling_max_freq` 写入被 `cpufreq_bouncing`（CFB）厂商限频覆盖、日志报「标准节点与 PPM 均被拒」的问题。

### OPLUS CFB 厂商限频兼容

- **原因**：OPLUS 内核模块 `cpufreq_bouncing` 通过 `freq_qos` 压住 CPU 频率，cpufreq 取所有 QoS 请求的最小值，所以 root 写 `scaling_max_freq` 后不生效、回读仍是被限频的值，`node_write` 回读校验失败。系统亮屏 / 唤醒还会把 CFB 重新启用。
- **修复**（`common.sh`）：新增 `cfb_prepare` / `cfb_restore` / `cfb_read` 等函数。节点 `/sys/module/cpufreq_bouncing/parameters/enable` 存在且 `conf/cfb_unlock` 开启（默认 on）时，记录原值到 `state/cfb_orig`、写 `enable=0` 并回读确认，再写入本模块各簇上限。
- **看护**：`cpu_policy.sh apply` 写上限前自动调用 `cfb_prepare`；`engine.sh tick` 每拍检查 CFB，一旦被系统重新置 1 就立即重关并强制重新 `apply` 当前模式与温控系数；关闭兼容开关、暂停调度、恢复开机频率、卸载或模块停用时 `cfb_restore` 写回原值并清理 `state/cfb_*`。
- **开关与可观测性**：新增 `conf/cfb_unlock`（`control.sh set cfb_unlock on|off`，默认 on）；`status` 新增 `cfb_unlock`、`cfb_present`、`cfb_state`；`diag` 新增「厂商限频兼容」项（已关闭 / 等待接管 / 兼容关闭告警）；`device` 新增「厂商限频」行；WebUI 调校页新增「厂商限频兼容（CFB）」卡片，仅在检测到 CFB 节点时显示；备份 / 导入包含 `cfb_unlock`。
- **测试**：shell 回归 294 → **320 项**（新增第 10 节：CFB 节点检测与关闭、原值记录、状态 / 诊断 / 设备输出、亮屏重启用后引擎看护重关并重写上限、关闭兼容恢复原值、暂停调度恢复原值与清理状态、备份导入 `cfb_unlock`），`core.js` 单测 79 → **80 项**；bash 与 dash 均通过，`shellcheck -S error` 无错。
- **文档与版本**：`module.prop` v1.3.1（versionCode 202701015），README 新增 CFB 章节与边界说明，`docs/screenshots/about.png` 更新为 v1.3.1。

## v1.3.0（2027-01-01，versionCode 202701014）

新增 **骁龙 8 Gen 3 及以上自动识别 cpufreq policy 并应用策略**：覆盖 8 Gen 3 / 8s Gen 3 / 8 Elite / 8 Gen 5 / 8 Elite Gen 5 / 8 Elite Gen 6 / 8 Elite Extreme Gen 6，布局不一致自动转自适应折算，频点偏差自动等比校正。

### 骁龙 8 Gen 3+ 自动识别策略

- **新增平台**：`sdm8g5`（Snapdragon 8 Gen 5，SM8845，6×3.32 + 2×3.80GHz）与 `sdm8e5`（Snapdragon 8 Elite Gen 5，SM8850，6×3.62 + 2×4.60GHz），依据高通公开规格折算功耗模型；修正 `sdm8elite`（SM8750）、`sdm8e6`（SM8950）、`sdm8e6x`（SM8975）的 cpumask，使簇首核与 6+2 / 3+3+2 核心编号对齐（修复 8 Elite 系列策略上限错写到性能簇的问题）。别名修正 `sm8850 → sdm8e5`、`sm8950 → sdm8e6`、`sm8975 → sdm8e6x`，新增 `sm8845 / canoe → sdm8g5`。
- **运行期 policy 探测**（`common.sh`）：新增 `soc_probe_policies` / `soc_build_sig` / `soc_sig_from_file` / `soc_layout_matches` / `soc_profile_ratio` / `soc_served_strategy`，支持 `related_cpus` / `affected_cpus`，按首核数字排序，兼容 `cpuN/cpufreq` 旧内核回退；每次 `apply` / `status` 只探测一次复用到全部路径。
- **自动应用三策略**（`cpu_policy.sh`）：运行期 policy 簇数量与每簇核数匹配平台配置 → `table`（策略表 + 某簇真实最高频与模型典型频偏差 >2% 时等比校正）；匹配到平台但布局不同（for Galaxy 合并簇 / 屏蔽核）→ `adaptive`（该 SoC 策略表各档平均比例 × 各 policy 真实最高频点，温控系数继续相乘）；否则 `generic` 通用百分比。
- **自动重新识别**：`init` 写 `conf/soc_sig`；`apply` 检测到拓扑变化 / 首次升级缺少 `soc_sig` / 已存 SoC 无策略表时自动重新识别并写入；新增 `control.sh redetect` 与 WebUI 诊断页「重新识别策略并应用」按钮。
- **可观测性**：`status` 新增 `soc_strategy`、`soc_topology`、`policy_count`；`diag` 重写「CPUFreq 节点」项显示自动识别到的各 policy 核数与最高频并新增「CPU 策略」项；`device` 新增「应用策略」；WebUI 诊断页顶部新增「SoC 与 CPU 策略」卡片，调校页在自适应模式补充说明。
- **测试**：shell 回归 247 → **294 项**（新增第 9 节：8 Elite / 8 Elite Gen 5 / 8 Gen 5 识别与上限、for Galaxy 3 簇自适应 74/35/30/88% 与 `redetect`、8 Elite for Galaxy 4.47GHz 等比校正、拓扑变化自动重识别并应用、`cpuN/cpufreq` 回退），`core.js` 单测 77 → **79 项**；bash 与 dash 均通过，`shellcheck -S error` 无错。
- **文档与截图**：README 新增「骁龙 8 Gen 3 及以上自动识别策略」章节与边界说明，`module.prop` 版本 v1.3.0（versionCode 202701014），重新生成 `docs/screenshots/diag.png`（540×1700）与 `about.png`（540×1820）。

## v1.2.0（2027-01-01，versionCode 202701013）

新增**温度墙调整**：性能系（性能 / 极速 / 狂暴）的温控触发温度改为可自定义，默认关闭、内置值不变。

### 温度墙调整

- 配置：`conf/tempwall`（`on|off`，默认 `off`）与 `conf/tempwall.conf`（`l1=84` `l2=88` `l3=92` `l4=95`）；`common.sh` 新增 `tempwall_default/get/val/write_all/on/target/trigger` 辅助函数。
- 生效方式：仅当「自定义温度墙」开启且当前模式为 `performance` / `fast` / `crazy` 时，引擎用自定义 L1–L4 取代内置 84/88/92/95℃；3℃ 回差、降温三拍确认与逐拍升档节奏不变，各档上限百分比表不变（性能 / 极速 90/80/70/55%，狂暴 95/88/78/60%）。均衡（70/75/80/85℃）与省电（66/70/75/80℃）始终使用内置阈值。
- 校验：`30 ≤ L1 < L2 < L3 < L4 ≤ 110` 且相邻档至少相差 2℃；非法值拒绝且不改现有配置。
- 控制后端：新增 `tempwall l1|l2|l3|l4 <℃>` 与 `tempwall reset`，`set tempwall on|off`；`status` 新增 `tempwall`、`tempwall_l1..l4`；`diag` 新增「温度墙」项（自定义阈值或内置分模式阈值）；备份 / 导入新增 `tempwall`、`tempwall_l1..l4` 并校验范围与递增关系。
- WebUI 调校页新增「温度墙调整」卡片：开关「启用自定义温度墙」、四个带实时读数的滑块（L1 轻度收紧 / L2 中度收紧 / L3 重度收紧 / L4 温度墙，显示对应上限系数）、恢复默认按钮；滑块松手即保存并按后端校验结果刷新。
- `core.js` 新增 `tempwall` 命令白名单（l1–l4 传 30–110 的整数，或 `reset`）与 `FLAGS` 中的 `tempwall`。
- 测试：shell 回归 198 → **247 项**（新增第 8 节温度墙：默认值、范围与相邻差校验、非法值不改配置、`reset`、自定义 70/74/78/82℃ 下 L1–L4 逐级触发与 3℃ 回差三拍回落、均衡档不受自定义阈值影响、备份导入与非法备份拒绝），`core.js` 单测 70 → **77 项**；bash 与 dash 均通过，`shellcheck -S error` 无错。
- 文档与截图：README 增加温度墙章节与边界说明，`module.prop` 描述更新；重新生成 `docs/screenshots/tuning.png`（540×2800）、`about.png`、`diag.png`。

## v1.1.0（2027-01-01，versionCode 202701012）

新增**线程调度**与**屏幕超频**两项扩展能力，均为纯 Android sh + toybox 实现，默认关闭，可在 WebUI「调校」页开关，并接入引擎、控制后端、诊断、备份导入与安装 / 卸载生命周期。

### 线程调度（`script/threads.sh`）

- 对前台游戏（内置 / 手动名单）或规则为 `performance` / `fast` / `crazy` 的应用，按线程名匹配关键线程：
  - 渲染线程：`RenderThread*` / `UnityGfxDevice*` / `RHIThread*` / `GLThread*` / `GPUThread*` / `VulkanThread*`
  - 主逻辑线程：`UnityMain*` / `GameThread*`
- 两档策略：`smart`（智能，默认）渲染线程 → 性能簇（除最低频簇外的全部核心）、主逻辑线程 → 最高频簇；`prime`（激进）渲染线程 → 最高频簇、主逻辑线程 → 最高频簇最后一颗（单簇 / 同频平台仍用整簇）。
- 通过 `pidof`（缺失时扫描 `/proc/*/cmdline`）+ `/proc/<pid>/task/*/comm` 扫描，`taskset -p` 写入掩码；首次改前记录原掩码，切换应用 / 熄屏 / 关闭开关 / 暂停调度 / 卸载时还原。
- 同应用同策略 12 拍（约 36 秒）重扫一次捕获新建线程；已绑定组合不重复调用 taskset；无 `taskset` 只记一次警告并停用，失败如实计数。
- 引擎每拍接入 `threads.sh tick`；`control.sh threads on|off|strategy smart|prime|clear|info`；WebUI 调校页新增线程调度卡片（开关、策略切换、当前绑定状态）；诊断新增「线程调度」项；备份 / 导入新增 `threads` / `threads_strategy`。
- `uninstall.sh` / `service.sh` / `engine off` 都会调用 `threads.sh clear` 还原亲和性。

### 屏幕超频（`script/display.sh`）

- 面板刷新率档位检测：读取 `/sys/class/graphics/fb*/modes`、`/sys/class/display/modes`、`/sys/class/drm/card*/.../modes` 与 `dumpsys display` 的 `fps=` 字段，升序去重写入 `state/display_modes`，最高档写入 `state/display_stock_max`。
- `settings` 写入 `peak_refresh_rate` / `min_refresh_rate`（回读校验，必要时按 ROM 习惯补写 `.0` 浮点），`display_hz=auto` 取面板最高档，自定义 24–300 Hz；可选 `display_sf=off|0..31` 调用 `service call SurfaceFlinger 1035 i32 <索引>`（dfps 同款 backdoor）。
- 目标高于面板声明最高档时记为「超频」（`state/display_info` 的 `oc=1` 并在日志注明 +N Hz）；不修改 dtbo / 面板时序，实际是否生效取决于内核与面板，写入后回读 settings 校验、不伪造结果。
- 首次接管前快照系统原值到 `state/display_orig.tsv`（含 `null`），`display_pin=off` 恢复原始下限，`display.sh restore` 完整还原；开机（`service.sh`）、亮屏边沿（`engine.sh` 调 `ensure`）、关闭开关 / 暂停调度 / 卸载时自动处理。
- 控制后端：`control.sh display info|hz auto|24-300|sf off|0-31|pin on|off|detect|restore`、`set display_oc on|off`、`set display_pin on|off`；WebUI 调校页新增屏幕超频卡片（开关、锁定下限、目标档位下拉、自定义 Hz、SF 索引、状态行、恢复按钮）；诊断新增「屏幕超频」项；备份 / 导入新增 `display_oc` / `display_hz` / `display_pin` / `display_sf`。

### 其他改动

- 引擎状态新增 `last_screen`，用于亮屏边沿补写刷新率；`control.sh status` 新增线程与屏幕状态键。
- 安装脚本校验新增脚本与插画文件、修复 `webroot/img/*` 权限；`uninstall.sh` 还原线程与刷新率；构建门禁 `tools/build.py` 必需文件加入 `threads.sh`、`display.sh` 与两张插画。
- 测试：shell 回归 106 → **198 项**（新增第 6 节线程调度、第 7 节屏幕超频，含 taskset / settings / service / pidof 夹具），`core.js` 单测 52 → **70 项**；bash 与 dash 均通过，`shellcheck -S error` 无错。
- WebUI：调校页新增两张卡片并重新截图（`docs/screenshots/tuning.png` 540×2300）。

## v1.0.1（2027-01-01，versionCode 202701011）

WebUI 更换为**纳西妲主题**（净善宫绿金 × 极光玻璃），并加入 Q 版纳西妲吉祥物；调度内核与 CLI 行为不变。

### 纳西妲主题 WebUI

- **配色**：深色「净善宫之夜」为森林墨绿底 + 草元素绿 / 薄荷青 / 浅金高光；浅色「白草净华」为嫩芽白绿底 + 深草绿。极光光斑、玻璃卡片、开关、按钮、进度条、导航选中态、Canvas 曲线与五种模式配色全部重新调色。
- **Q 版纳西妲插画**（`webroot/img/`，全部本地打包）：
  - `nahida.png`：全身立绘（385×520，透明背景），用于总览页「纳西妲的小提示」气泡；
  - `nahida-avatar.png`：头像（224×224，透明背景），用于顶栏品牌图标、关于页大头像与网页 favicon。
- **纳西妲的小提示**：总览 hero 下方新增吉祥物气泡，随当前模式与运行状态变化文案（省电 / 均衡 / 性能 / 极速 / 狂暴 / 只读预览 / 已暂停）。
- **细节装饰**：hero 与关于页四叶草元素水印、区块标题叶片项目符号、金色头像环、漂浮小动画（`prefers-reduced-motion` 下自动关闭）、星空尘埃底纹。
- **其他**：`<title>` 改为「流光 · 性能调度 · 纳西妲」，品牌副标题改为「纳西妲 · 性能调度」；关于页新增「纳西妲主题」说明与「净善宫绿金」标签；`module.prop` 描述注明纳西妲主题。
- **文档**：README / NOTICE 补充主题说明、6 张新截图与插画版权声明（纳西妲为米哈游《原神》角色，插画为 AI 生成同人素材）。
- **测试**：`device 版本` 用例与内置 Demo 数据版本同步为 `v1.0.1`；`node --check`、52 项 core 单测、106 项 shell 回归、构建门禁全部通过；无头 Edge 验证深色五页与浅色总览渲染正常。

## v1.0.0（2027-01-01，versionCode 202701010）

首个版本：学习 `nanhe_ovo-module` v1.14.0 的架构后独立实现的 Android 性能调度模块。

### 调度内核（纯 Android sh + toybox，无 busybox / awk）

- **表驱动 CPU 策略**（`cpu_policy.sh` + `soc_profiles.tsv`）：读取构建期生成的每簇上限表，在 `scaling_available_frequencies` 中选择不超过目标的最高真实 OPP 写 `scaling_max_freq`；被厂商拒绝时走 MTK PPM / `cpufreq_limits` 兜底；任何失败都如实记日志，不伪造成功。
- **五档真正拉开**：`powersave < balance < performance < fast < crazy`。`performance` 取功耗墙折算上限；`fast` 在 `performance` 与典型峰值之间按 55% 插值（参考实现的 `performance` 与 `fast` 功率墙逐份相同，CPU 上限一致）；`crazy` 取 `cpuinfo_max_freq`。
- **拓扑指纹识别 SoC**：110 个平台的「簇核数 + 最高频」指纹直接匹配 + 79 条属性别名提示；`template` 与缺失预算的配置自动处理（110/111 可用，缺省预算按比例推导）。无匹配时退化为通用百分比（55/75/90/95/100%）。
- **单进程决策引擎**（`engine.sh`，3 秒一拍，`state/counters` 持久化状态 + `mkdir` 锁）：统一处理屏幕亮灭（3 拍确认）、前台识别（top-app cpuset，dumpsys 20 秒兜底）、CPU 负载、温度、电量 / 充电；自动调频（性能基线 / 连续 2 拍高负载升极速 / 轻载 `idle_ticks` 拍回落均衡 / 2 拍防抖）、分应用规则（任意应用生效）、游戏默认极速、熄屏规则、手动锁定、启动爆发、低电量守护（充电豁免、显式规则优先）。
- **一体化温控闸门**：按模式 4 档阈值 + 3℃ 回差 + 降温 3 拍确认，换算成上限系数传给 `cpu_policy` 一次写入（生效上限 = min(模式上限, 硬件峰值×档位百分比)），没有独立的 `thermal_base` 基线与跨进程竞争。
- **GPU 窗口**（`gpu.sh`）：高通 kgsl 按真实 OPP 设置 min/max 窗口；Mali devfreq 抬高表内下限并收紧阈值；省电 / 均衡还原开机原值。
- **开机快照与还原**：本次开机首次接管前记录各簇上下限，`restore` / 暂停 / 卸载时写回并清理 PPM 记录与 uclamp。
- **看门狗与持久暂停**：`service.sh` 监督 `engine.sh loop` 崩溃自动重启；暂停状态写 `conf/enabled=off`，重启后保持暂停且不写频率。

### 控制后端（`control.sh`）与配置

- 所有配置集中在 `/data/adb/liuguang_perf/conf`（root-only，0600），原子替换 + 规则 `.bak`；不再依赖 `/sdcard` 上的配置目录。
- 命令：`status snapshot history mode screen_off auto set engine rule rules games installed addgame delgame caps tunables tune diag logs logline clearlog backup import device`。
- 配置导出 / 导入固定路径 `/sdcard/Download/liuguang_perf_backup.conf`，逐项校验，非法备份整份拒绝。
- 9 项「一键体检」`diag`：引擎心跳、SoC 模型、节点可写性、热区、电池、前台识别、开机快照、配置完整性、备份目录。
- 统一日志 `logs/control.log`（360 行环形，时间 / 级别 / 标签 / 内容）。

### 极光玻璃 WebUI（`webroot/`，纯本地、无外部资源）

- 五个页面：总览 / 应用 / 调校 / 诊断 / 关于；深色默认 + 浅色主题，极光渐变背景、毛玻璃卡片、底部悬浮胶囊导航。
- 总览：模式大字与模式卡（点选即手动锁定）、五个开关（调度服务 / 自动调频 / 启动爆发 / 低电量守护 / 温控闸门）、CPU 负载环形仪表、温度 / 电量 / 温控档位 / 前台应用四宫格、最近约 10 分钟负载温度曲线（Canvas）、每簇实时频率与模式上限占比条；2 秒轮询 `snapshot`。
- 应用：熄屏规则、已绑定规则列表、游戏名单（105 内置 + 手动添加 / 移出）、已安装第三方应用（搜索 + 任意应用绑定模式）。
- 调校：6 个参数滑块即改即存，CPU 策略表按簇展示五档上限与典型峰值，一键恢复开机频率并暂停。
- 诊断：体检结果、配置导出 / 导入、日志查看 / 清空。
- 无 KernelSU 桥接时进入只读演示模式（示例数据 + 横幅提示），不会伪造写入成功。

### 安装器 / 卸载

- `customize.sh`：完整性、语法与权限校验，`control.sh init` 写入默认配置并检测 SoC，保留升级用户的配置；仅提示冲突模块，不修改其它模块。
- `uninstall.sh`：停止引擎、还原频率、备份规则与自定义名单到 Download 后清理运行时目录。
- 纯脚本、无原生二进制、不限制架构；模块包约 75 KB，源码包约 408 KB。

### 构建 / 测试

- `tools/gen_profiles.py`：生成 `soc_profiles.tsv`（110 平台 / 1395 行）与 `soc_index.tsv`，含模式完整、单调性、上限不超过典型峰值自检；重复运行结果逐字节一致。
- `tools/build.py`：生成 + 门禁（必需文件、UTF-8/LF、策略表完整性、别名与游戏名单、WebUI 无外链、HTML id 与 app.js 对齐、体积上限、禁原生二进制）+ 模块包 / 源码包 zip（固定时间戳、UTF-8 文件名、可执行位）。
- `tests/shell/run-tests.sh`：106 项离线行为回归，bash 与 dash 均通过；`tests/core.test.cjs`：52 项命令白名单 / 解析器 / 桥接单测通过；`shellcheck -S error` 无错误。
- 无头 Edge 验证：深色 / 浅色主题、五个页面渲染、模拟 `ksu.exec` 桥接下的模式点击与开关命令调用。

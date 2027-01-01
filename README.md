# 流光 · 性能调度（Liuguang Perf）· 纳西妲主题

面向 Magisk / KernelSU / APatch 的 Android 性能调度模块：把 SoC 功耗模型折算成每簇五档 CPU 上限表，由**单个决策引擎**按前台应用、负载、温度、电量与充电状态统一调度，支持**骁龙 8 Gen 3 及以上自动识别 cpufreq policy 并自适应应用策略**，并附带**温度墙调整**（自定义性能系温控阈值）、**线程调度**（关键线程绑核）、**屏幕超频**（高刷解锁 / 自定义 Hz）、**小米 HyperOS mi_thermald 双路限频接管（cpu_limits + scaling_max_freq）/ 狂暴引擎 / FEAS / msm_performance 与 OPLUS CFB 厂商限频兼容**、**日志导出**与纯本地的纳西妲主题 WebUI（净善宫绿金 × 极光玻璃，带 Q 版纳西妲吉祥物）。

> **快，但不过火。** 不关闭温控、不升压、不写死频点、不改 governor；写失败如实记录，不伪造成功。

- 版本：`v1.3.4`（versionCode `202701018`）
- 模块 ID：`liuguang_perf`
- 刷入包：`dist/liuguang-perf-v1.3.4-202701018.zip`（约 **186 KB**，含两张 Q 版纳西妲插画；纯脚本、无原生二进制、不限制架构）
- 要求：Magisk / KernelSU / APatch + Root；WebUI 需要支持 KernelSU WebUI 桥接的管理器（Magisk 本体可用 KsuWebUIStandalone 打开 `webroot/index.html`）

| 总览（深色） | 应用 | 调校 |
| --- | --- | --- |
| ![总览](docs/screenshots/overview.png) | ![应用](docs/screenshots/apps.png) | ![调校](docs/screenshots/tuning.png) |
| 诊断 | 关于 | 总览（浅色） |
| ![诊断](docs/screenshots/diag.png) | ![关于](docs/screenshots/about.png) | ![总览浅色](docs/screenshots/overview-light.png) |

> 截图来自无桥接时的只读预览（示例数据），真机由 `ksu.exec` 驱动，界面一致。WebUI 采用纳西妲主题：深色为「净善宫之夜」森林绿金，浅色为「白草净华」；Q 版纳西妲插画为 AI 生成的同人风格素材（角色版权归米哈游所有，详见 `NOTICE`）。

---

## 1. 参考来源与独立实现声明

开发前学习了 [nanhe-ovo/nanhe_ovo-module](https://github.com/nanhe-ovo/nanhe_ovo-module) `v1.14.0`（南何ovo · 性能调度）的整体设计：表驱动 CPU 策略、五档模式、分应用规则、温控闸门、GPU 窗口、Miuix 风格 WebUI 与离线测试思路。

本项目**脚本、数据格式、WebUI、构建与测试均为重写**，没有复制其脚本或前端代码；仅复用两类 Apache-2.0 数据（来源与许可见 `NOTICE`）：

1. `data/soc/*.json`：SoC 功耗模型，来自 Uperf-Game-Turbo（作者 Matt Yang / 吟惋兮，Apache-2.0），取自 `nanhe_ovo-module` 的整理版本；
2. `module/game.list`：内置游戏包名基础数据（Uperf-Game-Turbo + `nanhe_ovo-module` 核对整理，Apache-2.0），本模块额外重写表头并只把「是否在名单中」当作前台识别依据。

---

## 2. 相对参考模块的优化

| 维度 | 参考模块 `nanhe_ovo` v1.14.0 | 流光 · 性能调度 |
| --- | --- | --- |
| **五档是否真的拉开** | 111 份配置里 `performance` 与 `fast` 读到的功率墙完全相同（已逐份核对：111/111 相同），两档 CPU 上限一模一样，差异只在 GPU 设置 | `performance` 取功率墙折算上限；`fast` 在 `performance` 与典型峰值之间按 55% 插值，五档 CPU 上限严格单调（省电 < 均衡 < 性能 < 极速 < 狂暴） |
| **进程模型** | `game_watch`、`thermal_guard`、`cpu_policy` 多进程/多份状态；温控另存 `thermal_base` 并直接写 `scaling_max_freq`，模式切换靠删基线避让，存在互抢与竞态 | 单进程 `engine.sh` 每 3 秒统一决策；温控换算成**上限系数**交给 `cpu_policy` 与模式上限一次性写入，没有独立基线、没有第二个进程写频率节点 |
| **温控写入** | `thermal_guard` 直接把 `HW×百分比` 的 kHz 写进 `scaling_max_freq`（不一定是真实 OPP，靠内核取整） | 一律经 `pick_opp` 在 `scaling_available_frequencies` 中选不超过目标值的**最高真实 OPP**，且只降不升 |
| **分应用规则** | 只对游戏名单里的包生效；给普通应用写进 `perapp_powermode.txt` 的规则实际不会触发；默认规则 `*` 不参与前台调度 | **任意前台应用**的规则都生效；去掉无效的 `*` 概念，优先级清晰：熄屏规则 > 分应用规则 > 游戏默认（极速）> 自动/手动 |
| **配置存放** | `/sdcard/Android/yc/uperf`（普通存储目录）+ JSON 作为切档门禁 | 全部在 `/data/adb/liuguang_perf/conf`（root-only，0600），原子写入 + 规则 `.bak`，单一数据源；`/sdcard` 只用于导出 / 导入备份 |
| **依赖与体积** | 自带 aarch64 busybox（约 2 MB）、脚本用到 awk、安装器强制 arm64；线程调度需另刷带 AppOptR 二进制的独立线程模块 | **纯 Android sh + toybox**（不用 awk），不携带任何二进制，安装器不再限制 arm64；刷入包约 186 KB（含两张 Q 版纳西妲插画）。线程调度用设备自带的 `taskset` 实现，屏幕超频用系统 `settings` / `service` 实现，均无原生依赖；小米 `mi_thermald` 双路接管（v1.3.4）借用管理器自带 busybox 设置私有挂载（不额外打包二进制） |
| **SoC 匹配** | 约 200 行属性名映射 + 拓扑复核；部分配置因字段缺失被跳过 | 112 个平台的**拓扑指纹**（簇核数 + 最高频，8% 容差）+ 83 条属性别名提示，属性伪装也能选对表；113 份配置里 112 份可用（仅 `template` 按设计跳过）。**骁龙 8 Gen 3 及以上**运行期自动探测 cpufreq policy：布局一致走策略表，布局不同（for Galaxy 合并簇 / 屏蔽核）自动转自适应折算，频点偏差 >2% 等比校正 |
| **自动调频** | 亮屏默认性能档；负载 ≥70%×2 拍升极速；≥88℃ 模式封顶性能、≥95℃ 降均衡（再叠加温控闸门，等于双重降档）；阈值写死 | 三阈值（轻载回落 / 升性能 / 升极速）+ 6 个可调参数；温度只由温控闸门统一处理，不双重降档；轻载可回落「均衡」省电；提供「轻载持续拍数」防抖 |
| **日志** | 多个分散日志文件 | 统一 `logs/control.log`（时间 / 级别 / 标签 / 内容，360 行环形），引擎、CPU、GPU、控制端、WebUI 写同一份；诊断页支持查看 / 清空 / **导出**（`control.sh exportlog` 生成 `/sdcard/Download/liuguang_perf_log_<时间>.txt`，含运行日志、诊断、状态、CPUFreq 快照、厂商限频参数与温控 cooling_device 明细） |
| **测试** | 自研 shell / core 测试 | 462 项离线 shell 回归（bash、dash 均通过）+ 82 项 `core.js` node 单测 + 构建门禁；夹具伪造 `/sys`、`/proc`、`/dev` 与 `getprop/dumpsys/pm/settings/service/taskset/pidof/setprop/mount/umount/busybox`，不需要真机或 root |

## 3. 新增功能（参考模块没有或做得更完整）

- **启动爆发**：切入游戏或「性能向」分应用规则（performance/fast）时，短时间高一档（性能→极速、极速→狂暴），`burst_sec` 秒后自动回落到基础档；可单独开关。
- **低电量守护**：未充电且电量 ≤ `batt_low` 时压到省电；充电自动豁免；显式分应用规则优先，不会覆盖你为某个应用锁定的档位。
- **全应用规则**：应用页除了 105 款内置游戏和手动添加的游戏，还能在「已安装」里给任意第三方应用绑定模式。
- **调校页**：6 个自动调频 / 触发参数滑块（升极速、升性能、轻载回落、轻载拍数、低电量阈值、爆发时长），松手即保存、后端校验交叉约束；并可视化展示各档 CPU 策略表。
- **诊断页**：10 项一键体检（引擎心跳、SoC 模型、节点可写性、热区、系统温控、电池、前台识别、开机快照、配置完整性、备份目录）、配置导出 / 导入、日志查看 / 清空 / **导出**（把完整运行日志与诊断信息打包成 txt 保存到 `/sdcard/Download`，方便直接发给开发者排查）。
- **实时曲线与簇频率**：总览页画布绘制最近约 10 分钟的负载 / 温度曲线，实时显示每个 CPU 簇的当前频率、模式上限与占比条。
- **暂停调度（持久化）**：「调度服务」开关关闭后会停止引擎并把各簇上下限写回开机快照，配置落盘，重启后仍保持暂停；「恢复开机频率并暂停」一键完成。
- **引擎看门狗**：`service.sh` 兼任监督者，`engine.sh loop` 意外退出 2 秒内自动拉起；模块被停用 / 卸载时退出循环并还原频率。
- **配置备份 / 导入**：固定路径 `/sdcard/Download/liuguang_perf_backup.conf`，文本格式可读可改；导入逐项校验，非法备份整份拒绝且不改动现有配置。
- **OPLUS CFB 厂商限频兼容**：针对一加 / OPPO / realme 部分骁龙 8 Elite 机型（如 OnePlus 13 / CPH2653）内核模块 `cpufreq_bouncing`（CFB）通过 `freq_qos` 压频导致 root 写 `scaling_max_freq` 回读不变、日志报「标准节点与 PPM 均被拒」的问题：检测到 `/sys/module/cpufreq_bouncing/parameters/enable` 时，调度期间临时写入 `enable=0`，并每拍看护（系统亮屏 / 唤醒会重新启用 CFB，引擎自动重关并强制重写当前上限）；暂停调度、卸载、关闭「厂商限频兼容」开关或导入为关闭时恢复首次接管前的原值。调校页仅在检测到 CFB 节点时显示对应卡片。
- **小米 HyperOS 限频兼容**：针对 Redmi / 小米 HyperOS 的 migt（mi_game 狂暴引擎）、FEAS perfmgr 与 msm_performance 通过 `freq_qos` / 内核上限压低 `scaling_max_freq` 回读的问题：平时不改动系统参数，仅当策略写入出现失败（回读低于目标）且检测到相关节点时，才临时接管并整轮重试；FEAS perfmgr 不再关闭 `perfmgr_enable`（关闭会冻结旧 qos 上限），改为把 `cpu*_offset` 抬高到 `9000000` 让下一次更新把 qos max 放回 `cpuinfo_max_freq`；同时兼容 msm_performance `cpu_max_freq`；引擎每拍看护，暂停 / 卸载 / 关闭开关时按原值恢复。诊断日志会直接写出「实际回读 X，疑似被厂商限频 / QoS 压住」或「写节点失败（权限 / 只读）」，并可一键导出完整日志与节点快照。调校页仅在检测到相关节点时显示对应卡片。
- **骁龙 8 Gen 3 及以上自动识别策略**：覆盖骁龙 8 Gen 3 / 8s Gen 3 / 8 Elite / 8 Gen 5 / 8 Elite Gen 5 / 8 Elite Gen 6 / 8 Elite Extreme Gen 6（新增 SM8850、SM8845 配置，并修正 8 Elite 系列按簇核数分配 CPU 的映射）。开机与每次策略应用自动探测运行期 cpufreq policy（兼容 `policy*` 与旧内核 `cpuN/cpufreq`），簇布局与平台配置一致时逐簇走策略表；布局不同时按模型各档平均比例 × 真实最高频点自适应折算；真实最高频与模型典型频偏差超过 2%（如 for Galaxy 超频版）时等比放大/缩小该簇上限；拓扑在系统更新后变化会自动重新识别，也可在诊断页一键「重新识别策略并应用」。
- **温度墙调整**：性能系（性能 / 极速 / 狂暴）的温控触发温度不再写死——开启自定义温度墙后可分别调整 L1–L4 四档（30–110℃、递增且相邻至少差 2℃），保留 3℃ 回差与降温三拍确认；均衡 / 省电仍用内置阈值；支持一键恢复默认 84/88/92/95℃。
- **线程调度（`threads.sh`）**：对前台游戏 / 性能向规则应用的关键线程设置 CPU 亲和性（`taskset`）：渲染线程（`RenderThread*` / `UnityGfxDevice*` / `RHIThread*` / `GLThread*` / `GPUThread*` / `VulkanThread*`）与主逻辑线程（`UnityMain*` / `GameThread*`）按「智能 / 激进」两档绑定到性能簇或最高频簇；退出前台、熄屏、关闭开关或暂停调度时恢复原始亲和性。默认关闭，无 `taskset` 自动停用。
- **屏幕超频（`display.sh`）**：从 sysfs（fb / display / drm modes）与 `dumpsys display` 收集面板档位；通过 `settings` 写 `peak_refresh_rate` / `min_refresh_rate` 解锁并锁定目标刷新率（自动取面板最高档或自定义 24–300 Hz），支持可选的 SurfaceFlinger 1035 backdoor 配置索引；目标高于面板声明最高档时标记「超频」，写入后回读校验、开机与亮屏边沿自动补写，关闭 / 暂停 / 卸载时还原首次接管前的系统原值。默认关闭。
- **纳西妲主题 WebUI**：净善宫绿金配色、极光玻璃卡片、底部悬浮胶囊导航、Q 版纳西妲吉祥物与头像（favicon 同步）；总览页「纳西妲的小提示」随当前模式与运行状态变化（省电 / 均衡 / 性能 / 极速 / 狂暴 / 只读预览 / 已暂停）；深色「净善宫之夜」与浅色「白草净华」双主题；全部图片本地打包、无外部资源、CSP 限制脚本只允许本地文件；无 KernelSU 桥接时自动进入只读演示模式（示例数据），不会伪造写入成功。

## 4. 调度规则

引擎每约 3 秒一拍（落盘于 `state/counters`，WebUI 的即时操作与守护循环共用同一套状态，`mkdir` 锁串行）：

1. **熄屏规则**：背光连续 3 拍为 0 才确认熄屏，切到熄屏规则（默认省电，可选省电 / 均衡 / 性能）；亮屏立即恢复。
2. **分应用规则**：前台包名（`top-app` cpuset，不可读时退化到约 20 秒一次的 `dumpsys activity` 兜底）命中规则即使用该模式；普通应用同样生效。
3. **游戏默认**：内置 `game.list` 或手动添加名单里的包，未单独绑定规则时使用「极速」。
4. **自动调频**（亮屏非游戏，且自动调频开启）：
   - 默认「性能」；负载 ≥ `load_hi` 连续 2 拍 → 「极速」；
   - 负载 ≥ `load_mid` → 保持 / 回到「性能」；
   - 负载连续 `idle_ticks` 拍 < `load_low` → 「均衡」；
   - 自动切换之间至少隔 2 拍，防止阈值附近抖动。
5. **手动锁定**：关闭自动调频后使用你点选的模式；之后重新打开自动调频即恢复自动。
6. **低电量守护**：在以上基础档位之上判定（显式分应用规则除外）。
7. **启动爆发**：只在游戏默认 / 性能向规则应用切到前台时生效，且优先级低于低电量守护。

**温控闸门**（默认开启）按温度分 4 档，直接作为 `cpu_policy apply <mode> <pct>` 的系数：

| 模式 | 触发温度（L1 / L2 / L3 / L4） | 上限百分比（L1→L4） | 回差 / 降温 |
| --- | --- | --- | --- |
| 性能 / 极速 | 84 / 88 / 92 / 95 ℃ | 90 / 80 / 70 / 55 % | 3℃ 回差；每 3 拍降一档；≥90℃ 允许一次降两档 |
| 狂暴 | 84 / 88 / 92 / 95 ℃ | 95 / 88 / 78 / 60 % | 同上 |
| 均衡 | 70 / 75 / 80 / 85 ℃ | 85 / 70 / 55 / 40 % | 同上 |
| 省电 | 66 / 70 / 75 / 80 ℃ | 85 / 70 / 55 / 40 % | 同上 |

生效上限 = `min(策略表模式上限, cpuinfo_max_freq × 温控百分比)`，再选真实 OPP；狂暴档策略表上限记 0（运行期取 `cpuinfo_max_freq`）。

**GPU 窗口**（`gpu.sh`）：高通 kgsl 在性能 / 极速 / 狂暴按真实 OPP 设置 `min_freq` / `max_freq` 窗口（如性能 45%–80%、极速 60%–90%、狂暴 80%–100%），省电 / 均衡还原开机原值；Mali / MTK devfreq 在性能以上抬高表内下限并收紧阈值，省电 / 均衡还原。**不改写 DDR 节点**。

### 骁龙 8 Gen 3 及以上自动识别策略

- **数据覆盖**：`sdm8g3`（8 Gen 3，SM8650）、`sdm8sgen3`（8s Gen 3，SM8635）、`sdm8elite`（8 Elite，SM8750，6×3.53 + 2×4.32GHz）、`sdm8g5`（8 Gen 5，SM8845，6×3.32 + 2×3.80GHz，新增）、`sdm8e5`（8 Elite Gen 5，SM8850，6×3.62 + 2×4.60GHz，新增）、`sdm8e6`（8 Elite Gen 6，SM8950）、`sdm8e6x`（8 Elite Extreme Gen 6，SM8975）。别名新增/修正 `sm8850 → sdm8e5`、`sm8950 → sdm8e6`、`sm8975 → sdm8e6x`、`sm8845 / canoe → sdm8g5`。
- **运行期 policy 自动探测**（`common.sh` 的 `soc_probe_policies`）：读取 `related_cpus`（缺失时 `affected_cpus`），按首核数字升序排序（避免 `policy10` 字典序排在 `policy2` 前）；没有 `cpufreq/policy*` 时回退扫描 `cpuN/cpufreq`。一次 `apply` 只探测一次并复用到策略表 / 自适应 / 通用兜底全部路径。
- **识别**：优先拓扑指纹（簇核数 + 最高频，允许 8% 综合偏差，覆盖 for Galaxy 频点差异并避免误匹配其它同布局平台），其次属性别名；识别结果与来源写入 `conf/soc`、`conf/soc_source`、`conf/soc_sig`。
- **三种应用方式**（`cpu_policy.sh` 自动选择，记录在 `state/applied_source`）：
  1. `table`：运行期 policy 的**簇数量与每簇核数**和平台配置完全一致时，使用策略表逐簇上限；若某簇真实 `cpuinfo_max_freq` 与模型典型频偏差 >2%（例如 8 Elite for Galaxy 超大核 4.47GHz vs 模型 4.32GHz），该簇上限按 `实际/典型` 等比校正，再按不超过目标值的最高真实 OPP 写入。
  2. `adaptive`：已通过别名/拓扑匹配到平台模型，但运行期簇布局与配置不同（例如 for Galaxy 把 3.15/2.96GHz 两档 A720 合并成一个 5 核 policy，或厂商屏蔽核心）时，不硬套绝对频点：用该 SoC 策略表里该模式的**平均上限比例**（如 8 Gen 3：省电 30% / 均衡 35% / 性能 74% / 极速 88% / 狂暴 100%）× 每个真实 policy 的 `cpuinfo_max_freq` 折算；温控系数继续相乘。
  3. `generic`：未匹配到平台模型或无可用 policy 时退回通用百分比（55/75/90/95/100%）。
- **自动重新识别**：`control.sh init`（开机 / 安装）记录拓扑指纹到 `conf/soc_sig`；`cpu_policy.sh apply` 发现拓扑指纹变化（系统 OTA、换机恢复、首次从旧版升级缺少 `soc_sig`）或已存 SoC 无策略表时自动重新识别并应用；也可执行 `control.sh redetect` 或在 WebUI 诊断页点击「重新识别策略并应用」。
- **可观测性**：`status` 新增 `soc_strategy`（table / adaptive / generic）、`soc_topology`、`policy_count`；`diag` 新增「CPU 策略」项并显示自动探测到的各 policy 核数与最高频；WebUI 诊断页顶部新增「SoC 与 CPU 策略」卡片，调校页在自适应模式下会提示当前为比例折算。
- **数据说明**：8 Gen 3 / 8s Gen 3 来自 Uperf 整理数据；8 Elite / 8 Elite Gen 6 / Extreme Gen 6 来自 `nanhe_ovo-module` 的推算配置（非官方调参表）；`sdm8g5` 与 `sdm8e5` 按高通公开规格（核心数与主频）折算功耗模型，均需真机校准。

### OPLUS CFB 厂商限频兼容（`cfb_unlock`，默认开启）

- **问题现象**：一加 / OPPO / realme 部分骁龙 8 Elite 机型的内核模块 `cpufreq_bouncing`（CFB）在持续负载约 50ms 后通过 `freq_qos` 把 CPU 压到较低频率（如 OnePlus 13 上 `policy0` 2.4GHz、`policy6` 2.44GHz）。由于 cpufreq 取所有 QoS 请求的最小值，root 写 `scaling_max_freq` 不会生效、回读仍是被限频的值，日志表现为「簇 N 写上限失败：标准节点与 PPM 均被拒」。
- **处理方式**：`common.sh` 的 `cfb_prepare` / `cfb_restore` 在节点 `/sys/module/cpufreq_bouncing/parameters/enable` 存在且 `conf/cfb_unlock` 未关闭时，先把原值记录到 `state/cfb_orig` 并写入 `enable=0`；随后再写各簇 `scaling_max_freq`。系统每次亮屏 / 唤醒会把 CFB 重新置 1，`engine.sh` 每拍调用 `cfb_prepare`，发现被重新启用就重关并强制 `apply` 一次当前模式上限；`cpu_policy.sh apply` 也会在写上限前自行检查一次。
- **恢复**：`cpu_policy.sh restore`（暂停调度、恢复开机频率、卸载、模块停用）会把 `enable` 写回 `state/cfb_orig`（通常为 1）并清理 `state/cfb_*`；`control.sh set cfb_unlock off`（或调校页「厂商限频兼容」开关）立即恢复系统原值并停止接管；备份 / 导入包含 `cfb_unlock`。
- **说明**：CFB 不是温控（Android 热控 / 高通 LMH 仍在），但关闭后持续高负载时芯片结温会更高；`sdm8elite` 策略表的性能 / 极速 / 狂暴上限与温控闸门仍照常生效。诊断页新增「厂商限频兼容」项，显示当前 `enable` 与原值；`status` 新增 `cfb_unlock`、`cfb_present`、`cfb_state`。
- **边界**：只处理 OPLUS 的 `cpufreq_bouncing`，不触碰 `oplus_bsp_task_overload` 对应用线程 `uclamp.max` 的调度限制；若你的机型没有 CFB 节点，本功能自动不启用、不显示。

### 小米 HyperOS 限频组件兼容（`mi_unlock`，默认开启）

- **问题现象**：Redmi K90（HyperOS 3 / 骁龙 8 Elite）等小米机型上，v1.3.0 / v1.3.1 日志反复出现「簇 N 写上限失败：标准节点与 PPM 均被拒」；升级 v1.3.2 后日志能显示回读值（如 `fast` 目标 3064739 / 3750616 kHz，写后回读被压到 1996800 / 1958400 kHz，疑似被厂商限频 / QoS 压住），说明标准节点可写但被厂商 `freq_qos` max 约束压住。v1.3.1 的 CFB 节点只存在于一加 / OPPO 机型，小米机型上没有该节点。
- **原因**：小米 `migt`（SM8750 上位于 `/sys/module/mi_game/parameters` 或 `/sys/module/migt/parameters` 的狂暴引擎）、`FEAS perfmgr` 与旧内核 `msm_performance` 都通过 `freq_qos` 给 CPU 加 max 约束；cpufreq 取所有约束的最小值，因此 root 写 `scaling_max_freq` 成功后会被压回更低值，回读校验失败。v1.3.2 关闭 `perfmgr_enable=0` 会让 perfmgr 的通知回调提前返回，**已存在的 qos 上限反而被冻结**，所以 v1.3.2 在 K90 上仍显示 1996800 / 1958400。
- **延迟接管**：正常写入成功时**完全不修改**任何小米节点；只有 `cpu_policy.sh apply` 出现簇写入失败（`aa_fail > 0`），并且检测到 migt / mi_game / glk、perfmgr（含 `*perfmgr*/parameters`）或 msm_performance 任一节点时，`mi_prepare` 才保存原值到 `state/mi_orig.tsv` 后接管：
  - `migt_freq` 清零、`migt_ceiling_freq` 抬到 `2147483647`（不设 ceiling）、`glk_disable=1`、`glk_fbreak_enable=0`、`glk_freq_limit_start=0`、`glk_freq_limit_walt=0`、`/proc/sys/glk/game_maxfreq_limit` 清零；
  - **FEAS perfmgr**：若存在 `cpu*_offset`（如 `cpu5_offset` / `cpu7_offset`）则写 `9000000`，**不关闭 `perfmgr_enable`**；如果检测到旧版 v1.3.2 曾把 `perfmgr_enable` 写成 0，自动按 `state/mi_orig.tsv` 里的原值（通常为 1）恢复，让 perfmgr 继续运行、在下一次界面帧更新时把 `freq_qos` max 放回 `cpuinfo_max_freq`（等于无约束），等待 0.2 秒后整轮重试写入；只有确实不存在任何 `cpu*_offset` 节点的老内核才回退到旧的 `perfmgr_enable=0` 写法；
  - `msm_performance/parameters/cpu_max_freq`：把 `0:1996800 4:1996800 7:1958400` 这类 `cpu:频率` 映射逐项改为 `cpu:9999000` 解除上限；
  - 随后整轮重试一次策略写入。
- **看护**：接管过一次后写入 `state/mi_active`，`engine.sh tick` 每拍调用 `mi_guard`，发现系统把 perfmgr offset / migt 参数重新打开或改回时立刻再接管并强制重写当前模式上限；`cpu_policy.sh apply` 在已接管时先确认参数再应用。
- **系统温控识别**：`mi_thermal_summary` 扫描 `/sys/class/thermal/cooling_device*`，匹配 `cpu*` / `cpufreq*` / `core*` / `soc*` 且 `cur_state > 0` 的活动项；策略写入失败时会写一条日志提示「系统温控 cooling_device 正在限制 CPU」，诊断页新增「系统温控」项。若实际限频来自内核温控，模块无法也不应该绕过，最终频率会取温控与模块上限中较小值。
- **恢复**：暂停调度、恢复开机频率、模块停用、卸载、`control.sh set mi_unlock off`（或调校页「小米限频兼容」开关）或导入为 off 时，`mi_restore` 按 `state/mi_orig.tsv` 写回首次接管前的原值（含 offsets / msm_performance / perfmgr_enable）并清理状态；备份 / 导入包含 `mi_unlock`。诊断页新增「小米限频兼容」项，`status` 新增 `mi_unlock`、`mi_present`、`mi_migt`、`mi_perfmgr`、`mi_pf_state`、`mi_active`，`device` 新增「小米限频」行。
- **失败诊断增强**：`node_write` 记录失败类型与回读值，日志会写明「写后回读 2400000，疑似被厂商限频 / QoS 压住」「写节点失败（权限 / 只读），回读 …」「节点不存在 / 节点是符号链接」。
- **日志导出**：诊断页运行日志标题栏新增「导出」按钮（或终端执行 `sh $S exportlog`），在 `/sdcard/Download/liuguang_perf_log_<YYYYmmdd_HHMMSS>.txt` 生成一份完整报告：模块版本 / SoC、全部运行日志、原始诊断结果、状态字段、每个 cpufreq policy 的硬上限 / 上限 / 下限 / 当前频率 / governor、含 migt / perfmgr / msm / boost / therm 的模块列表、厂商限频参数目录完整 dump、全部 thermal cooling_device 的 type / cur_state / max_state，以及 `thermal_message` 节点快照（v1.3.4 起）。若仍出现回读被压，请导出这份 txt 发来，就能直接看出是 perfmgr、migt、mi_thermald 还是系统温控在限频。
- **安全边界**：只处理 migt / mi_game / glk / FEAS perfmgr / msm_performance 的上述频率参数，不触碰温控 cooling_device / 高通 LMH、不降压、不写死频点；没有写入冲突的小米设备不会被改动；关闭兼容可完全恢复原值。`mi_thermald` 的 CPU 限频接管见下一节（v1.3.4），它不关闭 `mi_thermald`，仍保留其 GPU / 充电 / 屏幕 / 电池温控。

#### Redmi K90 真机实测：mi_thermald 双路限频接管（v1.3.4）

- **真机根因**：在 Redmi K90（2510DRK44C / `annibale`，HyperOS OS4.0 / V816，SM8750 / 骁龙 8 Elite，Android 17，KernelSU）上实测发现，v1.3.3 只拦截 `/sys/class/thermal/thermal_message/cpu_limits` 时，`fast` 写入虽然当拍成功（policy0 2918400 / policy6 3513600 kHz），但滑动屏幕 / 唤醒后仍会被 `mi_thermald` 压回 **1996800 / 1958400 kHz**。进一步用 kprobe 跟踪 `freq_qos_update_request` 与 `/proc/<mi_thermald>/fd` 确认：`mi_thermald` **既写 `thermal_message/cpu_limits`**（`cpu0 2400000` / `cpu6 2246400`），**也直接向 `cpufreq/policy*/scaling_max_freq` 写入更低上限**（进程启动时打开多份 fd），只挡 `cpu_limits` 不够。
- **双路拦截（`module/script/mi_thermal.sh`）**：
  1. 先把真实 `cpu_limits` 与每个 `cpufreq/policy*/scaling_max_freq` 通过 `mount --bind` 绑定到 `$RUN/mi_thermal_alias/` 下的别名文件（`cpu_limits`、`policy0.max`、`policy6.max`…），并用系统 busybox 执行 `mount --make-private` 将别名设为**私有挂载**，防止 sysfs 共享挂载组把后续 dummy 挂载传播到别名上（真机上不设私有会把别名一起盖住，模块就会写进 dummy 假成功）；
  2. 再用空文件 `$RUN/thermal_cpu_limits.dummy` 分别 bind-mount 覆盖原 `cpu_limits` 与各簇原 `scaling_max_freq`，然后 `setprop ctl.stop/start mi_thermald` 重启它，使其后续打开的是被覆盖路径；同时经真实 `cpu_limits` 别名把各簇上限抬到 `cpuinfo_max_freq`；
  3. 模块自己的 `cpu_policy.sh` / `control.sh snapshot` / `exportlog` / `diag` 通过 `common.sh` 新增的 `cpu_max_path()` / `cpu_max_read()` 走别名读写真实节点；`node_write()` 在接管但别名映射/挂载异常时返回「节点不存在」，绝不回退写 dummy 伪造成功；开始覆盖前还会校验别名读取到纯数字频率、写入后校验 dummy 仍为 0 字节，失败即自动归还。
- **温控归还**：CPU 结温 ≥ **80℃** 时停止 `mi_thermald`、逐层卸载原路径 dummy 与真实别名、清理别名目录、重启 `mi_thermald` 并写状态 `hot`（本模块温控闸门 / 温度墙 / 内核 LMH 仍生效）；回落到 ≤ **70℃** 且 `mi_thermald` 运行时重新接管。引擎每拍检查挂载与别名是否丢失，丢失会自动重接管；接管失败会记录日志并归还，不留下半接管状态。
- **单实例与陈旧锁修复**：`service.sh` / `engine.sh` 启动时清理旧 `service.sh`、旧 `engine.sh loop` 与残留 `mi_thermal` 状态，`run_loop` 用 `engine.pid` 做单实例保护；`lock_acquire` 对持锁进程在写入 pid 前被杀留下的**无 pid 空锁目录**最多等待 1 秒后自动清理（否则会卡住 `control.sh engine on` 等同步操作最多 20 秒）。
- **真机验证结果**（v1.3.4 脚本 + KernelSU root + USB ADB）：
  - 接管后 6 个挂载点齐全（真实别名 3 个 + 原路径 dummy 3 个），`dummy` 保持 0 字节，`state/mi_thermal_state=active`，`mi_thermald` 服务 running；
  - 经真实别名读取 `scaling_max_freq`：policy0 = **2918400**、policy6 = **3513600**；熄屏唤醒 + 连续多次滑动屏幕并等待 22 秒（引擎心跳持续推进、`fast` 100%）后仍保持上述值，日志无「写上限失败」；
  - 模拟 82℃ 调用 `mi_thermal.sh tick 82`：立即归还（`state=hot`、挂载 0、别名目录删除、`mi_thermald` 重启）；下一拍引擎读到 51℃ 自动重新接管（挂载恢复 6 个、别名值恢复 2918400 / 3513600、`fast` 应用成功）；
  - 诊断页显示「小米温控接管：已接管 mi_thermald CPU 限频（拦截 thermal_message/cpu_limits 与 scaling_max_freq，保留 GPU / 充电 / 屏幕温控）；CPU 结温 ≥ 80℃ 自动归还」，`exportlog` 报告包含 `thermal_message` 段与 `mi_thermal_state=active`。
- **边界**：依赖设备上有 busybox（KernelSU 的 `/data/adb/ksu/bin/busybox`、Magisk 的 `/data/adb/magisk/busybox`、APatch 或 PATH 中的 `busybox`；找不到则接管失败并记日志，不会伪装成功）；不同 HyperOS 版本的节点名可能不同，接管前会校验节点存在；不修改 `mi_thermald` 本体或其 GPU / 充电 / 屏幕 / 电池温控逻辑，不绕过内核 LMH / 硬件温控。

### Redmi K90 性能与温度平衡建议（骁龙 8 Elite）

1. 先确认 v1.3.4 诊断页「小米温控接管」显示「已接管 mi_thermald CPU 限频」（不是「归还」或等待），运行日志不再出现「写上限失败 / 写后回读 …，疑似被厂商限频 / QoS 压住」，否则下面的频率上限不会真正生效；若仍被压，请在诊断页点日志「导出」，把 `/sdcard/Download/liuguang_perf_log_*.txt` 发来（里面已含 perfmgr / migt / msm / thermal_message / cooling_device 完整参数）。
2. 日常 / 长时间游戏用「性能」档（本模块 `sdm8elite` 约 2.50 / 3.05GHz），重载需要爆发时再切「极速」（约 3.06 / 3.75GHz）；避免长时间停在「狂暴」（满频 3.53 / 4.32GHz），它是发热与掉电最大的档位。
3. 开启「温控闸门」与「自定义温度墙」，把性能系阈值设为 **72 / 76 / 80 / 84℃**（默认 84/88/92/95℃ 对“不过热”偏高）；引擎读的是 CPU / SoC 结温（通常比机身表面高 10–20℃），结温 80℃ 左右机身一般只是温热。
4. 自动调频参数建议：升极速阈值 `load_hi` 调到 90（避免轻易上 3.06 / 3.75GHz）、升性能 `load_mid` 40–50、轻载回落 25、轻载拍数 6、启动爆发 `burst_sec` 0–3 秒（默认 8 秒，切游戏时短时会高一档）；重载游戏可在应用页把游戏单独绑「性能」，替代默认游戏「极速」。
5. 保持「屏幕超频」关闭（减少整机功耗），尽量不要边充边玩；HyperOS 的机身 / 皮温温控与芯片结温不是同一个读数，别只凭手感判断。

### 温度墙调整（自定义性能系阈值）

- 开关：`conf/tempwall`（`on|off`，默认 `off`）；数值：`conf/tempwall.conf` 的 `l1`–`l4`（默认 84 / 88 / 92 / 95℃）。
- 开启后仅对 **性能系**（`performance` / `fast` / `crazy`）生效：温度达到 L1 → 一级收紧，依次到 L4 最严；各档上限系数不变（性能 / 极速 90 / 80 / 70 / 55%，狂暴 95 / 88 / 78 / 60%）。均衡与省电始终使用内置阈值（70/75/80/85℃、66/70/75/80℃），避免调高性能系温度墙时把低功耗档的保护一起放松。
- 约束：`30 ≤ L1 < L2 < L3 < L4 ≤ 110`，且相邻档至少相差 2℃（后端与 WebUI 命令校验，非法值拒绝且不改现有配置）；3℃ 回差与降温连续 3 拍确认沿用原逻辑（`tempwall_trigger` / `tempwall_target`）。
- 命令：`control.sh tempwall l1|l2|l3|l4 <℃>`、`control.sh tempwall reset`、`control.sh set tempwall on|off`；`status` 输出 `tempwall` 与 `tempwall_l1..l4`；诊断新增「温度墙」项；备份 / 导入包含 `tempwall` 与 `tempwall_l1..l4` 并做范围与顺序校验。
- 关闭 `thermal_guard` 时温度墙不生效；修改阈值后下一拍引擎按新阈值重新计算档位（沿用逐拍升档 / 三拍降档节奏）。

### 线程调度（`threads.sh`，默认关闭）

- **生效范围**：内置 `game.list` / 手动添加的游戏，或分应用规则为 `performance` / `fast` / `crazy` 的前台应用（显式规则优先于游戏名单；规则为省电 / 均衡时视为不参与）。
- **线程角色**：渲染线程 = `RenderThread*`、`UnityGfxDevice*`、`RHIThread*`、`GLThread*`、`GPUThread*`、`VulkanThread*`；主逻辑线程 = `UnityMain*`、`GameThread*`；其余线程不碰。
- **策略**（`threads strategy smart|prime`）：
  - `smart`（智能，默认）：渲染线程 → 性能簇（除最低频簇外的全部核心）；主逻辑线程 → 最高频簇。
  - `prime`（激进）：渲染线程 → 最高频簇；主逻辑线程 → 最高频簇最后一颗（单簇 / 同频平台仍用整簇，不会把主线程钉死在单核）。
- **实现**：引擎每拍在 `$ETSCR=awake` 时调用 `threads.sh tick <screen> <fg> <now> <asleep_cnt>`；用 `pidof` 找进程（缺失时扫描 `/proc/*/cmdline`），读取 `/proc/<pid>/task/*/comm` 匹配角色，用 `taskset -p <mask> <tid>` 写入；首次修改前记录原始掩码，切换应用 / 熄屏 / 关闭 / 暂停时 `taskset -p <orig> <tid>` 还原；同应用同策略每 12 拍重扫一次捕获新建线程，已绑定的线程不重复写入。状态在 `state/thread_*`，`threads.sh info` 可查看掩码。
- 未检测到 `taskset` 时只记录一次日志并停用；绑核失败计数写入日志，不伪造成功。

### 屏幕超频（`display.sh`，默认关闭）

- **检测**：解析 `/sys/class/graphics/fb*/modes`（如 `U:1080x2400p-90`）、`/sys/class/display/modes`、`/sys/class/drm/card*/.../modes` 与 `dumpsys display` 的 `fps=` 字段，去重后写入 `state/display_modes`，最高档写入 `state/display_stock_max`。
- **应用**：`display.sh apply` 在 `display_oc=on` 时取目标（`display_hz=auto` → 面板最高档；或自定义 24–300 Hz）：
  1. 首次接管前把 `settings get system peak_refresh_rate` / `min_refresh_rate` 快照到 `state/display_orig.tsv`（原值 `null` 也记录）；
  2. 写 `peak_refresh_rate=<目标>`，回读不符时按部分 ROM 的浮点写法补写 `<目标>.0` 再回读，仍不符则记失败；
  3. `display_pin=on` 时同时写 `min_refresh_rate=<目标>`；关闭 pin 时恢复首次接管前的下限原值；
  4. `display_sf=off|0..31` 时调用 `service call SurfaceFlinger 1035 i32 <索引>`（dfps 同款 backdoor，失败只记日志）；
  5. 重写 `state/display_info`（`stock / target / peak / min / sf / oc / state / ts`），目标高于面板最高档时 `oc=1` 并写日志「屏幕超频：…（面板声明最高 X Hz，+N Hz）」。
- **时机**：`control.sh init` 检测档位；`service.sh` 开机后按配置应用一次；`engine.sh` 在熄屏→亮屏边沿执行 `display.sh ensure`（只在回读不等于目标时重写）；关闭开关、暂停调度、卸载或导入为关闭时执行 `display.sh restore` 写回快照。
- **边界**：只写系统设置与可选的 SF backdoor，不修改 dtbo / 面板时序；目标超过面板实际能力时设置写入成功但屏幕不一定真能跑到，以系统实际刷新率为准，本模块不伪造「已超频到 N Hz」的结论。

## 5. 安装与使用

1. 在管理器里刷入 `dist/liuguang-perf-v1.3.4-202701018.zip`；重启。
2. KernelSU / APatch：模块页 → 流光 · 性能调度 → 打开 WebUI；Magisk：用 KsuWebUIStandalone 等工具打开 `/data/adb/modules/liuguang_perf/webroot/index.html`。
3. 首次进入建议先看「诊断」页：确认「SoC 与 CPU 策略」卡片显示的平台、应用方式（策略表 / 自适应折算）与识别到的 policy 数量，以及节点可写、引擎心跳正常；换机或系统更新后可点「重新识别策略并应用」。
4. 升级会保留 `conf/` 下所有用户配置；卸载脚本会停引擎、还原开机频率，并把分应用规则与自定义游戏名单备份到 `/sdcard/Download/liuguang_perf_*.bak`。

终端也能直接操控（需要 root）：

```sh
S=/data/adb/modules/liuguang_perf/script/control.sh
sh $S status
sh $S mode fast                 # 手动锁定极速（同时关闭自动调频）
sh $S auto on                   # 重新交给自动调频
sh $S screen_off balance        # 熄屏规则
sh $S rule com.example.app performance
sh $S rule com.example.app auto # 移除规则
sh $S addgame com.example.game 我的游戏
sh $S delgame com.example.game
sh $S set burst off             # burst / battery_guard / thermal_guard
sh $S tune load_hi 80           # 6 个可调参数
sh $S engine off                # 暂停调度并还原开机频率
sh $S engine on
sh $S diag
sh $S redetect                 # 重新识别 SoC / cpufreq policy 并立即应用当前策略
sh $S set cfb_unlock off         # 关闭 OPLUS CFB 厂商限频兼容（恢复系统原值；默认 on）
sh $S set mi_unlock off          # 关闭小米 migt / FEAS / msm_performance 限频兼容（恢复系统原值；默认 on）
sh $S logs 50
sh $S exportlog                  # 导出完整日志与诊断到 /sdcard/Download/liuguang_perf_log_<时间>.txt
sh $S backup && sh $S import
# 线程调度
sh $S threads on                  # 开启（默认关闭，需手动开启）
sh $S threads strategy prime      # smart（智能）/ prime（激进）
sh $S threads info
# 屏幕超频
sh $S display info                # 面板档位 / 当前 peak / min / 目标
sh $S display hz 144              # 目标 144Hz（auto 或 24–300）
sh $S set display_oc on           # 开启并立即写入
sh $S display sf 2                # 可选 SF backdoor 索引（off 或 0–31）
sh $S set display_pin off         # 取消下限锁定
sh $S display restore             # 恢复系统原刷新率并关闭
# 温度墙调整（性能系）
sh $S tempwall l1 80              # 四档阈值 l1/l2/l3/l4（30–110℃，递增且相差 ≥2℃）
sh $S set tempwall on             # 启用自定义温度墙（默认关闭、内置 84/88/92/95℃）
sh $S tempwall reset              # 恢复默认 84/88/92/95℃
```

`cpu_policy.sh` 可单独调用：`apply <mode> [pct]`、`restore`、`status`、`snapshot`。  
输出协议见 `control.sh` 文件头（`key<TAB>value`、`s|k=v|...`、`r/g/i/cap/t/d/l/kv` 行），前端解析在 `webroot/core.js`。

## 6. 目录结构

```
liuguang-perf/
├── module/                    刷入包内容（打包根）
│   ├── module.prop / customize.sh / service.sh / post-fs-data.sh / uninstall.sh
│   ├── soc_profiles.tsv       构建期生成：soc / mode / cluster / first_cpu / cap_khz / typical_khz
│   ├── soc_index.tsv          构建期生成：SoC 拓扑指纹（簇核数:典型最高频）
│   ├── soc_alias.tsv          属性别名提示（83 条）
│   ├── game.list              内置游戏名单（105 款）
│   ├── script/
│   │   ├── common.sh          路径 / 日志 / 配置 / 校验 / 温度档位 / SoC 与 cpufreq policy 探测 / 锁
│   │   ├── cpu_policy.sh      表驱动 CPU 策略层（自动识别 / 自适应折算 / 频点校正 / OPP 选择 / PPM 兜底）
│   │   ├── engine.sh          单进程决策引擎（采样 / 自动 / 温控 / 爆发 / 电量）
│   │   ├── control.sh         WebUI 后端与 CLI
│   │   ├── gpu.sh             GPU 分模式窗口
│   │   ├── threads.sh         线程调度（关键线程 taskset 亲和性 / 快照恢复）
│   │   └── display.sh         屏幕超频（档位检测 / 刷新率写入 / SF backdoor / 还原）
│   ├── webroot/               index.html / style.css / core.js / app.js
│   │   └── img/               nahida.png（Q 版全身立绘）/ nahida-avatar.png（头像 & favicon）
│   └── META-INF/com/google/android/update-binary
├── data/soc/*.json            113 份 SoC 功耗模型源数据（Apache-2.0；含 SM8850 / SM8845 规格折算配置）
├── tools/gen_profiles.py      生成策略表与拓扑索引（含单调性、上限自检）
├── tools/build.py             构建 + 门禁校验 + 打包模块包 / 源码包
├── tests/shell/run-tests.sh   462 项离线行为回归（bash / dash / busybox sh）
├── tests/core.test.cjs        82 项 WebUI 协议与解析单测
├── docs/screenshots/          WebUI 截图（深色 / 浅色 / 五个页面）
├── CHANGELOG.md / NOTICE / LICENSE
└── dist/                      构建产物（本地生成）
```

## 7. 构建与测试

```sh
python tools/gen_profiles.py      # 由 data/soc 重新生成 soc_profiles.tsv / soc_index.tsv
python tools/build.py             # 生成 + 校验 + 打包 dist/liuguang-perf-v1.3.4-202701018.zip 与源码包
node tests/core.test.cjs          # 82 项 core.js 单测
bash tests/shell/run-tests.sh     # 462 项 shell 回归（dash / busybox sh 同样可跑）
```

`tests/shell/run-tests.sh` 用 `LG_MODDIR / LG_RUNTIME / LG_SYSFS / LG_PROC / LG_DEV / LG_SDCARD / LG_NOW` 把模块重定向到临时夹具，覆盖：

- SoC 拓扑识别 / 属性别名 / 无节点通用兜底；
- 五档上限、温控系数、真实 OPP 选择、min 钳制、restore、通用百分比；
- 自动调频升档 / 轻载回落、熄屏 3 拍确认、游戏默认 + 启动爆发及到期回落、规则覆盖、普通应用规则、低电量守护与充电豁免、显式规则优先、温控分级 / 回差 / 关闭恢复、手动锁定、暂停还原与拒绝切档；
- `control.sh` 名单增删、规则读写、参数范围与交叉校验、caps / snapshot / history / logs / diag / device 输出、备份导入往返与非法备份拒绝、熄屏规则；
- kgsl GPU 窗口与还原；
- 线程调度：拓扑掩码（智能 `fc/80`、激进 `80/80`）、关键线程绑定与普通线程不碰、同应用 12 拍内不重复写、策略切换重绑、离开游戏 / 熄屏 / 关闭开关恢复原亲和性、非法策略拒绝、diag 项；
- 屏幕超频：面板档位解析（`dumpsys display` 的 `fps=` 多值 + fb modes）、默认状态、`auto` 写 peak/min、自定义 144 Hz 标记超频、关闭 pin 还原下限、SF backdoor 调用与状态、非法值拒绝、熄屏→亮屏边沿 `ensure` 补写、关闭 / restore 还原首次接管前原值、含新配置的备份导入与非法备份整体拒绝；
- 温度墙：默认内置阈值、四档范围（30–110℃）与相邻 ≥2℃ 校验、非法值拒绝且不改配置、`reset`、自定义 70/74/78/82℃ 下性能档逐级触发 L1–L4（90/80/70/55%）与 3℃ 回差三拍回落、均衡档 83℃ 仍只按内置阈值到 L3、备份导入与非法备份拒绝；
- OPLUS CFB 厂商限频兼容：检测到 `cpufreq_bouncing/parameters/enable` 时 apply 自动关闭并记录原值、status / diag / device 字段、引擎亮屏重启用后看护重关并强制重写上限、`set cfb_unlock off` 恢复原值、暂停调度还原 CFB 原值并清理状态、备份 / 导入 `cfb_unlock`；
- 小米 HyperOS 限频兼容：检测 `migt` / `mi_game` / `glk` / `perfmgr` 节点；正常写入不接管；人为使 `scaling_max_freq` 写入失败后验证 `mi_prepare` 接管全部参数、原值落盘、日志写回读原因、status / diag / device 字段；恢复节点后重试成功；引擎看护重关被系统重新打开的 perfmgr / migt 并重写上限；`set mi_unlock off` 与暂停调度恢复原值并清理状态；备份 / 导入 `mi_unlock`；
- v1.3.3 日志导出与增强兼容：`exportlog` 路径/重名递增/报告章节（运行日志、诊断、状态、CPUFreq 快照、厂商限频参数、温控 cooling_device、thermal_message）与内容断言；活动 cooling_device 触发 diag 告警与 apply 日志提示；perfmgr 带 `cpu5_offset` / `cpu7_offset` 时接管写 `9000000` 且保持 `perfmgr_enable=1`；模拟 v1.3.2 旧状态 `perfmgr_enable=0` + 原值 1 时恢复 1 并设 offsets；`set mi_unlock off` 还原 offsets；`msm_performance cpu_max_freq` 映射改写为 `9999000`、原值保存与关闭还原；
- v1.3.4 小米 `mi_thermald` 双路限频接管与单实例：`mi_thermal.sh` 私有别名 bind-mount + dummy 覆盖 6 个挂载点、`mi_thermal_fds.tsv` 原路径→别名映射、`cpu_limits` 写 `cpu0/cpu2/cpu5/cpu7` 硬件最高频、alias 仿真校验（符号链接指向真实夹具节点）、dummy 0 字节检查；82℃ 归还卸载全部挂载并清理别名目录/状态 `hot`、74℃ 保持不挂载、68℃ 重接管重建别名、挂载丢失下一拍自动重接管并写日志；接管期间 `cpu_policy apply fast` 经别名把真实夹具 `scaling_max_freq` 写成 fast 上限（2000000 / 2600000 等）而非写 dummy；关闭 `mi_unlock` / `cleanup` 清空挂载 / 别名 / 状态并重启 `mi_thermald`；`exportlog` 含 `thermal_message` 快照与 `mi_thermal_state`；`engine.pid` 单实例保护与旧 loop 清理；
- 骁龙 8 Gen 3+ 自动识别策略：8 Elite（SM8750）/ 8 Elite Gen 5（SM8850）/ 8 Gen 5（SM8845）拓扑与别名识别及五档上限；for Galaxy 3 簇（2+5+1）合并布局自动转自适应按 74/35/30/88% 折算与 `redetect`；8 Elite for Galaxy 4.47GHz 频点等比校正；拓扑变化后 apply 自动改识别 sdm8e5 并应用；旧内核 `cpuN/cpufreq` 回退探测写入；诊断页 CPU 策略项与 status 新字段。

> **诚实说明**：v1.3.4 的 `mi_thermald` 双路限频接管已在 Redmi K90（2510DRK44C / HyperOS OS4.0 / SM8750，KernelSU，USB ADB）真机实测通过（`fast` 上限保持、熄屏唤醒滑动不回落、82℃ 归还与 68℃ 重接管、`control.sh engine on` 返回 ok）；其余机型与功能仍以离线夹具回归（bash 与 dash 均通过）和无头浏览器渲染检查为准，未在所有厂商 ROM 上逐一真机测试。骁龙 8 Gen 3 / 8s Gen 3 使用 Uperf 整理模型，8 Elite 系列为推算配置，`sdm8g5` / `sdm8e5` 为公开规格折算模型，均可能存在机型差异；首次在真机使用请先打开「诊断」页确认「SoC 与 CPU 策略」卡片的平台、应用方式与 policy 数量，若识别错误或未匹配可点「重新识别策略并应用」并反馈 `ro.board.platform` / `ro.soc.model`。

## 8. 配置与运行时文件

| 路径 | 说明 |
| --- | --- |
| `/data/adb/liuguang_perf/conf/` | `enabled` `auto` `burst` `battery_guard` `thermal_guard` `manual_mode` `screen_off_mode` `tunables.conf` `perapp.conf` `custom_games.conf` `soc` `soc_source` `soc_sig` `cfb_unlock` `threads` `threads_strategy` `display_oc` `display_hz` `display_pin` `display_sf` `tempwall` `tempwall.conf`（l1–l4） |
| `/data/adb/liuguang_perf/state/` | `boot_caps.tsv`（本次开机原始上下限）、`boot_id`、`counters`、`live`、`cur_mode`、`applied_pct`、`heartbeat`、`want_mode`、`thermal_level`、`fg_pkg`、`cpu_times`、`ppm_clusters`、`gpu_orig/`、`thread_last` / `thread_applied.tsv` / `thread_orig.tsv` / `thread_info`（线程调度）、`display_modes` / `display_stock_max` / `display_orig.tsv` / `display_info`（屏幕超频） |
| `/data/adb/liuguang_perf/logs/control.log` | 统一运行日志（360 行环形） |
| `/data/adb/liuguang_perf/history.tsv` | 最近 200 拍负载 / 温度 / 电量 / 模式（配合 `snapshot` 供总览曲线） |
| `/data/adb/liuguang_perf/run/` | 锁目录、`engine.pid`、`service.pid`；小米温控接管期间还有 `thermal_cpu_limits.dummy`、`mi_thermal_alias/`（真实节点私有别名）与 `mi_thermal_fds.tsv`（原路径 → 别名映射），归还 / 暂停 / 卸载时清理 |
| `/sdcard/Download/liuguang_perf_backup.conf` | 配置导出 / 导入文件 |
| `/sdcard/Download/liuguang_perf_log_<YYYYmmdd_HHMMSS>.txt` | 诊断页 / `exportlog` 导出的完整日志与系统参数报告 |

调参默认值：`load_hi=75`、`load_mid=40`、`load_low=25`、`idle_ticks=6`、`batt_low=15`、`burst_sec=8`；约束 `load_low < load_mid ≤ load_hi`。

## 9. 能力边界

- 只使用标准 cpufreq 节点与真实 OPP 表；标准节点被拒绝时走 MTK PPM / `cpufreq_limits` 兜底，仍然失败会写入日志并保持旧值重试，不会伪造成功。
- 不关闭内核温控、不修改 governor、不升压、不写死频点；模式上限只是上限，低负载仍由 schedutil / 厂商 DVFS 下调。
- 没有对应 SoC 功耗模型时退化为通用百分比（省电 55% / 均衡 75% / 性能 90% / 极速 95% / 狂暴 100%）。
- 骁龙 8 Gen 3 及以上的自动识别依赖运行期 cpufreq policy 拓扑：策略表模式按簇逐项套用；布局不同（for Galaxy 合并簇 / 屏蔽核）时自适应模式只是按模型各档平均比例 × 真实最高频点折算，精度略低于专有表，不代表厂商调参；`sdm8g5` / `sdm8e5` 及 8 Elite 系列为规格/推算模型，未在对应真机校准，如诊断页显示的平台与机型不符请手动点击「重新识别策略并应用」或反馈平台属性。
- 厂商私有温控 / PPM 可能覆盖写入；不同机型 GPU 节点能力不同，GPU 设置失败只记日志。
- 温度墙仅在开启「自定义温度墙」且当前模式为性能 / 极速 / 狂暴时替换触发温度（30–110℃、相邻差 ≥2℃），不改变各档上限百分比表；均衡 / 省电始终使用内置阈值。关闭「温控闸门」后温度墙不生效；不同厂商热区读数偏差可能较大，请结合诊断页与实测调整，不建议把 L4 设得高于 100℃。
- 线程调度只调整关键线程的 CPU 亲和性（`taskset`），不修改 nice / 调度类 / cgroup，也不包含 AppOptR 那样的原生 eBPF 线程引擎；部分反作弊游戏可能对绑核敏感，默认关闭，出现闪退或卡顿请关闭。
- 屏幕超频通过系统 `settings`（`peak_refresh_rate` / `min_refresh_rate`）与可选的 SurfaceFlinger 1035 backdoor 实现，不修改 dtbo / 面板时序；目标超过面板实际支持档位时能否生效取决于内核与面板，模块只保证设置写入并回读校验、不保证硬件真能跑到该刷新率。
- OPLUS CFB（`cpufreq_bouncing`）兼容只在节点存在且 `cfb_unlock=on` 时临时关闭厂商限频，并非温控；关闭后持续高负载结温会更高，模块的温控闸门与温度墙仍按设定压频，请勿把 L4 温度墙设得过高。本模块不处理 `oplus_bsp_task_overload` 的 `uclamp.max` 保护，也不修改 CFB 的 `config` 限频档位。
- 小米限频兼容（`mi_unlock=on`）仅在检测到 migt / mi_game / glk / FEAS perfmgr / msm_performance 且策略写入失败时才延迟接管，不是温控；`mi_thermald` 的接管在检测到 `thermal_message/cpu_limits` 且 `mi_thermald` 服务运行时由引擎首拍执行（不关闭该服务，只拦截其 CPU 限频路径，保留 GPU / 充电 / 屏幕 / 电池温控），需要 busybox 支持私有挂载；关闭这些限频参数后持续高负载结温会更高，务必配合温控闸门 / 温度墙使用。FEAS perfmgr 通过 `cpu*_offset=9000000` 让下一次 perfmgr 更新释放 qos max，需要界面帧触发 perfmgr 通知，通常 1–2 拍内生效；若设备没有 `cpu*_offset` 节点则回退为关闭 `perfmgr_enable`。系统温控 `cooling_device` / 内核 LMH 处于活动状态时模块无法绕过，实际频率会取温控与模块上限的较小值；`mi_thermald` 接管期间 CPU 结温达到 80℃ 会自动归还，回落到 70℃ 以下再重新接管。不同 HyperOS 版本的参数名可能不同（例如 `migt` 与 `mi_game` 目录、`migt_ceiling_freq` 的格式），若日志仍显示回读被压低，请用诊断页「导出」或 `exportlog` 导出报告反馈；本模块不修改小米 GPU 调度，也不修改 `mi_thermald` 本体。
- 不提供 DDR / 总线上限；不与其它会写 CPU 上限、线程亲和性或刷新率设置的模块同时使用。
- 自动调频阈值是通用取值，可在「调校」页按机型微调；极端场景请手动锁定模式。

## 10. 许可与致谢

- 本项目代码与文档：Apache-2.0，见 `LICENSE`。
- SoC 功耗模型数据：Uperf-Game-Turbo（Apache-2.0，https://github.com/yinwanxi/Uperf-Game-Turbo），经 `nanhe_ovo-module` 仓库整理。
- 内置游戏名单基础数据：Uperf-Game-Turbo performance 档 + `nanhe_ovo-module` 核对整理（Apache-2.0）。
- 学习参考：`nanhe_ovo-module`（Apache-2.0，https://github.com/nanhe-ovo/nanhe_ovo-module）。线程调度的角色划分（渲染 / 主逻辑线程）与语义核思路参考了其独立线程模块所封装的 AppOptR（SutoLiu，GPL-3.0）的规则语义；本项目为纯 shell 独立实现，未包含 AppOptR 的代码或二进制。
- WebUI 主题插画：`webroot/img/nahida.png` 与 `nahida-avatar.png` 为 AI 生成的 Q 版纳西妲同人风格素材（豆包图像生成），仅作非商业主题装饰；纳西妲（Nahida）为米哈游《原神》角色，角色相关权利归米哈游所有。
- 详见 `NOTICE`。

本项目为独立实现，与上述项目、米哈游及小米 / Miuix 均无隶属或官方关系。

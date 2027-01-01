# 流光 · 性能调度（Liuguang Perf）· 纳西妲主题

面向 Magisk / KernelSU / APatch 的 Android 性能调度模块：把 SoC 功耗模型折算成每簇五档 CPU 上限表，由**单个决策引擎**按前台应用、负载、温度、电量与充电状态统一调度，并配一套纯本地的纳西妲主题 WebUI（净善宫绿金 × 极光玻璃，带 Q 版纳西妲吉祥物）。

> **快，但不过火。** 不关闭温控、不升压、不写死频点、不改 governor；写失败如实记录，不伪造成功。

- 版本：`v1.0.1`（versionCode `202701011`）
- 模块 ID：`liuguang_perf`
- 刷入包：`dist/liuguang-perf-v1.0.1-202701011.zip`（约 **150 KB**，含两张 Q 版纳西妲插画；纯脚本、无原生二进制、不限制架构）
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
| **依赖与体积** | 自带 aarch64 busybox（约 2 MB）、脚本用到 awk、安装器强制 arm64 | **纯 Android sh + toybox**（不用 awk），不携带任何二进制，安装器不再限制 arm64；刷入包约 150 KB（含两张 Q 版纳西妲插画） |
| **SoC 匹配** | 约 200 行属性名映射 + 拓扑复核；部分配置因字段缺失被跳过 | 110 个平台的**拓扑指纹**（簇核数 + 最高频）直接匹配 + 79 条属性别名提示；属性伪装也能选对表；111 份配置里 110 份可用（仅 `template` 按设计跳过），缺失的省电/均衡预算自动推导 |
| **自动调频** | 亮屏默认性能档；负载 ≥70%×2 拍升极速；≥88℃ 模式封顶性能、≥95℃ 降均衡（再叠加温控闸门，等于双重降档）；阈值写死 | 三阈值（轻载回落 / 升性能 / 升极速）+ 6 个可调参数；温度只由温控闸门统一处理，不双重降档；轻载可回落「均衡」省电；提供「轻载持续拍数」防抖 |
| **日志** | 多个分散日志文件 | 统一 `logs/control.log`（时间 / 级别 / 标签 / 内容，360 行环形），引擎、CPU、GPU、控制端、WebUI 写同一份，可在诊断页查看与清空 |
| **测试** | 自研 shell / core 测试 | 106 项离线 shell 回归（bash、dash 均通过）+ 52 项 `core.js` node 单测 + 构建门禁；夹具伪造 `/sys`、`/proc`、`/dev` 与 `getprop/dumpsys/pm`，不需要真机或 root |

## 3. 新增功能（参考模块没有或做得更完整）

- **启动爆发**：切入游戏或「性能向」分应用规则（performance/fast）时，短时间高一档（性能→极速、极速→狂暴），`burst_sec` 秒后自动回落到基础档；可单独开关。
- **低电量守护**：未充电且电量 ≤ `batt_low` 时压到省电；充电自动豁免；显式分应用规则优先，不会覆盖你为某个应用锁定的档位。
- **全应用规则**：应用页除了 105 款内置游戏和手动添加的游戏，还能在「已安装」里给任意第三方应用绑定模式。
- **调校页**：6 个自动调频 / 触发参数滑块（升极速、升性能、轻载回落、轻载拍数、低电量阈值、爆发时长），松手即保存、后端校验交叉约束；并可视化展示各档 CPU 策略表。
- **诊断页**：9 项一键体检（引擎心跳、SoC 模型、节点可写性、热区、电池、前台识别、开机快照、配置完整性、备份目录）、配置导出 / 导入、日志查看 / 清空。
- **实时曲线与簇频率**：总览页画布绘制最近约 10 分钟的负载 / 温度曲线，实时显示每个 CPU 簇的当前频率、模式上限与占比条。
- **暂停调度（持久化）**：「调度服务」开关关闭后会停止引擎并把各簇上下限写回开机快照，配置落盘，重启后仍保持暂停；「恢复开机频率并暂停」一键完成。
- **引擎看门狗**：`service.sh` 兼任监督者，`engine.sh loop` 意外退出 2 秒内自动拉起；模块被停用 / 卸载时退出循环并还原频率。
- **配置备份 / 导入**：固定路径 `/sdcard/Download/liuguang_perf_backup.conf`，文本格式可读可改；导入逐项校验，非法备份整份拒绝且不改动现有配置。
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

**GPU 窗口**（`gpu.sh`）：高通 kgsl 在性能 / 极速 / 狂暴按真实 OPP 设置 `min_freq` / `max_freq` 窗口（如性能 45%–80%、极速 60%–90%、狂暴 80%–100%），省电 / 均衡还原开机原值；Mali / MTK devfreq 在性能以上抬高表内下限并收紧阈值，省电 / 均衡还原。**不改写 DDR 节点，不提供线程调度与刷新率接管**（见边界）。

## 5. 安装与使用

1. 在管理器里刷入 `dist/liuguang-perf-v1.0.1-202701011.zip`；重启。
2. KernelSU / APatch：模块页 → 流光 · 性能调度 → 打开 WebUI；Magisk：用 KsuWebUIStandalone 等工具打开 `/data/adb/modules/liuguang_perf/webroot/index.html`。
3. 首次进入建议先看「诊断」页：确认 SoC 匹配（否则是通用百分比兜底）、节点可写、引擎心跳正常。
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
sh $S logs 50
sh $S backup && sh $S import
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
│   ├── soc_alias.tsv          属性别名提示（79 条）
│   ├── game.list              内置游戏名单（105 款）
│   ├── script/
│   │   ├── common.sh          路径 / 日志 / 配置 / 校验 / 温度档位 / 锁
│   │   ├── cpu_policy.sh      表驱动 CPU 策略层（OPP 选择 / PPM 兜底 / 开机快照）
│   │   ├── engine.sh          单进程决策引擎（采样 / 自动 / 温控 / 爆发 / 电量）
│   │   ├── control.sh         WebUI 后端与 CLI
│   │   └── gpu.sh             GPU 分模式窗口
│   ├── webroot/               index.html / style.css / core.js / app.js
│   │   └── img/               nahida.png（Q 版全身立绘）/ nahida-avatar.png（头像 & favicon）
│   └── META-INF/com/google/android/update-binary
├── data/soc/*.json            111 份 SoC 功耗模型源数据（Apache-2.0）
├── tools/gen_profiles.py      生成策略表与拓扑索引（含单调性、上限自检）
├── tools/build.py             构建 + 门禁校验 + 打包模块包 / 源码包
├── tests/shell/run-tests.sh   106 项离线行为回归（bash / dash / busybox sh）
├── tests/core.test.cjs        52 项 WebUI 协议与解析单测
├── docs/screenshots/          WebUI 截图（深色 / 浅色 / 五个页面）
├── CHANGELOG.md / NOTICE / LICENSE
└── dist/                      构建产物（本地生成）
```

## 7. 构建与测试

```sh
python tools/gen_profiles.py      # 由 data/soc 重新生成 soc_profiles.tsv / soc_index.tsv
python tools/build.py             # 生成 + 校验 + 打包 dist/liuguang-perf-v1.0.1-202701011.zip 与源码包
node tests/core.test.cjs          # 52 项 core.js 单测
bash tests/shell/run-tests.sh     # 106 项 shell 回归（dash / busybox sh 同样可跑）
```

`tests/shell/run-tests.sh` 用 `LG_MODDIR / LG_RUNTIME / LG_SYSFS / LG_PROC / LG_DEV / LG_SDCARD / LG_NOW` 把模块重定向到临时夹具，覆盖：

- SoC 拓扑识别 / 属性别名 / 无节点通用兜底；
- 五档上限、温控系数、真实 OPP 选择、min 钳制、restore、通用百分比；
- 自动调频升档 / 轻载回落、熄屏 3 拍确认、游戏默认 + 启动爆发及到期回落、规则覆盖、普通应用规则、低电量守护与充电豁免、显式规则优先、温控分级 / 回差 / 关闭恢复、手动锁定、暂停还原与拒绝切档；
- `control.sh` 名单增删、规则读写、参数范围与交叉校验、caps / snapshot / history / logs / diag / device 输出、备份导入往返与非法备份拒绝、熄屏规则；
- kgsl GPU 窗口与还原。

> **诚实说明**：当前没有连接真机 / root 设备，以上全部是离线夹具回归（bash、dash 与 Windows busybox sh 均通过）与无头浏览器渲染检查；没有在真实手机上刷入实测。首次在真机使用请先打开「诊断」页确认 SoC 匹配、节点可写与引擎心跳；若 SoC 未匹配会显示为通用百分比上限，不影响功能但精度不如专有功耗模型。

## 8. 配置与运行时文件

| 路径 | 说明 |
| --- | --- |
| `/data/adb/liuguang_perf/conf/` | `enabled` `auto` `burst` `battery_guard` `thermal_guard` `manual_mode` `screen_off_mode` `tunables.conf` `perapp.conf` `custom_games.conf` `soc` `soc_source` |
| `/data/adb/liuguang_perf/state/` | `boot_caps.tsv`（本次开机原始上下限）、`boot_id`、`counters`、`live`、`cur_mode`、`applied_pct`、`heartbeat`、`want_mode`、`thermal_level`、`fg_pkg`、`cpu_times`、`ppm_clusters`、`gpu_orig/` |
| `/data/adb/liuguang_perf/logs/control.log` | 统一运行日志（360 行环形） |
| `/data/adb/liuguang_perf/history.tsv` | 最近 200 拍负载 / 温度 / 电量 / 模式（配合 `snapshot` 供总览曲线） |
| `/data/adb/liuguang_perf/run/` | 锁目录与 `engine.pid` |
| `/sdcard/Download/liuguang_perf_backup.conf` | 配置导出 / 导入文件 |

调参默认值：`load_hi=75`、`load_mid=40`、`load_low=25`、`idle_ticks=6`、`batt_low=15`、`burst_sec=8`；约束 `load_low < load_mid ≤ load_hi`。

## 9. 能力边界

- 只使用标准 cpufreq 节点与真实 OPP 表；标准节点被拒绝时走 MTK PPM / `cpufreq_limits` 兜底，仍然失败会写入日志并保持旧值重试，不会伪造成功。
- 不关闭内核温控、不修改 governor、不升压、不写死频点；模式上限只是上限，低负载仍由 schedutil / 厂商 DVFS 下调。
- 没有对应 SoC 功耗模型时退化为通用百分比（省电 55% / 均衡 75% / 性能 90% / 极速 95% / 狂暴 100%）。
- 厂商私有温控 / PPM 可能覆盖写入；不同机型 GPU 节点能力不同，GPU 设置失败只记日志。
- 不提供线程调度（参考模块的 AppOptR 独立线程模块）、DDR / 总线上限与屏幕刷新率接管；不与其它会写 CPU 上限的模块同时使用。
- 自动调频阈值是通用取值，可在「调校」页按机型微调；极端场景请手动锁定模式。

## 10. 许可与致谢

- 本项目代码与文档：Apache-2.0，见 `LICENSE`。
- SoC 功耗模型数据：Uperf-Game-Turbo（Apache-2.0，https://github.com/yinwanxi/Uperf-Game-Turbo），经 `nanhe_ovo-module` 仓库整理。
- 内置游戏名单基础数据：Uperf-Game-Turbo performance 档 + `nanhe_ovo-module` 核对整理（Apache-2.0）。
- 学习参考：`nanhe_ovo-module`（Apache-2.0，https://github.com/nanhe-ovo/nanhe_ovo-module）。
- WebUI 主题插画：`webroot/img/nahida.png` 与 `nahida-avatar.png` 为 AI 生成的 Q 版纳西妲同人风格素材（豆包图像生成），仅作非商业主题装饰；纳西妲（Nahida）为米哈游《原神》角色，角色相关权利归米哈游所有。
- 详见 `NOTICE`。

本项目为独立实现，与上述项目、米哈游及小米 / Miuix 均无隶属或官方关系。

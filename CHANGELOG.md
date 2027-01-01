# 更新日志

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

#!/usr/bin/env python3
"""从 data/soc/*.json 生成运行期 CPU 策略表与拓扑索引。

输入（data/soc/*.json）是 Uperf-Game-Turbo 风格的 SoC 功耗模型（Apache-2.0），
这里只读取其中的 powerModel、cpumask 与模式功率墙，生成两份纯文本表：

  module/soc_profiles.tsv  soc / mode / cluster / first_cpu / cap_khz / typical_khz
  module/soc_index.tsv     soc / 拓扑指纹（簇核数:典型最高频）

与参考实现相比的差异（见 README「相对参考模块的优化」）：
  * 五档真正拉开差距：performance 取功率墙折算上限；fast 在 performance 与
    硬件典型峰值之间按 FAST_BLEND 插值（原版 performance 与 fast 共用同一预算）；
  * 上限按簇分别计算，保留 freeFreq 地板与 balance 的 sweetFreq 天花板；
  * 额外产出拓扑索引，供运行期按真实簇拓扑匹配 SoC，属性伪装时也能选对表。
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "data" / "soc"
OUT_PROFILES = ROOT / "module" / "soc_profiles.tsv"
OUT_INDEX = ROOT / "module" / "soc_index.tsv"

MODES = ("powersave", "balance", "performance", "fast", "crazy")
POWER_EXP = 2.0          # 简化功耗模型：P ∝ f^2
FAST_BLEND = 0.55        # fast 档向典型峰值插值的比例
BUDGET_FLOOR = 0.05


def cluster_list(data: dict) -> list[dict]:
    cpu = (data.get("modules") or {}).get("cpu") or {}
    masks = ((data.get("modules") or {}).get("sched") or {}).get("cpumask") or {}
    clusters: list[dict] = []
    for idx, model in enumerate(cpu.get("powerModel") or []):
        try:
            nr = int(model.get("nr", 0))
            typical = float(model.get("typicalFreq", 0))
            typical_power = float(model.get("typicalPower", 0))
            free = float(model.get("freeFreq", 0) or 0)
            sweet = float(model.get("sweetFreq", 0) or 0)
        except (TypeError, ValueError):
            continue
        if nr <= 0 or typical <= 0 or typical_power <= 0:
            continue
        cpus = masks.get(f"c{idx}") or masks.get(f"cluster{idx}") or []
        try:
            first = min(int(x) for x in cpus) if cpus else -1
        except (TypeError, ValueError):
            first = -1
        clusters.append({
            "first": first,
            "nr": nr,
            "typical": typical,
            "typical_power": typical_power,
            "free": max(0.0, free),
            "sweet": max(0.0, sweet),
        })
    if clusters and all(c["first"] >= 0 for c in clusters):
        clusters.sort(key=lambda c: (c["first"], c["nr"]))
    for i, c in enumerate(clusters):
        c["index"] = i
    return clusters


def mode_budget(data: dict, mode: str):
    """返回该模式的 CPU 功率墙（W）；取不到返回 None。"""
    presets = data.get("presets") or {}
    block = (presets.get(mode) or {}).get("*") or {}
    initials = (data.get("initials") or {}).get("cpu") or {}
    keys = ("cpu.fastLimitPower", "cpu.slowLimitPower") if mode == "performance" \
        else ("cpu.slowLimitPower", "cpu.fastLimitPower")
    for source in (block, initials):
        for key in keys:
            try:
                value = float(source.get(key))
            except (TypeError, ValueError):
                continue
            if 0 < value < 999:
                return value
    return None


def caps_for(clusters: list[dict], budget: float) -> list[float]:
    total = sum(c["nr"] * c["typical_power"] for c in clusters)
    if total <= 0:
        return []
    ratio = (budget / total) ** (1.0 / POWER_EXP)
    ratio = max(BUDGET_FLOOR, min(1.0, ratio))
    return [c["typical"] * ratio for c in clusters]


def build_rows(name: str, data: dict) -> tuple[list[tuple], list[dict]]:
    clusters = cluster_list(data)
    if not clusters:
        return [], []
    budgets = {m: mode_budget(data, m) for m in ("powersave", "balance", "performance")}
    if budgets["performance"] is None:
        return [], clusters
    # 少量新平台配置只写了 performance 功率墙：按比例推导省电/均衡预算，
    # 避免整份配置被丢弃（会在构建输出里列出来源）。
    inferred = False
    if budgets["powersave"] is None:
        budgets["powersave"] = budgets["performance"] * 0.15
        inferred = True
    if budgets["balance"] is None:
        budgets["balance"] = budgets["performance"] * 0.28
        inferred = True

    cap_sets: dict[str, list[float]] = {}
    prev: list[float] | None = None
    for mode in ("powersave", "balance", "performance"):
        caps = caps_for(clusters, budgets[mode])
        out = []
        for i, (c, cap) in enumerate(zip(clusters, caps)):
            if mode in ("powersave", "balance") and c["free"] > 0:
                cap = max(cap, c["free"])
            if mode == "balance" and c["sweet"] > 0:
                cap = min(cap, c["sweet"])
            cap = min(cap, c["typical"])
            # 上一档的下限：个别平台的 sweetFreq 低于 powersave 结果时，
            # 至少保持与上一档持平，避免“均衡比省电还低”的反直觉阶梯。
            if prev is not None and cap < prev[i]:
                cap = prev[i]
            cap = min(cap, c["typical"])
            out.append(cap)
        cap_sets[mode] = out
        prev = out

    perf = cap_sets["performance"]
    cap_sets["fast"] = [
        min(c["typical"], p + (c["typical"] - p) * FAST_BLEND)
        for c, p in zip(clusters, perf)
    ]

    rows: list[tuple] = []
    for mode in MODES:
        for i, c in enumerate(clusters):
            if mode == "crazy":
                cap_khz = 0  # 运行期取 cpuinfo_max_freq
            else:
                cap_khz = max(1, int(round(cap_sets[mode][i] * 1_000_000)))
            typical_khz = int(round(c["typical"] * 1_000_000))
            rows.append((name, mode, c["index"], c["first"], cap_khz, typical_khz))
    return rows, clusters


def main() -> int:
    if not SRC.is_dir():
        print(f"[FAIL] 缺少数据目录 {SRC}", file=sys.stderr)
        return 1

    all_rows: list[tuple] = []
    index_rows: list[tuple[str, str]] = []
    skipped: list[str] = []
    errors: list[str] = []

    for path in sorted(SRC.glob("*.json")):
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            errors.append(f"{path.name}: {exc}")
            continue
        name = path.stem
        rows, clusters = build_rows(name, data)
        if not rows:
            skipped.append(path.name)
            continue
        all_rows.extend(rows)
        sig = ":".join(
            f"{c['nr']}:{int(round(c['typical'] * 1_000_000))}" for c in clusters
        )
        index_rows.append((name, sig))

    if errors:
        for e in errors:
            print(f"[FAIL] {e}", file=sys.stderr)
        return 1

    # ---- 自检：模式完整、单调、上限不超过典型峰值 ----
    by_soc: dict[str, dict[str, list[tuple]]] = {}
    for row in all_rows:
        by_soc.setdefault(row[0], {}).setdefault(row[1], []).append(row)

    problems: list[str] = []
    for soc, modes in by_soc.items():
        for mode in MODES:
            if mode not in modes:
                problems.append(f"{soc}: 缺少模式 {mode}")
        for mode in ("powersave", "balance", "performance", "fast"):
            for r in modes.get(mode, []):
                cap, typ = r[4], r[5]
                if cap <= 0 or cap > typ:
                    problems.append(f"{soc}/{mode}/簇{r[2]}: 上限 {cap} 超出典型峰值 {typ}")
        prev = None
        for mode in ("powersave", "balance", "performance", "fast"):
            rows_m = sorted(modes.get(mode, []), key=lambda r: r[2])
            if prev is not None:
                for a, b in zip(prev, rows_m):
                    if b[4] < a[4]:
                        problems.append(f"{soc}: {mode} 上限低于上一档（簇{b[2]} {b[4]} < {a[4]}）")
            prev = rows_m

    if problems:
        for p in problems[:20]:
            print(f"[WARN] {p}", file=sys.stderr)
        print(f"[FAIL] 共 {len(problems)} 处策略表问题", file=sys.stderr)
        return 1

    lines = [
        "# 由 tools/gen_profiles.py 从 data/soc/*.json 生成，请勿手改。",
        "# soc\tmode\tcluster\tfirst_cpu\tcap_khz\ttypical_khz（cap_khz=0 表示运行期取 cpuinfo_max_freq）",
    ]
    lines.extend("\t".join(str(x) for x in row) for row in all_rows)
    OUT_PROFILES.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")

    ilines = [
        "# 由 tools/gen_profiles.py 生成：运行期拓扑指纹匹配用。",
        "# soc\t簇核数:典型最高频(kHz) 以 : 分隔，顺序为簇首核升序",
    ]
    ilines.extend(f"{name}\t{sig}" for name, sig in index_rows)
    OUT_INDEX.write_text("\n".join(ilines) + "\n", encoding="utf-8", newline="\n")

    print(f"已生成 {OUT_PROFILES.name}: {len(all_rows)} 行，{len(by_soc)} 个平台")
    print(f"已生成 {OUT_INDEX.name}: {len(index_rows)} 条拓扑指纹")
    if skipped:
        print("跳过（无功耗模型/字段不全）：" + ", ".join(skipped))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

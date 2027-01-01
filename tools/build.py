#!/usr/bin/env python3
"""流光 · 性能调度 —— 构建脚本

步骤：
  1. 重新生成 SoC 策略表与拓扑索引（tools/gen_profiles.py）；
  2. 门禁校验：文件完整性、LF 行尾、策略表模式完整、WebUI 无外部资源、体积上限；
  3. 打包模块刷入包 dist/liuguang-perf-<version>-<versionCode>.zip；
  4. 打包源码包 dist/liuguang-perf-src-<version>.zip（含 data/soc 以便复现）。

用法：python tools/build.py [--skip-gen] [--no-src]
"""

from __future__ import annotations

import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MODULE = ROOT / "module"
DIST = ROOT / "dist"

TEXT_SUFFIXES = {".sh", ".prop", ".tsv", ".list", ".js", ".css", ".html", ".conf", ".md"}
REQUIRED_MODULE = [
    "module.prop", "customize.sh", "service.sh", "post-fs-data.sh", "uninstall.sh",
    "soc_profiles.tsv", "soc_index.tsv", "soc_alias.tsv", "game.list",
    "META-INF/com/google/android/update-binary", "META-INF/com/google/android/updater-script",
    "script/common.sh", "script/cpu_policy.sh", "script/engine.sh", "script/control.sh", "script/gpu.sh",
    "script/threads.sh", "script/display.sh",
    "webroot/index.html", "webroot/style.css", "webroot/core.js", "webroot/app.js",
    "webroot/img/nahida.png", "webroot/img/nahida-avatar.png",
]
EXECUTABLE = {"customize.sh", "service.sh", "post-fs-data.sh", "uninstall.sh", "update-binary"}
MODES = ("powersave", "balance", "performance", "fast", "crazy")
MAX_MODULE_BYTES = 800 * 1024


def read_prop(path: Path) -> dict:
    out = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if "=" in line and not line.startswith("#"):
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip()
    return out


def fail(msg: str) -> None:
    print(f"[FAIL] {msg}", file=sys.stderr)
    raise SystemExit(1)


def run_gen() -> None:
    sys.path.insert(0, str(ROOT / "tools"))
    import gen_profiles  # type: ignore

    rc = gen_profiles.main()
    if rc != 0:
        fail("gen_profiles.py 生成失败")


def check_lf(path: Path) -> None:
    data = path.read_bytes()
    if b"\r\n" in data:
        fail(f"{path.relative_to(ROOT)} 含 CRLF 行尾，请改为 LF")
    if b"\r" in data:
        fail(f"{path.relative_to(ROOT)} 含孤立 CR")


def validate_module() -> dict:
    # 1) 完整性
    for rel in REQUIRED_MODULE:
        p = MODULE / rel
        if not p.is_file() or p.stat().st_size == 0:
            fail(f"缺少必需文件或为空：module/{rel}")

    # 2) 行尾 / UTF-8
    for p in MODULE.rglob("*"):
        if not p.is_file():
            continue
        if p.name in ("update-binary", "updater-script") or p.suffix in TEXT_SUFFIXES or p.suffix == "":
            try:
                p.read_bytes().decode("utf-8")
            except UnicodeDecodeError:
                fail(f"{p.relative_to(ROOT)} 不是合法 UTF-8")
            if "META-INF" not in p.parts:  # update-binary/updater-script 也统一 LF
                check_lf(p)

    # 3) 策略表：平台覆盖 / 模式完整
    rows = []
    for line in (MODULE / "soc_profiles.tsv").read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) != 6:
            fail(f"soc_profiles.tsv 列数不是 6：{line[:60]}")
        rows.append(parts)
    by_soc: dict[str, dict[str, int]] = {}
    for soc, mode, _cluster, _first, cap, _typ in rows:
        if mode not in MODES:
            fail(f"soc_profiles.tsv 未知模式：{mode}")
        by_soc.setdefault(soc, {})[mode] = by_soc.get(soc, {}).get(mode, 0) + 1
    if len(by_soc) < 100:
        fail(f"策略表平台数偏少：{len(by_soc)}")
    for soc, modes in by_soc.items():
        for m in MODES:
            if m not in modes:
                fail(f"{soc} 缺少模式 {m}")
    index = [l for l in (MODULE / "soc_index.tsv").read_text(encoding="utf-8").splitlines()
             if l and not l.startswith("#")]
    if len(index) != len(by_soc):
        fail(f"soc_index.tsv 条数 {len(index)} 与策略表平台数 {len(by_soc)} 不一致")
    for line in index:
        parts = line.split("\t")
        if len(parts) != 2 or parts[0] not in by_soc:
            fail(f"soc_index.tsv 行异常：{line[:60]}")
        for pair in parts[1].split(":"):
            if ":" in pair or not pair:
                continue
            # 签名是 nr:freq:nr:freq，按冒号分割后成对出现，这里只检查纯数字
        if not re.fullmatch(r"(\d+:\d+:)*\d+:\d+", parts[1]):
            fail(f"soc_index.tsv 指纹格式异常：{line[:80]}")

    # 4) 别名表格式
    alias_n = 0
    for line in (MODULE / "soc_alias.tsv").read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) != 2:
            fail(f"soc_alias.tsv 列数不是 2：{line[:60]}")
        if parts[1] not in by_soc:
            fail(f"soc_alias.tsv 指向不存在的 SoC：{parts[1]}")
        alias_n += 1
    if alias_n < 40:
        fail("soc_alias.tsv 条目过少")

    # 5) 游戏名单
    games = {}
    for line in (MODULE / "game.list").read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) != 2 or not re.fullmatch(r"[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+", parts[0]):
            fail(f"game.list 行异常：{line[:60]}")
        games[parts[0]] = parts[1]
    if len(games) < 90:
        fail(f"game.list 数量偏少：{len(games)}")

    # 6) WebUI 纯本地：不得引用外部脚本 / 样式 / 图片
    web = MODULE / "webroot"
    for name in ("index.html", "style.css", "core.js", "app.js"):
        text = (web / name).read_text(encoding="utf-8")
        if re.search(r"""(?:src|href)\s*=\s*["']https?://""", text):
            fail(f"webroot/{name} 引用了外部资源")
        if "@import" in text and name.endswith(".css"):
            fail(f"webroot/{name} 使用了 @import")
        if name == "index.html" and "http" in re.sub(r'http-equiv="Content-Security-Policy"[^>]*', "", text):
            pass  # 正文可以出现说明性文字，但禁止 src/href 外链已由上面检查
    html = (web / "index.html").read_text(encoding="utf-8")
    for need in ('id="theme-toggle"', 'src="core.js"', 'src="app.js"', 'id="mode-grid"', 'id="toast"'):
        if need not in html:
            fail(f"webroot/index.html 缺少 {need}")
    # 页面引用的 id 与 app.js 中 $('...') 基本对齐
    ids = set(re.findall(r'id="([A-Za-z0-9_-]+)"', html))
    app = (web / "app.js").read_text(encoding="utf-8")
    # 运行时生成的 id（tv-/tr- 前缀）与模板里没有的排除
    used = set(re.findall(r"\$\('([A-Za-z0-9_-]+)'\)", app))
    missing = sorted(i for i in used if i not in ids and not i.startswith(("tv-", "tr-")))
    if missing:
        fail("app.js 引用了 HTML 中不存在的 id：" + ", ".join(missing))

    # 7) 体积上限与原生二进制禁入
    total = sum(p.stat().st_size for p in MODULE.rglob("*") if p.is_file())
    if total > MAX_MODULE_BYTES:
        fail(f"模块体积 {total} 超过上限 {MAX_MODULE_BYTES}")
    for p in MODULE.rglob("*"):
        if p.is_file() and p.suffix in (".so", ".apk", ".dex", ".jar") or p.name == "busybox":
            fail(f"模块内不应携带原生二进制：{p.relative_to(ROOT)}")

    props = read_prop(MODULE / "module.prop")
    for k in ("id", "name", "version", "versionCode", "author", "description"):
        if not props.get(k):
            fail(f"module.prop 缺少 {k}")
    if props["id"] != "liuguang_perf":
        fail("module.prop 的 id 必须为 liuguang_perf")
    if not props["version"].startswith("v"):
        fail("version 应以 v 开头")

    return {
        "version": props["version"], "versionCode": props["versionCode"],
        "soc_count": len(by_soc), "rows": len(rows), "games": len(games),
        "aliases": alias_n, "module_bytes": total,
    }


def zip_permissions(name: str) -> int:
    base = name.rsplit("/", 1)[-1]
    if base.endswith(".sh") or base in EXECUTABLE:
        return 0o755
    return 0o644


def write_zip(out: Path, files: list[tuple[Path, str]]) -> None:
    out.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for src, arc in files:
            info = zipfile.ZipInfo(arc, date_time=(2027, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = (zip_permissions(arc) & 0xFFFF) << 16
            info.flag_bits |= 0x800  # UTF-8 文件名
            zf.writestr(info, src.read_bytes())
    with zipfile.ZipFile(out) as zf:
        bad = zf.testzip()
        if bad:
            fail(f"{out.name} 压缩包自检失败：{bad}")


def build_module_zip(meta: dict) -> Path:
    files = []
    for p in sorted(MODULE.rglob("*")):
        if p.is_file():
            files.append((p, p.relative_to(MODULE).as_posix()))
    out = DIST / f"liuguang-perf-{meta['version']}-{meta['versionCode']}.zip"
    write_zip(out, files)
    return out


def build_src_zip(meta: dict) -> Path:
    files = []
    skip_dirs = {"dist", ".test-tmp", ".git", "__pycache__"}
    for p in sorted(ROOT.rglob("*")):
        if not p.is_file():
            continue
        rel = p.relative_to(ROOT)
        if any(part in skip_dirs for part in rel.parts):
            continue
        if p.name.startswith(".dbg") or p.name.endswith((".pyc", ".log")):
            continue
        files.append((p, "liuguang-perf/" + rel.as_posix()))
    out = DIST / f"liuguang-perf-src-{meta['version']}.zip"
    write_zip(out, files)
    return out


def main() -> int:
    skip_gen = "--skip-gen" in sys.argv
    no_src = "--no-src" in sys.argv
    if not skip_gen:
        run_gen()
    meta = validate_module()
    mod_zip = build_module_zip(meta)
    print(f"[OK] 模块包 {mod_zip.relative_to(ROOT)}  {mod_zip.stat().st_size / 1024:.1f} KB")
    if not no_src:
        src_zip = build_src_zip(meta)
        print(f"[OK] 源码包 {src_zip.relative_to(ROOT)}  {src_zip.stat().st_size / 1024:.1f} KB")
    print(f"     版本 {meta['version']}（{meta['versionCode']}） · SoC {meta['soc_count']} · 策略行 {meta['rows']} · "
          f"游戏 {meta['games']} · 别名 {meta['aliases']} · 模块体积 {meta['module_bytes'] / 1024:.1f} KB")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

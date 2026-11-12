#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""打包 AGN-source-v1.4.32.zip：Dart 双工程源码 + Rust 核心层 agn-core/。

沿用历史源码包的双层路径（agn-shell/agn-shell/... 与 agn-server/agn-server/...），
并包含 agn-core/（Rust crate 源码，排除 target/ 构建产物）。
v1.4.32 新增文件（ssh_transport.dart / oauth_exchange.dart / api_v1432.dart /
test/v1432_*_test.dart / DynamicColorChannel.kt / dynamic_color_service.dart /
build_quickjs_groundwork.py / smoke_v1432.py 等）由目录遍历自动纳入
（tools/ 脚本仍不进 zip，由 sync 单独推送）。

如实标注：源码包沿用 v1.4.27 起的历史范围，仅含 src/（Dart 双工程）与
agn-core/（Rust crate）；Handoff 根 tools/ 下的 smoke_v1431.py /
pack_source_v1431.py / agn_gitlab_push.py 等脚本**不进本 zip**，而是由
agn_gitlab_push.py 的 sync 单独推送到 GitLab 仓库 tools/ 目录。
exclude 与 sync 对齐；绝不打进真实 data/。
"""
import os
import zipfile
from pathlib import Path

HANDOFF = Path("/workspace/AGN-Studios-Handoff")
SRC = HANDOFF / "src"
OUT = HANDOFF / "AGN-source-v1.4.32.zip"
EXCLUDES = {
    "build", ".dart_tool", ".gradle", ".idea", ".git",
    "ios", "macos", "windows", "linux", "web", "target",
    "local.properties", ".flutter-plugins", ".flutter-plugins-dependencies",
}

if OUT.exists():
    OUT.unlink()

files = 0
roots = [
    (SRC / "agn-shell", "agn-shell"),       # Dart 客户端（双层路径）
    (SRC / "agn-server", "agn-server"),     # Dart 后端（双层路径）
    (HANDOFF / "agn-core", "agn-core"),     # Rust 核心层（v1.4.27 起）
]

with zipfile.ZipFile(OUT, "w", zipfile.ZIP_DEFLATED) as z:
    for root, arc_prefix in roots:
        if not root.is_dir():
            print(f"[warn] 跳过不存在的目录：{root}")
            continue
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [d for d in dirnames if d not in EXCLUDES]
            rel_dir = os.path.relpath(dirpath, root).replace(os.sep, "/")
            arc_dir = arc_prefix if rel_dir == "." else f"{arc_prefix}/{rel_dir}"
            z.writestr(arc_dir + "/", b"")
            for f in filenames:
                if f in EXCLUDES or f.endswith(".iml"):
                    continue
                full = Path(dirpath) / f
                z.write(full, f"{arc_dir}/{f}")
                files += 1

print(f"[DONE] {OUT.name}: {files} 个文件, {OUT.stat().st_size / 1024 / 1024:.2f} MB")
print("包含：agn-shell/ + agn-server/ + agn-core/（Rust crate）")

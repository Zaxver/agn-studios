#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""打包 AGN-source-v1.4.29.zip：Dart 双工程源码 + Rust 核心层 agn-core/。

沿用历史源码包的双层路径（agn-shell/agn-shell/... 与 agn-server/agn-server/...），
并包含 agn-core/（Rust crate 源码，排除 target/ 构建产物）。
v1.4.29 新增文件（api_v1429.dart / native_capabilities.dart /
agn-core/src/native_ui.rs / native_exec.rs /
前端 native_capabilities_screen.dart / native_channel.dart / native_strings.dart /
NativeCapabilities.kt / 各 v1429 测试等）由目录遍历自动纳入。与 agn_gitlab_push.py 的 sync excludes 对齐；绝不打进真实 data/。
"""
import os
import zipfile
from pathlib import Path

HANDOFF = Path("/workspace/AGN-Studios-Handoff")
SRC = HANDOFF / "src"
OUT = HANDOFF / "AGN-source-v1.4.29.zip"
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

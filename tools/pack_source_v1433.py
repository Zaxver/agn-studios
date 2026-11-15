#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""打包 AGN-source-v1.4.33.zip：Dart 双工程源码 + Rust 核心层 agn-core/。

v1.4.33 关键修正：本轮施工基线是 **GitLab 远端 main 的镜像仓库 REPO**
（用户在远端推了新代码，Function 阶段全部改动直接在 REPO 完成），
而 /workspace/AGN-Studios-Handoff/src 是 v1.4.32 旧代码。历史
pack_source_v14xx.py 从 Handoff/src 打包会漏掉用户新推代码与本轮
P0/P1 全部改动 —— 本脚本改为**从 REPO 直接遍历**，确保源码包与
发布 tag 完全一致。

沿用历史源码包范围：agn-shell/ + agn-server/（双层路径）+ agn-core/
（Rust crate，排除 target/ 构建产物）。仓库根 tools/*.py 脚本不进 zip，
由 agn_gitlab_push.py 的 sync 单独推送；docs/ 与两份分析报告亦不进 zip。
exclude 与 sync 对齐；绝不打进真实 data/、绝不打进 .git/。
"""
import os
import zipfile
from pathlib import Path

REPO = Path("/root/.codebuddy/artifact/2f8a7d30-9c21-4f0b-1d57-618d392a8000/repo")
OUT = Path("/workspace/AGN-Studios-Handoff/AGN-source-v1.4.33.zip")
EXCLUDES = {
    "build", ".dart_tool", ".gradle", ".idea", ".git",
    "ios", "macos", "windows", "linux", "web", "target",
    "local.properties", ".flutter-plugins", ".flutter-plugins-dependencies",
}

if not REPO.is_dir():
    raise SystemExit(f"[ERROR] 施工仓库不存在：{REPO}")
if OUT.exists():
    OUT.unlink()

files = 0
roots = [
    (REPO / "agn-shell", "agn-shell"),       # Dart 客户端（双层路径）
    (REPO / "agn-server", "agn-server"),     # Dart 后端（双层路径）
    (REPO / "agn-core", "agn-core"),         # Rust 核心层（v1.4.27 起）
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

# 自检：本轮 Function 阶段新增文件必须都在包内（防止打包源错位）
must_have = [
    "agn-server/agn-server/lib/device_tool_schemas.dart",
    "agn-server/agn-server/lib/oauth_token_vault.dart",
    "agn-server/agn-server/lib/skill_guard.dart",
    "agn-server/agn-server/lib/sub_agent_loop.dart",
    "agn-server/agn-server/test/v1433_skills_depth_test.dart",
    "agn-server/agn-server/test/v1433_search_depth_test.dart",
    "agn-shell/agn-shell/lib/services/bridge_dispatch.dart",
    "agn-shell/agn-shell/lib/services/device_tool_router.dart",
    "agn-shell/agn-shell/lib/services/browser_action_executor.dart",
    "agn-core/src/js_lite.rs",
]
with zipfile.ZipFile(OUT) as z:
    names = set(z.namelist())
missing = [m for m in must_have if m not in names]
if missing:
    print("[ERROR] 源码包缺少本轮关键文件：")
    for m in missing:
        print("   -", m)
    raise SystemExit(1)

print(f"[DONE] {OUT.name}: {files} 个文件, {OUT.stat().st_size / 1024 / 1024:.2f} MB")
print("包含：agn-shell/ + agn-server/ + agn-core/（Rust crate）")
print("自检：10 个 v1.4.33 Function 阶段关键文件全部在包内 ✓")

#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""v1.4.32 · QuickJS-JNI 地基复现脚本（只编译地基，不接 JNI、不改 APK）。

实测结论（2026-11-13，构建环境 NDK 28.2.13676358）：
  * quickjs-ng master 核心 4 文件（quickjs.c / libregexp.c / libunicode.c /
    dtoa.c）可用 NDK aarch64-linux-android33-clang 直接交叉编译为
    libquickjs_arm64.so（约 1.2 MB），JS_NewRuntime / JS_NewContext /
    JS_Eval / JS_FreeContext / JS_FreeRuntime 等 C API 均导出。
  * 同源码用系统 gcc 编译的 linux-x64 版经真实 C 程序调用 JS_Eval，
    求值 "var a=6,b=7; a*b+1" 得到 43，证明引擎真能跑，不只是符号齐全。

如实边界（G7）：
  * 本脚本**不生成 JNI 桥**（无 JNI_OnLoad / Java native 方法 / Kotlin 封装），
    **不接入 Flutter MethodChannel**，**不把 .so 打进 APK**。
  * QuickJS-JNI 完整引擎、线程模型、Android 端调用与卡顿验证仍需真机。
    脚本产出的 .so 只是给真机侧接线用的可复现地基。

用法：
  python3 tools/build_quickjs_groundwork.py \
      --ndk /opt/android-sdk/ndk/28.2.13676358 \
      --out-dir /tmp/agn_quickjs_out
  # 已有源码包时可 --quickjs-tar /path/quickjs.tar.gz 跳过下载
"""
import argparse
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request

TARBALL_URL = (
    "https://codeload.github.com/quickjs-ng/quickjs/tar.gz/refs/heads/master"
)
CORE = ["quickjs.c", "libregexp.c", "libunicode.c", "dtoa.c"]
CONFIG_VERSION = '"2025-04-26"'
KEY_SYMBOLS = [
    "JS_NewRuntime",
    "JS_NewContext",
    "JS_Eval",
    "JS_GetPropertyStr",
    "JS_FreeContext",
    "JS_FreeRuntime",
]
SMOKE_SRC = r"""
#include "quickjs.h"
#include <stdio.h>
#include <string.h>
int main(void) {
  JSRuntime *rt = JS_NewRuntime();
  JSContext *ctx = JS_NewContext(rt);
  const char *src = "var a = 6, b = 7; a * b + 1;";
  JSValue v = JS_Eval(ctx, src, strlen(src), "<agn-smoke>", JS_EVAL_TYPE_GLOBAL);
  if (JS_IsException(v)) { printf("JS exception\n"); return 2; }
  int32_t n = -1; JS_ToInt32(ctx, &n, v);
  printf("JS_Eval('var a=6,b=7; a*b+1') = %d\n", n);
  JS_FreeValue(ctx, v); JS_FreeContext(ctx); JS_FreeRuntime(rt);
  return n == 43 ? 0 : 1;
}
"""


def run(cmd, **kw):
    print("  $", " ".join(str(x) for x in cmd))
    return subprocess.run(cmd, check=True, **kw)


def fetch_and_extract(tar_path, work):
    if tar_path:
        src_tar = tar_path
    else:
        src_tar = os.path.join(work, "quickjs.tar.gz")
        print("[1/5] 下载 quickjs-ng 源码包 …")
        urllib.request.urlretrieve(TARBALL_URL, src_tar)
    print("  解压 …")
    with tarfile.open(src_tar, "r:gz") as t:
        # Python 3.11 的 extractall 没有 filter 参数，手动做路径穿越防护。
        for m in t.getmembers():
            parts = m.name.split("/")
            if m.name.startswith("/") or ".." in parts:
                continue
            t.extract(m, work)
    root = None
    for name in os.listdir(work):
        p = os.path.join(work, name)
        if os.path.isdir(p) and os.path.exists(os.path.join(p, "quickjs.c")):
            root = p
            break
    if not root:
        raise RuntimeError("未在源码包中找到 quickjs.c")
    return root


def build_arm64(root, ndk, out):
    cc = os.path.join(
        ndk,
        "toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android33-clang",
    )
    nm = os.path.join(
        ndk, "toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-nm"
    )
    if not os.path.exists(cc):
        raise RuntimeError(f"NDK clang 不存在：{cc}")
    so = os.path.join(out, "libquickjs_arm64.so")
    print("[2/5] NDK 交叉编译 arm64-v8a …")
    # v1.4.34 修复：必须写 -Wl,-soname,libquickjs.so。
    # 无 SONAME 时，后续 CMake 以 IMPORTED 库链接 libagn_quickjs_jni.so，
    # 链接器会把 IMPORTED_LOCATION 完整绝对路径写进 DT_NEEDED →
    # 构建机路径硬编码，设备 dlopen 必失败（真机 RPATH bug 根因，
    # 见 Device-Test-Report-v1.4.34-dev.md）。
    run(
        [
            cc, "-shared", "-fPIC", "-O2", "-D_GNU_SOURCE",
            "-Wl,-soname,libquickjs.so",
            f"-DCONFIG_VERSION={CONFIG_VERSION}", f"-I{root}",
            *[os.path.join(root, c) for c in CORE],
            "-o", so, "-lm",
        ]
    )
    print(f"  ✓ {so} ({os.path.getsize(so)} bytes)")
    print("[3/5] 校验导出符号 …")
    got = subprocess.run(
        [nm, "-D", "--defined-only", so],
        capture_output=True, text=True, check=True,
    ).stdout
    missing = [s for s in KEY_SYMBOLS if f" T {s}" not in got]
    if missing:
        raise RuntimeError(f"缺少导出符号：{missing}")
    print(f"  ✓ {len(KEY_SYMBOLS)} 个关键 JS_* C API 全部导出")
    return so


def build_x64_and_smoke(root, out):
    so = os.path.join(out, "libquickjs_x64.so")
    print("[4/5] 系统 gcc 编译 linux-x64 版 …")
    run(
        [
            "gcc", "-shared", "-fPIC", "-O2", "-D_GNU_SOURCE",
            f"-DCONFIG_VERSION={CONFIG_VERSION}", f"-I{root}",
            *[os.path.join(root, c) for c in CORE],
            "-o", so, "-lm", "-lpthread",
        ]
    )
    c = os.path.join(out, "qjs_smoke.c")
    exe = os.path.join(out, "qjs_smoke")
    with open(c, "w", encoding="utf-8") as f:
        f.write(SMOKE_SRC)
    print("[5/5] 真实 C 程序调用 JS_Eval …")
    run(["gcc", c, f"-I{root}", "-L", out, "-lquickjs_x64",
         "-lm", "-lpthread", "-o", exe])
    env = dict(os.environ, LD_LIBRARY_PATH=out)
    p = subprocess.run([exe], env=env, capture_output=True, text=True)
    print("  " + p.stdout.strip())
    if p.returncode != 0:
        raise RuntimeError(f"JS_Eval 求值失败：{p.stderr}")
    print("  ✓ 真实求值通过（引擎可运行，非仅符号）")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ndk", default="/opt/android-sdk/ndk/28.2.13676358")
    ap.add_argument("--out-dir", default="/tmp/agn_quickjs_out")
    ap.add_argument("--quickjs-tar", default=None)
    a = ap.parse_args()
    out = os.path.abspath(a.out_dir)
    os.makedirs(out, exist_ok=True)
    work = tempfile.mkdtemp(prefix="agn_qjs_")
    try:
        root = fetch_and_extract(a.quickjs_tar, work)
        build_arm64(root, a.ndk, out)
        build_x64_and_smoke(root, out)
        print("\n[DONE] QuickJS 地基构建完成。")
        print("  产出仅供真机侧接线使用；JNI 桥 / MethodChannel / 真机验证"
              " 仍待用户测试，不冒充完成（G7）。")
    except Exception as e:
        print(f"[FAIL] {type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(1)
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()

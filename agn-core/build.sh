#!/usr/bin/env bash
# agn-core 双产物构建：linux-x64（AOT 后端）+ aarch64-linux-android（APK jniLibs）。
# 零外部依赖，可离线构建。失败不伪报成功，Android 不可用时明确标注降级。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
HANDOFF="$(cd "$ROOT/.." && pwd)"
cd "$ROOT"

echo "[1/6] cargo test"
cargo test --quiet

echo "[2/6] cargo build --release (host)"
cargo build --release
LINUX_SO="$ROOT/target/release/libagn_core.so"
if [ ! -f "$LINUX_SO" ]; then echo "ERROR: 缺少 $LINUX_SO"; exit 1; fi
cp "$LINUX_SO" "$HANDOFF/libagn_core.so"
echo "  linux .so -> $HANDOFF/libagn_core.so ($(stat -c %s "$LINUX_SO") bytes)"

echo "[3/6] 校验导出符号"
NM_OUT="$(nm -D "$LINUX_SO" | grep -c ' T agn_' || true)"
echo "  导出 agn_* 符号数: $NM_OUT"
if [ "$NM_OUT" -lt 14 ]; then echo "ERROR: 导出符号不足"; exit 1; fi
nm -D "$LINUX_SO" | grep ' T agn_' | awk '{print "   ", $3}' | sort

echo "[4/6] C ABI 外部冒烟（真实 C 程序链接 .so，视角同 Dart FFI）"
CC_BIN="${CC:-cc}"
if command -v "$CC_BIN" >/dev/null 2>&1; then
  "$CC_BIN" -O2 -Wall tests/smoke.c \
    -L"$ROOT/target/release" -lagn_core \
    -Wl,-rpath,"$ROOT/target/release" \
    -o /tmp/agn_core_smoke
  /tmp/agn_core_smoke
else
  echo "  [warn] 无 C 编译器，跳过 C ABI 冒烟"
fi

echo "[5/6] aarch64-linux-android (NDK)"
NDK="${ANDROID_NDK_HOME:-/opt/android-sdk/ndk/28.2.13676358}"
LINKER="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android33-clang"
if [ ! -f "$LINKER" ]; then
  echo "  [warn] 未找到 NDK linker: $LINKER —— Android 侧走纯 Dart 降级"
else
  if ! rustup target list --installed | grep -q '^aarch64-linux-android$'; then
    echo "  安装 rust target aarch64-linux-android ..."
    rustup target add aarch64-linux-android || echo "  [warn] target 安装失败"
  fi
  if rustup target list --installed | grep -q '^aarch64-linux-android$'; then
    CC_aarch64_linux_android="$LINKER" \
    CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$LINKER" \
    AR_aarch64_linux_android="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-ar" \
      cargo build --release --target aarch64-linux-android
    ANDROID_SO="$ROOT/target/aarch64-linux-android/release/libagn_core.so"
    JNI="$HANDOFF/src/agn-shell/agn-shell/android/app/src/main/jniLibs/arm64-v8a"
    mkdir -p "$JNI"
    cp "$ANDROID_SO" "$JNI/libagn_core.so"
    echo "  android .so -> $JNI/libagn_core.so ($(stat -c %s "$ANDROID_SO") bytes)"
  else
    echo "  [warn] android target 不可用 —— Android 侧走纯 Dart 降级"
  fi
fi

echo "[6/6] 产物清单"
ls -la "$HANDOFF/libagn_core.so"
ls -la "$HANDOFF/src/agn-shell/agn-shell/android/app/src/main/jniLibs/arm64-v8a/" 2>/dev/null || true
echo "DONE"

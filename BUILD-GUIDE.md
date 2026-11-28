# AGN Studios v1.4.34-dev · 本地构建说明

> **本包内容**：AGN 全量源码（Rust 核心 + Dart/shelf 后端 + Flutter 前端），含 v1.4.33 Function 阶段全部代码 + v1.4.34-dev DEV-06 ToolPkg 运行时 + QuickJS preload 修复。
> **基线 commit**：`cddecc9`（GitLab `tshe3806/agn-studios` main 分支）

---

## 1. 环境要求

| 工具 | 版本 | 用途 |
|---|---|---|
| Flutter | 3.27.x+ | 前端编译 + APK 构建 |
| Dart SDK | 随 Flutter | 后端编译 + 测试 |
| Rust | 1.75+ | agn-core 原语编译 |
| Android SDK | API 36（compileSdk） | APK 构建 |
| Android NDK | 28（r28b） | QuickJS JNI 交叉编译（可选，.so 已预编译） |
| C 编译器 | gcc/clang | Rust C ABI smoke 测试 |
| Python 3 | 3.8+ | 冒烟测试脚本 |

## 2. 目录结构

```
AGN-source-v1.4.34-dev/
├── agn-core/          # Rust 核心（17 个 C ABI 原语 + 双平台 .so）
├── agn-server/        # Dart/shelf 后端（65 个 lib + 1067 单测）
├── agn-shell/         # Flutter 前端（39 个 dart + 343 widget 测试）
├── docs/              # 项目文档（9 份）
├── tools/             # 构建/测试脚本（17 个 py）
├── README.md          # 仓库说明
├── Latest-check.md    # 最新分析报告
├── .gitlab-ci.yml     # CI 配置（参考用）
└── LICENSE
```

## 3. 构建步骤

### 3.1 Rust 核心（可选，.so 已预编译在 jniLibs）

```bash
cd agn-core
cargo test --release          # 期望 219/219
cargo clippy --all-targets --release -- -D warnings  # 0 warning
bash build.sh                 # 重建双平台 .so + C ABI smoke
```

### 3.2 后端测试

```bash
cd agn-server/agn-server
dart pub get
dart analyze                  # 期望 No issues found!
dart test                     # 期望 All tests passed!（1067 + 8 skip）
```

### 3.3 前端测试

```bash
cd agn-shell/agn-shell
flutter pub get
flutter analyze               # 期望 0 error / 0 warning（267 info 正常）
flutter test                  # 期望 All tests passed!（343/343）
```

### 3.4 构建 APK

```bash
cd agn-shell/agn-shell

# 修改 android/local.properties 指向你的 SDK
echo "sdk.dir=/path/to/android-sdk" > android/local.properties
echo "flutter.sdk=/path/to/flutter" >> android/local.properties

flutter build apk --release   # 产出 build/app/outputs/flutter-apk/app-release.apk
```

## 4. v1.4.34-dev 新增内容（相对 v1.4.33）

| 文件 | 改动 | 说明 |
|---|---|---|
| `agn-server/lib/tool_pkg_runtime.dart` | **新建 310 行** | ToolPkg 运行时：loader / Hook 注册 / Provider 注入 / 持久化 |
| `agn-server/lib/api_v1428.dart` | +43 行 | 3 个新 REST 端点：install / uninstall / runtime summary |
| `agn-shell/android/.../QuickJsRuntime.kt` | +7 行 | 预加载 libquickjs.so 修复 RPATH dlopen 失败 |

### QuickJS .so 加载问题

设备 logcat 显示：
```
Failed to load libagn_quickjs_jni: dlopen failed: library 
"/root/.codebuddy/artifact/.../libquickjs.so" not found
```
根因：`libquickjs.so` 编译时无 SONAME，CMake 以 IMPORTED 库链接时链接器把
IMPORTED_LOCATION 完整路径写进 `libagn_quickjs_jni.so` 的 DT_NEEDED。
修复（已入库 commit `71ad398`）：
- `CMakeLists.txt`：IMPORTED 目标加 `SONAME libquickjs.so` 属性
- `build_quickjs_groundwork.py`：交叉编译加 `-Wl,-soname,libquickjs.so`
- `QuickJsRuntime.kt` init：先 `System.loadLibrary("quickjs")` 预加载再加载 JNI 库

**构建后自检（必须）**：
```bash
readelf -d build产物路径/libagn_quickjs_jni.so | grep NEEDED
# 第一条必须是 libquickjs.so（不是任何绝对路径）
```
若仍是绝对路径，说明用了旧脚本产的 `libquickjs.so`（无 SONAME），需重跑
`tools/build_quickjs_groundwork.py` 重新生成后再链接。

### ToolPkg 运行时端点

```
POST /api/tool-pkgs/install     # 安装包（校验→注册工具→Hook→Provider）
DELETE /api/tool-pkgs/<name>    # 卸载包
GET /api/tool-pkgs/runtime      # 运行时摘要
```

## 5. 验证清单

| 项 | 方法 | 期望 |
|---|---|---|
| Rust | `cargo test --release` | 219/219 |
| 后端 | `dart test` | 1067 + 8 skip |
| 前端 | `flutter test` | 343/343 |
| AOT 冒烟 | `python3 tools/smoke_v1433.py` | 150/150 |
| ToolPkg | `curl POST /api/tool-pkgs/install` | ok:true |
| QuickJS | 装 APK 后 logcat `AGN-QuickJs` | `libquickjs.so pre-loaded` + `libagn_quickjs_jni.so loaded` |

## 6. CI 状态

GitLab CI 额度已用完（`ci_quota_exceeded`），无法通过 CI 构建 APK。请本地构建验证。

## 7. 永久排除项（不要做）

- 在线市场 / 在线商店 / 生态分发
- ~~TTS / STT 及一切发声~~：红线已于 2026-11-24 终局批示解除（v4 需求清单 12-A：全量移植、P0），实现归语音批。
- 虚拟形象（暂缓）
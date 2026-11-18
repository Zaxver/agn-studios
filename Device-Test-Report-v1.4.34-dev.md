# AGN Studios v1.4.34-dev 真机测试报告

- **测试时间**：2026-11-18 12:35 ~ 12:56
- **测试设备**：Xiaomi 21121119SC / Android 13 (API 33) / MIUI V140
- **测试 APK**：`agn-shell-v1.4.34-dev.apk`（release `v1.4.34-dev`，基于 main `bd1b6d6`）+ 本地 patchelf 修补
- **测试内容**：DEV-06 ToolPkg 运行时 + QuickJS RPATH 修复

---

## 一、APK 构建与修补说明

### 1. 构建者产物问题（已定位）
原 release APK 中 `libagn_quickjs_jni.so` 的 DT_NEEDED 硬编码了构建机绝对路径：
```
readelf -d libagn_quickjs_jni.so
NEEDED  /root/.codebuddy/artifact/2f8a7d30-.../jniLibs/arm64-v8a/libquickjs.so
```
这是构建机 NDK 链接期参数错误（CMake 以绝对路径链接），设备上必然 dlopen 失败。

### 2. 本地修补流程（测试用）
1. `patchelf --replace-needed '<绝对路径>' 'libquickjs.so'` 修复 DT_NEEDED
2. Python zipfile 以 **ZIP_STORED**（未压缩）方式重写 APK 全部条目（`extractNativeLibs=false` 要求）
3. `zipalign -p 4096` 页对齐
4. `apksigner` v2 签名（新 keystore `CN=AGN Fix`）

首次修补失败教训：`zip` 命令默认 Deflate 压缩 + `jarsigner` 仅 v1 签名 →
设备报 `INSTALL_FAILED_INVALID_APK: Failed to extract native libraries, res=-2`。
修复：Stored 存储 + zipalign -p + apksigner v2 后安装成功。

> ⚠️ **修复建议**：构建侧应在 CMakeLists.txt 修正链接路径
> （`target_link_libraries(agn_quickjs_jni quickjs)` 用 target 名而非绝对路径），
> 二进制修补仅是测试用过渡方案。

---

## 二、核心验证结果

### 1. QuickJS .so 加载 —— ✅ 真机验证通过

修补后每次冷启动 logcat：
```
11-18 12:55:48.177 I AGN-QuickJs: libquickjs.so pre-loaded
11-18 12:55:48.178 I AGN-QuickJs: libagn_quickjs_jni.so loaded
```
（对比修补前：`E AGN-QuickJs: Failed to load libagn_quickjs_jni: dlopen failed: library "/root/.codebuddy/..." not found`）

| 验证项 | 结果 |
|---|---|
| preload 逻辑（Kotlin 修复） | ✅ `libquickjs.so pre-loaded` |
| JNI 桥加载 | ✅ `libagn_quickjs_jni.so loaded` |
| 重启后仍稳定加载 | ✅ 多次 force-stop/start 验证一致 |

### 2. ToolPkg REST 端点 —— ✅ 真机验证通过

| 端点 | 操作 | 结果 |
|---|---|---|
| `GET /api/tool-pkgs/runtime` | 查询摘要 | ✅ `{"installed_count":0,...}` |
| `POST /api/tool-pkgs/install` | 安装（2 工具 + 1 hook，启用 1 个） | ✅ `tools_registered:1, tools_skipped:1, hooks_registered:1` |
| `GET /api/tool-pkgs/runtime` | 安装后查询 | ✅ `installed_count:1, tools_registered:1, hooks_active:1` |
| `DELETE /api/tool-pkgs/test-pkg` | 卸载 | ✅ `{"ok":true,"removed":1}` |
| `GET /api/tool-pkgs/runtime` | 卸载后查询 | ✅ 全部归零 |

行为符合设计：enabledTools 裁剪（hello_tool 被 skip）、hook 注册（pre）、
包记录含完整 manifest。注：install 持久化到 `config.extras.v1428.tool_pkgs_installed`
后随 uninstall 清空，重启后 runtime 归零（进程内存态设计，与交接文档一致）。

### 3. 后端健康 —— ✅
```
GET /api/health → {"ok":true,"service":"agn-server","version":"1.4.33"}
```
（versionName 保持 1.4.33 / versionCode 41，未升版本号）

### 4. 无障碍服务 —— ✅
重装清授权后，`settings put secure enabled_accessibility_services` 写入恢复：
```
Bound services: Service[label=AGN 无障碍, capabilities=33,
  eventTypes=[TYPE_VIEW_CLICKED, TYPE_WINDOW_STATE_CHANGED,
  TYPE_WINDOW_CONTENT_CHANGED, TYPE_VIEW_SCROLLED]]
Crashed services: {}
```

### 5. 原生接线 —— ✅
```
GET /api/native/wiring → code_wired_count:5
(a11y_automation / browser_agent / js_runtime / media_projection / overlay_window)
js_runtime methods: ["agn/quickjs.evalOneShot"]  ← QuickJS 通道已声明
```

---

## 三、发现的遗留问题（如实记录，非 DEV-06 范围）

### P0：OOBE 保存配置触发未捕获类型转换异常
真机 logcat 完整堆栈：
```
Unhandled Exception: type '_Map<dynamic, dynamic>' is not a subtype of
type 'Map<String, dynamic>' in type cast
#0  AgnApi.applyServerConfig (package:agn_app/services/agn_api.dart:680)
#1  AgnApi.patchConfig (package:agn_app/services/agn_api.dart:1747)
#2  _OobeScreenState._applyMode (package:agn_app/screens/oobe_screen.dart:237)
```
- 崩点：`final cfg = (_config['server'] ?? {}) as Map<String, dynamic>;`
- 根因：OOBE `_applyMode` 构造的 patch Map 为 `_Map<dynamic, dynamic>`，
  patchConfig 合并进 `_config` 后，`_config['server']` 拿到 dynamic map，强转崩溃
- 影响：**后端实际已成功启动**（isolate 在异常前已 ready），仅 UI 层异步异常 +
  「设置→后端」页保存时可能同样崩
- 修复建议：agn_api.dart:680 改用 `_cfgMap` 风格容错转换：
  `final cfg = _config['server'] is Map ? Map<String, dynamic>.from(_config['server']) : <String, dynamic>{};`
  （与 llm.dart:101 `_cfgMap` 同构）

### P1：RPATH 根因在构建侧未修
本次用二进制修补验证通过，但源码构建（CI 或他人本地）仍会产出坏 APK。
需修 CMakeLists.txt 链接参数。

---

## 四、结论

| 项 | 状态 |
|---|---|
| DEV-06 ToolPkg 运行时（install/uninstall/runtime 端点） | ✅ 真机验证通过 |
| DEV-06 QuickJS preload（Kotlin init 顺序） | ✅ 真机验证通过 |
| QuickJS JNI 实际加载（需 patchelf 修补 .so） | ✅ 真机验证通过（修补版） |
| 后端健康 / 无障碍 / 原生接线 | ✅ 复验通过 |
| OOBE patchConfig 类型崩溃 | ⚠️ 新发现 P0，待修 |
| 构建 CMake RPATH | ⚠️ 根因待修（P1） |

**v1.4.34-dev 核心目标（DEV-06）真机验证完成。** 两个遗留问题已定位根因并给出修复方案，可进入下一迭代。
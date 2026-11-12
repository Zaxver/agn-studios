# AGN · 待真机测试清单（v1.4.32）

> 用户指令：「先尝试，如实在不行就放着我稍后测试」。
> 本版已在构建环境把能真跑通的都真跑通了（见文末「已收口，无需真机」），
> 下面是**确实需要真机 / 用户授权 / 联网**才能验证或完成的部分。
> 每一项都标明**已做到哪一步**、**真机上怎么测**、**什么算失败**，不把
> 「代码写了但没验证」说成「已完成」。

## 0. 测试前准备

- 安装本版 APK：`agn-shell-v1.4.32.apk`（`versionCode=40 / versionName=1.4.32`，arm64 `libagn_core.so` 已打入）。
- Android 12+（API 31+）真机一台，开启 USB 调试；`adb logcat -s agn_dynamic_color` / `flutter` 观察日志。
- 后端随 APK 内嵌在 `127.0.0.1:11828`，本机 `curl http://127.0.0.1:11828/api/v1432/health` 可用。
- **局域网广播保持原状，请勿在测试中改动**（用户长期约束「广播局域网必须做但别修坏」）。
- 永久不做：在线市场 / 在线商店 / 生态分发 / 第三方扩展在线安装浏览；TTS/STT 及一切发声；虚拟形象暂缓。测试时不用管这些。

---

## T1 · Android 12+ 壁纸动态取色 —— 通道已编译，真机行为待测

**已做到**：
- `DynamicColorChannel.kt`：API 31+ 调用 `WallpaperManager.getWallpaperColors(FLAG_SYSTEM)` 读主/次/三级色，返回 `primary_hex`；取不到 / 低版本 / 抛异常一律 `available=false` + 原因，绝不伪造。注册在 `MainActivity.configureFlutterEngine` 的 try/catch 内，失败不影响主流程。
- `dynamic_color_service.dart`：MethodChannel 取 seed → 复用 v1.4.31 纯 Dart tonal palette 组装 M3 角色；取不到色如实回落静态 seed，`hct_exact=false`、`dynamic_from_wallpaper=false`。
- **已在构建环境验证**：Gradle/Kotlin 编译通过并打进 APK（90.1 MB）；Dart 单测 5/5（成功取色 / 失败回落 / 通道抛异常 / dark 透传 / 非法 seed）。

**真机怎么测**：
1. 装 APK，打开 App 进入设置/主题相关页面（目前 `DynamicColorService` 只提供 `resolve()`，**UI 尚未接线调用它**，所以需要先在调试入口触发一次 `resolve()` 并打印返回值；或直接用 adb shell 调 MethodChannel 不方便 —— 建议临时加一个调试按钮）。
2. 换一张主色明显的壁纸（如纯蓝 / 纯橙），再次触发 `resolve()`。
3. 观察返回 JSON：`dynamic_from_wallpaper` 应为 `true`，`seed` 应随壁纸变化，`seed_source=android.wallpaperColors`。

**预期**：两次不同壁纸返回不同 `seed`，且 `scheme.roles.primary` 随之变化。
**失败判定**：
- 始终 `available=false` + `reason=wallpaper_colors_null` → 该 ROM/OEM 未实现 WallpaperColors，属如实降级，不算崩溃，但需记录机型。
- 换壁纸后 `seed` 不变 → 需要补 `OnColorsChangedListener`（本版明确未注册）。
- App 崩溃 / 通道异常冒泡 → 失败，需回日志。
- UI 上主题没变属**预期**（UI 未接线），不算通道失败。

**如实边界**：本项是「平台通道 + 回落逻辑可编译验证」，**取色真机有效性与 UI 接线未完成**。

---

## T2 · WebView 真 OAuth 授权页 —— **本版未实现，需先决策再做**

**已做到**：
- v1.4.31：PKCE verifier/S256（RFC 7636 附录 B 向量）、授权 URL 构造、token 解析脱敏、账号状态机。
- v1.4.32：`oauth_exchange.dart` 真实 token 端点 POST（授权码 / refresh 两种 grant），本地真实 HTTP provider 端到端 9/9；REST `POST /api/v1432/oauth/token`、`/api/v1432/oauth/refresh`。**明文 token / client_secret 绝不回显**。

**还差什么（未做，不冒充）**：
- `webview_flutter`（pub 4.14.1）依赖与 WebView 授权页 UI：**本版没有引入**，因为无真机无法验证渲染/回调，且引入新依赖到 APK 有「别修坏」风险。
- 自定义 scheme / redirect URI 回调接收、state CSRF 校验与 verifier 的会话绑定、provider 差异适配。

**真机怎么测（等实现后）**：配一个真实 OAuth provider（或本地 mock 授权页），在 App 内打开 WebView 授权 → 登录 → 回调 → 后端用 verifier 换 token → 账号进入 `active`。
**失败判定**：token 明文出现在日志/接口返回、state 不匹配却放行、无网络时冒充成功 —— 均属必须修的失败。

---

## T3 · 浏览器 WebView 真渲染与 Agent 交互 —— **本版未实现**

**已做到**：v1.4.31 数据层（URL 规范化、HTML 静态元数据抽取、动作白名单校验）；本版未改动。
**还差什么**：WebView 真渲染、JS 注入执行、Agent 动作闭环（点击/滚动/抽取）、截图尺寸与桌面 viewport（Operit v1.12.2 修复清单里就有这几项）。
**真机怎么测（等实现后）**：打开一个测试页 → 下发 `validateBrowserAction` 允许的动作 → 观察真渲染结果与抽取内容一致；复杂页面/跨域/截图尺寸是重点。
**失败判定**：动作校验通过但页面无响应、把「静态解析成功」当成「真交互成功」—— 按 G7 属冒充。

---

## T4 · QuickJS-JNI 完整引擎 —— 地基已备，JNI 桥未接

**已做到（本版真实尝试结果）**：
- `git clone` quickjs-ng 被 GnuTLS TLS 中断，改用 codeload tarball 成功（891 KB）。
- `tools/build_quickjs_groundwork.py` 可复现：NDK 28.2.13676358 的 `aarch64-linux-android33-clang` 交叉编译核心 4 文件（`quickjs.c` / `libregexp.c` / `libunicode.c` / `dtoa.c`）→ **arm64 `libquickjs_arm64.so` 1,183,744 bytes**，`JS_NewRuntime` / `JS_NewContext` / `JS_Eval` / `JS_GetPropertyStr` / `JS_FreeContext` / `JS_FreeRuntime` 6 个 C API 全部导出。
- 同源码用 gcc 编 linux-x64 版，真实 C 程序调用 `JS_Eval("var a=6,b=7; a*b+1")` 得到 **43**，证明引擎真能跑，不只是符号齐全。
- 参照基线核对：Operit 主线的 `quickjs/` 模块 README 明确写「**还没有接到 app 模块**」，与 AGN 现状同类。

**还差什么（未做）**：JNI 桥（`JNI_OnLoad` / Java native 方法 / Kotlin Runtime 封装 / HostBridge）、`.so` 打进 `jniLibs`、Flutter MethodChannel 接线、JNI 线程模型与卡顿验证。**本版刻意不把 `.so` 打进 APK**（未接桥的二进制是死重量）。

**真机怎么测（等接线后）**：
1. 先跑 `python3 tools/build_quickjs_groundwork.py --ndk <你的NDK路径> --out-dir <目录>` 重新生成地基（脚本不依赖本项目其他代码）。
2. 把 `libquickjs_arm64.so` 放入 `android/app/src/main/jniLibs/arm64-v8a/`，接 JNI 桥后构建 APK，真机上执行一段 JS 并取回结果。
3. 压测：连续 100 次求值、超时脚本中断、异常不崩、内存不涨。

**失败判定**：求值结果与 linux 版不一致、JNI 线程卡 UI、脚本无超时保护 —— 均需修。

---

## T5 · 18 项系统级真执行 —— 需真机 + 用户授权，本版未动

v1.4.29 已交付诚实能力矩阵（状态仅 `primitive_ready / skeleton / needs_permission / needs_device`，`implemented_on_device` 恒为 **0**）。本版**未改动**该矩阵与 Kotlin `NativeCapabilities.kt` 探测逻辑（「别修坏」）。

| 组 | 项 | 真机测试要点 |
|---|---|---|
| 权限类 | 无障碍点击、MediaProjection 截帧、悬浮窗、前台服务、Shizuku/Dhizuku ADB、SAF | 逐项在系统设置里授权后触发，核对 `canDrawOverlays` / `isIgnoringBatteryOptimizations` / 无障碍服务启用状态返回值与真机一致；**拒绝授权时必须如实失败** |
| 算力/运行时 | proot Ubuntu rootfs、本地 GGUF/MNN 推理、PTY 多会话、QuickJS-JNI | 真执行命令 / 加载小模型 / 多会话并发；核对 Rust 原语 `would_execute=false` 与真执行开关分离 |
| 设备/工具 | 蓝牙族、Tasker、小组件、MCP stdio（Android 无 node/python）、可视化工作流 UI 执行引擎 | 逐项验证；MCP stdio 在 Android 上应给出明确「请改用远程 SSE」提示而非假装可用 |

**通用失败判定**：任何一项在**未授权**时返回「已成功执行」即属严重缺陷（正是 Operit v1.12.2 修复过的「把已连通误判为能力已验证」）。测试请重点打这一类。

---

## 已收口，无需真机（本版真跑通，勿再列入待测）

| 项 | 验证方式 | 结果 |
|---|---|---|
| 真实 SSH/SFTP 传输 | 真实 OpenSSH `sshd` + `dartssh2` 公钥认证，exec 拿 exit code，SFTP 写/读/stat/list/rename/remove | 集成测试 **7/7**；AOT 冒烟 REST 接线 + 降级 142/142 |
| OAuth token 端点真交换 | 真实 `HttpClient` POST 本地真实 HTTP provider（授权码 / refresh） | 单测 **9/9**；AOT 冒烟真交换 + 降级通过 |
| 路径穿越防护 | `../../etc/passwd` 曾真的读到系统文件 → 补 `sshPathWithinRoot` + realpath 二次校验 | 单测 + 集成测试均拒绝，回归已钉死 |
| QuickJS 引擎可用性 | NDK 交叉编译 + linux 版真实 C 调用 `JS_Eval` | arm64 符号齐全 / 求值 43 |
| C6 参照基线 | GitHub API 只读查询 Operit v1.12.2 / main `7a39941bad80` / Operit 2 | 见 `AGN-C6-Operit-当前版复比.md` |

> **一句话**：能离线真验证的都真跑完了；剩下这些是**真的要你在真机上按上面步骤测**，
> 其中 T2 / T3 连实现都还没做（本版尝试后如实放下），T1 / T4 是「代码已备、行为待测」。

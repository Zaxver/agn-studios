# AGN · 待真机测试清单（v1.4.33 · Function 阶段口径同步）

> 用户指令沿革：「先尝试，如实在不行就放着我稍后测试」→「我写了很多代码且推送了……
> 根据报告最大程度完成/修复」。
> **本版按 GitLab 远端 main 最新源码 + 两份再次分析报告重新核过口径**：
> v1.4.32 时 T2 / T3 写的「本版未实现」、T4 写的「JNI 桥未接」、T5 写的
> 「`implemented_on_device` 恒为 0」**均已过时**。原生通道、WebView 页面、
> QuickJS JNI 代码与 Dart 侧接线在 v1.4.33 已闭环（见下），下面每一项都标明
> **代码已做到哪一步**、**真机上怎么测**、**什么算失败**，不把「代码写了但没在真机
> 验证」说成「真机能力已完成」。

## 0. 测试前准备

- 安装本版 APK（arm64 `libagn_core.so` 与 `libquickjs.so` 均在 `jniLibs/arm64-v8a`）。
- Android 12+（API 31+）真机一台，开启 USB 调试；`adb logcat -s agn_dynamic_color` / `flutter` 观察日志。
- 后端随 APK 内嵌在 `127.0.0.1:11828`，本机 `curl http://127.0.0.1:11828/api/v1432/health` 可用。
- **局域网广播保持原状，请勿在测试中改动**（用户长期约束「广播局域网必须做但别修坏」）。
- 永久不做：在线市场 / 在线商店 / 生态分发 / 第三方扩展在线安装浏览；虚拟形象暂缓。语音能力（TTS/STT 及一切发声）红线已于 2026-11-24 终局批示解除（v4 需求清单 12-A：全量移植、P0），实现归语音批，测试时不用管。

---

## T1 · Android 12+ 壁纸动态取色 —— 通道已编译，真机行为待测

**已做到**：
- `DynamicColorChannel.kt`：API 31+ 调用 `WallpaperManager.getWallpaperColors(FLAG_SYSTEM)` 读主/次/三级色，返回 `primary_hex`；取不到 / 低版本 / 抛异常一律 `available=false` + 原因，绝不伪造。注册在 `MainActivity.configureFlutterEngine` 的 try/catch 内，失败不影响主流程。
- `dynamic_color_service.dart`：MethodChannel 取 seed → 复用 v1.4.31 纯 Dart tonal palette 组装 M3 角色；取不到色如实回落静态 seed，`hct_exact=false`、`dynamic_from_wallpaper=false`。
- **已在构建环境验证**：Gradle/Kotlin 编译通过并打进 APK；Dart 单测 5/5（成功取色 / 失败回落 / 通道抛异常 / dark 透传 / 非法 seed）。

**真机怎么测**：
1. 装 APK，打开 App 进入设置/主题相关页面（目前 `DynamicColorService` 只提供 `resolve()`，**UI 尚未接线调用它**，所以需要先在调试入口触发一次 `resolve()` 并打印返回值；建议临时加一个调试按钮）。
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

## T2 · WebView 真 OAuth 授权页 —— **代码链路已闭环，待真机验证**

> v1.4.32 旧口径「本版未实现，需先决策再做」已作废。

**已做到（v1.4.33 现状）**：
- `webview_screens.dart` 的 `OAuthAuthorizeScreen`：`webview_flutter` 真 WebView 授权页、PKCE verifier/S256、授权 URL 构造、回调接收与 state 校验、token 端点真交换（`POST /api/v1432/oauth/token`、`/refresh`）。**明文 token / client_secret 绝不回显**。
- `oauth_exchange.dart`：真实 `HttpClient` POST 本地真实 HTTP provider（授权码 / refresh 两种 grant），v1.4.32 端到端 9/9。
- **本轮 P0-4 补齐最后一公里**：新增进程内存态 `OAuthTokenVault`（明文只在内存，不写盘 / 不回显 / 不落日志）；`ApiV1432` token/refresh 成功时写入 vault，新增 `/api/v1432/oauth/status`、`/revoke`；`LlmService._effectiveApiKey()` 让主循环构造上游 `Authorization` 时**优先取 active token、过期真 refresh、失败回落 Key 池**。补 `v1433_oauth_loop_test.dart` 真 HTTP 20/20。

**还差什么（真机 / 联网，不冒充）**：
- 真实第三方 OAuth provider 的授权页渲染、redirect URI / 自定义 scheme 回调、state CSRF 与 verifier 的会话绑定在真机 + 真实服务商上未验证。
- provider 差异适配（各家 authorize/token 参数、scope、PKCE 强制程度）。

**真机怎么测**：配一个真实 OAuth provider（或本地 mock 授权页），在 App 内打开 WebView 授权 → 登录 → 回调 → 后端用 verifier 换 token → 在模型请求里核对 `Authorization: Bearer <active token>`。
**失败判定**：token 明文出现在日志/接口返回、state 不匹配却放行、无网络时冒充成功 —— 均属必须修的失败。

---

## T3 · 浏览器 WebView 真渲染与 Agent 交互 —— **已实现并接线，待真机验证**

> v1.4.32 旧口径「本版未实现」已作废。

**已做到（v1.4.33 现状）**：
- `BrowserAgentScreen`：真 `WebViewController`（导航 / `runJavaScript` / `runJavaScriptReturningResult` / 抽取正文），页面动作先过 `/api/browser/url`、`/api/browser/action`、`/api/browser/metadata` 服务端校验再真执行（`BrowserActionExecutor`，14/14 离线单测）。
- **本轮 P0-5 补齐 Agent 侧最后一公里**：新增 `browser_*` 5 个 Agent 工具（`browser_navigate` / `click` / `scroll` / `extract` / `screenshot`）并进入 `_toolSchemas()` 与 `_runTool()`；`browserBridgeRegistry` 注册活跃 WebView 页；`BridgeDispatcher` 把 WS bridge 分到 `device` / `browser` / `system` 三条路由，`main_screen._handleBridge()` 已切换（`bridge_dispatch_test.dart` + `device_tool_router_test.dart` 32/32、`browser_action_executor_test.dart` 14/14、后端 `v1433_device_tools_test.dart` 9/9）。
- 未知工具与既有 `tap/swipe/press_key` 失败逐字回落旧 `SystemChannel.bridge()` su 链路（「别修坏」）。

**如实边界（不伪造）**：`browser_screenshot` 当前 WebView 平台**未提供可靠截图通道**，工具明确返回 `success:false` + 说明「请在设备上使用系统截图」，绝不把静态解析当成真截图成功。复杂页面 / 跨域 / 桌面 viewport / 真渲染一致性仍待真机。

**真机怎么测**：打开一个测试页 → 由 Agent 下发 `browser_navigate` / `browser_click` / `browser_extract` → 观察真渲染结果与抽取内容一致；复杂页面、跨域、截图尺寸是重点。
**失败判定**：动作校验通过但页面无响应、把「静态解析成功」当成「真交互成功」—— 按 G7 属冒充。

---

## T4 · QuickJS-JNI 引擎 —— **JNI 桥与 Dart 通道已接，运行时真加载待真机**

> v1.4.32 旧口径「地基已备，JNI 桥未接 / 刻意不把 `.so` 打进 APK」已作废。

**已做到（v1.4.33 现状）**：
- `QuickJsRuntime.kt`、`quickjs_jni.c`、`quickjs.h`、`libquickjs.so`（`android/app/src/main/jniLibs/arm64-v8a/`，**已随 APK 打包**）均已就位；`AgnAccessibilityService.kt` / `ScreenCaptureChannel.kt` / `OverlayChannel.kt` 同样已挂载在 `MainActivity`。
- v1.4.32 地基可复现：NDK 28 交叉编译 arm64 `.so`（6 个 `JS_*` C API 导出）+ linux 版真实 C 调用 `JS_Eval("var a=6,b=7; a*b+1")` 得到 **43**。
- **本轮 P0-2/P0-3 补齐 Dart 侧最后一公里**：`DeviceToolRouter` 把 `js_eval` 路由到 `agn/quickjs` 通道，`device_tool_schemas.dart` 把 `js_eval` 注册为 Agent 可声明工具，`llm.dart._toolSchemas()` / `_runTool()` 真下发，`BridgeDispatcher` 分发。离线回归覆盖路由、参数透传、通道异常如实降级。

**还差什么（真机 / 授权，不冒充）**：`.so` 在真机上的 `System.loadLibrary` 真加载、JNI 桥 `JNI_OnLoad` / native 方法真求值、JNI 线程模型与卡顿、超时脚本中断、内存不涨。**本轮只验证纯 Dart 路由与工具声明，未冒充引擎真执行**（对应报告 P1-11 边界）。

**真机怎么测**：
1. 装 APK，触发 `js_eval`（或 Agent 调用 `js_eval`）执行一段 JS 并取回结果，核对与 linux 版一致。
2. 压测：连续 100 次求值、超时脚本中断、异常不崩、内存不涨。

**失败判定**：求值结果与 linux 版不一致、JNI 线程卡 UI、脚本无超时保护、加载失败却返回「已执行」—— 均需修。

---

## T5 · 18 项系统级真执行 —— 需真机 + 用户授权；矩阵已改为「代码接线 + 真机证据回填」

> v1.4.32 旧口径「`implemented_on_device` 恒为 0，本版未改动该矩阵」已作废。

**本轮 P0-1 做了什么（保留诚实原则）**：
- `native_capabilities.dart` 不再把 `implemented_on_device` **写死为 0**，改为「默认 0 + 真机证据 `DeviceImplementationLedger` 回填」：只有登记了合法真机证据来源才计数，`server_verified:false` / `static_status_changed:false`，**静态状态不变、不冒充完成**。
- 新增 `kCodeWiredCapabilities` 5 项代码接线清单（a11y / media_projection / overlay / js_runtime / browser_agent）与 `kCodeWiredMethods`；`a11y_automation` / `media_projection` / `js_runtime` 依据真实通道方法从 `primitive_ready`/`needsDevice` 诚实升级为 `skeleton`；`browser_agent` / `overlay_window` notes 改为代码接线事实但 `needsDevice` 仍 `true`。
- `api_v1429.dart` 新增 `/api/native/wiring`（只给代码接线事实）、`/api/native/evidence`（登记真机证据）、`/api/native/evidence/revoke`；health 的 `implemented_on_device` 改从 `capabilitySummary()` 读取。旧 37 条 + 新 16 条矩阵测试合计 53/53。
- 4 种诚实状态（`primitive_ready / skeleton / needs_permission / needs_device`）、`needsDevice=true`、免责声明、`validateProbeResult` 降级护栏**全部保留**。

| 组 | 项 | 真机测试要点 |
|---|---|---|
| 权限类 | 无障碍点击、MediaProjection 截帧、悬浮窗、前台服务、Shizuku/Dhizuku ADB、SAF | 逐项在系统设置里授权后触发，核对 `canDrawOverlays` / `isIgnoringBatteryOptimizations` / 无障碍服务启用状态返回值与真机一致；**拒绝授权时必须如实失败** |
| 算力/运行时 | proot Ubuntu rootfs、本地 GGUF/MNN 推理、PTY 多会话、QuickJS-JNI | 真执行命令 / 加载小模型 / 多会话并发；核对 Rust 原语 `would_execute=false` 与真执行开关分离 |
| 设备/工具 | 蓝牙族、Tasker、小组件、MCP stdio（Android 无 node/python）、可视化工作流 UI 执行引擎 | 逐项验证；MCP stdio 在 Android 上应给出明确「请改用远程 SSE」提示而非假装可用 |

**通用失败判定**：任何一项在**未授权**时返回「已成功执行」即属严重缺陷（正是 Operit v1.12.2 修复过的「把已连通误判为能力已验证」）。测试请重点打这一类；真机证据登记后 `implemented_on_device` 才允许 > 0。

---

## 已收口，无需真机（离线真验证，勿再列入待测）

| 项 | 验证方式 | 结果 |
|---|---|---|
| 真实 SSH/SFTP 传输 | 真实 OpenSSH `sshd` + `dartssh2` 公钥认证，exec 拿 exit code，SFTP 写/读/stat/list/rename/remove | 集成测试 7/7；AOT 冒烟 REST 接线 + 降级 142/142 |
| OAuth token 端点真交换 + 账号闭环 | 真实 `HttpClient` POST 本地真实 HTTP provider（授权码 / refresh）+ `LlmService` 真上游 `Authorization` 取 vault | v1.4.32 9/9 + **v1.4.33 `v1433_oauth_loop_test.dart` 20/20** |
| 路径穿越防护 | `../../etc/passwd` 曾真的读到系统文件 → 补 `sshPathWithinRoot` + realpath 二次校验 | 单测 + 集成测试均拒绝，回归已钉死 |
| QuickJS 引擎可用性（linux 侧） | NDK 交叉编译 + linux 版真实 C 调用 `JS_Eval` | arm64 符号齐全 / 求值 43 |
| C6 参照基线 | GitHub API 只读查询 Operit v1.12.2 / main / Operit 2 | 见 `AGN-C6-Operit-当前版复比.md` |
| **P0 六项接线断点** | 5 个 Kotlin 通道接进 Dart、13 个新工具注册、能力矩阵契约、OAuth 闭环、浏览器 Agent 闭环 | 后端 `v1433_device_tools_test.dart` 9/9、`capability_wiring_test.dart` 16/16；前端路由/桥接 32/32、浏览器执行器 14/14 |
| **P1 深度（纯代码层）** | 四协议多轮工具映射 58/58、子 Agent 真循环 11/11、群聊真生成发言 8/8、Skills frontmatter 真消费 18/18、搜索升级 26/26 | 后端全量 `dart test` **1067 +8 skip**；前端 `flutter test` 全通过 |
| **边界** | QuickJS `.so` 运行时真加载 / ToolPkg 真机加载 / 浏览器截图通道 | **如实留待真机，未冒充完成** |

> **一句话**：T2 / T3 / T4 的「未实现 / JNI 桥未接」已随用户新推代码与本轮接线**闭环为「代码已实现、待真机验证」**；
> T5 的矩阵已从「写死 0」升级为「代码接线事实 + 真机证据回填」，但**静态状态不改、未登记证据即未验证**。
> 真机上要测的是**渲染 / 授权 / JNI 加载 / 系统级真执行**，不是「代码在不在」。

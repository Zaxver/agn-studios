# Function 阶段任务分析：纯代码 vs 需要实机

> **基线**：`main@5922e1b`（v1.4.32+40）
> **分析日期**：2026-11-15
> **结论**：P0 全部 6 项 + P1 大部分（7~10、12）**纯代码即可完成**，无需实机操作。

---

## ✅ 纯代码就能做（不碰真机）

### P0-1 · 改能力矩阵契约

**文件**：`agn-server/agn-server/lib/native_capabilities.dart`

**现状**：
- `:323` `'implemented_on_device': 0` 写死
- `:374` `return capabilitySummary()['implemented_on_device'] == 0;` 断言强制为 0
- `:306` 注释「恒为 0（契约 §四 / G7）」

**要做**：
1. 去掉 `implemented_on_device` 写死 0，改为按 Kotlin 探测/真执行回填
2. 删除 `:374` 的断言
3. 4 项原生能力状态升级（`a11y_automation`/`media_projection`/`overlay_window`/`js_runtime`）

**为什么不需要实机**：改 Dart 常量和断言逻辑，纯代码。

---

### P0-2 · 5 个原生通道接进 Dart

**文件**：`agn-shell/agn-shell/lib/services/native_channel.dart`（现 93 行，只有 `agn/native`）

**现状**：
- Kotlin 侧已注册 5 个 MethodChannel：`agn/a11y`、`agn/screen_capture`、`agn/overlay`、`agn/quickjs`、`agn/native`
- Dart 侧只有 `agn/native` 的封装（`probeAll`/`openAccessibilitySettings` 等）
- `agn/a11y`、`agn/screen_capture`、`agn/overlay`、`agn/quickjs` 在 lib 目录下**全库零命中**

**要做**：
给 `NativeChannel` 类（或新建文件）加方法：
- `agn/a11y`：`getFlatTree()`、`clickAt(x,y)`、`clickByText(text)`、`performScroll(direction)`、`globalAction(action)`、`gestureClick(x,y)`、`gestureSwipe(x1,y1,x2,y2)`、`isConnected()`
- `agn/screen_capture`：`requestPermission()`、`isPermissionGranted()`、`captureScreen()` → base64 PNG、`captureScreenRaw()` → base64 RGBA、`stop()`
- `agn/overlay`：`isShowing()`、`canDrawOverlays()`、`show(text)`、`update(text)`、`dismiss()`
- `agn/quickjs`：`create()`、`eval(code)`、`destroy()`

每个方法用 `_safe` 兜底（MissingPluginException → null/false），风格与现有 `agn/native` 一致。

**为什么不需要实机**：只是新建 Dart 方法调用 `MethodChannel('agn/a11y').invokeMethod(...)`，Kotlin 侧已注册好了。

---

### P0-3 · 设备工具改走无障碍优先

**文件**：`agn-server/agn-server/lib/llm.dart`（`_runTool` 方法 `:2470` 附近）+ `agn-shell/agn-shell/android/app/src/main/kotlin/.../MainActivity.kt`（`:444~466`）

**现状**：
```dart
// llm.dart:2478
const bridged = {
  'press_key': 'press_key',
  'input_text': 'input_text',
  'tap': 'tap',
  'swipe': 'swipe',
};
// → _bridgeTool → MainActivity.bridgeTool → runSuCommand("input tap ...")
// 无 root 即失效
```

**要做**：
1. `tap`/`swipe`/`input_text`/`press_key`：优先调 `agn/a11y` 的 `gestureClick`/`gestureSwipe`/`clickAt`/`globalAction`，失败才回退 `su input`
2. 新增工具并注册进 `_toolSchemas()` 和 `_runTool()`：
   - `screenshot`：调 `agn/screen_capture` 的 `captureScreen()`
   - `ui_tree_dump`：调 `agn/a11y` 的 `getFlatTree()`
   - `ui_click_text`：调 `agn/a11y` 的 `clickByText(text)`
   - `overlay_show`/`overlay_hide`/`overlay_update`：调 `agn/overlay`
   - `js_eval`：调 `agn/quickjs` 的 `eval(code)`

3. 注意 `llm.dart` 是后端文件（`agn-server/agn-server/lib/llm.dart`），`_bridgeTool` 走的是 HTTP → Flutter MethodChannel。新工具如果调原生通道，需要确认桥接路径：
   - 方案 A：后端 `_runTool` 新增 case → 通过 HTTP API 调 Flutter → Flutter 调 MethodChannel
   - 方案 B：直接在 Flutter 端 `MainActivity.bridgeTool` 里加 case（已有 `tap`/`swipe` 等 case 在这里）

**为什么不需要实机**：改 switch case 和工具 schema 声明，纯逻辑改写。

---

### P0-4 · OAuth 闭环

**文件**：`agn-shell/agn-shell/lib/screens/settings_screen.dart`（`:235` 已挂 `OAuthAuthorizeScreen`）、`agn-server/agn-server/lib/llm.dart`、`agn-server/agn-server/lib/gateway.dart`

**现状**：
- `OAuthAuthorizeScreen`（`webview_screens.dart`）已实现 PKCE + WebView 授权 + 取 code + 调 `/api/v1432/oauth/token`
- `account_workspace.dart`(662 行) 已实现 token 状态机
- **但**：`llm.dart` 和 `gateway.dart` 全文零命中 `oauth`/`access_token`/`OAuthAccount`
- 上游请求的 `Authorization: Bearer` 仍只取自 `store.keys`

**要做**：
1. 在 `llm.dart` 发上游请求前（约 `:1226` 附近），检查该 provider 是否有绑定的 OAuth account
2. 如有 active token，用 `account_workspace` 的 token 替换 `Authorization` header（OpenAI 用 `Bearer`，Anthropic 用 `x-api-key`）
3. token 过期时自动 refresh
4. 给 `OAuthAuthorizeScreen` 在设置页加可见入口（目前 `:235` 已有挂载但可能不在可见列表中——需检查）

**为什么不需要实机**：改 Dart 请求构造逻辑，纯接线。

---

### P0-5 · 浏览器 Agent 打通

**文件**：`agn-shell/agn-shell/lib/screens/webview_screens.dart`（`BrowserAgentScreen` 已 395 行）、`agn-server/agn-server/lib/api_v1431.dart`、`agn-server/agn-server/lib/llm.dart`

**现状**：
- `BrowserAgentScreen` 已有真 `WebViewWidget` + `NavigationDelegate` + `runJavaScriptReturningResult` + 点击/滚动/抽取
- `api_v1431.dart` 有 3 条 REST（`normalizeAgentUrl`/`extractPageMetadata`/`validateBrowserAction`）——纯字符串处理
- 页面**不调用** `/api/browser/*`（全 lib 零命中）
- 66 个 Agent 工具里无任何 `browser_*`

**要做**：
1. `webview_screens.dart` 的动作改为走 `/api/browser/*` 校验
2. 在 `llm.dart` 的 `_toolSchemas()` 注册：`browser_navigate`、`browser_click`、`browser_scroll`、`browser_extract`、`browser_screenshot`
3. 在 `_runTool()` 加对应 case

**为什么不需要实机**：改 Dart 页面调用 + 注册工具 schema，纯代码。

---

### P0-6 · 文档口径同步

**文件**：`docs/AGN-待真机测试清单.md` 等 4 份

**要做**：
- T2/T3 改「已实现，待真机验证」
- T4 改「JNI 桥已备，Dart 入口待接」
- T5 按矩阵回填
- C6 复比 / 交接说明 / 路线清单 §11 同步

**为什么不需要实机**：改 markdown。

---

### P1-7 · 四协议补工具结果映射

**文件**：`agn-server/agn-server/lib/provider_spec.dart:118~210`、`agn-server/agn-server/lib/upstream_adapter.dart`(123 行)

**现状**：
| 协议 | 工具结果回传 | 多模态 |
|---|---|---|
| OpenAI Chat | ✅ 正常 | ✅ `image_url` |
| Responses | ❌ `role:'tool'` 塞进 `input`，无 `function_call_output` | ⚠️ `input_image` 有但工具项丢 |
| Anthropic | ❌ `role:'tool'` 被直接丢弃，无 `tool_result` block | ❌ 透传 OpenAI `image_url` → 400 |
| Gemini | ❌ 整个 case 没有 `body['tools']` | ❌ `parts` 只有 text，图片丢弃 |

**要做**：
- Responses：补 `function_call_output` + `previous_response_id`
- Anthropic：补 `tool_result`/`image` block + `thinking`/`cache_control`；消息循环接收 `role:'tool'`
- Gemini：补 `tools:[{functionDeclarations}]` + `functionResponse` + `inlineData` + `systemInstruction`

**为什么不需要实机**：改 body 构造和 SSE 解码逻辑，纯协议代码。

---

### P1-8 · 子 Agent 真循环

**文件**：`agn-server/agn-server/lib/llm.dart:2221~2290`、`agn-server/agn-server/lib/sub_agent.dart`(376 行)

**现状**：`_delegateAgent` = 校验 → 隔离消息 → `await _callUpstreamOnce(messages, 4096)` → 合并。单次补全，无工具循环。

**要做**：复用主循环（带工具集 + depth + 取消），替换 `_callUpstreamOnce`。`allowed_tools` 执行时真裁剪，`maxDepth=3` 真递归。

**为什么不需要实机**：纯逻辑重构。

---

### P1-9 · 群聊真生成发言

**文件**：`agn-server/agn-server/lib/api_v1430.dart:258~308`、`agn-server/agn-server/lib/group_chat.dart`(161 行)

**现状**：`/turn` 只返回 `next_speaker` 和调度信息，不生成发言。

**要做**：`/turn` 调上游（按 persona 的 system prompt），生成发言，写回独立 history，@ 触发指定角色。

**为什么不需要实机**：改 REST handler，纯代码。

---

### P1-10 · Skills 本地协议补深度

**文件**：`agn-server/agn-server/lib/skill_md.dart`(194 行)、`agn-server/agn-server/lib/skill_repo.dart:169~193`、`agn-server/agn-server/lib/llm.dart:2928~2940`

**现状**：`load_skill` 返回 SKILL.md 正文文本字符串。`allowed-tools` 解析了无人消费。

**要做**：`allowed-tools` 执行时裁剪工具集；`scripts/` 执行（可用已备 QuickJS）；角色绑定；渐进加载真工具。

**为什么不需要实机**：纯 Dart 代码改动。（`scripts/` 执行调 QuickJS 是 P1-11 的实机项，但协议层裁剪和绑定不需要）

---

### P1-12 · 搜索升级

**文件**：`agn-server/agn-server/lib/search_providers.dart:11`、`agn-server/agn-server/lib/web_scraper.dart`(98 行)、`agn-server/agn-server/lib/research_kit.dart:72,289`

**现状**：8 家搜索（ddg/bing/custom 仍 HTML 正则）；深度搜索默认不联网；记忆抽取用 `RegExp`。

**要做**：补 API 型搜索服务；深度搜索改 LLM 驱动多轮 + 引用标注。

**为什么不需要实机**：纯代码。

---

## ⚠️ 纯代码写完后需要实机验证

这些任务**写代码不需要实机**，但**写完后的端到端验证需要真机**：

| 任务 | 代码已完成 | 实机验证内容 |
|---|---|---|
| P0-2/3 无障碍通道 | Dart 封装 + 工具注册写好即提交 | 无障碍点击真执行、截屏出图、悬浮窗显示 |
| P0-4 OAuth | 接线写好即提交 | WebView 授权流程跑通 + 模型请求带 token |
| P0-5 浏览器 Agent | 工具注册写好即提交 | Agent 调 `browser_navigate` 等真执行 |
| P1-7 四协议 | 协议适配写好即提交 | 配对应协议 API Key 测试多轮工具调用 |

---

## ❌ 必须实机才能做的

| 任务 | 原因 |
|---|---|
| **P1-11 · ToolPkg 运行时用 QuickJS 跑本地包** | QuickJS JNI 需要 `.so` 库加载（`System.loadLibrary("agn_quickjs_jni")`），只能在真机环境执行和验证 |

---

## 任务量估算

| 分组 | 项数 | 改动文件数 | 预计代码量 | 需要实机 |
|---|---|---|---|---|
| P0（接线与口径） | 6 项 | ~10 个 Dart + 4 个 MD | ~500~800 行 | 写不需要 |
| P1-7（四协议） | 1 项 | 2 个 Dart | ~300~500 行 | 写不需要 |
| P1-8~10（Agent 深度） | 3 项 | ~6 个 Dart | ~400~600 行 | 写不需要 |
| P1-12（搜索升级） | 1 项 | 3 个 Dart | ~200~300 行 | 写不需要 |
| P1-11（QuickJS） | 1 项 | 多文件 | ~300 行 | **需要实机** |

---

## 已完成的基础（不要重复做）

以下代码已经存在且经过 CI + 真机验证，接手者只需在上层接线：

| 已有资产 | 位置 | 验证状态 |
|---|---|---|
| `AgnAccessibilityService.kt` 344 行 | `android/app/src/main/kotlin/.../` | ✅ CI 通过 + 真机 Bound + capabilities=33 |
| `ScreenCaptureChannel.kt` 300 行 | 同上 | ✅ CI 通过 |
| `OverlayChannel.kt` 145 行 | 同上 | ✅ CI 通过 |
| `QuickJsRuntime.kt` 102 行 + `quickjs_jni.c` 439 行 + `.so` | 同上 + jniLibs | ✅ CI 通过 |
| `accessibility_service_config.xml` | `android/app/src/main/res/xml/` | ✅ 真机验证 |
| `AndroidManifest.xml` 已声明 service + permission | `android/app/src/main/` | ✅ 真机验证 |
| `MainActivity.kt` 已注册 5 个 MethodChannel | 同上 | ✅ CI 通过 |
| `NativeChannel.dart`（`agn/native` 封装，93 行） | `lib/services/` | ✅ 已有 |
| 商汤修复 + 空提供商提示 | `api_keys_screen.dart` | ✅ CI + 真机验证 |
| 自动获取模型按钮 | `settings_screen.dart` | ✅ CI + 真机验证（拉到 8 个模型） |

---

## CI 构建信息

- **仓库**：`https://gitlab.com/tshe3806/agn-studios.git`（project id `87869674`，分支 `main`）
- **构建耗时**：稳定在 690~730 秒
- **编译阶段**：约 6~7 分钟出现，超过 8 分钟仍在跑即说明编译已通过
- **artifacts 下载**：需用 `curl -sL --retry 10 --retry-delay 5 --retry-max-time 600` 或 `wget -q` 后台下载，前台 15 秒超时会截断
- **签名**：当前 debug 签名，未配 release keystore
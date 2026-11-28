# AGN Studios · Latest Check

> **阶段**：Start → Write → **Function（You are here）** → DEBUG → Theme → complete
> **核验日期**：2026-11-15　**基线**：`main@5922e1b`（v1.4.32+40，26 tag）
> **参照**：Operit `1.12.2+2 / 7a39941`、RikkaHub `master / 90ef90b`（均为本次重新拉取的最新版）

**这份文件是给接手者看的「最新检查结论 + Function 阶段开工单」。** 内容来自对三仓**全量源码**的逐文件核验，不是文档自述的转述。

---

## 0. 阅读须知（请务必先读）

1. **不要采信 `docs/` 里的「已完成 / ✅」自述**。本轮所有结论都回查了源码行号；已经发现多处「文档说完成，代码只有薄封装」以及反过来「文档说未实现，代码其实已写好」。
2. **严格区分五个层次**：配置层 / 数据层 / 真接线 / 真执行 / 真渲染。「有个 REST 端点」「有个数据结构」「有个 UI 页」都不等于能力可用。
3. **本轮的核心判断不是「缺功能名」**。AGN 现在有 **75,790 行 Dart + 7,315 行 Rust + 1,907 行 Kotlin**，后端 65 个 lib，功能名几乎覆盖了两个参照客户端。真实缺口是 **「最后一公里接线断点 + 11 处薄封装」**。
4. **先做 §5 的 P0，不要先写新功能**。P0 六项改动小、收益最大，且都是把**已经写好的代码**接起来。

---

## 1. 基线快照

| 项目 | 版本 / HEAD | 规模 | 备注 |
|---|---|---|---|
| **AGN**（本仓，private） | v1.4.32+40 `5922e1b` | Dart 75,790 / Rust 7,315 / Kotlin 1,907 / C 439 行；后端 lib 65 个 dart、前端 39 个 dart | 相比 v1.4.26 +23,495 行、48 次提交 |
| Operit | 1.12.2+2 `7a39941` | Kotlin 499,277 行；169 个工具实现文件 | 多模块 + quickjs/llm/terminal/web-chat |
| RikkaHub | master `90ef90b` | Kotlin 178,140 行；17 模块 | 新增 `web-ui` / `tools` / `mediagen` / `oauth` / `workspace` / `terminal` / `speech`；搜索 21 家 |

**路线边界已变**（见 `docs/AGN-路线转向-完整待办清单.md` §0）：11-10 拍板「必须 rust + flutter」「完全模仿 Operit」「可转向原生 Agent 平台」，原 B 类 10 项由「不实施」解禁为「要做」。
**仍永久排除**：Skill/插件**在线**市场与生态分发（G8）、虚拟形象（暂缓）、独立 React Web 工程（由 WebUI v2 替代）、广播局域网现状、Key 加密强度。见 §6。
> **2026-11-24 终局批示（v4 需求清单十章修正记录，本文件同步）**：**语音能力全量移植，不再列为排除项**（升格 12-A，P0）；原「TTS/STT 及一切发声（G3 完全静音）」口径作废。实现归语音批。

---

## 2. 【最高优先级】真能力已写好，但链路是断的 🔴

这是本轮最重要的发现：实机上写的原生能力都是**真实现且已在 `MainActivity.kt:31-44` 挂载**，但 Dart 侧零调用、后端能力矩阵不承认、文档还写「未实现」、Agent 一个工具都用不到。

| 实机已写（源码证据） | 后端矩阵 | Dart 调用 | Agent 可用 | 文档自述 |
|---|---|---|---|---|
| `AgnAccessibilityService.kt` **344 行**：真 `ACTION_CLICK` / `dispatchGesture` / 节点树；Manifest 已声明 `BIND_ACCESSIBILITY_SERVICE` | `a11y_automation = primitive_ready`，`implemented_on_device` 恒 **0** | `agn/a11y` **全 lib 零命中** | ❌ `tap/swipe/input_text/press_key` 仍走 `MainActivity.bridgeTool → runSuCommand("input ...")`，**无 root 即失效** | T5「本版未动」 |
| `ScreenCaptureChannel.kt` **300 行**：MediaProjection + 前台服务；`:40-41` 已 attach | `media_projection = primitive_ready` | `agn/screen_capture` 零命中 | ❌ 66 工具里无 `screenshot` | T5 同上 |
| `OverlayChannel.kt` **145 行**：真 `WindowManager.addView`；`:43-44` 已 attach | `overlay_window = skeleton` | `agn/overlay` 零命中 | ❌ 无悬浮窗工具 | 路线清单 P1-10 |
| `QuickJsRuntime.kt` **102 行** + `quickjs_jni.c`(439) + `libquickjs.so` arm64 + CMake | `js_runtime = needs_device` | `agn/quickjs` 零命中 | ❌ 只有 Rust `js_lite.rs` 的 3 个 op | T4「JNI 桥未接」 |
| `webview_screens.dart` **395 行**：`OAuthAuthorizeScreen` 真 WebView + PKCE + 拦截回调取 code + 调 `/api/v1432/oauth/token` | 账号态在 `account_workspace.dart` 独立状态机 | 设置页**只挂了 `BrowserAgentScreen`**，OAuth 页**无入口** | ❌ token 拿到后 `llm.dart`/`gateway.dart` **零引用**，不用于任何模型请求 | T2 写「本版未实现，webview_flutter 未引入」——但 `pubspec.yaml:24` 已有该依赖且页面已实现 |
| `BrowserAgentScreen`：真 `WebViewWidget` + `NavigationDelegate` + `runJavaScriptReturningResult` + 点击/滚动/抽取闭环 | `api_v1431.dart` 3 条 REST 只是 `normalizeAgentUrl` / `extractPageMetadata(html)` / `validateBrowserAction` **纯字符串处理** | 页面**不调用** `/api/browser/*`（全 lib 零命中） | ❌ 66 工具里无任何 `browser_*` | T3「本版未实现」 |
| `DynamicColorChannel.kt` 86 行 | — | ✅ `dynamic_color_service.dart` 已接 | — | T1 待测 |

> `agn-server/agn-server/lib/native_capabilities.dart:323` 把 `implemented_on_device` **写死为 0**，`:374` 还有断言强制必须为 0。这不是能力没做，是**能力矩阵契约拒绝承认已做的能力**。`docs/AGN-待真机测试清单.md` T2/T3 的「本版未实现」已过期。

---

## 3. 【S 级】功能列出来了，但形态与参照不对等 / 偷懒

### 3.1 四协议只有 OpenAI Chat 是完整闭环 🔴
`provider_spec.dart`(749) 确实为 4 种协议分别构造了 URL/headers/body/SSE 解码，但内部消息模型是 OpenAI 风格，转换层只是「压平成 OpenAI delta」：

| 协议 | 工具结果回传 | 多模态 |
|---|---|---|
| OpenAI Chat | ✅ `role:'tool' + tool_call_id` 原生可用 | ✅ `image_url` |
| Responses | ❌ `role:'tool'` 原样塞进 `input`，**没有 `function_call_output`** | ⚠️ 有 `input_image` 但工具项丢失 |
| Anthropic | ❌ 消息循环只收 `system/developer/user/assistant`，**`role:'tool'` 被直接丢弃**，无 `tool_result` block | ❌ 直接透传 OpenAI `image_url` 数组 → API 会 400 |
| Gemini | ❌ **整个 case 没有 `body['tools']`**（`provider_spec.dart:181-210`），模型根本不会发起工具调用 | ❌ `parts` 只有 text，图片静默丢弃 |

证据：`token_estimator.dart:279-282` 的 `followUp` 固定产出 `role:'tool'`；`provider_spec.dart` 全文 grep `tool_call_id / function_call_output / functionResponse / functionDeclarations / systemInstruction / cache_control / previous_response_id` **零命中**；`llm.dart:1480` 直接透传下一轮。
**影响**：设置里切成 Responses/Anthropic/Gemini，**多轮工具调用直接断链**。讽刺的是**对外网关** `gateway.dart:379-457` 的 Anthropic `tool_use/tool_result/image` blocks 互译反而比内部适配完整。

### 3.2 OAuth 账号态：只做到「换到 token」，没做到「用账号发请求」 🔴
真做了 `account_workspace.dart`(662) PKCE 状态机、`oauth_exchange.dart`(169) `HttpClient.postUrl` 真 POST、`api_v1432.dart` 两条 REST、前端 WebView 授权页。没做的是：`llm.dart`/`gateway.dart` **全文零命中** `oauth / access_token / OAuthAccount`，上游 `Authorization: Bearer` 仍取自 `store.keys`。参照 RikkaHub `ChatGPTProvider/ClaudeProvider/GoogleProvider/GrokProvider.kt` + `AccountAuth.kt`。

### 3.3 子 Agent = 单次补全 🔴
`llm.dart:2221-2290` 的 `_delegateAgent` = 校验 → 隔离消息 → **`await _callUpstreamOnce(messages, 4096)`** → 合并结果。`sub_agent.dart`(376) 开头自述「零 IO / 零网络 / 零外部依赖」。没有自己的工具循环、多轮推理、递归；`allowed_tools` 只是返回给调用方看的字段，`maxDepth=3` 只做校验，实际永不递归。参照 Operit `core/tools/agent/`、RikkaHub `ai/agent/`。

### 3.4 群聊 = 调度器，不生成发言 🔴
`group_chat.dart`(161) 只有 `parseMentions` + 三种 `TurnPolicy` + `nextSpeaker()` + history CRUD；`api_v1430.dart:258-278` 的 `/turn` 只返回 `next_speaker` 和一句「轮转调度 / @ 优先」，`:281` 的 `message` 只把外部传入的消息存进 history。**全仓没有按 persona 调上游生成发言的代码**。文档 `AGN-路线转向-完整待办清单.md:248` 标 ✅，按 G7 应改标「调度器 + 历史已交付，角色发言未接线」。

### 3.5 Skills：SKILL.md 协议 = 一段提示词 🔴
`skill_md.dart`(194) 是纯文本 frontmatter 解析器；`skill_repo.dart:169-193` 从 `${dir}/SKILL.md` 读文件塞进 `LoadedSkill.prompt`；`llm.dart:2928-2940` 的 `load_skill` **返回正文字符串**。没有 `allowed-tools` 执行时约束（解析了无人消费）、没有 `scripts/` 或任何脚本/资源执行、没有渐进加载真工具、没有角色绑定/版本/依赖校验。参照 RikkaHub `SkillFrontmatterParser / SkillValidator / SkillManager / SkillsTools / SkillsPage` + `builtin_skills`；Operit `SkillManager.kt / SkillPackage.kt`。
⚠️ **在线市场已排除**，这里说的是**本地协议深度**，不算越界。

### 3.6 本地 ToolPkg：只有 manifest，没有「包」 🔴
`tool_pkg.dart`(296) 第 1-3 行自述「纯逻辑层……不执行、不联网、不落盘」；能力 = 字段校验 + 纯数据注册计划 + 权限过滤。`api_v1428.dart:66-68` 只有 `/validate` 和 `/install-plan`，**没有安装 / 加载 / 执行**。参照 Operit `core/tools/packTool/` **20+ 文件**（Loader / Manager / RuntimeMonitor / HookModels / ComposeDslParser / ApiVersion / ManifestRequirement），是「工具+UI+Provider+Hook+运行时」五合一。AGN 约 1/5。

### 3.7 搜索 / 抓取 / 深度搜索 / 记忆：规则与正则 🔴
- 搜索 8 家（`search_providers.dart:11`）：tavily/exa/jina/brave/searxng 是真 API，ddg/bing/custom 仍 HTML 正则；每家默认 `take(5)`。RikkaHub **21 家**（含 `CustomJsSearchService` 用 QuickJS 跑用户脚本）。
- `web_scraper.dart`(98)：正则剥标签 + 解码 5 个实体 + 截断 12000 字。无正文密度 / JS 渲染 / markdown / 链接图片抽取 / 反爬。
- 深度搜索 `api_advanced.dart:337` **默认 `online != true` 只返回规则生成的查询**，命中恒为空；`research_kit.dart:72` 靠字符串拼多轮 query，不是 LLM 反思式检索。
- 记忆抽取 `research_kit.dart:289` `RegExp(r'我的.{1,24}是')`；检索 `memory_rank.dart` 字面 `contains` + 2-gram；`memory_graph.dart`(417) 是纯图数据结构，需 REST 手工写，无自动建图 / 时间衰减 / 向量语义。
- 12 个 advanced 工具（`render_chart` 输出 Markdown 字符串、`git_status_hint` 拼提示文本、`ask_user_card` 生成选择题文本…）全是纯函数，但**确实真接线**了（比上轮的假 ✅ 强）。

> 语义不是一回事：模型看到 `deep_research` 会以为是深度检索，实际拿到的是规则查询生成器。

### 3.8 MCP：只有 tools 子集 🔴
支持 `initialize` / `notifications/initialized` / `tools/list` / `tools/call`；`mcp_extensions.dart` 的 `resources/list|read`、`prompts/list|get`、`nextCursor`、`parseStreamableHttpResponse`、`shouldReconnect` 只是**解析函数**。没有 `sampling/createMessage`、`roots/list`、`elicitation/create`、`completion/complete`、`logging/setLevel`、`resources/subscribe`、变更通知处理；stdio 在 Android 仍无可执行前提（仓内无 node/python/uvx）。

### 3.9 文档解析 / OCR：朴素抽文本 🔴
`document_parser.dart`(395)：PDF 正则抽 `Tj/TJ`（`:311`），无字体/编码/压缩流完整解码；DOCX/PPTX/ODT/EPUB 解 zip 后正则抽 `<w:t>` / `<a:t>`，丢表格/图片/样式/公式；**`ocrImagePrompt()` 只是返回一句「请逐字转录图片中的所有文字」的提示词**，不是本地 OCR 引擎。参照 RikkaHub `document/` 17 个 Kotlin 文件；Operit「OCR、图像理解、相机、FFmpeg」。

### 3.10 其它名实不符
| 项 | 实际 |
|---|---|
| 云同步 | `api_extras.dart:376-393` **真发 HTTP PUT**（含 SigV4），但只有上传备份，无下载恢复/列表/增量/冲突处理 ⚠️ |
| Mermaid | `mermaid_view.dart` + `mermaid_graph.dart` 真 CustomPainter，但**只 flowchart/graph TD\|LR 子集** ⚠️ |
| 并行对话 | `parallel_chat.dart` + `chat.dart` Zone 隔离 + 按 convId 取消，**真并发**；但语义是「多个会话各自生成」，非「同一会话并行分支/多流对比」 ⚠️ |
| WebUI v2 (1010 行) | 会话 CRUD/流式/停止/思考块/设置/导出/快捷键/退避重连都有；**附件上传如实禁用** ⚠️（已决策替换，可接受） |
| 终端 | `exec.dart:80-90` `Process.run(shell,['-c',cmd])`，**15 秒超时**、无 PTY/多会话/流式/Ubuntu rootfs ⚠️ |
| 工作流 | 只有 Rust `workflow.dag.topo / validate` 原语，**无 UI、无执行引擎** ❌ |
| 代码编辑器 | 只有 Rust `code.diff.lines / stat / patch.apply` 原语，**无编辑器/高亮/预览/变更追踪** ❌ |
| 媒体生成 | 全仓零命中 ❌（RikkaHub `mediagen/` 21 文件、Operit GPT Image 2.6） |
| 本地推理 | 只有 `gguf.header.parse` 原语 ❌ |
| 模型注册表 | `model_registry.dart` 只有 `contextWindow/tools/vision` 3 维 + 13 家预设 ⚠️ 偏薄 |
| i18n | 8 语数量对等，但文档自承「覆盖非质量」 ⚠️ 留 DEBUG |

---

## 4. 【B 级】真正对等 / 别误改 ✅

这些源码核实是**真接线、真执行**的，不要因为上面一堆问题被顺手改掉：

- **Key 池策略引擎**（排序键/冷却分类/余额轮询/dry-run/限流）+ **对外 OpenAI/Anthropic 兼容网关**：`gateway.dart` 完整处理 `text/image/tool_use/tool_result` blocks、`message_start/delta/stop` SSE、`normalizeUsage`、工具配对——**比内部四协议适配还完整**。
- **逐工具三档权限**：`tool_permissions.dart` → `llm.dart:2404-2467` 真接主循环，`deny` 回灌、`ask` 走 `_bridgeTool('tool_confirm')`、会话内免重复询问。
- **Hook / 沙箱 / 统计 / 后台任务板**：`tool_runtime.dart` → `llm.dart:588-614` `_runToolWrapped` 真接 pre/post Hook、路径白名单、统计、通知注入 `buildSystem()`。
- **并行工具执行**：`runToolsInOrder` + `Future.wait` + `planParallelToolRound` 按原顺序回填事件与 parts；`agent.tool_rounds` 可配 1..20。
- **真 token 估算**、上下文压缩、parts 时序（思考块逐块计时）、TTFT/tok/s、断流 `[DONE]` 标注、取消 partial 跨轮累积。
- **Rust `agn-core`**：零外部 crate 的 17 个 C ABI op（QR / LCS diff / PTY ANSI / 帧 RLE / store patch merge / DAG 拓扑 / GGUF 头 / JS 子集）+ 双平台 `.so` + FFI 优雅降级。
- **`ssh_transport.dart`(502) 真 SSH/SFTP**：公钥/密码认证 + exec + 7 个 SFTP op，真实 OpenSSH 端到端 7/7，已修路径穿越——**本版质量最高的一块**。
- **单 APK 内嵌 shelf 后端 + 离线自给自足 + 局域网广播**、Tavern PNG/JSON + 世界书、QR CustomPainter、8 语、M3 动态取色通道、**原子写 + 损坏备份**（`store.dart:338-345`）。

---

## 5. Function 阶段开工单（按性价比排序，不越 §6 边界）

### P0 · 接线与口径（改动小、收益最大，**先做**）

| # | 动作 | 落点 |
|---|---|---|
| 1 | **改能力矩阵契约**：去掉 `implemented_on_device` 写死 0 与 `:374` 断言，改为按 Kotlin 探测/真执行回填；4 项状态升级 | `agn-server/agn-server/lib/native_capabilities.dart:108-303,323,374`、`api_v1429.dart` |
| 2 | **5 个原生通道接进 Dart**：`agn/a11y`、`agn/screen_capture`、`agn/overlay`、`agn/quickjs` 各加 `NativeChannel` 方法 + 设置/调试页开关 | `agn-shell/agn-shell/lib/services/native_channel.dart`（现只有 `agn/native` 探测/跳设置页） |
| 3 | **设备工具改走无障碍优先**：`tap/swipe/input_text/press_key` 优先 `agn/a11y`（`performAction`/`dispatchGesture`），`su input` 仅回退；新增 `screenshot`、`ui_tree_dump`、`ui_click_text`、`overlay_show/hide`、`js_eval` 并注册进 `_toolSchemas()/_runTool()` | `llm.dart:2471-2486`、`MainActivity.kt:444-466` |
| 4 | **OAuth 闭环**：给 `OAuthAuthorizeScreen` 加入口；把 `account_workspace` 的 active token 接进 provider 请求（按 provider 生成 `Authorization`/`x-api-key`），过期自动 refresh | `settings_screen.dart`、`llm.dart:1226`、`oauth_exchange.dart` |
| 5 | **浏览器 Agent 打通**：`BrowserAgentScreen` 动作走 `/api/browser/*` 校验，并把 `browser_navigate/click/scroll/extract/screenshot` 注册为 Agent 工具 | `webview_screens.dart:218-395`、`api_v1431.dart:306-320` |
| 6 | **文档口径同步**：T2/T3 改「已实现，待真机验证」、T4 改「JNI 桥已备，Dart 入口待接」、T5 按矩阵回填；C6 复比 / 交接说明 / 路线清单 §11 同步 | `docs/AGN-待真机测试清单.md:42-66` 等 4 份 |

### P1 · 协议与 Agent 深度（Function 阶段主体）

| # | 动作 | 落点 |
|---|---|---|
| 7 | 四协议补工具结果映射：Responses `function_call_output` + `previous_response_id`；Anthropic `tool_result`/`image` block + `thinking`/`cache_control`；Gemini `tools:[{functionDeclarations}]` + `functionResponse` + `inlineData` + `systemInstruction` | `provider_spec.dart:118-210`、`upstream_adapter.dart` |
| 8 | 子 Agent 真循环：复用主循环（带工具集 + depth + 取消），替换 `_callUpstreamOnce` | `llm.dart:2221-2290`、`sub_agent.dart` |
| 9 | 群聊真按 persona 生成发言：`/turn` 调上游、写回独立 history、@ 触发指定角色 | `api_v1430.dart:258-308` |
| 10 | Skills 本地协议补深度：`allowed-tools` 执行时裁剪、`scripts/` 执行（可用已备 QuickJS）、角色绑定、渐进加载真工具 | `skill_md.dart`、`skill_repo.dart`、`llm.dart:2928` |
| 11 | ToolPkg 运行时：用 `agn/quickjs` 跑本地包，补 loader / Hook 注册 / Provider 注入 / UI 挂载 | `tool_pkg.dart`、`api_v1428.dart`、`QuickJsRuntime.kt` |
| 12 | 搜索升级：补 API 型服务（Firecrawl/Perplexity/LinkUp/Zhipu…）、服务端渲染抓取、深度搜索改 LLM 驱动多轮 + 引用标注 | `search_providers.dart`、`web_scraper.dart`、`research_kit.dart:72` |

### P2 · 数据面与能力面（衔接 DEBUG / 路线第 1 期）

13. 记忆向量化（`/v1/embeddings` 现在默认 501，`gateway.dart:76`）+ 时间/语义/关系混合检索 + 自动建图。
14. 可视化工作流 UI + 执行引擎；代码编辑器 / 语法高亮 / 实时预览 / 变更追踪。
15. 终端升级：Ubuntu PRoot 真执行、PTY 多会话 / 流式 / tmux；工作区接 SSH/SFTP 文件树、SAF。
16. Shizuku 执行通道、Tasker/Intent、前台服务保活、蓝牙族、桌面组件（B 类已解禁，按路线逐项加桥）。
17. 语音/媒体生成（P1-5；G3 静音红线已按 2026-11-24 终局批示解除，语音按 v4 12-A 全量移植、归语音批）、本地 GGUF/MNN 推理（P1-4）。
18. WebUI 附件上传（新增 HTTP 上传端点，解除 `web_ui_v2.dart:134,208` 禁用）、Mermaid 全量、ko/zh_hant 译文质量。

### 验收口径（每项做完请自查）

- 能力是否**从 Agent 工具链可达**（`_toolSchemas()` 有声明 + `_runTool()` 有 case + 真执行），而不只是有 REST / 有 UI 页 / 有数据结构。
- 切成 Responses / Anthropic / Gemini 后，**多轮工具调用能否跑通**（这是当前最容易漏的回归点）。
- 无 root 设备下 `tap/swipe/input_text` 是否仍可用（改走无障碍后应可用）。
- 文档 `docs/` 的「已完成 / 未实现」是否与代码一致（G7 不冒充完成）。

---

## 6. ⛔ 不计入差距（已拍板，不要做）

- Skill / 插件**在线**市场、商店、生态分发、第三方在线安装与浏览。
- ~~TTS/STT 及任何发声能力（原 G3 完全静音）~~：红线已于 2026-11-24 终局批示解除，按 v4 需求清单 12-A 全量移植（P0），实现归语音批。
- 虚拟形象（暂缓）；独立 React/Vite Web 工程（由 WebUI v2 深度可用替代）。
- 广播局域网现状（保持不动）；Key 加密强度（维持轻量混淆）。

> **注意**：「本地 Skills 协议」「本地 ToolPkg 插件包机制」「MCP 会话」**不是市场**，仍在 P1 范围内（§5 #10 / #11）。若边界后续有调整，请同步改本文件与 `docs/AGN-路线转向-完整待办清单.md`。

---

## 7. 源码证据索引（便于直接定位）

| 结论 | 关键文件:行 |
|---|---|
| 四协议工具链断裂 | `provider_spec.dart:118-210,147-177`；`token_estimator.dart:279-282`；`llm.dart:1480,1187-1195` |
| 协议适配只压平 OpenAI delta | `upstream_adapter.dart` 全文 123 行 |
| 对外网关反而更完整 | `gateway.dart:379-457`、`:68-145` |
| OAuth 不接请求 | `llm.dart`/`gateway.dart` 全文零 `oauth`；`oauth_exchange.dart:87-97`；`webview_screens.dart:119` |
| 子 Agent 单次补全 | `llm.dart:2265-2270`；`sub_agent.dart:4-5` |
| 群聊不生成 | `api_v1430.dart:258-308`；`group_chat.dart` 全文 161 行 |
| Skills = 文本 | `skill_md.dart` 全文；`skill_repo.dart:169-193`；`llm.dart:2928-2940` |
| ToolPkg = 数据结构 | `tool_pkg.dart:1-3,221-222`；`api_v1428.dart:66-68` |
| 深度搜索默认不联网 | `api_advanced.dart:337-350`；`research_kit.dart:289` |
| MCP 方法子集 | `mcp_client.dart:63-142`；`mcp_protocol.dart:109-130` |
| 实机代码与矩阵脱节 | `native_capabilities.dart:108-303,323,374`；`MainActivity.kt:31-44`；`services/native_channel.dart:14-90` |
| WebView 页与文档脱节 | `webview_screens.dart:30,88-119,221-395`；`settings_screen.dart:238`；`pubspec.yaml:24` |
| 设备工具仍走 su | `MainActivity.kt:444-466`；`llm.dart:2471-2486` |
| 终端 15 秒 sh | `exec.dart:80-90` |
| 云同步真 PUT | `api_extras.dart:374-393`；`cloud_sync.dart:156,232` |
| 真 SSH/SFTP | `ssh_transport.dart:93-290` |
| 权限/Hook 真接线 | `llm.dart:2404-2467,588-614`；`tool_runtime.dart:97-205` |

---

> **一句话**：AGN 现在「功能列表像 Operit」，但 Function 阶段的真实缺口是 **接线断点 + 11 处薄封装**。把 P0 六项做完（尤其实机原生能力接进 Agent 工具链、四协议工具结果映射、OAuth/浏览器闭环），才会变成「用起来像 Operit」。

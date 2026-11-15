# AGN Studios · Function 阶段交付说明（v1.4.33）

> 用户指令：「我写了很多代码且推送了，然后查看 gitlab 仓库下面的两个新的 md 文档，
> 那是再次分析报告，根据报告最大程度完成/修复」。
> 施工基线：**GitLab 远端 `main@f6727b0`**（用户新推代码 + 两份分析报告），
> 不是旧本地 Handoff；真实 `data/` 全程未触碰；广播局域网保持原状；
> 方案 B（rust + flutter）不变；永久排除与暂缓边界继续生效。

## 一、依据与判断

| 报告 | 核心结论 |
|---|---|
| `Function-Phase-Task-Analysis.md` | 基线 `main@5922e1b`（v1.4.32+40）；**P0 全部 6 项 + P1 大部分纯代码即可完成**，无需实机；P1-11 QuickJS/ToolPkg 运行时必须真机。 |
| `Latest-check.md` | AGN 现在「功能列表像 Operit」，真实缺口是**接线断点 + 11 处薄封装**；要求回查源码、不采信 `docs/` 自述。 |

源码级核实确认的断点：Kotlin 5 个 MethodChannel 已挂载但 Dart 全库零调用；
能力矩阵把 `implemented_on_device` 写死为 0；`llm.dart` 设备工具仍走
`runSuCommand("input ...")` 旧链路；OAuth token 换到后未被模型请求使用；
`BrowserAgentScreen` 有真 WebView 但页面动作不调 `/api/browser/*`、66 个工具里
无 `browser_*`；四协议只有 OpenAI Chat 多轮工具调用完整；子 Agent / 群聊 /
Skills / 搜索均为薄封装。

## 二、P0 六项接线与口径（全部完成）

| 项 | 断点 | 本版改动 | 离线验证 |
|---|---|---|---|
| **P0-1 能力矩阵契约** | `implemented_on_device` 写死 0、矩阵不承认已写实现 | `native_capabilities.dart` 改为「默认 0 + 真机证据 `DeviceImplementationLedger` 回填」；新增 `kCodeWiredCapabilities` 5 项与 `kCodeWiredMethods`；a11y/media_projection/js_runtime 依真实通道方法诚实升级 `skeleton`；`api_v1429.dart` 新增 `/api/native/wiring`、`/api/native/evidence`、`/api/native/evidence/revoke`，health 计数改读 `capabilitySummary()`。静态 4 种状态、`needsDevice=true`、免责声明、probe 降级护栏全部保留 | 旧 37 + 新 16 = **53/53**；AOT 冒烟新增 4 项 |
| **P0-2 五个原生通道接进 Dart** | Dart 侧 `agn/a11y`、`agn/screen_capture`、`agn/overlay`、`agn/quickjs` 零调用 | 前端新增 `device_tool_router.dart`：纯函数 `routeDeviceTool()` + `DeviceToolExecutor` 注入 `ChannelCall`，未知工具回落 `system`，异常/`MissingPluginException` 如实降级 | 17 项 |
| **P0-3 设备工具改走无障碍优先 + 新工具注册** | 工具链够不到新通道 | 后端新增 `device_tool_schemas.dart`（8 原生 + 5 浏览器工具）并接入 `llm.dart._toolSchemas()` / `_runTool()`（`bridged` 表 +13 项）；前端 `main_screen._handleBridge()` 改走 `BridgeDispatcher`，`tap/swipe/press_key` 失败逐字回落旧 su 链路 | 后端 9/9 + 前端 32/32 |
| **P0-4 OAuth 账号闭环** | token 换到后未被 `llm.dart` / `gateway.dart` 使用 | 新增进程内存态 `OAuthTokenVault`（明文只在内存、不写盘/不回显/不落日志）；`oauth_exchange.dart` 成功时写 vault 且返回值仍脱敏；`api_v1432.dart` 加 `/oauth/status`、`/oauth/revoke`；`LlmService._effectiveApiKey()` 让 3 处 `buildUpstreamRequest()` 优先取 active token、过期真 refresh、失败回落 Key 池；`_pickKey()` 支持无 Key 池虚拟 Key 且不污染 `store.keys` | **20/20** 真 HTTP 闭环 |
| **P0-5 浏览器 Agent 闭环** | 页面动作不过 `/api/browser/*`，工具集无 `browser_*` | 新增 `BrowserActionExecutor`（先 `/api/browser/url` / `action` / `metadata` 校验再真执行 WebView）、`browser_bridge.dart` 活跃页注册表、`bridge_dispatch.dart` 三路由分发；`BrowserAgentScreen` 注册/注销桥并统一改走校验；`browser_screenshot` 如实返回不可用、不伪造 | 前端 **14/14** + 后端 9/9 |
| **P0-6 文档口径同步** | T2/T3「未实现」、T4「JNI 桥未接」、T5「恒为 0」过期 | 重写《AGN-待真机测试清单.md》为 v1.4.33；4 份历史文档加醒目口径更新块（历史记录原样保留）；后端 README / `llm.dart` / `search_service.dart` 注释 8→12 家 provider 同步 | 源码+文档一致 |

## 三、P1 深度（纯代码可验证范围内最大程度完成）

| 项 | 改动 | 验证 |
|---|---|---|
| **P1-7 四协议多轮工具调用** | `provider_spec.dart` 按 `hasToolRound(messages)` 分流：真实工具轮启用 Responses `function_call`/`function_call_output` + `previous_response_id`、Anthropic `tool_use`/`tool_result` blocks + 多模态/thinking/cache_control、Gemini `tools[{functionDeclarations}]` + `functionCall`/`functionResponse`/`inlineData`/`systemInstruction`；普通对话逐字保持 v1.4.25 行为 | 新旧协议测试合计 **58/58** |
| **P1-8 子 Agent 真循环** | 新增 `sub_agent_loop.dart` 纯逻辑状态机（工具裁剪 / 工具消息 / 轮次 / 停止原因）；`llm.dart._subAgentUpstreamOnce()` + `delegateToSubAgent()` 改多轮工具循环，替换 v1.4.28 单次 `_callUpstreamOnce`，带 depth + chain 防环 + 取消 + 工具轮上限 | **11/11** 真 HTTP |
| **P1-9 群聊真生成发言** | `group_chat.dart` 新增 `mentionedSpeaker()` / `buildGroupTurnMessages()`（persona + 独立 history + lastText + mentions）；`api_v1430.dart._groupTurn()` @ 点名优先、真调 `LlmService.completeOnce()` 并写回该成员独立 history，返回 `generated` / `upstream_called` / `independent_history`；失败如实降级为仅调度 | **8/8** |
| **P1-10 Skills frontmatter 真消费** | `skill_md.dart` 新增 `parseSkillAllowedTools/Roles/Scripts`、`skillAllowsTool`（通配/排除）、`skillMatchesRole`、`skillToolSchemas`；新增 `skill_guard.dart` 活跃 Skill 门控（`allowed-tools` 执行期裁剪、角色绑定、脱敏状态）；`llm.dart` 接 `load_skill`（返回正文+frontmatter+真工具 schema+status）、`unload_skill`、schema 补 `role` 参数；scripts 恒标注 `scripts_executed:false` | **18/18** |
| **P1-12 搜索升级** | `search_providers.dart` 新增 4 家可配置 API provider（firecrawl / perplexity / linkup / zhipu，共 **12 家 / 9 家 API 型**，容错 JSON 解析、畸形如实返空）；`web_scraper.dart` 抽出 `extractReadableText`（main/article 优先、先去标签再解码）+ `buildRenderFetchSpec`（Firecrawl / Jina Reader）+ `parseRenderedContent`，`ScrapeResult` 恒标注 `rendered` / `render_note`；`research_kit.dart` 新增 `DeepSearchPlanner`（LLM 驱动多轮、规划失败确定性兜底、引用映射 `annotateCitationReport`）；`llm.dart` `deep_research` 加 `plan:llm` 分支、可注入 `searchExecutor` / `deepSearchPlanner`，默认分支逐字零回归 | **26/26** |

## 四、如实标注的边界（不冒充完成）

- **P1-11**：QuickJS `.so` 运行时 `System.loadLibrary` 真加载、JNI native 方法真求值、
  ToolPkg 运行时真加载，均需 Android 真机/授权。本轮只完成纯 Dart 路由与工具声明，
  **未冒充引擎真执行**。
- **浏览器截图**：`browser_screenshot` 当前 WebView 平台无可靠截图通道，工具明确
  返回 `success:false` + 说明，绝不把静态解析当真截图。
- **服务端渲染抓取**：本地纯 Dart 只做静态 HTML 抽取；真 JS 渲染需外部渲染服务
  （需 api_key 且联网）。规格/解析为纯函数，`rendered` 未配置时恒 false。
- **真机证据**：矩阵 `implemented_on_device` 默认 0，只有登记合法真机证据来源才计数，
  `server_verified:false` / `static_status_changed:false`，静态状态不改。
- **永久不做**：在线市场 / 在线商店 / 生态分发 / 第三方扩展在线安装浏览；
  TTS/STT 及一切发声；虚拟形象暂缓；广播局域网不动。

## 五、全量验收（离线真实执行）

| 层 | 命令 | 结果 |
|---|---|---|
| Rust | `cargo test --release` | **219/219** |
| Rust | `cargo clippy --release -- -D warnings` | 0 warning |
| Rust | C ABI 外部冒烟（真实 C 程序链接 `.so`） | **PASS（0 failure）**，17 个 `agn_*` 导出符号 |
| Rust | linux-x64 `.so` 611,672 B / android arm64 `.so` 566,800 B | 双平台重编，已同步 Handoff 与 jniLibs |
| 后端 | `dart analyze` | **No issues found!** |
| 后端 | `dart test` | **1067 +8 skip All tests passed!** |
| 前端 | `flutter analyze` | 267 info / **0 error / 0 warning** |
| 前端 | `flutter test` | **343 All tests passed!** |
| AOT | `dart compile exe bin/server.dart` | 12,970,376 B，health `version=1.4.33` |
| AOT | `python3 tools/smoke_v1433.py` | **150/150**（含 8 项 Function 阶段新端点断言） |
| 源码包 | `python3 tools/pack_source_v1433.py` | 309 文件 / 2.75 MB，10 个关键新文件自检全在包内 |
| 真实 `data/` | — | 全程未触碰（AOT/冒烟均用临时目录） |

## 六、版本与产物

- 版本：`pubspec.yaml 1.4.33+41`（versionCode 41）、`Cargo.toml 1.4.33`、
  `lib.rs VERSION 1.4.33`；lib/test 内 40 处带引号版本字面量 + Rust health 断言同步升级。
- 产物：`agn-shell-v1.4.33.apk`（arm64 单 APK，含内嵌后端）、
  `AGN-source-v1.4.33.zip`、linux-x64 AOT `agn-server`、双平台 `libagn_core.so`。
- 工具：`tools/smoke_v1433.py`、`tools/pack_source_v1433.py`；
  `tools/agn_gitlab_push.py` 新增 `AGN_SYNC_SKIP_COPY=1`（施工基线=REPO 时跳过旧
  Handoff 单向复制，避免覆盖用户新推代码与本轮改动），版本号改从 REPO 读取。
- 8 份新后端测试 + 3 份新前端测试 + 4 份 Rust/脚本版本自检，全部实跑通过。

## 七、发布与远端核验

按用户长期约束「以后也自动推送」，本版执行
`AGN_SYNC_SKIP_COPY=1 python3 tools/agn_gitlab_push.py publish 1.4.33 --notes ...`，
随后文档二次 `sync` 与远端核验（tags / Releases / Assets / docs 占位符）。
最终数字以《AGN-Studios-GitLab-发布清单.md》v1.4.33 核验条目为准。

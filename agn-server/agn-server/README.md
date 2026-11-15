# AGN Server

AGN Studios 后端服务（**v1.4.33**，Dart / shelf 编排 + **Rust `agn-core` 核心层（C ABI `.so`，经 `ffi` 加载）**）。

> **方案 B · rust + flutter**：Rust 只承担性能敏感 / 密码学 / 编码 / 流解析原语，跑在后端 isolate 热路径；Dart shelf 继续负责 REST / WS / SSE 编排。`.so` 由顶层 `agn-core/build.sh` 产出（linux-x64 放本服务同级目录、android arm64 放 `jniLibs`）；**`.so` 缺失 / ABI 不匹配 / 运行期异常一律自动降级为纯 Dart 实现，绝不阻断启动**。详见 `agn-core/README.md`。

**两种运行方式：**
1. **App 内嵌（自给自足）**：Flutter 端 `AgnApi.embeddedEnabled = true`（main.dart 默认开启），
   进程内直接启动本服务（仅 127.0.0.1 回环），数据持久化在 App 文档目录 `agn-data/`。
   APK 无需任何外部依赖即为完整可用的真实应用。
2. **独立进程**：PC/其他设备上运行（0.0.0.0 对外），App 设置 → 后端 → 关闭「App 自带后端」并填地址。与前端 `agn-shell` 的 `AgnApi` **一一对应**：
   前端 Mock 里的每个方法在这里都有真实实现（REST + WebSocket），并带 JSON 文件持久化。

## 运行

```bash
# 方式一：AOT 二进制（无依赖，linux-x64）
AGN_DATA=./data ./agn-server 11828

# 方式二：源码运行
dart pub get
dart run bin/server.dart 11828
```

- REST：`http://0.0.0.0:11828/api/*`
- 对外网关：`http://0.0.0.0:11828/v1/*`（OpenAI 兼容 + Anthropic 互译）
- WebSocket 聊天：`ws://0.0.0.0:11828/ws`
- 内置 WebUI v2（会话 / 流式 / 设置 / 错误可见）：`http://0.0.0.0:11828/`
- Rust 状态 / 微基准：`GET /api/rust`、`POST /api/rust/bench`
- 局域网状态 / 设备发现：`GET /api/lan/status`、`GET /agn.json`
- 数据目录：`./data/agn_data.json`（首次启动自动种子；测试/冒烟一律临时目录，不触碰真实数据）

## 与前端的对应关系

| 前端 AgnApi 方法 | 服务端端点 |
|---|---|
| `ping()` | `GET /api/health` |
| `getConversations()` | `GET /api/conversations` |
| `createConversation(title)` | `POST /api/conversations` |
| `getConversation(id)` | `GET /api/conversations/{id}` |
| `deleteConversation(id)` | `DELETE /api/conversations/{id}` |
| `deleteMessage(convId, msgId)` | `DELETE /api/conversations/{id}/messages/{mid}` |
| `updateGroup(convId, group)` | `PATCH /api/conversations/{id}` |
| 聊天流（status/tool_call/tool_result/text_chunk/done） | `WS /ws`（协议同 Mock，含 thinking/usage） |
| `getConfig()/patchConfig()/updateConfig()` | `GET/PATCH/PUT /api/config`（深合并） |
| Key 池（添加/编辑/删除/回收） | `GET/POST/PATCH/DELETE /api/keys`、`POST /api/keys/recycle` |
| `getKeyStatus()` | `GET /api/key-status` |
| 提供商 CRUD | `GET/POST/PATCH/DELETE /api/providers` |
| `getModels()` | `GET /api/models` |
| 角色卡 CRUD | `GET/POST/DELETE /api/personas` |
| 记忆库 CRUD | `GET/POST/DELETE /api/memories` |
| `getSkills()` / 开关 | `GET /api/skills`、`PATCH /api/skills/{name}` |
| `getStats()` | `GET /api/stats`、`POST /api/stats/reset` |
| 终端命令 | `POST /api/terminal`（工作区沙箱 shell） |
| 策略 dry-run | `POST /api/strategy/dry-run` |
| 调试器日志 | `GET /api/logs` |
| MCP server 增删查 / 工具列表 / 手动调用 | `GET/POST/DELETE /api/mcp/servers`、`GET /api/mcp/tools`、`POST /api/mcp/call` |
| MCP 工具级启用配置 | `GET/POST /api/mcp/config`（`disabled_tools`） |

## 前端接入

设置 → 通用 → 后端：关闭「使用 App 自带后端」，填主机地址 + 端口即可。
前端自动切换到远程模式：聊天走 WS（流式/思考/工具一致），会话/配置/Key 池/统计走 REST，
顶栏横幅绿=已连接、黄=连接中、红=断开。

## 结构

```
bin/server.dart          入口（端口/数据目录/静态 WebUI 托管）
lib/store.dart           存储层（原子写 + 损坏备份 + 深合并配置 + Key 轻量混淆）
lib/api.dart             REST 路由
lib/chat.dart            WS 聊天（流式生成 / 工具循环 / usage 统计）
lib/bootstrap.dart       启动引导、鉴权 / CORS、MCP 路由、WebUI v2、Rust/LAN 端点
lib/llm.dart             Agent 主循环、工具声明与执行、上下文压缩、Skills/MCP 注入
lib/gateway.dart         对外 OpenAI / Anthropic 网关
lib/search_service.dart  联网搜索执行（ddg/bing/Tavily/Exa/Jina/Brave/SearXNG/custom）
lib/web_scraper.dart     网页正文抓取
lib/skill_md.dart        本地 SKILL.md frontmatter 解析
lib/mcp_*.dart           MCP 协议 / 传输 / 客户端 / REST 管理
lib/agn_ffi.dart         v1.4.27：Rust C ABI dlopen 封装 + 纯 Dart 优雅降级
lib/web_ui_v2.dart       v1.4.27：完整可用 WebUI 单页（会话/WS 流式/设置/错误可见）
lib/agent_tools.dart      v1.4.27：13 个 advanced 工具纯函数层（接进主循环）
lib/api_advanced.dart    高级设置 REST 聚合层
lib/transformers.dart / tool_runtime.dart / research_kit.dart   v1.4.26 能力层
lib/api_v1428.dart             v1.4.28：REST 聚合层（22 条路由）
lib/agent_tools_v1428.dart     v1.4.28：6 个主循环工具
lib/sub_agent.dart / memory_graph.dart / tool_pkg.dart   v1.4.28：Agent / 图谱 / ToolPkg 纯逻辑层
lib/http_proxy.dart / models_dev_catalog.dart            v1.4.28：代理 / 模型目录纯逻辑层
lib/api_v1429.dart             v1.4.29：原生能力 REST 聚合层（能力矩阵 / 统一原语分派 / 探测归一化 / 健康自检）
lib/native_capabilities.dart   v1.4.29：18 项诚实能力矩阵纯函数层（状态无「已完成」、implemented_on_device=0）
lib/api_v1430.dart             v1.4.30：会话编排与创作 REST 聚合层（17 端点）
lib/parallel_chat.dart         v1.4.30：并行生成任务表（并发上限 / 状态机 / 取消 / 僵尸清理）
lib/llm_context.dart           v1.4.30：基于 Zone 的请求级状态隔离（async 自动传播）
lib/group_chat.dart            v1.4.30：多角色群聊（@ 解析 / 三策略调度 / 独立历史）
lib/card_generator.dart        v1.4.30：角色卡结构化 prompt / 解析 / 校验（不接真上游）
```

> Rust 源码在仓库根 `agn-core/`（不在本 Dart 包内）；`pubspec.yaml` 仅需 `ffi: ^2.1.3`。Rust QR 编码器见 `agn-core/src/qr.rs`（零依赖，`agn_qr_matrix` C ABI）；v1.4.29 原生原语见 `agn-core/src/native_ui.rs` / `native_exec.rs`（统一 `agn_native_dispatch` C ABI）。

## v1.4.33 新增（Function 阶段：接线断点 + 薄封装补齐）

> 依据 GitLab 远端 `main` 的《Function-Phase-Task-Analysis.md》/《Latest-check.md》
> 两份再次分析报告。完整交付说明见 `docs/AGN-Function阶段交付说明-v1.4.33.md`。

- **P0 接线**：`device_tool_schemas.dart`（8 原生 + 5 浏览器工具）接入 `llm.dart._toolSchemas()` / `_runTool()`；`native_capabilities.dart` 改「代码接线事实 + 真机证据 `DeviceImplementationLedger` 回填」，`api_v1429.dart` 新增 `/api/native/wiring`、`/api/native/evidence`、`/api/native/evidence/revoke`；`oauth_token_vault.dart` 进程内存态 + `_effectiveApiKey()` 让主循环优先取 active token（过期真刷新、明文不写盘/不回显）；`api_v1432.dart` 加 `/api/v1432/oauth/status`、`/revoke`。
- **P1 深度**：`provider_spec.dart` 四协议多轮工具调用映射；`sub_agent_loop.dart` + `delegateToSubAgent()` 真循环；`group_chat.dart` / `api_v1430.dart` 群聊真按 persona 生成发言并写回独立 history；`skill_md.dart` frontmatter 真消费 + `skill_guard.dart` 执行期裁剪 + `load_skill` 返回真工具 schema。
- **P1-12 搜索升级**：`search_providers.dart` 新增 firecrawl / perplexity / linkup / zhipu 共 **12 家 / 9 家 API 型**（请求规格构造 + 容错 JSON 解析，畸形如实返空）；`web_scraper.dart` 抽出 `extractReadableText` + `buildRenderFetchSpec`（Firecrawl / Jina Reader）+ `parseRenderedContent`，`ScrapeResult` 恒标注 `rendered` / `render_note`（本地静态抽取**不冒充** JS 渲染）；`research_kit.dart` 新增 `DeepSearchPlanner`（LLM 驱动多轮、`plan:llm`、规划失败确定性兜底、引用映射），`llm.dart` 加可注入 `searchExecutor` / `deepSearchPlanner`，默认分支逐字零回归。
- **回归**：`dart analyze` 0 issue / `dart test` **1067 通过 / 8 skip**；AOT 冒烟 `smoke_v1433.py` **150/150**（含 8 项新端点断言）；health 版本 `1.4.33`，Rust C ABI 亦为 `1.4.33`。
- **如实边界**：QuickJS `.so` 运行时真加载 / ToolPkg 运行时 / 浏览器截图通道 / 系统级真执行仍需真机，未冒充完成；无命中不伪造结果或引用。

## v1.4.32 新增（真机侧先行）

- **真实 SSH/SFTP 传输**：`ssh_transport.dart` 引入纯 Dart `dartssh2 4.1.0`，真实 TCP + 公钥/密码认证 + 真实 SFTP 子系统；`api_v1432.dart` 新增 6 条 REST（`/api/v1432/health`、`/ssh/sessions`、`/ssh/connect`、`/ssh/exec`、`/ssh/sftp`、`/ssh/disconnect`）。后端跑在 linux-x64 AOT，**无需 Android 真机**；无服务端 / 认证失败一律如实 `ok:false`，绝不注册假会话。
- **真实 OAuth2 token 交换**：`oauth_exchange.dart` 用 `dart:io HttpClient` 发固定 `Content-Length` 的 form POST，真实解析响应并复用 v1.4.31 `parseTokenResponse` / `publicTokenResponse`；端点 `POST /api/v1432/oauth/token`、`/api/v1432/oauth/refresh`。**明文 access/refresh token 与 client_secret 绝不回显**；WebView 授权页 UI 仍需真机。
- **真实安全缺陷修复**：v1.4.31 `normalizeRemotePath` 对 `base/../../etc/passwd` 折叠后仍返回 `ok:true`，真执行时会真的读到系统文件；本版补 `sshPathWithinRoot` 根目录前缀校验 + SFTP `realpath` 二次校验（防符号链接穿越），单测与真连集成测试均钉死回归。
- **如实边界**：本层是真传输，与 v1.4.31 `/api/workspace/ssh/*` 纯数据层（connect 仍如实 503）完全隔离，**旧路由零改动**；WebView 授权页 / 浏览器真渲染 / QuickJS-JNI / 壁纸动态取色真机行为仍未完成（G7）。
- **回归**：`dart analyze` 0 issue / `dart test` **943 通过 / 8 skip**；AOT 冒烟 `smoke_v1432.py` **142/142**；全部旧端点与降级断言保留。

## v1.4.31 新增（自动推进第 4 批：软件侧收口）

- **21 条 REST**（`api_v1431.dart`）：OAuth2 账号态 7 条、SSH/SFTP 工作区 8 条、浏览器 Agent 3 条、角色卡真上游 1 条、M3 取色 2 条、JS 子集 3 条（另加 `/api/v1431/health` 聚合自检），全部注册在 `/api/` 通配 mount 之前。
- **A-9 角色卡真上游**：`creation_software.dart` + `llm.dart` 新增公开 `completeOnce`（只转发既有 `_callUpstreamOnce`，零改动旧逻辑）；`POST /api/card/generate` 真的调用上游 → 解析 → 校验；无 Key / 空响应 / 非法输出 / 异常一律 `ok:false` 且不返回 `card`，绝不伪造内容。
- **A-2 / A-5 / A-7 数据层**：`account_workspace.dart`（OAuth2 PKCE 含 RFC 7636 附录 B 向量、token 脱敏、状态机 / SSH 目标解析与 `..` 穿越防护与命令白名单 / 浏览器 URL 与元数据静态抽取），全部内存态、不写真实 `data/`。
- **A-16 M3 取色**：`creation_software.dart` HSL↔hex + 13 档 tonal palette + 明暗色角色组装，纯 Dart 确定性算法，`hct_exact=false` 如实标注。
- **A-15 Rust JS 子集**：`agn-core/src/js_lite.rs` 3 op 经统一 C ABI 分派（ops 14 → 17）；`/api/v1431/js/*` 在 `.so` 缺失时如实 503 + `dart-fallback`，不伪造结果。
- **回归**：后端 `dart analyze` 0 issue、`dart test` **923 通过 / 1 skip**（新增 27）；前端 `flutter test` 292/292；AOT 冒烟 `smoke_v1431.py` **127/127**。`smoke_v1430.py` 旧回归项全部保留。
- **🔴 如实边界**：WebView 真授权 / dartssh2 真传输 / 浏览器真渲染 / QuickJS-JNI / Android 12+ 壁纸动态取色仍需设备 / 网络 / 平台通道，本版绝不冒充完成。

## v1.4.30 新增（自动推进第 3 批：会话编排与创作能力）

- **并行对话真可用（P2 A-4）**：`parallel_chat.dart` 会话级生成任务表 + `llm_context.dart` Zone 隔离；`llm.dart` 6 个请求级字段改为「私有 legacy + getter 读 Zone」，并新增 `kBridgeZoneKey` 隔离 `bridge`，修掉 `LlmService` 单例多流并发互相串状态的真实缺陷；`chat.dart` 接入 tryAcquire / `runZoned + runWithLlmContext` / 双保险 `isCancelled` / finally finish-release，超限时经 `status` 事件如实告知，原有 `_cancelByConv` 完全保留。
- **群聊 / 角色卡（A-8 / A-9）**：`group_chat.dart` @ 提及解析 + roundRobin/mentionFirst/random（seed 可复现）+ 每房间独立历史；`card_generator.dart` 结构化 prompt / 围栏与夹杂文字解析 / 必填校验；**`upstream_called=false`，AI 真生成需上游 Key，不伪造内容**。
- **代码 Diff（A-6）**：`agn-core/src/diff.rs` 3 个 Rust 原语经统一 `agn_native_dispatch` 分派（op 11 → 14），`/api/code/diff` 转发；`.so` 缺失 / 原语报错一律 503 + `engine:'dart-fallback'`。
- **17 条 REST**（`/api/parallel/*` 5、`/api/group/*` 7、`/api/card/*` 3、`/api/code/diff`、`/api/v1430/render/config`、`/api/v1430/health`），全部注册在 `/api/` 通配 mount 之前；`/api/parallel/config` 支持并发上限热调（1..8，越界如实拒绝）。
- **渲染配置与 WebUI**：`/api/v1430/render/config` 供前端 `RenderConfig.fromMap` 真生效（独立路径，与 v1.4.28 的 `/api/render/config` 并存、零覆盖）；`web_ui_v2.dart` 深度体验（并行流式按 convId 隔离 / 会话搜索 / 模型参数 / 导出 / 快捷键 / 重试重连 / 思考尾部折叠），附件继续如实禁用。
- 回归：后端 `dart analyze` 0 issue、`dart test` **896 通过 / 1 skip**（新增并行 51 + 群聊角色卡 85）；前端 `flutter test` **292/292**（新增渲染配置 70）；Rust / AOT 冒烟 / APK / 源码包 / 自动推送数据见《AGN-交接说明.md》「三一」节。`smoke_v1429.py` 旧回归项全部保留。

## v1.4.29 新增（自动推进第 2 批：原生能力平台通道骨架 + Rust 重能力渐进）

> **如实边界（G7）**：本版只交付「Rust 可离线完整验证的纯计算原语 + Kotlin 平台通道探测骨架 + 诚实能力矩阵」。系统级真执行（无障碍点击 / MediaProjection 截屏 / proot 真跑 / 本地 GGUF 推理 / Shizuku ADB 等）**需真机 + 用户授权，本版绝不冒充已完成**；能力矩阵 18 项状态只有 `primitive_ready / skeleton / needs_permission / needs_device`，`implemented_on_device` 恒为 0。

- **Rust 重能力原语（零外部 crate）**：`agn-core/src/native_ui.rs`（无障碍节点树扁平化 / 查询、屏幕帧 RLE 压缩 / 差分）与 `native_exec.rs`（PTY/ANSI 流解析、工作流 DAG 拓扑与环检测、增量写 patch 深合并、proot 命令静态校验、GGUF 头解析），共 **11 个 op** 经统一 C ABI `agn_native_dispatch(op, payload_json)` 暴露；`agn_native_ops()` 返回全部 op；`agn_health_json()` capabilities 追加。`proot.cmd.check` 的 `would_execute` 恒为 false（只校验、绝不真执行）。
- **Dart FFI 封装**：`agn_ffi.dart` 新增 `nativeDispatch()` / `nativeOps()` 与顶层 `agnNativeDispatch()` / `agnNativeOps()`，懒绑定 `agn_native_dispatch`；`.so` 缺失 / ABI 不匹配 / 异常一律优雅降级并如实报错，**不伪造原语结果**，且不影响其它已绑定 Rust 能力（G4 别修坏）。
- **REST 聚合层 `api_v1429.dart`**：`/api/native/capabilities`（+ `/<id>`）、`/api/native/summary`、`/api/native/ops`、`/api/native/dispatch`（未知 op 400、失败 503）、`/api/native/probe`（Kotlin 真机探测结果如实归一化，伪造 `available:true` 一律降级 `needs_device`）、`/api/native/health`（矩阵诚实性 + 声明 op 与 Rust 实际注册一致性）；由 `bootstrap.dart` 挂载在 `/api/` 通配之前。
- **诚实能力矩阵 `native_capabilities.dart`**：P1 第二层 8 项 + B 类 10 项共 18 项，8 项 `primitive_ready`（带 rustOps）、8 项 `skeleton`（带 channelMethods）、2 项 `needs_device`，全部 `needsDevice=true`；`isHonestMatrix()` 自检、`validateProbeResult()` 安全归一化。测试 37/37。
- **Kotlin 平台通道骨架**：新增独立 `agn/native` 通道（`NativeCapabilities.kt`），`probeAll` 真实探测 10 项权限/硬件状态（`available` 恒 false、每项独立 try/catch）+ 6 个系统设置跳转 + SAF/权限/设备信息；**MainActivity 仅追加 2 行注册，Manifest 只加 3 条 uses-permission、不注册任何新组件**（守住「别修坏」）。
- **前端**：`NativeCapabilitiesScreen` 顶部醒目 disclaimer（「需真机授权、不代表已实现」）、按 P1/B 分组的能力卡片 + 4 色状态徽标（严禁「已完成/✅」）、真机探测经 `agn/native` → 后端归一化；抽屉入口注入 `loadSummary` / `loadProbe`；`native_channel.dart` / `native_strings.dart` 独立文件，不触碰主字典。测试 12/12。
- 回归：后端 `dart analyze` 0 issue、`dart test` **760 通过 / 1 skip**；Rust `cargo test` **149/149** / `cargo clippy --all-targets --release -- -D warnings` 0 warning / C ABI smoke **32 项全 PASS**（追加 9 项原生原语用例、导出 17 个 `agn_*` 符号）+ `build.sh` exit=0；前端 `flutter analyze` 0 error/0 warning、`flutter test` **222/222**；AOT 冒烟 `tools/smoke_v1429.py` **71/71**（原生端点 + 11 op 真实调用 + 降级不伪造 + 旧端点零回归）。`smoke_v1428.py` 旧回归项全部保留。

## v1.4.28 新增（自动推进第 1 批：Agent 平台化 + Rust QR 真二维码 + P2/P3 清零）

- **Rust QR 真二维码**：`agn-core/src/qr.rs`（约 805 行零依赖手写编码器）+ C ABI `agn_qr_matrix` + `agn_ffi.dart` 的 `qrMatrix()` / `agnQrMatrix()`；返回真实 0/1 模块矩阵 JSON，**纯 Dart 降级不伪造二维码**（如实报错）。与 Python `qrcode` 标准实现逐点一致 44/44，OpenCV 解码 11/13（2 例为解码器掩码缺陷，非 Rust 编码错误）；`tests/smoke.c` 追加 8 项 QR 用例。
- **REST 聚合层 `api_v1428.dart`（22 条路由）**：`/api/qr/matrix`、`/api/agents`（CRUD + A2A Card + 委派）、`/api/memory/graph`、`/api/tool-pkgs`（本地 manifest 校验 / 安装计划，在线分发字段一律拒绝）、`/api/proxy/config`、`/api/models/catalog`（内置 12 家 / 31 模型快照，不伪造实时）、`/api/translate/history`、`/api/inbox/push`、`/api/render/config`、`/api/tools/run`；由 `bootstrap.dart` 挂载，配置统一落 `config['extras']['v1428']`，不预置进 `defaultConfig()`，旧数据零迁移。
- **主循环真接线**：`agent_tools_v1428.dart` 的 6 个工具（`delegate_agent / memory_graph_query / model_catalog_search / tool_pkg_validate / qr_matrix / render_config_get`）注册进 `_toolSchemas()` / `_runTool()`；`llm.dart` 真实应用 HTTP 代理（`findProxy` / `authenticateProxy`，回环强制直连，未配置不触碰网络路径）、新增 `delegateToSubAgent()`（真实上游，无 Key / 上游失败如实 `ok:false`）与 `runToolForTester()`（拒绝有副作用的文件 / 终端 / 桥接工具）。
- **纯逻辑层测试**：`sub_agent.dart`（A2A / 权限隔离 / 深度与循环防护，50/50）、`memory_graph.dart` + `tool_pkg.dart`（52/52）、`http_proxy.dart` + `models_dev_catalog.dart`（44 用例）、`agent_tools_v1428.dart`（27/27）。
- **前端联动**：Mermaid flowchart/graph 子集真渲染（不支持时序 / 甘特如实回退源码）、QR 真二维码分享、工具测试器顶栏入口接真实后端、翻译历史落盘、ko / zh_hant 主字典补到 918 条全量（覆盖 100% 指覆盖非质量，译文如实标注）；`agn_api.dart` 新增 21 个 v1.4.28 API 方法。
- 回归：后端 `dart analyze` 0 issue、`dart test` **723 通过 / 1 skip**；`cargo test` 29/29 + `clippy` 0 warning + C ABI smoke 全 PASS（原 16 + QR 8 = 24 项）+ `build.sh` exit=0；前端 `flutter test` 210/210；AOT 冒烟 `tools/smoke_v1428.py` **51/51**（含 `.so` 缺失降级不崩、无 Key 委派如实失败、远程下载被拒、工具试跑副作用拒绝、旧端点零回归）。`smoke_v1427.py` 旧回归项全部保留。

## v1.4.27 新增（路线转向第 0 期：Rust 核心层 + 广播局域网 + WebUI v2 + 假 ✅ 清零）

- **Rust 核心层接线**：`agn_ffi.dart` 的 `AgnCore` 单例 `dlopen` 加载 `agn-core` C ABI `.so`（ABI 版本 1，不匹配即降级）；`bootstrap.dart` 启动日志记录 `engine/available/abi/fallback`，新增 `GET /api/rust`（状态 + health）与 `POST /api/rust/bench`（微基准，非法 body 400）。所有返回字符串由 `agn_string_free` 释放，null / 非法 UTF-8 安全拒绝。
- **性能护栏**：Rust 只在后端 isolate 热路径，UI isolate 不碰 FFI；`llm.dart` 的每轮 `done` 事件新增 `content_digest`（FNV-1a 64）与 `rust_engine`；`agn-core/build.sh` 用真实 C 程序链接 `.so` 做 C ABI 冒烟（16/16）。
- **广播局域网重做（守住「别修坏」）**：`GET /agn.json`（根级免鉴权设备发现，仅服务元信息、声明 `rust_core` 能力）、`GET /api/lan/status`（绑定 / 鉴权 / URL / 自检 / Rust 状态 / 未鉴权告警）；`_detectLanUrls()` 枚举 IPv4、`_probeLan()` 后台带超时自检，全部 `unawaited` 不阻塞冷启动。冷启动 e2e `v1427_lan_wiring_test.dart` 5/5。
- **WebUI v2**：`web_ui_v2.dart`（`miniWebUiV2`）替代旧迷你版，会话 CRUD / WS 流式 / 停止 / 思考工具块 / 设置 / 错误可见 / 重连 / 先 `escapeHtml` 再渲染 Markdown；附件不支持时如实禁用。`v1427_webui_test.dart` 14/14。
- **Agent 主循环假 ✅ 清零**：`agent_tools.dart` 的 13 个 advanced 工具注册进 `_toolSchemas()` 并接进 `_runTool()`（`deep_research` 走真实 `webSearch()`，不伪造命中）；`buildSystem()` 消费 `BackgroundTaskBoard.pendingNotifications()` 注入下一轮。`v1427_agent_tools_test.dart` 48/48。
- **纯 Dart 优雅降级**：`.so` 缺失时 `/api/rust` 显示 `engine=dart-fallback available=false fallback_active=true`，功能一致、性能略低，服务照常可用。
- 回归：后端 `dart analyze` 0 issue、`dart test` **550 通过 / 1 skip**；`cargo test` 14/14 + `clippy` 0 warning + C ABI smoke 16/16；前端 `flutter test` 161/161；AOT 冒烟 `tools/smoke_v1427.py` **30/30**（含 `.so` 缺失降级不崩、局域网 3 个 URL 真实可访问）。

## v1.4.26 新增

- **高级设置 REST 聚合层** `api_advanced.dart`：16 条 `/api/advanced/*` 路由（11 条唯一端点路径），配置统一落 `config.advanced`，写入即落盘。
- **提示词 transformer 链** `transformers.dart`：`buildSystem()` 末尾按序应用 think 标签 / 正则 / 模板变量 / 文档前置 / 时间提醒 / 工作区提醒 / trim 等规则；未配置时严格 no-op，历史 system 提示词逐字不变。
- **渲染配置** `normalizeRenderConfig()`：Mermaid / 代码行号 / 可折叠代码 / 引用高亮 / LaTeX / 思考展开行数 / 字体缩放（带 clamp），随 `done.render_config` 下发前端。
- **工具运行时编排** `tool_runtime.dart`：`_runToolWrapped()` 统一包装全部工具调用——pre Hook 改参 → 沙箱路径白名单 → 真实执行 → 统计 / 后台任务板登记 → post Hook 改输出；逐工具超时 / 重试 / 可取消计划由 `runtimePlanFor()` 生成预览。
- **深度搜索与引用**：`buildDeepSearchQueries()` 多轮查询、`mergeSearchRounds()` 去重编号、`formatCitations()` / `citeInText()` 引用标注；默认只生成查询不伪造命中，显式 `online:true` 才调用真实搜索服务。
- **记忆增强**：记忆空间解析、文档分块（段落优先 + overlap）、线索句抽取、按标题归一化合并、`memorySearchConfig()` 与空间过滤。
- **辅助工具集**：Markdown 图表 / 日历信息 / AskUser 卡 / `AGNCFG1:` 去密钥配置分享编解码 / 项目模板 / Git 状态摘要 / 时间行 / 模式注入 / ETag 刷新判定。
- **App 高级设置页**：六 Tab（Transformer / 渲染配置 / 工具运行时 / 统计与后台任务 / 深度搜索与记忆 / 辅助工具），独立 `advancedStrings` 8 语查表；顶栏新增入口。
- 回归：后端 `dart test` 468/468（含 `v1426_wiring_test.dart` 6 条主接线回归），AOT 冒烟 46/46（含旧端点零回归）。

## v1.4.25 新增

- Provider 抽象层：OpenAI Chat / OpenAI Responses / Anthropic Messages / Google Gemini 四种原生上游，内置供应商预设、模型能力注册表、分任务模型、自定义 HTTP 头与请求体覆盖。
- `/v1/embeddings`：配置 `gateway.embeddings_provider` 后真实转发；未配置仍返回 501 明确文案（不假装实现）。
- 逐工具三档权限（allow / ask / deny）持久化 + 角色级绑定 + 单工具超时/重试编排。
- 消息全文搜索（倒排索引）、会话收藏 / 文件夹 / 锁定 / 归档 / 批量迁移。
- 文档解析：PDF / DOCX / PPTX / EPUB / ODT / 文本类附件抽取正文；附件本地缓存与文件魔数判 MIME；OCR 提示词工具。
- WebDAV / S3 云同步、自动备份计划、定时触发序列；MCP resources / prompts / 分页 cursor / 自动重连 / streamable-http 解析。
- 迷你 WebUI：Markdown 基础渲染 + 会话列表与历史切换；角色卡 Tavern PNG 内嵌导出、压缩 iTXt 导入、Lorebook / 世界书 / 正则输出过滤。
- App 扩展功能页（工具权限 / 消息搜索 / 会话管理 / 翻译 / 快捷与辅助 / 同步与定时），词条扩至 8 语。

## v1.4.24 新增

- 联网搜索扩展至 12 家 provider（含 9 家 API 型：tavily/exa/jina/brave/searxng + v1.4.33 新增 firecrawl/perplexity/linkup/zhipu）+ 网页正文抓取工具 `scrape_web`；v1.4.33 P1-12 追加服务端渲染抓取规格（Firecrawl / Jina Reader，纯函数构造、如实标注「本地静态抽取未执行 JS 渲染」）与 LLM 驱动多轮深度搜索（`deep_research` 传 `plan:llm`，命中/引用绝不伪造）
- 本地 Skills 协议：`skills/<name>/SKILL.md` frontmatter + 渐进加载 + `load_skill` 工具
- MCP App 配置 UI 与按工具启用（`GET/POST /api/mcp/config`）
- MCP stdio 的 Android 可执行前提探测：缺运行时时给出明确原因并建议改用远程 SSE
- Termux 命令输出回传（写共享文件 + 轮询读回 stdout 与退出码）
- 图片附件按文件魔数判定 MIME、进程内 base64 缓存（不再按扩展名猜、不再每轮重编码）
- 迷你 WebUI 复用同一会话；根 README 与版本号统一为真实技术栈 / 1.4.24

## v1.1.0 新增（历史）

- 默认不再填充任何演示数据（记忆/Key/对话为空，开箱即干净）
- `POST /api/files/upload?name=` 附件真实上传（存 workspace/uploads/）
- 聊天附件消费：文本文件注入上下文（截断 8KB），图片走 OpenAI vision base64 格式
- 上下文按 `max_context_length` 预算裁剪；自动总结达到阈值写入记忆库
- 内置迷你 WebUI：浏览器直接访问 `http://host:port/` 即可聊天
- Android 终端 shell 自动回退（bash → /system/bin/sh）

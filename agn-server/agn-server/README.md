# AGN Server

AGN Studios 后端服务（**v1.4.28**，Dart / shelf 编排 + **Rust `agn-core` 核心层（C ABI `.so`，经 `ffi` 加载）**）。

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
```

> Rust 源码在仓库根 `agn-core/`（不在本 Dart 包内）；`pubspec.yaml` 仅需 `ffi: ^2.1.3`。Rust QR 编码器见 `agn-core/src/qr.rs`（零依赖，`agn_qr_matrix` C ABI）。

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

- 联网搜索扩展至 8 家 provider（含 5 家 API 型）+ 网页正文抓取工具 `scrape_web`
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

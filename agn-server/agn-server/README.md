# AGN Server

AGN Studios 后端服务（**v1.4.26**，Dart / shelf，无 Rust / Cargo 依赖）。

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
- 内置迷你 WebUI：`http://0.0.0.0:11828/`
- 数据目录：`./data/agn_data.json`（首次启动自动种子）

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
lib/bootstrap.dart       启动引导、鉴权 / CORS 中间件、MCP 路由、迷你 WebUI
lib/llm.dart             Agent 主循环、工具声明与执行、上下文压缩、Skills/MCP 注入
lib/gateway.dart         对外 OpenAI / Anthropic 网关
lib/search_service.dart  联网搜索执行（ddg/bing/Tavily/Exa/Jina/Brave/SearXNG/custom）
lib/web_scraper.dart     网页正文抓取
lib/skill_md.dart        本地 SKILL.md frontmatter 解析
lib/mcp_*.dart           MCP 协议 / 传输 / 客户端 / REST 管理
```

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

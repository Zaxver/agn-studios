# AGN Studios

> 单 APK 自给自足的 AI Agent 工具站：**Flutter (Dart) 客户端 + Dart/shelf 内嵌后端**。
> 本仓库托管于 GitLab：`https://gitlab.com/tshe3806/agn-studios`，非 GitHub 镜像。

## 它实际是什么

| 项 | 实际情况 |
|---|---|
| 客户端 | Flutter / Dart（`agn-shell/`），Android 单 APK，**arm64**，minSdk **33**（Android 13+） |
| 后端 | Dart / `shelf`（`agn-server/`），默认内嵌在 App 进程内、仅监听 127.0.0.1:11828 |
| 数据 | 本地 JSON 文件持久化（`agn-data/agn_data.json`，原子写 + 损坏备份） |
| 网关 | 对外 OpenAI 兼容 `/v1/chat/completions` + Anthropic `/v1/messages` 互译，Key 池轮换 |
| 独立部署 | 另提供 `dart compile exe` 产出的 **linux-x64 AOT 二进制**，可 0.0.0.0 对外运行 |

**不是**：不是 Rust / Cargo 项目，没有 `agn serve` CLI，不提供 Linux/Windows x86 桌面发行版，
不依赖 Termux 或 root 即可运行核心功能，也不含任何在线市场 / 商店 / 插件生态分发。

## 功能

- **AI Agent**：50+ 内置工具（文件 / 终端 / HTTP / 计算 / 记忆 / 角色卡 / 会话 / 设备桥接 / 文档解析 / 视觉 OCR / 全文检索 / 翻译）+ MCP 动态工具注入；工具并行执行、逐工具三档权限（允许 / 每次询问 / 禁止）持久化。
- **Provider 抽象层**：OpenAI Chat Completions / OpenAI Responses / Anthropic Messages / Google Gemini 四种原生上游，13 家内置供应商预设、模型能力注册表、分任务模型、自定义 HTTP 头与请求体覆盖、连接测试；`/v1/embeddings` 配置后真实转发。
- **Skills**：本地 Skills 协议（工作区 `skills/<name>/SKILL.md`，frontmatter + 渐进加载），内置技能仓库；**仅本地，无在线市场**。
- **MCP**：JSON-RPC 2.0，远程 SSE server + streamable-http 响应解析、App 内配置 UI、按工具启用、resources / prompts 查询、分页 cursor 与自动重连；stdio 在 Android 单 APK 内因缺少 node/python/uvx 运行时通常不可用，界面已如实标注。
- **联网搜索**：ddg / bing / Tavily / Exa / Jina / Brave / SearXNG / 自定义 endpoint + 网页正文抓取；失败绝不静默吞掉。
- **文档与附件**：PDF / DOCX / PPTX / EPUB / ODT / 文本类附件正文抽取、附件本地缓存、文件魔数判 MIME、视觉模型 OCR。
- **角色卡**：Tavern V1/V2 JSON 与 PNG tEXt 导入（含压缩 iTXt）、JSON / **PNG 内嵌导出**、Lorebook 世界书与正则输出过滤。
- **记忆**：关键词加权 + 同义词 + 时间衰减排序，自动总结写库。
- **数据与扩展**：消息全文搜索、会话收藏 / 文件夹 / 锁定 / 批量迁移、WebDAV / S3 云同步与自动备份、定时触发收件箱、快捷消息、AI 翻译页。
- **高级设置（v1.4.26）**：提示词 transformer 链（think 标签 / 正则 / 模板变量 / 文档前置 / 时间提醒，作用于 system 提示词）、渲染配置（Mermaid / 代码行号 / 思考展开行数 / 字体缩放，随 `done` 事件下发）、工具运行时编排（pre/post Hook 改参改输出、沙箱路径白名单、逐工具超时 / 重试 / 可取消计划）、工具调用实时统计与后台任务板、深度搜索多轮查询 + 引用编号标注、记忆空间 / 文档分块 / 记忆合并、辅助工具集（Markdown 图表 / 日历 / AskUser 卡 / 去密钥配置分享 / 项目模板 / Git 状态摘要 / 时间 / 模式注入 / ETag 刷新判定），共 16 条 `/api/advanced/*` REST 路由（11 条唯一路径）；未配置时全部严格 no-op，历史行为零回归。
- **多语言**：中文（简体）/ English / 日本語 / 한국어 / 繁體中文 / Français / Deutsch / Español，带回退链；高级设置页独立 8 语查表。
- **迷你 WebUI**：浏览器访问 `http://host:11828/` 即可聊天（Markdown 基础渲染、会话列表与历史切换、REST + WebSocket）。
- **本地 Mock 服务端**：`tools/agn_mock_server.py`，12 种预设场景，可完整测试客户端（卡住、快速输出、模拟调用工具等）。

## 快速开始

### 安装 App

从本仓库 **Releases** 下载 `agn-shell-vX.Y.Z.apk`（Android 13+ / arm64），安装即可使用，
无需外部服务。首次启动 OOBE 完成后自动开启局域网访问；建议到「网关设置」开启鉴权并配置访问令牌。

### 独立运行后端（PC / 服务器）

```bash
# 方式一：交付包内的 linux-x64 AOT 二进制（免 Dart 环境）
AGN_DATA=./data ./agn-server 11828

# 方式二：源码运行（需 Dart SDK 3+）
cd agn-server
dart pub get
dart run bin/server.dart 11828
```

- REST：`http://0.0.0.0:11828/api/*`
- 对外网关：`http://0.0.0.0:11828/v1/*`
- WebSocket 聊天：`ws://0.0.0.0:11828/ws`
- 内置 WebUI：`http://0.0.0.0:11828/`

### 从源码构建

```bash
cd agn-shell && flutter pub get && flutter build apk --release
cd agn-server && dart pub get && dart compile exe bin/server.dart -o agn-server
```

> 两个工程保持 `agn-shell/agn-shell` 与 `agn-server/agn-server` 的双层路径依赖，
> 详见 `docs/AGN-交接说明.md`「构建方法」。

## 边界（已确认不做）

Skills / 插件**在线市场**、第三方扩展在线安装与浏览、proot Ubuntu 真实执行、
无障碍 UI 自动化、MediaProjection 截屏、STT/TTS、本地模型推理、媒体生成、浏览器 Agent、
可视化工作流、虚拟形象等需原生服务 / JNI 的能力，均不在本路线内。

## 文档

- `docs/AGN-交接说明.md` —— 完整变更记录、构建方法、包内清单
- `docs/AGN-下一步规划-深度思考与Todolist.md` —— 分期规划与差距排期
- `docs/AGN-AI自动测试提示词.md` —— AI 自动操作与测试提示词
- `tools/agn_gitlab_push.py` —— 每版交付末尾自动同步源码 + 建 tag/Release
- `tools/agn_mock_server.py` —— 本地 Mock 服务端

## License

GPL-3.0

## Contributors

- **Zaxver** — Project owner.
- **My Dear ATRI** — Powerful High-performance Robot.

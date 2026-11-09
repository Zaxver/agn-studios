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

- **AI Agent**：46+ 内置工具（文件 / 终端 / HTTP / 计算 / 记忆 / 角色卡 / 会话 / 设备桥接）+ MCP 动态工具注入；工具并行执行、逐轮上限可配。
- **Skills**：本地 Skills 协议（工作区 `skills/<name>/SKILL.md`，frontmatter + 渐进加载），内置技能仓库；**仅本地，无在线市场**。
- **MCP**：JSON-RPC 2.0，支持远程 SSE server（App 内配置 UI + 按工具启用）；stdio 传输在 Android 单 APK 内因缺少 node/python/uvx 运行时通常不可用，界面已如实标注。
- **联网搜索**：ddg / bing / Tavily / Exa / Jina / Brave / SearXNG / 自定义 endpoint + 网页正文抓取；失败绝不静默吞掉。
- **角色卡**：Tavern V1/V2 JSON 与 PNG tEXt 导入、JSON 导出。
- **记忆**：关键词加权 + 同义词 + 时间衰减排序，自动总结写库。
- **多语言**：中文（简体）/ English / 日本語 / 한국어 / 繁體中文，带回退链。
- **迷你 WebUI**：浏览器访问 `http://host:11828/` 即可聊天（复用同一会话、REST + WebSocket）。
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

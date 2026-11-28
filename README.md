# AGN Studios

> 单 APK 自给自足的 AI Agent 工具站：**Flutter (Dart) 客户端 + Dart/shelf 编排后端 + Rust (`agn-core`) 核心层**。
> 本仓库托管于 GitLab：`https://gitlab.com/tshe3806/agn-studios`，非 GitHub 镜像。
> 应用定位：模仿 Operit 并在其基础上优化和引入功能；技术栈 **rust + flutter**（方案 B：Rust 核心层 + Dart 编排）。

## 它实际是什么

| 项 | 实际情况 |
|---|---|
| 客户端 | Flutter / Dart（`agn-shell/`），Android 单 APK，**arm64**，minSdk **33**（Android 13+） |
| 后端 | Dart / `shelf`（`agn-server/`），默认内嵌在 App 进程内、仅监听 127.0.0.1:11828；负责 REST / WS / SSE 编排 |
| **Rust 核心层** | **`agn-core/`**（零外部 crate，`cdylib`），提供 SHA-256 / HMAC / base64 / FNV-1a / CRC32 / SSE 归并 / token 估算 / 微基准等原语，经稳定 **C ABI** `agn_*` 暴露；Dart 侧 `ffi` `dlopen` 加载，android arm64 `.so` 打进 APK、linux-x64 `.so` 供 AOT 后端加载 |
| 数据 | 本地 JSON 文件持久化（`agn-data/agn_data.json`，原子写 + 损坏备份） |
| 网关 | 对外 OpenAI 兼容 `/v1/chat/completions` + Anthropic `/v1/messages` 互译，Key 池轮换 |
| 独立部署 | 另提供 `dart compile exe` 产出的 **linux-x64 AOT 二进制**，可 0.0.0.0 对外运行 |
| 局域网 | 全网卡绑定 + `/agn.json` 设备发现 + `/api/lan/status` 状态与自检；回环冷启动专项回归，不因 Rust `.so` 缺失而打不开 |

**关于 Rust 的定位与降级**：Rust 只承担性能敏感/密码学/编码/流解析原语，跑在后端 isolate 热路径，UI isolate 不碰 FFI；`.so` 缺失、ABI 不匹配或任意运行期异常都**自动降级为纯 Dart 实现**，功能一致、性能略低，绝不导致应用打不开。方案 B 是渐进落地：PTY / JS / proot 等重能力仍待后续期。

**不是**：没有 `agn serve` CLI，不提供 Linux/Windows x86 桌面发行版，不依赖 Termux 或 root 即可运行核心功能；
不含任何在线市场 / 商店 / 插件生态分发；语音能力（TTS/STT、音频/音乐生成、播放、语音通话）按 2026-11-24 终局批示全量移植（v4 需求清单 12-A、P0，原「完全静音」红线已解除，实现归语音批），虚拟形象暂缓。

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
- **WebUI v2（v1.4.27 完整可用）**：浏览器访问 `http://host:11828/` 即可获得对齐 APK 的简要体验——会话列表/新建/切换/改名/删除、`/ws` WebSocket 流式输出、停止保留已生成内容、Markdown **先转义再渲染**、思考/工具块、模型与连接/设置面板、错误可见、断线重连、深浅色自适应；附件不支持时如实禁用（不伪造成功）。不另立前端工程，同源直连真实 REST + WS。
- **Rust 核心层与性能护栏（v1.4.27）**：`agn-core` 零依赖 C ABI，Dart FFI 优雅降级；`/api/rust` 状态、`/api/rust/bench` 微基准；每轮 `done` 带 `content_digest`（FNV-1a 64）与 `rust_engine`；`cargo test` / `clippy` 0 warning / 真实 C 程序链接 `.so` 冒烟。
- **广播局域网与设备发现（v1.4.27）**：`/agn.json`（免鉴权服务元信息）、`/api/lan/status`（绑定地址 / 鉴权 / 可访问 URL / 自检 / Rust 状态 / 未鉴权告警）；网络探测带超时、吞异常、不阻塞冷启动；冷启动与「打不开」专项回归。
- **Agent 主循环工具化（v1.4.27 假 ✅ 清零）**：13 个 advanced 工具（`deep_research` 真实联网 / `cite_text` / 记忆候选 / 合并 / 文档分块 / 图表 / 日历 / AskUser / 配置分享 / 项目模板 / Git 摘要 / 模式注入 / 时间）注册进模型可自主调用的 `_toolSchemas()` 与 `_runTool()`；后台任务通知由 `buildSystem()` 注入下一轮；Mermaid / QR / 工具测试器在无渲染器/编码库时如实标注源码视图或文本分享，不伪造图形。
- **Rust QR 真二维码（v1.4.28）**：`agn-core/src/qr.rs` 零依赖手写编码器（版本 1~10 / GF(256) RS 纠错 / 8 掩码罚分择优），经 C ABI `agn_qr_matrix` + Dart FFI 返回真实 0/1 模块矩阵，前端 `CustomPainter` 真绘制；**纯 Dart 降级不伪造二维码**。与 Python `qrcode` 标准实现逐点一致 44/44，OpenCV 解码 11/13（2 例为解码器掩码缺陷，非 Rust 错误）。
- **Agent 能力平台化（v1.4.28）**：`api_v1428.dart` 22 条路由（子 Agent/A2A CRUD + Agent Card + 真实委派、记忆图谱、ToolPkg 本地 manifest、代理配置、models.dev 内置目录、翻译历史、收件箱、渲染配置、工具试跑、QR 矩阵）；6 个工具注册进主循环可自主调用；`llm.dart` 真实 HTTP 代理（回环直连、未配置不触碰网络路径）与 `delegateToSubAgent()`（无 Key 如实失败）；ToolPkg 含 `url/downloadUrl/remoteUrl` 等在线分发字段一律拒绝（G8，在线市场永久排除）。
- **前端真渲染与全量本地化（v1.4.28）**：Mermaid flowchart/graph 子集真渲染（时序/甘特等如实回退源码）、QR 配置分享真二维码、工具测试器顶栏入口接真实后端、翻译历史落盘、ko / zh_hant 主字典补到 918 条全量（覆盖 100% 指覆盖非质量；字表/机器辅助译文如实标注未经母语审校）。
- **原生能力平台通道骨架 + Rust 重能力渐进（v1.4.29）**：`agn-core/src/native_ui.rs` / `native_exec.rs` 零依赖手写 11 个纯计算原语（无障碍节点树扁平化/查询、屏幕帧 RLE/差分压缩、PTY/ANSI 流解析、工作流 DAG 拓扑/环检测、增量写 patch 深合并、proot 命令静态校验、GGUF 头解析），经统一 C ABI `agn_native_dispatch(op, payload)` 暴露；`agn_ffi.dart` 懒绑定 + 优雅降级（不伪造结果）；`api_v1429.dart` 提供能力矩阵 / 原语分派 / 探测归一化 / 健康自检 REST；`native_capabilities.dart` 定义 18 项**诚实能力矩阵**（状态只有 `primitive_ready / skeleton / needs_permission / needs_device`，`implemented_on_device=0`）。Kotlin 新增独立 `agn/native` 探测通道（`NativeCapabilities.kt`，真实权限/硬件探测 10 项 + 系统设置跳转，`available` 恒 false），MainActivity 仅追加 2 行、Manifest 只加 3 条权限、不注册新组件（守住「别修坏」）。前端 `NativeCapabilitiesScreen` 醒目 disclaimer + 分组能力卡片 + 4 色状态徽标，严禁「已完成/✅」。
  - **🔴 如实边界**：系统级真执行（无障碍点击 / MediaProjection 截屏 / proot 真跑 / 本地 GGUF 推理 / Shizuku ADB 等）需真机 + 用户授权，**本版只交付骨架与原语，绝不冒充已完成**；线上市场 / 一切发声 / 虚拟形象维持永久排除。
- **会话编排与创作能力（v1.4.30）**：第 3 期第 1 批，6 项**纯软件可离线完整验证**的能力全部真接线，不停留在配置层：
  - **并行对话（P2 A-4）**：`parallel_chat.dart` 会话级生成任务表（并发上限热调 1..8 / 状态机 / 按 convId 取消 / 僵尸清理）+ `llm_context.dart` 基于 **Dart Zone** 的请求级状态隔离；`llm.dart` 6 个请求级字段 getter 化 + `kBridgeZoneKey` 隔离 bridge，修掉 `LlmService` 单例在多流并发时互相覆盖的**真实缺陷**（30+ 读取点零改动、单流旧行为逐字不变）；`chat.dart` tryAcquire / runZoned / 双保险取消 / finally 清理。
  - **多角色群聊 / @ / 独立历史（A-8）** 与 **角色卡结构化生成（A-9）**：`group_chat.dart` / `card_generator.dart` + 10 条 REST；角色卡**不接真上游**（`upstream_called=false`），AI 真生成需上游 Key，绝不伪造卡片内容。
  - **代码 Diff（A-6，G1/G2）**：`agn-core/src/diff.rs` 零依赖手写行级 LCS diff / hunk 合并 / 统计 / patch 还原 3 个原语，链入统一 `agn_native_dispatch`（op 由 11 → **14**）；`/api/code/diff` 在 `.so` 缺失时如实 503 + `dart-fallback`。
  - **渲染配置前端真生效（§4.2-21）**：`render_config.dart` 7 键模型 + `configurable_content_view.dart` 真渲染（行号 / 折叠 / 引用高亮 / 字号 / 思考尾部 / mermaid / LaTeX 如实源码），`main_screen._md()` 按内容真切换，纯文本零回归。
  - **WebUI v2 深度体验（§4.2-22）**：单页增强多会话并行流式按 `conversation_id` 隔离、会话搜索/重命名/置顶/删除、模型与参数、Markdown/JSON 导出、快捷键、错误重试 + 指数退避重连、思考尾部折叠；附件上传继续如实禁用。
  - `api_v1430.dart` 17 条 REST + `OrchestrationScreen` 四 tab 页（并行任务 / 群聊 / 角色卡 / 代码 Diff）+ 独立词条，抽屉入口挂主界面。
  - **🔴 如实边界**：OAuth 账号态 / SSH-SFTP / 内置浏览器 Agent 化 / 自定义 JS 搜索 / M3 动态取色 / 角色卡真上游生成，以及 18 项系统级真执行仍需真机 + 用户授权或后续期，**本版绝不冒充完成**；在线市场 / 一切发声 / 虚拟形象继续永久排除或暂缓。
- **软件侧收口（v1.4.31）**：第 3 期第 2 批，把 v1.4.30 之后**无需真机、可离线完整验证**的 6 项能力收口，方案 B（rust + flutter）不变：
  - **A-2 OAuth2 账号态**：`account_workspace.dart` PKCE verifier / S256（RFC 7636 附录 B 已知向量）、授权 URL 构造、token 解析 + 脱敏、状态机（pending / active / expired / refresh_failed / revoked）、state CSRF 校验；`webview_authorization_available=false`。
  - **A-5 SSH/SFTP 工作区数据层**：目标解析（含 IPv6 / SCP 冒号风格）、`..` 穿越防护、命令白名单 + shell 元字符拒绝、主机密钥指纹格式；`connect` 如实 **503** `ssh_transport_not_available`，**绝不伪造已连接**。
  - **A-7 浏览器 Agent 数据层**：URL 规范化、HTML 元数据静态抽取、动作指令白名单；`webview_available=false`。
  - **A-9 角色卡真上游生成**：`creation_software.dart` + `llm.dart` 公开 `completeOnce` 包装，`POST /api/card/generate` **真的调用上游** → 结构化解析 → 校验；无 Key / 空响应 / 非法输出 / 异常一律如实失败，绝不伪造卡片。
  - **A-15 自定义 JS 搜索（rust）**：`agn-core/src/js_lite.rs` 零外部 crate 手写 JSON 解析 + JS **子集**求值器（短路逻辑、比较、路径、`.length`、6 个纯函数），3 op 经统一 C ABI 追加（ops 14 → **17**）；拒绝 `fetch()` 等任意调用，**不是 QuickJS/JNI**。
  - **A-16 Material 3 取色**：纯 Dart HSL↔hex、13 档 tonal palette、明暗色角色组装，`hct_exact=false` / `dynamic_from_wallpaper=false` 如实标注。
  - `api_v1431.dart` **21 条 REST** + `/api/v1431/health` 自检；C ABI smoke 45 项、后端单测 +27（923/1skip）、AOT 冒烟 **127/127**、Rust `cargo test` **219/219**。
  - **🔴 如实边界**：WebView 真授权页、dartssh2 真传输、浏览器真渲染 / 交互、QuickJS-JNI、Android 12+ 壁纸动态取色、C6 联网切 Operit 当前版，以及 18 项系统级真执行仍需真机 + 授权或后续期，**绝不冒充完成**；在线市场 / 一切发声 / 虚拟形象继续永久排除或暂缓。
- **真机侧先行（v1.4.32）**：用户「先尝试，如实在不行就放着我稍后测试」。修正两项「需真机」误判并真跑通，方案 B（**rust + flutter**）不变：
  - **真实 SSH/SFTP 传输**：`ssh_transport.dart`（`dartssh2` 纯 Dart，零 JNI / 零平台通道）—— agn-server 跑在 linux-x64 AOT，**无需 Android 真机**。真实 OpenSSH `sshd` 公钥认证 + `exec` 真实退出码 + SFTP 写/读/stat/list/mkdir/rename/remove，集成测试 **7/7**；命令白名单、路径边界、主机指纹可选校验齐备。
  - **真实 OAuth2 token 端点交换**：`oauth_exchange.dart`（`dart:io HttpClient`，固定 `Content-Length`），真实 HTTP POST + 真实响应解析 + 复用 v1.4.31 脱敏；授权码 / refresh 两 grant 单测 **9/9**，**明文 token / client_secret 绝不回显**。
  - `api_v1432.dart` **8 条 REST** + `/api/v1432/health`；与 v1.4.31 `/api/workspace/ssh/*` 数据层完全隔离，旧路由零改动。
  - **真实缺陷修复**：真执行后暴露 `normalizeRemotePath` 会把 `base/../../etc/passwd` 折叠成 `/etc/passwd` 且仍返回 ok:true（曾真的读到系统文件）→ 补 `sshPathWithinRoot` 前缀校验 + SFTP `realpath` 二次校验，单测与真连集成测试钉死回归。
  - **C6 基线切换**：弃用 RikkaHub 2.5.6 旧快照 → `AAswordman/Operit` v1.12.2（main `7a39941bad80`）+ Operit 2（Rust + Flutter）方向对齐；复比见 `docs/AGN-C6-Operit-当前版复比.md`。
  - **真机侧地基**：`DynamicColorChannel.kt`（API 31+ WallpaperColors 读 seed，失败如实回落）+ `dynamic_color_service.dart`；QuickJS NDK 交叉编译地基（`tools/build_quickjs_groundwork.py`，arm64 `.so` 1.2 MB / 6 个 `JS_*` C API + linux 版真求值 43）。
  - 全量验收：Rust 219/219 + clippy 0 warning + C ABI smoke 45 项、后端 943/8skip、前端 297/297、AOT 冒烟 **142/142**、APK **90.1 MB**（`versionCode=40`）、源码包 **279 文件 / 2.14 MB**。
  - **🔴 如实边界**：WebView 真授权页 UI 与浏览器 WebView 真渲染/交互**本版未实现**；QuickJS-JNI 完整引擎（JNI 桥未接）、Android 12+ 动态取色真机有效性、18 项系统级真执行仍需真机 + 授权。逐项「怎么测 / 预期 / 失败判定」见 `docs/AGN-待真机测试清单.md`，**绝不冒充完成**；在线市场 / 一切发声 / 虚拟形象继续永久排除或暂缓。
- **Function 阶段（v1.4.33）**：按 GitLab 远端 `main` 两份再次分析报告最大程度补齐「接线断点 + 薄封装」，方案 B（**rust + flutter**）不变：
  - **P0 六项接线**：5 个 Kotlin 原生通道接进 Dart（`device_tool_router.dart` / `bridge_dispatch.dart`，未知工具逐字回落旧 su 链路）、13 个新工具注册进 Agent 工具链、能力矩阵升级为「代码接线事实 + 真机证据 ledger 回填」（`implemented_on_device` 默认 0、静态状态不改）、OAuth 账号闭环（`oauth_token_vault.dart` 进程内存态 + 主循环 active token 优先 + 过期真刷新 + 失败回落 Key 池）、浏览器 Agent 闭环（页面动作先过 `/api/browser/*` 校验，`browser_*` 工具下发活跃 WebView 页，截图如实不可用）、待真机清单与 4 份历史文档口径同步。
  - **P1 深度**：四协议多轮工具调用、子 Agent 真循环、群聊真按 persona 生成发言、Skills frontmatter 真消费（`allowed-tools` 执行期裁剪 / 角色绑定 / 渐进加载真工具 schema）、搜索升级（**12 家 provider / 9 家 API 型**、服务端渲染抓取规格、`DeepSearchPlanner` LLM 驱动多轮 + 引用标注）。
  - 全量验收：Rust 219/219 + clippy 0 warning + C ABI PASS、后端 `dart analyze` 0 issue / `dart test` **1067+8skip**、前端 `flutter analyze` 0 error/0 warning / `flutter test` **343**、AOT 冒烟 **150/150**、APK **97.4 MB**（`versionCode=41`）、源码包 **309 文件 / 2.75 MB**。
  - **🔴 口径更新**：上方 v1.4.32 的「WebView 授权页 / 浏览器真渲染未实现」「QuickJS JNI 桥未接」已随用户新推代码与本版接线闭环为 **「代码已实现、待真机验证」**；QuickJS `.so` 运行时真加载 / ToolPkg 运行时 / 系统级真执行仍需真机，不冒充完成。详见 `docs/AGN-Function阶段交付说明-v1.4.33.md` 与 `docs/AGN-待真机测试清单.md`。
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
- 内置 WebUI v2：`http://0.0.0.0:11828/`
- Rust 状态 / 微基准：`GET /api/rust`、`POST /api/rust/bench`
- 局域网状态 / 设备发现：`GET /api/lan/status`、`GET /agn.json`

### 从源码构建

```bash
# 1) Rust 核心层（需 Rust + Android NDK r28 的 aarch64-linux-android target）
cd agn-core && bash build.sh          # cargo test → host .so → C ABI smoke → arm64 .so
#    产物：顶层 libagn_core.so（AOT 用）、agn-shell/.../jniLibs/arm64-v8a/libagn_core.so（APK 用）

# 2) Dart 后端 + Flutter 客户端
cd agn-server && dart pub get && dart compile exe bin/server.dart -o agn-server
cd agn-shell && flutter pub get && flutter build apk --release
```

> `build.sh` 会校验 C ABI 导出符号并用真实 C 程序链接 `.so` 冒烟；Android target 不可用时明确标注降级，
> 不伪报成功。Dart 两个工程保持 `agn-shell/agn-shell` 与 `agn-server/agn-server` 的双层路径依赖；
> 详见 `docs/AGN-交接说明.md`「构建方法」与 `agn-core/README.md`。

## 边界（2026-11-10 路线转向后确认）

- **永久不做**：Skills / 插件**在线市场**、第三方扩展在线安装与浏览、任何在线商店 / 生态分发；
  ~~**整个应用完全静音**——TTS/STT、音频/音乐生成、提示音、媒体播放、音乐队列、语音通话一律不做~~（红线已于 2026-11-24 终局批示解除：v4 需求清单 12-A 全量移植、P0，实现归语音批）；虚拟形象暂缓。
- **已解禁为待办（不再不做）**：proot Ubuntu 真实执行、无障碍 UI 自动化、MediaProjection 截屏、
  本地 MNN/GGUF 推理、媒体生成（语音部分按 v4 12-A 全量移植，归语音批）、浏览器 Agent、可视化工作流、Room/ObjectBox 等原生能力，
  以及 Shizuku ADB / 悬浮窗 / Tasker / 蓝牙 / SAF / 前台服务 / QuickJS-JNI / PTY / 桌面小组件等 B 类能力。
  这些随方案 B 的 Rust 核心层与 Kotlin 平台通道分期落地，详见 `docs/AGN-路线转向-完整待办清单.md`。
- **G2 性能红线**：引入新语言/套件不得导致应用卡顿；FFI 同步调用只在后端 isolate，UI 帧率不受影响。

## 文档

- `docs/AGN-交接说明.md` —— 完整变更记录、构建方法、包内清单
- `docs/AGN-下一步规划-深度思考与Todolist.md` —— 分期规划与差距排期
- `docs/AGN-路线转向-完整待办清单.md` —— 路线转向后的完整待办基线（P0/P1/P2/P3 与验收口径）
- `docs/AGN-Studios-GitLab-发布清单.md` —— tag / Release / Assets 清单
- `docs/AGN-AI自动测试提示词.md` —— AI 自动操作与测试提示词
- `docs/AGN-Mock服务端-使用说明.md` —— 本地 Mock 服务端用法
- `agn-core/README.md` —— Rust 核心层的 C ABI / 降级语义 / 双平台构建
- `tools/agn_gitlab_push.py` —— 每版交付末尾自动同步源码 + 建 tag/Release
- `tools/agn_mock_server.py` —— 本地 Mock 服务端
- `tools/smoke_v1427.py` / `tools/smoke_v1428.py` / `tools/smoke_v1429.py` / `tools/smoke_v1430.py` —— AOT 冒烟（Rust 接入 / 局域网 / WebUI v2 / 降级 / 零回归；v1429 追加原生能力矩阵 / 11 op 真实调用；v1430 追加并行任务表 / 群聊 / 角色卡 / 代码 Diff / 渲染配置 / 聚合自检）
- `tools/pack_source_v1428.py` / `tools/pack_source_v1429.py` / `tools/pack_source_v1430.py` —— 源码打包（Dart 双工程 + `agn-core/` Rust crate）
- `agn-core/src/native_ui.rs` / `agn-core/src/native_exec.rs` —— v1.4.29 Rust 原生原语（11 op，统一 C ABI 分派）
- `agn-core/src/diff.rs` —— v1.4.30 代码 Diff 原语（LCS / stat / patch，3 op；合计 14 op）
- `src/agn-server/agn-server/lib/api_v1430.dart` / `parallel_chat.dart` / `llm_context.dart` / `group_chat.dart` / `card_generator.dart` —— v1.4.30 会话编排与创作后端
- `src/agn-shell/agn-shell/lib/screens/orchestration_screen.dart` / `lib/services/render_config.dart` / `lib/widgets/configurable_content_view.dart` —— v1.4.30 前端编排页与渲染配置真生效
- `agn-core/src/js_lite.rs` —— v1.4.31 JS 子集搜索原语（3 op；合计 17 op）
- `src/agn-server/agn-server/lib/api_v1431.dart` / `account_workspace.dart` / `creation_software.dart` —— v1.4.31 软件侧收口后端
- `src/agn-server/agn-server/lib/ssh_transport.dart` / `oauth_exchange.dart` / `api_v1432.dart` + `test/v1432_*_test.dart` —— v1.4.32 真实 SSH/SFTP 传输、OAuth token 交换与回归测试
- `src/agn-shell/agn-shell/android/.../DynamicColorChannel.kt` / `lib/services/dynamic_color_service.dart` —— v1.4.32 动态取色平台通道与回落（真机行为待测）
- `tools/build_quickjs_groundwork.py` / `smoke_v1432.py` / `pack_source_v1432.py` —— v1.4.32 QuickJS 地基、AOT 冒烟与源码包脚本
- `docs/AGN-C6-Operit-当前版复比.md` / `docs/AGN-待真机测试清单.md` —— v1.4.32 新增参照基线复比与真机测试交接

## License

GPL-3.0

## Contributors

- **Zaxver** — Project owner.
- **My Dear ATRI** — Powerful High-performance Robot.

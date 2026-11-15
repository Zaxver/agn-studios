# AGN · C6 参照基线切换与差异复比（v1.4.32）

> **⚠️ v1.4.33 Function 阶段口径更新（2026-11-15）**：本文表格里
> 「仅 WebView 授权页 UI 待真机」「浏览器 Agent 真渲染交互待真机」「QuickJS
> JNI 桥 / MethodChannel 仍待」「`implemented_on_device=0`」「搜索 8 家」等
> 表述是 **v1.4.32 历史状态**。按 GitLab 远端 main 最新源码与两份再次分析报告，
> v1.4.33 已把 P0 六项接线断点与 P1 深度补齐：5 个原生通道接进 Dart + 13 个新
> 工具、能力矩阵改「代码接线事实 + 真机证据 ledger 回填」、OAuth 账号闭环、
> 浏览器 Agent 闭环、四协议多轮工具、子 Agent 真循环、群聊真生成发言、Skills
> frontmatter 真消费；P1-12 搜索升级到 **12 家 provider（9 家 API 型）** +
> 服务端渲染抓取规格 + LLM 驱动多轮深度搜索。上述均为「**代码链路闭环 + 离线
> 验证**」，真机渲染 / 授权 / JNI 运行时加载 / 系统级真执行仍待真机，**不冒充
> 完成**。当前准确口径见《AGN-待真机测试清单.md（v1.4.33）》与
> 《AGN-Function阶段交付说明-v1.4.33.md》。本文历史记录原样保留，仅作沿革参考。

> 采集日期：**2026-11-13**。数据来源：GitHub REST API（`api.github.com`）只读查询，
> 未 clone 上游仓库、未复制任何上游源码。本文只做**能力对标与架构参照**，
> 不引入 Operit 代码。Operit 主线许可证为 **LGPL-3.0-only**，若未来要合并其
> 代码必须另行处理许可证与署名，本版不涉及。

## 一、基线切换结论

| 项 | 旧基线 | 新基线（本版启用） |
|---|---|---|
| 参照对象 | RikkaHub 2.5.6 旧快照 | **Operit 当前版** |
| 主线仓库 | — | [`AAswordman/Operit`](https://github.com/AAswordman/Operit) |
| 最新 Release | — | **v1.12.2**（`Operit AI V1.12.2`，2026-09-18） |
| main HEAD | — | **`7a39941bad80`**（2026-11-12，`bump version to 1.12.2+2`） |
| 主语言 / 许可证 | — | Kotlin / LGPL-3.0-only，9,551 stars |
| **第二代跨端实现** | 无 | [`AAswordman/Operit2`](https://github.com/AAswordman/Operit2)：**Rust 运行时 + Flutter 客户端 + CLI/TUI**，主语言 Rust，2026-11-12 有提交，698 stars |

**关键结论**：AGN 长期锁定的「**rust + flutter**」技术栈，与 Operit 官方第二代
（Operit 2）的方向一致；但两者是**独立实现**，架构并不相同 —— Operit 主线仍是
Kotlin + JNI 重模块，Operit 2 才转向 Rust/Flutter。AGN 的 Rust 是**零外部 crate
的 C ABI 原语层**（`agn-core`），Flutter 侧是**单 APK + 内嵌 Dart/shelf 后端 +
linux-x64 AOT**，不是 Operit 的 Kotlin 多模块 + CMake/JNI 组合。因此对标应看
**能力覆盖**，不是照搬模块结构。

## 二、Operit 当前版模块结构（`main` 根目录）

| 目录 | 用途 | 与 AGN 的关系 |
|---|---|---|
| `app/` | 主 Android 应用、工具系统、ObjectBox 模型 | 对应 AGN `src/agn-shell/` |
| `quickjs/` | **QuickJS JNI 模块**（CMake 拉上游 C 源码 + `quickjs_jni.cpp` + Kotlin Runtime/HostBridge/兼容层） | 对应 AGN P1-15；**其 README 明确写「还没有接到 app 模块」** |
| `llm/llama/`、`llm/mnn/` | llama.cpp / MNN 本地推理（CMake/JNI） | 对应 AGN 18 项系统级中的本地 GGUF/MNN，需真机算力 |
| `terminal/` | Ubuntu 24.04 用户空间（Git 子模块）、多终端会话 | 对应 AGN P1-1 proot / PTY，需真机 |
| `web-chat/` | React + Vite Web Chat 前端 | 对应 AGN WebUI（shelf 内嵌 HTML，非 React） |
| `examples/` | JS/TS ToolPkg 示例（聊天/搜索/绘图/浏览器自动化/系统控制/地图） | 对应 AGN 自定义 JS 搜索；AGN **不做在线扩展分发** |
| `avator/` | DragonBones / FBX / MMD 虚拟形象运行时 | AGN **虚拟形象暂缓**，不对标 |
| `showerclient/` | Shower 虚拟显示客户端 | 需权限与真机 |
| `docs/`、`ci/`、`tools/` | 文档、CI、构建脚本 | — |

## 三、能力清单（摘自 README `Highlights` / `Main Features` / `Project Evolution`）

- 云端与本地模型：OpenAI Chat/Responses、Anthropic、Gemini 及兼容服务；GGUF/MNN 本地推理。
- **工具与设备自动化**：PhoneAgent/AutoGLM 视觉屏幕理解、无障碍点击、悬浮窗、虚拟显示（需权限与设备支持）。
- **工作区**：应用内目录、SAF、**SSH / SFTP 文件系统**；项目模板覆盖 Web/Android/Flutter/Node/TS/Python/Java/Go。
- **终端**：Ubuntu 24.04 用户空间、多会话、Python/Node/vim/SSH/tmux、Logcat/SQLite/Git/APKTool。
- **浏览器 Agent**：自主导航 / 抽取 / 交互。
- **角色与编排**：角色卡绑定独立模型/记忆/工具包/Skills/MCP，群聊编排，工作流，Artifact。
- **扩展体系**：ToolPkg、MCP（本地/远程，uvx/npx）、Skills、**统一在线市场**（搜索/安装/管理）。
- **语音与媒体**：TTS/STT 独立服务档案、绘图、语音。
- **Web Chat / HTTP API**：默认关闭，启用前需审阅网络暴露与 bearer token。
- 版本演进：2025-04~08 工具调用/MCP/语音/角色卡 → 2025-09~12 Ubuntu 终端/记忆/MNN/**SSH 工作区**/GUI 自动化/Skill → 2026 工作流/GGUF/**浏览器 Agent**/群聊/Web Chat/ToolPkg/统一市场。
- v1.12.2（2026-09-18）重点：Token 用量账本与统计、TTS/STT 服务档案、按窗口重建记忆、DeepSeek Harness、MiniMax/OpenCode Zen/xAI Grok/**OpenAI Codex OAuth**、按提供商配置思考深度、ToolPkg 版本化 API、数据库健康检查修复、主进程/插件 QuickJS/终端/设备性能监控、日语本地化；以及大量工具调用配对、群聊重复发送、长工具结果被截断等稳定性修复。

> **对齐提示**：v1.12.2 修复清单里「工具调用与结果配对」「群聊编排重复发送」「长工具结果被提前丢弃」「媒体能力测试把『已连通』误判为『能力已验证』」，与 AGN 早期的缺陷反馈高度重合。AGN 的「如实边界 / 不冒充完成」口径（G7）正好对应最后一条。

## 四、AGN v1.4.32 对照矩阵

| 能力 | Operit 当前版 | AGN v1.4.32 | 判定 |
|---|---|---|---|
| 技术栈 | 主线 Kotlin + JNI；Operit 2 = Rust + Flutter | Rust (`agn-core` C ABI) + Flutter + Dart/shelf | **方向一致，实现独立** |
| SSH / SFTP 工作区 | 有（文件系统级） | **v1.4.32 真传输**：dartssh2 公钥认证 + exec + 7 个 SFTP op，真实 OpenSSH 端到端 7/7 | ✅ 已可离线完整验证 |
| OAuth2 账号态 | 有（含 Codex OAuth） | v1.4.31 PKCE/token 生命周期/状态机 + **v1.4.32 真实 token 端点交换**（`oauth_exchange.dart` 真 HTTP POST、明文不回显）；**仅 WebView 授权页 UI 待真机** | ✅ 交换链路已可离线完整验证 |
| 浏览器 Agent | 有（自主导航/交互） | v1.4.31 数据层（URL/元数据/动作校验）；**真渲染交互待真机** | 🔶 差距最大项之一 |
| 自定义 JS 搜索 | ToolPkg JS/TS + QuickJS JNI 模块（**未接 app**） | v1.4.31 Rust `js_lite.rs` 子集（3 op，零外部 crate，统一 C ABI）；**v1.4.32 追加 QuickJS 地基**：quickjs-ng 经 NDK 交叉编译出 arm64 `.so`（1.2 MB，`JS_Eval` 等 6 个 C API 导出）+ linux 版真求值 43；**JNI 桥 / MethodChannel / 真机验证仍待** | 🔶 双方均未接完整引擎，AGN 已备可复现地基 |
| 角色卡 / 群聊 / 编排 | 有 | v1.4.30 结构化角色卡 + 多角色群聊 + 会话级并行任务表；v1.4.31 角色卡**真上游生成** | ✅ 已交付 |
| M3 取色 | 有 Material Symbols / 主题 | v1.4.31 纯 Dart tonal palette；**v1.4.32 追加** `DynamicColorChannel.kt`（API 31+ WallpaperColors 读 seed）+ `dynamic_color_service.dart`（取不到色如实回落、`hct_exact=false`），Gradle 编译与 5 条 Dart 单测通过；**换壁纸后颜色是否真变化待真机** | 🔶 算法 + 通道已备，真机行为待测 |
| 本地模型 / 终端 / 无障碍 / 悬浮窗 | 有（llama.cpp/MNN/Ubuntu/AutoGLM） | 18 项系统级能力诚实矩阵 `implemented_on_device=0` | ❌ 需真机 + 用户授权 |
| 在线市场 / ToolPkg / Skills / MCP 分发 | 有统一市场 | **永久不做**（用户明确约束） | ⛔ 不对标 |
| TTS / STT / 语音 / 一切发声 | 有独立服务档案 | **永久不做** | ⛔ 不对标 |
| 虚拟形象 | `avator/` 三套运行时 | **暂缓** | ⛔ 暂不对标 |
| 局域网广播 | 未见明确同类 | AGN 已有，**本轮及后续保持不动** | ✅ 保持现状 |

## 五、差距与后续优先级（如实，不冒充完成）

1. **仍需真机 + 用户授权**：WebView 真 OAuth 授权页 / token 端点真交换、浏览器 WebView 真渲染与交互、QuickJS-JNI 完整引擎、Android 12+ 壁纸动态取色、18 项系统级真执行（无障碍点击、MediaProjection、proot rootfs、本地 GGUF/MNN、Shizuku、悬浮窗、前台服务、PTY 多会话、蓝牙族、SAF 等）。
2. **仍需联网持续跟踪**：本基线为 2026-11-13 快照；Operit 主线与 Operit 2 均在活跃提交（main 分别于 2026-11-12 有更新）。后续每版应重查 `releases/latest` 与 main HEAD，刷新本表。
3. **本版已消除两项误判**（v1.4.31 把后端能力错当成 Android 端能力）：
   - 「真实 SSH/SFTP 传输」：agn-server 跑在 linux-x64 AOT、`dartssh2` 是纯 Dart，**无需 Android 真机**。本版起真实 OpenSSH sshd 完成公钥认证 + exec + 7 个 SFTP op 的端到端验证（集成测试 7/7），并借此发现并修复了 `../../etc/passwd` 的真实路径穿越缺陷。
   - 「token 端点真交换」：本质是一次普通 HTTPS POST，同样无需真机。本版用真实 `HttpClient` + 本地真实 HTTP provider 跑通授权码/刷新两种 grant（单测 9 条），并修正了 chunked → 固定 `Content-Length` 的兼容性问题。
   - **仍需真机的是 UI / 平台通道部分**：WebView 授权页、浏览器真渲染与交互、QuickJS-JNI 完整引擎、Android 12+ 壁纸动态取色、18 项系统级真执行。见《AGN-待真机测试清单.md》。

## 六、持续跟踪机制

- 每版发布前用只读 API 重查：`/repos/AAswordman/Operit/releases/latest`、
  `/repos/AAswordman/Operit/commits/main`、`/repos/AAswordman/Operit2/commits/main`。
- 版本或能力有变化时更新本文 §一 / §四，并在 `AGN-交接说明.md` 该版变更记录里引用。
- **不 clone、不复制、不引入上游源码**；AGN 保持自用、零后门、真实 `data/` 不触碰。

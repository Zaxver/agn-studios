# AGN 路线转向后的完整待办清单

> **⚠️ v1.4.33 Function 阶段口径更新（2026-11-15）**：本文 §11 及文末
> 「P1-6 浏览器 Agent `skeleton`」「T2 / T3 **本版未实现**」「QuickJS JNI 桥
> 未接」「能力矩阵 `implemented_on_device` 恒为 0」「搜索 8 家」等均为
> **v1.4.26~v1.4.32 历史状态**。按《Function-Phase-Task-Analysis.md》/
> 《Latest-check.md》两份报告，v1.4.33 已把 Function 阶段的「接线断点 + 薄封装」
> 最大程度补齐：P0 全部 6 项、P1-7 四协议多轮工具、P1-8 子 Agent 真循环、
> P1-9 群聊真生成发言、P1-10 Skills frontmatter 真消费、P1-12 搜索升级
> （12 家 provider / 服务端渲染抓取规格 / LLM 驱动多轮 + 引用标注）。
> **P1-11（QuickJS `.so` 运行时真加载 / ToolPkg 运行时）仍需真机，如实留待。**
> 当前准确口径见《AGN-待真机测试清单.md（v1.4.33）》与
> 《AGN-Function阶段交付说明-v1.4.33.md》。本文历史记录原样保留，仅作沿革参考。

> **基线**：GitLab `main@6041450` / v1.4.26+34（25 tag / 25 Release），52,295 行 Dart、后端 lib 39 文件、后端 test 28 文件（468/468）。
> **依据**：用户 2026-11-07 路线转向指令 +《AGN-v1.4.26-核验-剩余待补.md》+《AGN-v1.4.23-复比-剩余差距.md》+ 本轮源码级核验（档 C「假 ✅」）。
> **状态**：**第 0 期（P0 四项）已由 v1.4.27 落地并验收**；P1/P2/P3 仍为后续期。Rust 落地形态已由用户拍板 **方案 B · Rust 核心层 + Dart 编排**（§10 分叉已关闭）。详见文末「§11 执行进度」。
> **新定位**：完全模仿 Operit，并在其基础上优化和引入功能；**可转向原生 Agent 平台**。

---

## 0. 决策变更总表（相对上一版清单）

| 条目 | 原状态 | 新状态 | 依据 |
|---|---|---|---|
| 技术栈 | Flutter/Dart + shelf，README 明确「不是 Rust 项目」 | **必须 rust + flutter** | 本轮硬约束；允许为新功能引进新语言/套件包 |
| 路线边界 | 不转向原生 Agent 平台 | **可转向**；B 类 10 项由「不实施」→「要做」 | 本轮拍板 |
| 第二层 10 项 | 全部「明确不承诺」 | **8 项要做**；~~TTS/STT 及一切发声永久不做~~（2026-11-24 终局批示解除，升格 12-A 全量移植）；虚拟形象暂时不做 | 本轮逐项判定；语音终局批示见 v4 需求清单十章修正记录 |
| 广播局域网 | 「广播局域网不动」，永久不改 | **得做**，且广播自身可用、别修坏 | 本轮点名：前后端分离优势所在 |
| WebUI | 迷你单页增强（会话下拉/Markdown） | **完全可用，具备 APK 端体验，可简要** | 本轮点名「现在就一个输入框」 |
| 完整 React/Vite Web 端 | P2 待办 | **被替换**：不另立前端工程，改做现有 WebUI 深度可用 | 本轮「有 apk 端体验（但也可简要）」 |
| Key 加密 | 轻量混淆 | 维持，随意，无待办 | 本轮「你随意」 |
| 第一层在线市场 | 🔴 永久排除 | **仍永久排除**（未提及解除） | 保留历史最强约束 |
| Skill/插件在线市场 | 🔴 永久排除 | 仍排除；**本地 ToolPkg 机制按纳入** | 本轮「完全接受所有转向」+ 模仿 Operit |
| 我上轮 3 个拍板点 | 待确认 | **按已授权处理**：B 类做、ToolPkg 纳入、档 C 接线 + 文档 ✅ 口径修正 | 本轮「我完全接受你的所有转向」 |
| 参照基线 | 锁 RikkaHub 2.5.6 旧快照 | **切到 Operit 当前版**并持续跟踪 | 新定位「完全模仿 Operit」 |

---

## 1. 全局硬约束（贯穿每一期，验收时逐条过）

| # | 约束 | 落地要求 |
|---|---|---|
| G1 | **必须 rust + flutter** | 见 P0-1；任何新增核心能力优先走 Rust，Dart/Flutter 负责 UI 与编排 |
| G2 | **引进新语言/套件包不得导致卡顿** | 性能红线：FFI/JNI 调用不阻塞 UI isolate；重计算放 Rust 后台线程；每期出帧率/冷启动/内存基线对比，回退即阻断发布 |
| G3 | ~~**整个应用完全静音**~~ | **红线已解除（2026-11-24 终局批示，v4 需求清单 12-A）**：语音能力（TTS/STT、音频/音乐生成、提示音、媒体播放、蓝牙音乐队列、语音通话）全量移植、P0；实现归语音批 | 图像/视频生成与纯文本通知读取本就在范围内，语音部分按 12-A 全量移植 |
| G4 | **别修坏** | 广播局域网曾直接导致应用打不开；所有启动链路改动必须带冷启动 e2e + OOBE 回归 +「打不开」专项用例 |
| G5 | 真实 `data/` 不触碰 | 测试/冒烟/备份一律临时目录 |
| G6 | 每版自动推送 GitLab | `publish <ver>` 一键 sync + 上传 + tag + Release + 远端核验；文档二次 sync |
| G7 | 不冒充完成 | 「配置层/数据层已交付」与「接线到主循环 / 前端真渲染」分开标注；假开关（v1.4.14 抓过的问题类型）零容忍 |
| G8 | Skill/插件**在线**市场、商店、生态分发、第三方扩展在线安装与浏览 | 🔴 永久排除；本地 `SKILL.md`、本地 ToolPkg、MCP 本地会话不受影响 |

---

## 2. P0 · 架构地基（阻塞后续大部分，先做）

| # | 待办 | 现状 | 要做 | 难点 | 验收 |
|---|---|---|---|---|---|
| P0-1 | **Rust 引入与技术栈对齐** | 后端为 Dart/shelf，根 README 明写「不是 Rust/Cargo 项目」；52,295 行 Dart、39 个 lib、468 测试、AOT 二进制 | 引入 Rust 并让「rust + flutter」成为真实技术栈；需先定形态（见 §10 分叉 A/B/C） | **全清单最难**：39 个 lib / 16+ 组 REST / JSON 持久化格式 / SSE 流 / 468 测试 / AOT 产物都要重新对齐；Rust↔Dart 边界（FFI/JNI/独立进程）选型决定后续所有排期；不能卡顿、不能破坏已交付能力 | 架构方案定稿 + 一个最小端到端链路（Rust 侧处理 → Dart 侧 SSE → 前端渲染）跑通且性能基线不回退 |
| P0-2 | **性能护栏与基准** | 无帧率/冷启动/内存基线；单 JSON 全量覆盖写已有写放大 | 建立基准测试与门禁：UI 帧率、冷启动耗时、内存峰值、FFI 调用耗时；重计算隔离到 Rust 线程；顺带修「单 JSON 全量覆盖写」为增量/索引写 | isolate/线程模型与 FFI 同步调用易掉帧；门禁必须自动化，否则「不卡顿」无法验证 | 每期发布前基线对比报告；无回归才允许 publish |
| P0-3 | **广播局域网重做 + 回归护栏** | `auth_enabled` 默认 `false` + OOBE 自动开局域网；历史曾致应用打不开 | 让局域网内其他设备**真实可用**：发现/连接/鉴权/完整调用 `/v1/*` 与 `/api/*`；开关自身可用；鉴权默认策略给出明确且不破坏启动的方案 | **不能修坏启动链路**：网络绑定、回环豁免、鉴权短路、OOBE 顺序任一处回退都会复现「打不开」；需在同网段真实双设备场景验证 | 冷启动 e2e + OOBE 全流程 + 局域网设备完整调用 + 「打不开」专项回归；G4 全过 |
| P0-4 | **WebUI 完全可用（简要但对齐 APK 体验）** | 核实文件确认已有会话下拉/历史加载/Markdown，但用户体感仍「就一个输入框」 | 补齐：会话列表与切换、消息流式输出、附件上传、模型/供应商选择、工具与思考展示、设置、错误可见；**不另立 React/Vite 工程**，在现有内嵌单页上做深 | 与 APK 端共用 REST/WS 契约却要独立实现状态机；流式 SSE + 中断 + 重连；保持 XSS 防护（现为先 esc 再渲染） | 用 WebUI 独立完成一轮「建会话→发消息→流式回复→切会话→传附件」，无需 APK |

---

## 3. P1 · 第二层解禁 8 项（用户点名「项目意义的存在」）

> 共同依赖：P0-1 的 Rust 落地形态 + Kotlin/平台通道；共同红线：G2 不卡顿、G4 别修坏（G3 静音红线已于 2026-11-24 终局批示解除，语音升格 12-A 全量移植、P0，实现归语音批）。

| # | 待办 | 难点 | 备注 |
|---|---|---|---|
| P1-1 | **proot Ubuntu 真实执行** | rootfs 下载解压→可执行的完整链路；现 `installer.dart:26` 明确「只解压不执行」；需 Rust/原生侧提供 PRoot 或等价隔离执行；资源占用大，最易卡顿 | 与 Termux 通道（`termux_exec/read`）共存取舍 |
| P1-2 | **无障碍 UI 自动化** | AccessibilityService + 节点树读取/点击/输入；需原生服务与权限声明；与 MediaProjection 同属系统级能力 | Operit 核心能力，模仿重点 |
| P1-3 | **MediaProjection 截屏** | 前台服务 + 虚拟显示 + 图像回传；与「完全静音」无冲突；截图数据量大，需 Rust 侧压缩避免卡顿 | 与 P1-2 组合成 UI Agent |
| P1-4 | **本地 MNN/GGUF 推理** | 模型加载/量化/推理引擎（MNN 或 llama.cpp 系）走 Rust FFI；内存与发热；后台线程隔离 | 与现有 13 家云供应商并存，做成本地 provider |
| P1-5 | **媒体生成** | 图像/视频生成接入；语音（TTS/STT、音频/音乐/配音）按 v4 12-A 全量移植（归语音批） | 原「按 G3 不做」已被 2026-11-24 终局批示推翻 |
| P1-6 | **浏览器 Agent** | 与 P2-A7「内置浏览器」合并升级：不止浏览，要能自主导航/抽取/交互；依赖 WebView + JS 注入（与 P1-10 JS 运行时衔接） | 原「浏览器 Agent 已排除」解禁 |
| P1-7 | **可视化工作流** | 节点编排 UI + 执行引擎 + 与工具/Agent 循环互通；状态持久化 | 与既有 `ExtrasScreen`/`AdvancedScreen` 的 UI 体系整合 |
| P1-8 | **Room/ObjectBox 迁移体系** | 从单 JSON 全量覆盖写迁至事务型存储 + 迁移脚本 + 索引；与 P0-2 增量写合并做 | 直接影响会话/消息 FTS/记忆的数据层 |

---

## 4. P1 · B 类 10 项解禁（原「评估后再定 / 不实施」→ 现「要做」）

> 原不实施的唯一理由「不转向原生 Agent 平台」已被推翻。全部依赖 P0-1 + Kotlin/平台通道；G2 不卡顿。

| # | 待办 | 难点 |
|---|---|---|
| P1-9 | Shizuku **ADB 级执行通道** | ADB 授权 + 平台通道；现 `tap/swipe/input_text` 全走 `runSuCommand("input ...")`，无 root 即失效 |
| P1-10 | 悬浮窗 / 聊天气泡 / 调试浮层 | `SYSTEM_ALERT_WINDOW` 已申请但只用于 OOBE 打勾；需 WindowManager 原生服务 |
| P1-11 | Tasker / Intent / 广播 / 开机触发 | BroadcastReceiver + 原生清单注册 + 与既有定时触发 Timer 去重 |
| P1-12 | 蓝牙 BLE/SPP + 通知读取 + 应用用量 + 系统设置 + 位置 + FFmpeg/相机工具 | 18 个原生工具族，逐个平台通道 + 运行时权限；音乐队列/音频播放按 v4 12-A 全量移植（归语音批） | 原「按 G3 不做」已被 2026-11-24 终局批示推翻 |
| P1-13 | SAF 文件系统 | ContentProvider / DocumentFile，Dart 侧拿不到，需平台通道 |
| P1-14 | 前台服务保活 | 与 MediaProjection/proot/PTY 共用保活服务；Android 后台限制与耗电 |
| P1-15 | JS 原生运行时（QuickJS/JNI） | 与 P2-A15「自定义 JS 搜索」、P1-6 浏览器 Agent 共用同一引擎；JNI 线程与卡顿风险最高 |
| P1-16 | PTY 多会话 / 流式输出 / 屏幕读取 | 交互式 PTY + 终端模拟器；与 P2-A5 SSH/SFTP 工作区合并设计 |
| P1-17 | 桌面小组件 / 默认助理 / 分享入口 | AppWidgetProvider + 系统角色；与 P2-A10 QR 分享衔接 |
| P1-18 | MCP stdio 在 Android 的真实可执行前提 | v1.4.24 只做「探测 + 诚实降级」；仓内无 node/python/uvx，`Process.start` 手机端无可执行前提；需随 proot/JS 运行时一并解决，实际可用不应只剩远程 SSE |

---

## 5. P2 · 核实文件 §4.1 A 类 16 项（保留；标注被上面升级/合并的）

| 原# | 待办 | 变化 | 难点 |
|---|---|---|---|
| 1 | HTTP 代理（含账号密码） | 保留，建议优先 | `provider_spec.dart` 无 proxy 字段；协议层唯一漏项 |
| 2 | OAuth 账号态（ChatGPT / Grok / Codex） | 保留 | WebView 授权页 + token 刷新，各家差异 |
| 3 | 子 Agent / A2A / 任务委派 | 保留，优先级升 | 递归 Agent 循环 + 上下文/权限隔离 + 防无限递归 |
| 4 | 并行对话（多流同时生成） | 保留，优先级升 | 现单流；会话级生成任务表 + WS 按 convId 路由；与 P2-#20 消息队列闭环合并 |
| 5 | SSH/SFTP 工作区 | 与 P1-16 PTY 合并 | `dartssh2`；ExecService 抽象加 backend 切换 |
| 6 | 代码编辑器 / Diff / 实时预览 / 变更追踪 | 保留 | `code_text_field` + diff 算法；工作区页现仅列表 + 纯文本 |
| 7 | 内置浏览器（多标签/历史/书签/下载/用户脚本） | **升级合并进 P1-6** | 不只是浏览入口，要 Agent 化 |
| 8 | 多角色群聊 / @ 交互 / 独立历史 | 保留 | 多 persona 轮转调度 + 消息 @ 解析 |
| 9 | 角色卡 AI 生成 | 保留 | 用现有上游 + 结构化输出校验 |
| 10 | QR 二维码（配置 / 角色卡分享） | 保留，与 P1-17 衔接 | `providerConfigShareText` 已剔密钥，补 QR 编码库 |
| 11 | **Mermaid 真渲染** | 与 P2-#21 合并 | `render_config.mermaid` 只是配置透传，前端零渲染器；WebView + mermaid.js 或纯 Dart 图渲染；**假开关必须清零** |
| 12 | 工具测试器 UI | 保留 | 交接自述「已完成」但全仓无 tester；扩单工具试跑面板 |
| 13 | 记忆图谱节点 / 关系编辑 | 保留 | `research_kit.dart` 无 link/graph/edge，只有「空间」维度 |
| 14 | 本地插件包 ToolPkg | **按已授权纳入**（仍非在线市场） | 工具 + UI + Provider + Hook + 运行时五合一；与 G8 边界写清 |
| 15 | 自定义 JS 搜索服务 | **升级合并进 P1-15** | 共用 QuickJS/JNI 引擎 |
| 16 | Material 3 细粒度主题 / 动态取色 / 预测性返回 | 保留 | 6 Tab 级配置；动态取色需 Android 12+ 平台通道 |

---

## 6. P2 · 核实文件 §4.2 六项收尾（工作量小，先收）

| 原# | 项 | 现状 → 收口 |
|---|---|---|
| 17 | ko / zh_hant 主字典全量 | extras 61 键 + advanced 59 键 × 8 语已真翻；**主字典 903 条仍渐进**，回退链显示 → 补齐 |
| 18 | 翻译历史持久化 | `extras_screen` 自承「仅内存」→ 落 `store` 独立列表 |
| 19 | models.dev 快照目录 | ETag 判定已有；缺内置目录数据 + 每日拉取任务 |
| 20 | 消息队列完整版 | 收件箱 + `BackgroundTaskBoard` 已有，但 `pendingNotifications()` 未被 `llm.dart` 消费 → 补「命令结束后主动注入下一轮对话」闭环（与 P2-4 合并） |
| 21 | 渲染配置全量生效 | mermaid / 引用高亮 / 代码行号 / 思考展开行数等已下发，前端逐个接真（与 P2-11 合并） |
| 22 | 完整 Web 端 | **已被 P0-4 替换**：不另立 React/Vite 工程，做现有 WebUI 完整可用；本项关闭 |

---

## 7. P3 · 档 C「假 ✅」口径清零（本轮源码核验新增）

| # | 项 | 现状 | 收口 |
|---|---|---|---|
| C1 | 深度搜索 / 引用 / 记忆 / 12 类辅助工具 | `research_kit.dart` 22 函数**只在 `api_advanced.dart` REST 被调用**；`_toolSchemas()` 53 个工具里没有它们 | 注册为模型可调用的 function calling 工具，Agent 自主可用 |
| C2 | 渲染配置 | 仅 `done.render_config` 配置透传 | 前端真渲染（与 P2-11/21 合并），否则按 G7 把开关藏掉 |
| C3 | 后台任务通知 | `taskBoard.start()/finish()` 只登记统计 | 消费 `pendingNotifications()`（与 P2-20 合并） |
| C4 | 记忆图谱 / 工具测试器 / QR / 自动记忆候选 | 图谱与 tester 零命中；QR 仅文本串；`extractMemoryCandidates()` 未接主循环 | 分别按 P2-13 / P2-12 / P2-10 / 主循环接线收口 |
| C5 | 文档 ✅ 口径 | 规划文档把「承载页/配置层」标为 ✅ | 改为「配置层已交付，未接入 Agent 循环」；呼应核实文件 §5「避免假开关复归」 |
| C6 | 参照基线 | ✅ **v1.4.32 已切换**：弃用 RikkaHub 2.5.6 旧快照，锁 `AAswordman/Operit` 当前版 v1.12.2（main `7a39941bad80`，2026-11-13 采集），并纳入 Operit 2（Rust + Flutter）做方向对齐 | 见 `AGN-C6-Operit-当前版复比.md`；后续每版只读重查上游 Release / main HEAD 持续刷新，不 clone、不复制上游源码（LGPL-3.0） |

---

## 8. 明确不做 / 维持（不计入待办）

| 项 | 状态 | 说明 |
|---|---|---|
| TTS / STT、**任何有声音的功能** | 🔴 永久不做 | 本轮新决策：整个应用完全静音；含音频/音乐生成、提示音、播放、音乐队列、语音通话 |
| 虚拟形象 | ⏸ 暂时不做 | 本轮「可暂时不做」，非永久排除 |
| Skill / 插件**在线**市场、商店、生态分发、第三方扩展在线安装与浏览 | 🔴 永久排除 | 历史最强约束，本轮未解除 |
| 完整 React/Vite 独立 Web 工程 | 决策替换，非遗漏 | 由 P0-4「现有 WebUI 完整可用」替代 |
| Key 加密 | 维持轻量混淆 | 本轮「你随意」，无待办；仍如实标注非密码学安全 |
| `auth_enabled` 默认策略 | 并入 P0-3 | 由广播局域网重做统一处理，不再单列 |
| minSdk 33 / 既有网关瘦身 / 配额余额 / 多格式会话导入导出 | 维持 | 未在本次转向中提出改变 |
| 真实 `data/` | 不触碰 | G5 |

---

## 9. 分期与统一验收口径

| 期 | 内容 | 出口条件 |
|---|---|---|
| **第 0 期（地基）** | P0-1 Rust 形态定型、P0-2 性能护栏、P0-3 广播局域网重做、P0-4 WebUI 完整可用 | 「rust + flutter」真实成立；性能基线建立；局域网双设备可用且冷启动不坏；WebUI 可独立完成一轮对话 |
| **第 1 期（原生能力）** | P1 第二层 8 项 + B 类 10 项，按 Rust/Kotlin 通道分批 | 每项真实可用（非探测/非降级）；G2 不卡顿、G3 静音、G4 不修坏 |
| **第 2 期（Agent 能力）** | 子 Agent/A2A、并行对话、消息队列闭环、记忆图谱、SSH/PTY、代码编辑器、浏览器 Agent | 主循环可自主调用；档 C 假 ✅ 清零 |
| **第 3 期（体验与收尾）** | P2 剩余 A 类、六项收尾、8 语全量、主题、OAuth/代理、文档口径修正 | 核实文件 §4.1/§4.2 全部关闭或明确标注 |

**每期统一验收**：后端全量 `dart analyze` / `dart test`（+ Rust 侧 `cargo test` / `clippy`）、前端 `flutter analyze` / `flutter test`、AOT 冒烟、APK manifest 版本核验、源码包逐文件对比、性能基线不回退、真实 `data/` 未触碰、`publish <ver>` 自动推送 + 文档二次 sync + 远端 tag/Release 核验、交接说明与规划文档同步。

---

## 10. Rust 落地形态分叉（✅ 已由用户拍板关闭）

**用户 2026-11-10 拍板：「B，其他有问题也可自行决定最优即可。开始执行」** → 采纳 **方案 B · Rust 核心层 + Dart 编排**。

| 方案 | 做法 | 代价 | 结果 |
|---|---|---|---|
| A · 后端整体 Rust 化 | shelf → axum/actix，52,295 行 Dart 后端重写 | 最大；468 测试、REST 契约、AOT 产物全部重做 | 未采纳 |
| **B · Rust 核心层 + Dart 编排** | Rust 承担性能敏感/密码学/编码/流解析原语（后续 PTY/JS/proot 重能力渐进纳入），Dart shelf 保留作 REST/SSE 编排，Flutter 做 UI | 中；需定义稳定 FFI 边界 | **✅ 采纳并落地（`agn-core/` C ABI `.so` + `agn_ffi.dart`）** |
| C · Rust `.so` + Flutter FFI | Rust 只做端侧库，后端仍 Dart | 最小；但后端不算 Rust | 未采纳 |

方案 B 满足「必须 rust + flutter」、把重能力放进 Rust 后台线程（G2 最易达标），又不动已验收的 468 个测试与 16+ 组 REST。

**其余均已按授权处理**：B 类 10 项做、ToolPkg 纳入、档 C 接线与文档 ✅ 口径修正、在线市场仍排除、TTS/STT 及一切发声不做、虚拟形象暂缓、WebUI 不另立工程。

---

## 11. 执行进度（v1.4.30 第 3 期第 1 批验收后回填）

> 对照 §9「第 0 期出口条件」逐条核验，全部达成；真实 `data/` 未触碰。完整变更见《AGN-交接说明.md》「二八 / 三一」节。

### ✅ 第 0 期（P0）已关闭

| # | 状态 | v1.4.27 落地 |
|---|---|---|
| P0-1 Rust 形态定型 | ✅ | `agn-core/` 零依赖 C ABI `.so` + `agn_ffi.dart` dlopen/优雅降级；双平台 `.so`（linux 顶层 + arm64 打进 APK）；根 README 改真实「rust + flutter（方案 B）」，删除「不是 Rust/Cargo 项目」 |
| P0-2 性能护栏 | ✅ 部分 | 已建 `/api/rust` + `/api/rust/bench` 微基准、Rust 入后端 isolate 热路径、`done.content_digest`/`rust_engine`、C ABI bench + 冷启动 + LAN 自检基线；**「单 JSON 全量覆盖写改增量/索引写」未做**（并入 P1-8 Room/ObjectBox 迁移），如实标注不冒充 |
| P0-3 广播局域网重做 | ✅ | `/agn.json` 发现、`/api/lan/status`、IPv4 枚举、带超时后台自检；冷启动 e2e 5/5、冒烟局域网 3 个 URL 真实可访问、「`.so` 缺失降级不崩」专项；G4 守住（未修坏启动） |
| P0-4 WebUI 完全可用 | ✅（简要对齐） | `web_ui_v2.dart`：会话 CRUD / WS 流式 / 停止 / 思考工具块 / 设置 / 错误可见 / 重连 / 先转义再渲染；**附件上传如实禁用**（`/ws` 仅支持服务端已存在文件名，浏览器无法上传，不伪造成功，见 G7） |

### ✅ 顺带关闭（P3 档 C / 部分 P2）

- **C1 假 ✅**：13 个 advanced 工具注册进 `_toolSchemas()`/`_runTool()`，`deep_research` 真实联网不伪造命中。
- **C3 后台任务通知**：`buildSystem()` 消费 `pendingNotifications()` 注入下一轮。
- **C4 部分**：工具测试器经 `onRun` 真实调后端；Mermaid / QR 在无渲染器/编码库时如实标注源码视图/文本分享（**真渲染/真二维码仍属 P2-11/10 待办**）。

### ✅ 第 2 期首批（v1.4.28，纯软件能力）已关闭

> 用户「继续推进 P1、P2、P3，可分多版交付、自动继续」→ 本批只做纯 Dart/Rust 可完整验证的软件能力，不含需真机/原生权限的项。

| 清单项 | 状态 | v1.4.28 落地 |
|---|---|---|
| P2 A-1 HTTP 代理 | ✅ | `http_proxy.dart` + `llm.dart` 真实 `findProxy`/`authenticateProxy`；回环强制直连，未配置不触碰网络路径 |
| P2 A-3 子 Agent / A2A | ✅（软件层） | `sub_agent.dart` + `delegateToSubAgent()` 真实上游 + REST CRUD/Card/委派；无 Key 如实失败 |
| P2 A-10 QR 真二维码 | ✅ | Rust `qr.rs` 零依赖编码器 + C ABI + FFI + 前端 `CustomPainter`；降级不伪造 |
| P2 A-11 Mermaid 真渲染 | ✅（子集） | flowchart/graph TD\|LR 子集真渲染；时序/甘特如实回退源码 |
| P2 A-12 工具测试器接线 | ✅ | 顶栏入口 → 真实 `/api/tools/run`，副作用工具拒绝 |
| P2 A-13 记忆图谱 | ✅ | 节点/边/最短路径/聚类 + REST 写入读回 |
| P2 A-14 ToolPkg | ✅（本地） | manifest 校验/注册计划/权限裁剪；在线分发字段拒绝（G8） |
| §4.2-17 ko/zh_hant 全量 | ✅ | 168 → 918 条，覆盖 100%（覆盖非质量，译文如实标注） |
| §4.2-18 翻译历史落盘 | ✅ | 写入 + 启动回填 |
| §4.2-19 models.dev 快照 | ✅ | 内置 12 家 / 31 模型，标 `builtin-snapshot`，不伪造实时 |
| §4.2-20 消息队列闭环 | ✅ | `/api/inbox/push` 入队 |
| §4.2-21 渲染配置 | ⚠️ 部分 | 后端下发与 REST 写入已全；**前端真生效仍待核验**，不冒充完成 |
| §4.2-22 WebUI v2 深度体验 | ⏳ | 留待 v1.4.30 |
| P3 档 C | ✅ 部分 | 22 端点 + 6 主循环工具 + 前端真渲染/真二维码/测试器接线，假 ✅ 进一步清零 |

### 🔶 第 1 期（v1.4.29）：18 项系统级能力「地基已交付」，真执行仍需真机授权

> 用户「第二层是项目意义的存在，除 TTS/STT 及一切发声外都得做」——本版按方案 B（rust + flutter）推进，但**系统级真执行需真机 + 用户授权**，无法在构建环境完整验证。按 G7「不冒充完成」，本版交付的是可离线完整验证的三层地基，能力矩阵 `implemented_on_device` 恒为 **0**。

| 清单项 | v1.4.29 落地（诚实口径） |
|---|---|
| P1-1 proot Ubuntu | `primitive_ready`（数据层）：Rust `proot.cmd.check` 静态命令校验，**`would_execute=false` 绝不真执行**；真 rootfs 执行仍需真机 |
| P1-2 无障碍 UI 自动化 | `primitive_ready`（数据层）：`a11y.tree.flatten` / `a11y.tree.find` 节点树解析；Kotlin 探测无障碍服务启用状态；**未注册 AccessibilityService 组件**，真点击需真机授权（G4 别修坏） |
| P1-3 MediaProjection 截屏 | `primitive_ready`（数据层）：`screen.frame.rle` / `diff` 帧压缩防爆卡顿；真截屏需前台服务 + 用户授权 |
| P1-4 本地 MNN/GGUF 推理 | `primitive_ready`（数据层）：`gguf.header.parse` 头解析；真模型加载/推理需真机算力 |
| P1-5 语音/媒体生成 | `needs_device`：仅登记条目（原「音频/音乐/配音按 G3 永久排除」口径已于 2026-11-24 终局批示解除，语音按 v4 12-A 全量移植、归语音批），未实施 |
| P1-6 浏览器 Agent | `skeleton`：与 P2-A7 合并升级，留待 v1.4.30 |
| P1-7 可视化工作流 | `primitive_ready`（执行引擎数据层）：`workflow.dag.topo` / `validate` 拓扑排序 + 环检测；节点编排 UI 与执行引擎联动留待后续 |
| P1-8 Room/ObjectBox 迁移 | `primitive_ready`（数据层）：`store.patch.merge` 增量深合并（显式 null 删除键）；事务型存储迁移仍未实施（与 P0-2 合并） |
| B 类 10 项（Shizuku ADB / 悬浮窗 / Tasker / 蓝牙族 / SAF / 前台服务 / QuickJS / PTY / 小组件 / MCP stdio） | 8 项 `skeleton`（Kotlin `agn/native` 通道已接线真实权限探测 + 系统设置跳转，真执行需真机），2 项 `needs_device`（`js_runtime` / `media_generation_silent`）；PTY 另有 `pty.ansi.strip` / `pty.line.feed` 流解析原语 |

**交付物**：`agn-core/src/native_ui.rs` + `native_exec.rs`（11 op，统一 `agn_native_dispatch` C ABI）、`agn_ffi.dart` FFI 降级、`native_capabilities.dart` 18 项诚实矩阵、`api_v1429.dart` 8 条 REST、`NativeCapabilities.kt` 探测通道（MainActivity 仅追加 2 行 / Manifest 只加 3 权限 / 不注册新组件）、`NativeCapabilitiesScreen` 前端可视化页（醒目 disclaimer，无假 ✅）。

### ✅ 第 3 期第 1 批（v1.4.30，纯软件可完整验证）已关闭

> 用户「继续推进 P1、P2、P3……自动继续」→ 本批只做纯 Dart/Flutter/Rust 可离线完整验证的能力，不含需真机 / WebView / 平台通道 / 新语言运行时的项。

| 清单项 | 状态 | v1.4.30 落地 |
|---|---|---|
| P2 A-4 并行对话（多流同时生成） | ✅ **真实可用** | `parallel_chat.dart` 会话级任务表（并发上限热调 1..8 / 状态机 / 按 convId 取消 / 超时清理）+ `llm_context.dart` **Zone 请求级隔离**；`llm.dart` 6 字段 getter 化 + `kBridgeZoneKey` 隔离 bridge（修掉真实并发串状态缺陷）；`chat.dart` tryAcquire / runZoned / 双保险取消 / finally 清理；REST 4 端点 + 前端可观测页 |
| P2 A-8 多角色群聊 / @ / 独立历史 | ✅ | `group_chat.dart`：@ 解析、三种调度（seed 可复现）、每房间独立历史 + 成员过滤、registry CRUD；REST 7 端点 |
| P2 A-9 角色卡 AI 生成 | ✅（结构化层） | `card_generator.dart`：结构化 prompt / schema、围栏与夹杂文字解析、必填字段与超长校验；**不接真上游，`upstream_called=false`，AI 真生成留待后续期**（G7 不伪造内容） |
| P2 A-6 代码 Diff / 变更追踪 | ✅（Rust 原语） | `agn-core/src/diff.rs` 零依赖 LCS diff + hunk 合并 + 统计 + patch 还原 3 op，链入统一 `agn_native_dispatch`（ops 11 → **14**）；`lib.rs` 三处接线 + C ABI smoke 追加；`/api/code/diff` 在 `.so` 缺失时如实 503 |
| §4.2-21 渲染配置前端真生效 | ✅（此前 ⚠️ 部分） | `render_config.dart` 7 键模型 + 5 纯函数、`configurable_content_view.dart` 真渲染（行号/折叠/引用/字号/思考尾部/mermaid/latex）；`main_screen.dart` 加载 `/api/v1430/render/config` 并在 `_md()` 按内容真切换，纯文本零回归 |
| §4.2-22 WebUI v2 深度体验 | ✅ | `web_ui_v2.dart` 单页增强：并行流式按 convId 隔离、会话搜索/重命名/置顶/删除、模型与参数、Markdown/JSON 导出、快捷键、错误重试 + 指数退避重连、思考尾部折叠；附件继续如实禁用 |
| P3 档 C 假 ✅ 口径 | ✅ 部分 | 上述 6 项全部**真接线到主循环 / REST / 前端**，不再停留在配置层；`OrchestrationScreen` 四段全部真实调用后端，失败如实显示 |

**交付物**：`api_v1430.dart`（17 条 REST）、`parallel_chat.dart` / `llm_context.dart` / `group_chat.dart` / `card_generator.dart`、`agn-core/src/diff.rs`、前端 `render_config.dart` / `configurable_content_view.dart` / `orchestration_screen.dart` / `orchestration_strings.dart`、`web_ui_v2.dart` 深度体验、`tools/smoke_v1430.py` / `pack_source_v1430.py`、各 v1430 测试。

### ⏳ 仍待后续期（未实施，非遗漏）

- **系统级真执行（后续期，需真机 + 用户授权）**：无障碍点击、MediaProjection 截帧、proot rootfs 真执行、本地 GGUF 推理、Shizuku ADB 执行、前台服务保活、悬浮窗、QuickJS/JNI 引擎、PTY 多会话、蓝牙族工具、可视化工作流 UI 执行引擎、Room/ObjectBox 事务迁移。**本版只交付骨架与原语，绝不冒充完成**。
- **v1.4.31 已收口「无需真机、可离线完整验证」的软件侧部分**：A-2 OAuth2 账号态（PKCE / token 生命周期 / 状态机）、A-5 SSH/SFTP 工作区（目标解析 / 路径穿越防护 / 命令白名单 / 状态机）、A-7 浏览器 Agent 数据层（URL 规范化 / 元数据静态抽取 / 动作校验）、A-9 角色卡**真上游生成**（真的调用 LlmService，无 Key 如实失败）、A-15 自定义 JS 搜索（Rust `agn-core` JS **子集** 3 原语，ops 14 → 17）、A-16 Material 3 取色（纯 Dart tonal palette / 角色组装算法）、C5 文档口径修正。**真执行边界一律如实标注，绝不冒充完成**。
- **v1.4.32+ 仍待（需真机 / 授权 / 平台通道 / 联网）**：WebView 真 OAuth 授权页与 token 端点真交换、dartssh2 真实 SSH/SFTP 传输、浏览器 WebView 真渲染与 Agent 交互、QuickJS-JNI 完整 JS 引擎、Android 12+ 壁纸动态取色、C6 参照基线切 Operit 当前版（需联网拉上游仓库做差异复比），以及 18 项系统级真执行。这些项**非遗漏、按分期如实留待后续**。
- **🔴 永久排除边界**：在线市场 / 在线商店 / 生态分发 / 第三方扩展在线安装浏览；TTS/STT 及一切发声（整个应用完全静音）；虚拟形象（暂缓）。继续生效。

### v1.4.32 变更（用户「先尝试，如实在不行就放着我稍后测试」）

**两项「需真机」误判已修正并真跑通**：① 真实 SSH/SFTP 传输 —— 后端跑在 linux-x64 AOT、`dartssh2` 纯 Dart，**无需 Android 真机**；真实 OpenSSH `sshd` 公钥认证 + exec + 7 个 SFTP op，集成测试 **7/7**。② OAuth2 token 端点真交换 —— 本质是后端普通 HTTP POST，真实 `HttpClient` + 本地真实 HTTP provider，单测 **9/9**。顺带修掉两个真实缺陷：`../../etc/passwd` 路径穿越（`sshPathWithinRoot` 前缀校验 + SFTP realpath 二次校验）、chunked → 固定 `Content-Length` 兼容。

**C6 已切基线**：RikkaHub 2.5.6 旧快照 → `AAswordman/Operit` v1.12.2（main `7a39941bad80`，2026-11-13 采集）+ Operit 2（Rust + Flutter）方向对齐；见 `AGN-C6-Operit-当前版复比.md`。

**真机侧尝试后如实放下**：Android 12+ 动态取色 Kotlin 通道 + Dart 回落（Gradle 编译验证，真机行为待测 T1）、QuickJS NDK 交叉编译地基（arm64 `.so` 1.2 MB + linux 真求值 43，JNI 桥未接 T4）；WebView 真 OAuth 授权页（T2）与浏览器 WebView 真渲染/交互（T3）**本版未实现**。详见《AGN-待真机测试清单.md》。永久排除边界继续生效。

### 全量验收（v1.4.32）

Rust `cargo test` **219/219** + clippy 0 warning + C ABI smoke **45 项全 PASS** + `build.sh` exit=0（17 个 `agn_*` 符号、双平台 `.so` 重建）；后端 `dart analyze` 0 issue / `dart test` **943 通过 / 8 skip**；前端 `flutter analyze` 0 error/0 warning（263 info）/ `flutter test` **297/297**；AOT 冒烟 `smoke_v1432.py` **142/142**（含真实 HTTP OAuth 交换）；AOT 二进制 13 MB；APK **90.1 MB**，`versionCode=40 / versionName=1.4.32`，arm64 `.so` 打入；源码包 **279 文件 / 2.14 MB**；QuickJS 地基 arm64 6 符号 + linux 求值 43。真实 `data/` 全程未触碰。

### 全量验收（v1.4.31）

Rust `cargo test` **219/219** + clippy 0 warning + C ABI smoke **45 项全 PASS** + `build.sh` exit=0（17 个 `agn_*` 符号、双平台 `.so` 重建、ops 14 → 17）；后端 `dart analyze` 0 issue / `dart test` **923 通过 / 1 skip**；前端 `flutter analyze` 0 error/0 warning（263 info）/ `flutter test` **292/292**；AOT 冒烟 `smoke_v1431.py` **127/127**（保留全部 v1.4.30 旧回归 + 21 项新端点 + 4 项降级断言）；AOT 二进制 **10.16 MiB**；APK `versionCode=39 / versionName=1.4.31` 且 arm64 `.so` 打入；源码包 **270 文件 / 2.12 MB**；`publish 1.4.31` 自动推送 + 文档二次 sync + 远端核验（结果见《AGN-Studios-GitLab-发布清单》）。真实 `data/` 全程未触碰。

### 全量验收（v1.4.30）

Rust `cargo test` **202/202** + `cargo clippy --all-targets --release -- -D warnings` **0 warning** + C ABI smoke **38 项全 PASS** + `build.sh` exit=0（17 个 `agn_*` 符号、linux-x64 / aarch64-linux-android 双平台 `.so` 重建，`ops` 11 → **14**）；后端 `dart analyze` **0 issue**、`dart test` **896 通过 / 1 skip**（期间修掉 1 处真实回归：WebUI 标题升级带版本号打断 `v1427_webui_test.dart` 旧连续子串断言，放宽为「产品名 + 可选版本号 + 简要版」正则，DOCTYPE/meta 等结构断言原样保留）；前端 `flutter analyze` **0 error / 0 warning**（263 项均为 info 级 lint）、`flutter test` **292/292**；WebUI 常量编译 `miniWebUiV2.length=50933`、10 项标识全 true；AOT 冒烟 `smoke_v1430.py` **104/104**（17 条新端点真实调用 / 14 op 统一分派 / `.so` 缺失降级如实 503 不伪造 / v1.4.28·29 旧端点零回归）；AOT 二进制 **10,567,376 bytes（10.08 MiB）**；APK **84.8 MB**，`versionCode=38 / versionName=1.4.30` 且 arm64 `libagn_core.so` 打入（Kotlin 编译通过）；源码包 `AGN-source-v1.4.30.zip` **265 文件 / 2.06 MB**；`publish 1.4.30` 自动推送 + 文档二次 sync + 远端核验（结果见《AGN-Studios-GitLab-发布清单》）。真实 `data/` 全程未触碰。

### 全量验收（v1.4.29）

Rust `cargo test` **149/149** + `cargo clippy --all-targets --release -- -D warnings` **0 warning** + C ABI smoke **32 项全 PASS** + `build.sh` exit=0（17 个 `agn_*` 符号、双平台 `.so` 重建）；后端 `dart analyze` 0 issue、`dart test` **760/1skip**；前端 `flutter analyze` 0 error/0 warning（250 info）、`flutter test` **222/222**；AOT 冒烟 `smoke_v1429.py` **71/71**（原生能力矩阵 / 11 op 真实调用 / `.so` 缺失降级不伪造 / 旧端点零回归）；APK **84.2 MB**，`versionCode=37 / versionName=1.4.29` 且 arm64 `.so` 打入（**Kotlin 编译通过**）；源码包 **252 文件 / 1.99 MB**；`publish 1.4.29` 自动推送 + 文档二次 sync + 远端核验。真实 `data/` 未触碰。

### 全量验收（v1.4.28）

Rust `cargo test` 29/29 + `clippy` 0 warning + C ABI smoke 全 PASS（24 项）+ `build.sh` exit=0；后端 `dart analyze` 0 issue、`dart test` 723/1skip；前端 `flutter analyze` 0 error/0 warning（250 info）、`flutter test` 210/210；AOT 冒烟 `smoke_v1428.py` 51/51；AOT 10.4 MB；APK `versionCode=36 / versionName=1.4.28` 且 `lib/arm64-v8a/libagn_core.so` 打入；源码包含 `agn-core/src/qr.rs` 与全部 v1428 文件；`publish 1.4.28` 自动推送 + 文档二次 sync + 远端 tag/Release 核验。真实 `data/` 未触碰。

### 全量验收（v1.4.27，历史）

Rust `cargo test` 14/14 + `clippy` 0 warning + C ABI smoke 16/16；后端 `dart test` 550/1skip；前端 `flutter test` 161/161；AOT 冒烟 30/30；APK `versionCode=35` 且 `.so` 打入；源码包 226 文件含 `agn-core/`。

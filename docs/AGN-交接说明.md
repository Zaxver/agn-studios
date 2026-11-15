# AGN Studios — 项目交付包（Handoff）

> **⚠️ v1.4.33 Function 阶段口径更新（2026-11-15）**：本文「三三、v1.4.32」
> 及以下涉及「WebView 授权页 / 浏览器真渲染与交互**本版未实现**」「QuickJS
> 只到地基、JNI 桥未接、刻意不把 `.so` 打进 APK」「`implemented_on_device`
> 恒为 0」「8 家搜索 provider」等表述均为 **v1.4.32 历史状态**，现已改变：
> 用户新推代码已包含 `AgnAccessibilityService.kt` / `ScreenCaptureChannel.kt` /
> `OverlayChannel.kt` / `QuickJsRuntime.kt` / `quickjs_jni.c` /
> `jniLibs/arm64-v8a/libquickjs.so` 与 `webview_screens.dart`（OAuth 授权页 +
> 浏览器 Agent 页）；v1.4.33 本轮补齐 P0 六项接线、P1 深度、P1-12 搜索升级
> （12 家 provider / 渲染抓取规格 / LLM 驱动多轮）。**代码链路已闭环且离线验证，
> 但真机渲染 / 授权 / JNI 运行时加载 / 系统级真执行仍待真机，不冒充完成。**
> 当前准确口径见《AGN-待真机测试清单.md（v1.4.33）》与
> 《AGN-Function阶段交付说明-v1.4.33.md》。本文历史记录原样保留，仅作沿革参考。

**版本：v1.4.32 ｜ 交接日期：2026-11-13 ｜ 平台：Android (arm64) + 服务端全平台**
**技术栈：Flutter (Dart) 客户端 + Dart/shelf 编排后端 + Rust (`agn-core`) 核心层（方案 B：FFI/C ABI）**

---

## GitLab 自动推送（v1.4.21 起，每版交付末尾自动执行）

仓库：`https://gitlab.com/tshe3806/agn-studios`（项目 ID `87869674`）｜历史约定：**一版一 Release**，APK 与源码 zip 托管于项目通用包仓库 `agn-release-assets`。

**工具**：`tools/agn_gitlab_push.py`（幂等、断点续跑；进度写 `state` 文件；token 不落盘、不写入任何交付物）。

| 命令 | 用途 |
|---|---|
| `AGN_GITLAB_TOKEN=… python3 tools/agn_gitlab_push.py upload 1.4.13 …` | 只上传资产（可后台预热，已上传自动跳过） |
| `python3 tools/agn_gitlab_push.py sync` | 把 `src/` 源码同步进 git 副本、commit、push main |
| `python3 tools/agn_gitlab_push.py release 1.4.13 …` | 建 tag + Release（资产未传会自动先传） |
| **`python3 tools/agn_gitlab_push.py publish 1.4.27 --notes "…"`** | **以后每版交付用这一条：sync + 单版本 Release 一键完成** |

凭据从环境变量 `AGN_GITLAB_TOKEN` 或 `~/.agn_gitlab_token` 读取。Tag 基于 `main` HEAD，Release 名 `AGN Studios vX.Y.Z`，Assets 同时附 APK 与源码 zip（浏览器链接 + API 链接）。脚本自身随 `sync` 进仓库 `tools/`，从仓库也能推送。

**资产约定**：`AGN-source-vX.Y.Z.zip` 沿用 v1.4.12 起的历史结构（v1.4.27 起新增第 3 个源码根）：**含 `agn-shell/`、`agn-server/` 两个 Dart 源码根目录 + `agn-core/` Rust crate 源码根目录**（Rust 的 `target/` 构建产物排除）；其中 `agn-shell/.../jniLibs/arm64-v8a/libagn_core.so` 是让源码包离线构建出带 Rust 引擎 APK 的必要预编译产物，如实保留并标注，**不是源码、也不含真实 data**。推送脚本、交接文档、规划文件属于交付工具链，放在 Handoff 根目录 `tools/` 与 `src/` 旁，并随 `sync` 进入 git 仓库的 `tools/` / `docs/`；`sync_source()` 自 v1.4.27 起同步 `agn-core/`、冒烟脚本与全部文档，保证推送源码与交付包一致。

**推送结果（2026-11-08 23:57 已核验，v1.4.23）**：
- `sync` 成功：main 从 `ba0f15d`（v1.4.12）连续同步到 v1.4.23 源码（本版 32 文件变更），`docs/` 全部文档与 `tools/` 脚本一并入库；v1.4.23 的 tag 基于源码提交 `ef067c1`。
- v1.4.13~v1.4.20 共 8 个积压版本 tag + Release 全部创建（v1.4.14 遇一次 GitLab 500，脚本自动重试成功）；`publish 1.4.21` 完成闭环验证；**`publish 1.4.22` 再次验证自动推送**（sync 15 文件变更 → 上传 APK 75.9MB + 源码 zip → 建 tag/Release）。以后每版交付末尾固定执行，无需再提醒。
- **截至 v1.4.23：GitLab 22 个 tag、22 个 Release**（v1.1.0 … v1.4.23）；v1.4.24 起为 23 / 23，见「二五」节；每个版本 Assets 同时附 APK 与源码 zip 的浏览器链接 + API 链接。清单见 `/workspace/AGN-Studios-GitLab-发布清单.md`。
- **截至 v1.4.25：GitLab 24 个 tag、24 个 Release**（v1.1.0 … v1.4.25），见「二六」节。
- **如实标注**：v1.4.13~v1.4.21 这 9 个 tag 均基于 main HEAD `fca9368`（v1.4.21 源码快照），因本地未留存中间源码提交，**其精确源码以对应 Release 的 `AGN-source-vX.Y.Z.zip` 为准**；v1.4.22 起 tag 基于真实源码提交 `6d86f8d`，与该版源码一致。

---

## 三四、v1.4.33 变更记录（Function 阶段：接线断点 + 薄封装补齐）

> 依据 GitLab 远端 `main@f6727b0` 与《Function-Phase-Task-Analysis.md》/
> 《Latest-check.md》两份再次分析报告；**施工基线改为 REPO**（用户新推代码），
> 真实 `data/` 未触碰，广播局域网不动，方案 B（rust + flutter）不变。
> 完整交付说明见《AGN-Function阶段交付说明-v1.4.33.md》。

- **P0 六项接线**：5 个 Kotlin 原生通道接进 Dart（`device_tool_router.dart` / `bridge_dispatch.dart`）、13 个新工具进 Agent 工具链、能力矩阵改「代码接线事实 + 真机证据 ledger 回填」（`implemented_on_device` 默认 0、静态状态不改）、OAuth 账号闭环（进程内存 vault + 主循环 active token 优先 + 过期真刷新）、浏览器 Agent 闭环（`/api/browser/*` 校验前置 + `browser_*` 工具 + 活跃 WebView 桥，截图如实不可用）、待真机清单与 4 份历史文档口径同步。
- **P1 深度**：四协议多轮工具调用、子 Agent 真循环、群聊真按 persona 生成发言、Skills frontmatter 真消费（`allowed-tools` 执行期裁剪 / 角色绑定 / 渐进加载真工具 schema）、搜索升级（12 家 provider / 服务端渲染抓取规格 / `DeepSearchPlanner` LLM 驱动多轮 + 引用标注）。
- **如实边界**：QuickJS `.so` 运行时真加载 / ToolPkg 运行时 / 浏览器截图通道 / 系统级真执行仍需真机，未冒充完成；本地静态抽取不冒充 JS 渲染；无命中不伪造结果或引用。
- **全量验收**：Rust 219/219 + clippy 0 warning + C ABI PASS；后端 `dart analyze` 0 issue / `dart test` 1067+8skip；前端 0 error / 0 warning（267 info）/ `flutter test` 343/343；AOT 冒烟 150/150；APK 92.9 MB（`versionCode=41`）；源码包 309 文件 / 2.75 MB。
- **自动推送**：`publish 1.4.33` → commit `542930a`（66 文件 / 8341 insertions）→ tag/Release `v1.4.33` → Assets `391941571`（APK）/ `391941626`（源码 zip）。发布脚本新增 `AGN_SYNC_SKIP_COPY=1`（施工基线=REPO 时跳过旧 Handoff 单向复制，避免覆盖用户新推代码）。二次 sync 与远端核验详见《AGN-Studios-GitLab-发布清单.md》。

## 三三、v1.4.32 变更记录（真机侧先行 · 先尝试，不行则留待真机测试）

> **用户指令**：「先尝试，如实在不行就放着我稍后测试」。本版对 v1.4.31 列出的「v1.4.32+ 仍待（需真机 / 授权 / 平台通道 / 联网）」逐项尝试，能真跑通的真跑通，跑不通的如实放下并产出《AGN-待真机测试清单.md》。方案 B（**rust + flutter**）不变；广播局域网、WebUI、既有主循环与全部旧端点零回归；真实 `data/` 全程未触碰。

### 三三·一 两项「需真机」误判的修正（本版最大成果）

v1.4.31 把若干**跑在后端（linux-x64 AOT）**的能力按 Android 端 UI/平台通道理解，误列为需真机。本版复核后真跑通：

| 项 | 修正依据 | 真验证结果 |
|---|---|---|
| 真实 SSH/SFTP 传输 | `agn-server` 跑在 linux-x64 AOT，`dartssh2` 是纯 Dart，不需要 Android 真机 | 真实 OpenSSH `sshd` + 公钥认证，exec 拿真实 exit code，SFTP 7 个 op 全往返；集成测试 **7/7**、AOT 冒烟 REST 接线通过 |
| OAuth2 token 端点真交换 | 本质是后端到 provider 的一次普通 HTTPS POST，与 WebView UI 无关 | 真实 `HttpClient` + 本地真实 HTTP provider（授权码 / refresh 两 grant）单测 **9/9**；AOT 冒烟真交换通过 |

**仍需真机的只是 UI / 平台通道部分**：WebView 授权页、浏览器真渲染与交互、QuickJS-JNI 完整引擎、Android 12+ 壁纸动态取色、18 项系统级真执行。

### 三三·二 本版交付清单

| 项 | 交付 | 状态 |
|---|---|---|
| 真实 SSH/SFTP 传输 | `ssh_transport.dart`（dartssh2 4.1.0，公钥/密码认证、会话注册表、7 个 SFTP op、白名单、路径边界、主机指纹可选校验）+ `api_v1432.dart` REST | ✅ 真跑通，可离线完整验证 |
| OAuth token 真交换 | `oauth_exchange.dart`（`dart:io HttpClient` 零新增依赖、固定 `Content-Length`、明文绝不回显）+ 2 条 REST | ✅ 真跑通 |
| **真实安全缺陷修复** | 真执行后暴露 v1.4.31 `normalizeRemotePath` 会把 `base/../../etc/passwd` 折叠成 `/etc/passwd` 仍返回 ok:true，**曾真的读到系统文件**；补 `sshPathWithinRoot` 前缀校验 + SFTP realpath 二次校验 | ✅ 单测 + 集成测试钉死回归 |
| C6 参照基线切换 | 弃用 RikkaHub 2.5.6 旧快照 → `AAswordman/Operit` v1.12.2（main `7a39941bad80`）+ Operit 2（Rust + Flutter）方向对齐；`AGN-C6-Operit-当前版复比.md` | ✅ 联网只读采集完成 |
| Android 12+ 动态取色 | `DynamicColorChannel.kt`（WallpaperColors 读 seed，失败如实回落）+ `dynamic_color_service.dart`（回落 + `hct_exact=false`） | 🔶 编译验证，真机行为待测（T1） |
| QuickJS-JNI 地基 | `tools/build_quickjs_groundwork.py`：NDK 28 交叉编译 arm64 `.so` 1,183,744 B（6 个 `JS_*` C API 导出）+ linux 版真实 C 调用 `JS_Eval` 求值 **43** | 🔶 地基已备，JNI 桥未接（T4） |
| 待真机测试清单 | `AGN-待真机测试清单.md`：T1~T5 每项「已做到哪一步 / 真机怎么测 / 预期 / 失败判定」 | ✅ 交付 |

**如实标注（T2 / T3 尝试后放下）**：WebView 真 OAuth 授权页与浏览器 WebView 真渲染/交互**本版未实现** —— 无真机无法验证渲染与回调，`webview_flutter 4.14.1` 也未引入（避免给 APK 加未验证依赖、遵守「别修坏」）。QuickJS 只到可复现地基，**刻意不把未接桥的 `.so` 打进 APK**。详见待真机测试清单，绝不冒充完成。

### 三三·三 全量验收（真实 `data/` 全程未触碰）

| 检查 | 结果 |
|---|---|
| Rust `cargo test --release` | **219 通过 / 0 failed**（`agn-core` 1.4.32，零外部 crate 不变） |
| Rust `cargo clippy --all-targets --release -- -D warnings` | **0 warning，exit=0** |
| C ABI smoke（真实 C 程序链接 `.so`） | **45 项全 PASS**；17 个 `agn_*` 符号；双平台 `.so` 重建（linux 611,672 B / android 566,800 B） |
| 后端 `dart analyze` / `dart test` | **No issues found** / **943 通过 / 8 skip**（v1.4.31 为 923/1skip；新增 19 条单测，SSH 集成测试默认 skip、带 `AGN_SSH_TEST_KEY` 时 7/7） |
| 前端 `flutter analyze` / `flutter test` | 0 error / 0 warning（263 info 级 lint）/ **297/297**（v1.4.31 为 292，新增 5） |
| AOT 冒烟 `tools/smoke_v1432.py` | **142/142 通过**（保留全部 v1.4.31 旧回归 + 13 项 v1432 新端点 + 3 项降级；含真实 HTTP OAuth 交换） |
| AOT 二进制 | `dart compile exe` 成功，**13 MB**（因 dartssh2/pointycastle 依赖增大），linux-x64 |
| APK | `agn-shell-v1.4.32.apk` **90.1 MB（86 MiB）**，`versionCode=40 / versionName=1.4.32`，arm64 `libagn_core.so` 打入，Kotlin 新通道编译通过 |
| 源码包 | `AGN-source-v1.4.32.zip` **279 文件 / 2.14 MB**，含全部 v1432 新文件，无真实 `data/` |
| QuickJS 地基 | arm64 `.so` 6 个关键符号导出 + linux 版 `JS_Eval` 真求值 43，`build_quickjs_groundwork.py` 可复现 |
| 真实 `data/` | 全程临时目录；SSH 工作区根在 `/tmp/agn_v1432_ws`，OpenSSH 配置在 `/tmp` 与 `/root/agn_ssh_test`，未触碰项目真实 `data/` |

### 三三·四 GitLab 自动推送与远端核验

> 按用户「以后也自动推送」固化流程，本版执行 `tools/agn_gitlab_push.py publish 1.4.32`：`sync`（Dart 双工程 + `agn-core/` Rust crate + 三份规划/交接文档 + **新增 2 份 docs**（`AGN-C6-Operit-当前版复比.md` / `AGN-待真机测试清单.md`，已加入 `sync_source()` 文档列表）+ `tools/` 全部脚本 → commit → push main）→ 上传 `agn-shell-v1.4.32.apk`（90.1 MB）与 `AGN-source-v1.4.32.zip`（279 文件 / 2.15 MB）到 generic package `v1.4.32` → 创建 `v1.4.32` tag 与 Release（4 条 Assets 链接）。凭据沿用 `~/.agn_gitlab_token`（权限 600，运行时注入、不写入 `.git/config`、不出现在任何交付物中）。**远端核验（发布后实测）**：tags **31**、Releases **31**（v1.1.0 … v1.4.32），推送前为 30 / 30、main HEAD `9832b3f`；`sync` 提交 **`e2db5be`**（`9832b3f → e2db5be`，47 文件变更 / 3220 insertions / 52 deletions：后端 `ssh_transport.dart` / `oauth_exchange.dart` / `api_v1432.dart` + 3 组 `v1432` 测试、前端 `DynamicColorChannel.kt` / `dynamic_color_service.dart` + 测试、`tools/smoke_v1432.py` / `pack_source_v1432.py` / `build_quickjs_groundwork.py`、2 份新 docs、全部文档与根 README）；`v1.4.32` tag 基于真实源码提交 `e2db5be`；Release `AGN Studios v1.4.32` 的 4 条 Assets 链接（APK `390308765` / 源码 zip `390308799` × 浏览器 / API）均已创建，并经 GitLab packages API 核对两个 `file_id` 真实存在且命中 Release。收尾文档回填后执行二次 `sync`，远端 `docs/` 6 份文档无占位符；二次 sync 后 main HEAD 以仓库 `git log -1` 为准。

---

## 三二、v1.4.31 变更记录（自动推进第 4 批：软件侧收口）

> **用户指令**：「继续（如无需真机实验的已完成，回复已完成，如还未完成则继续）」。核对完整待办清单后确认 v1.4.30 之后仍有未完成项，其中 6 项**无需真机、可离线完整验证**，故继续施工本版收口；真机 / 授权 / 平台通道 / 联网切基线项如实留待后续（G7 不冒充完成）。方案 B（**rust + flutter**）不变，广播局域网 / WebUI / 既有主循环零回归。

### 三二·一 六项软件侧能力（真接线、可离线完整验证）

| 清单项 | 交付 | 如实边界 |
|---|---|---|
| A-2 OAuth2 账号态 | `account_workspace.dart`：PKCE verifier（43..128 chars）/ S256 challenge（**RFC 7636 附录 B 已知向量**验证）、授权 URL 构造、token 解析 + 8 位指纹脱敏、状态机 `pending→active→expired / refresh_failed / revoked`、state CSRF 校验；REST 7 条 | WebView 真授权页 + token 端点真交换需设备 / 上游服务；`webview_authorization_available=false`，**绝不回显 token 明文** |
| A-5 SSH/SFTP 工作区 | 目标解析（`user@host:port:/path`、IPv6、SCP 冒号风格）、远程路径 `..` 穿越防护、命令白名单 + shell 元字符拒绝、主机密钥指纹格式、连接状态机；REST 8 条 | 无 dartssh2 传输层，`connect` 如实 **503** `ssh_transport_not_available`、`connected=false`，**绝不伪造已连接** |
| A-7 浏览器 Agent 数据层 | URL 规范化（仅 http/https、去 fragment、拒 userinfo）、HTML 元数据静态抽取、动作指令白名单校验；REST 3 条 | WebView 真渲染 / JS 交互需设备；`webview_available=false`、`executed=false` |
| A-9 角色卡**真上游生成** | `creation_software.dart` + `llm.dart` 新增公开 `completeOnce` 包装（只转发既有 `_callUpstreamOnce`，不改旧逻辑）；`POST /api/card/generate` **真的调用上游** → 结构化解析 → 校验；无 Key / 空响应 / 非法输出 / 异常全链路如实失败 | 绝不伪造卡片内容；AOT 冒烟在无 Key 环境验证返回 `ok:false` 且无 `card` 字段 |
| A-15 自定义 JS 搜索（Rust） | `agn-core/src/js_lite.rs` 零外部 crate 手写 JSON 解析 + JS **子集**求值器（短路 `&&`/`\|\|`、比较、路径 `a.b[0].c`、`.length`、6 个纯函数），3 op 经统一 C ABI `agn_native_dispatch` 追加（ops 14 → **17**）；`js.search.text` 用同一子集表达式逐行过滤 | **不是 QuickJS/JNI**：无循环 / 函数定义 / 副作用 / 网络，拒绝 `fetch()` 等任意调用；真 QuickJS-JNI 需 Android 真机 |
| A-16 Material 3 取色 | `creation_software.dart`：HSL↔hex、13 档 tonal palette、明暗色角色组装，纯 Dart 确定性算法；REST 2 条 | 非 Google HCT 精确实现（`hct_exact=false`）；Android 12+ 壁纸动态取色需平台通道 + 真机 |

配套：`api_v1431.dart`（**21 条 REST**）、`bootstrap.dart` 挂载、`Cargo.toml` / `lib.rs` 版本 1.4.31、`tests/smoke.c` 追加 7 项断言、后端 27 条新单测、AOT 冒烟 `smoke_v1431.py` 127 项。

### 三二·二 C5 文档口径修正 / C6 参照基线现状

- **C5**：本版按「不冒充完成」统一给所有数据层 / 骨架能力加注真执行边界；并修正 v1.4.30 收尾时发现的 3 处虚写（`/api/render/config` → `/api/v1430/render/config`、打包脚本注释声称纳入根 `tools/*.py`、`flutter analyze` info 数 265→263）。路线清单里 `primitive_ready` / `skeleton` / `needs_device` 口径保持，`implemented_on_device` 恒为 0。
- **C6（参照基线切 Operit 当前版）**：**如实留待后续**。本地参照源码为 `参考源码/extracted/operit-tmp/operit/` 快照，切「当前版」需联网拉取上游仓库并做差异复比，本版不冒充已切换。

### 三二·三 全量验收（真实 `data/` 全程未触碰）

| 检查 | 结果 |
|---|---|
| Rust `cargo test --release` | **219 通过 / 0 failed**（v1.4.30 为 202，新增 `js_lite.rs` 17 测试） |
| Rust `cargo clippy --all-targets --release -- -D warnings` | **0 warning，exit=0** |
| C ABI smoke（真实 C 程序链接 `.so`） | **45 项全 PASS**（v1.4.30 为 38，新增 7 项 JS 子集断言）；17 个 `agn_*` 符号、双平台 `.so` 重建（linux 611,672 B / android 566,800 B） |
| 后端 `dart analyze` / `dart test` | **No issues found** / **923 通过 / 1 skip**（v1.4.30 为 896/1skip，新增 27） |
| 前端 `flutter analyze` / `flutter test` | 0 error / 0 warning（263 info）/ **292/292** |
| AOT 冒烟 `tools/smoke_v1431.py` | **127/127 通过**（保留全部 v1.4.30 旧回归，追加 21 项新端点 + 4 项降级断言） |
| AOT 二进制 | `agn-server` **10,653,240 bytes（10.16 MiB）**，linux-x64，v1.4.31 |
| APK | `agn-shell-v1.4.31.apk`，`versionCode=39 / versionName=1.4.31`，arm64 `libagn_core.so` 打入 |
| 源码包 | `AGN-source-v1.4.31.zip` **270 文件 / 2.12 MB**（含 `agn-core/src/js_lite.rs`、全部 v1431 新文件与修正后的测试） |
| 真实 `data/` | 冒烟 / 测试全用临时目录，未触碰 |

> **如实标注**：本版交付的是 6 项**无需真机、可在构建环境完整验证**的软件能力（数据层 / 状态机 / 算法层 / Rust 原语 + 一次真的上游调用链路）。**仍未实施**：WebView 真授权页、真实 SSH/SFTP 传输、浏览器真渲染与交互、QuickJS-JNI、Android 12+ 壁纸动态取色、C6 联网切 Operit 当前版，以及 18 项系统级真执行（需真机 + 用户授权）。在线市场 / 在线商店 / 生态分发、TTS/STT 及一切发声永久不做，虚拟形象暂缓。

### 三二·四 GitLab 自动推送与远端核验

> 按用户「以后也自动推送」固化流程，本版执行 `tools/agn_gitlab_push.py publish 1.4.31`：`sync`（Dart 双工程 + `agn-core/` Rust crate（新增 `js_lite.rs`）+ 三份规划/交接文档 + `tools/` 全部脚本 → commit → push main）→ 上传 `agn-shell-v1.4.31.apk`（85.2 MB）与 `AGN-source-v1.4.31.zip`（270 文件 / 2.12 MB）到 generic package `v1.4.31` → 创建 `v1.4.31` tag 与 Release（4 条 Assets 链接）。凭据沿用 `~/.agn_gitlab_token`（权限 600，运行时注入、不写入 `.git/config`、不出现在任何交付物中）。**远端核验（发布后实测）**：tags **30**、Releases **30**（v1.1.0 … v1.4.31），推送前为 29 / 29、main HEAD `e0dd25a`；`sync` 提交 **`f85e8f4`**（`e0dd25a → f85e8f4`，40 文件变更 / 3762 insertions / 57 deletions：`agn-core/src/js_lite.rs` + `lib.rs` 统一分派接线、C ABI smoke 扩至 45 项、后端 `account_workspace.dart` / `creation_software.dart` / `api_v1431.dart` / `llm.dart` / `bootstrap.dart` + `v1431_software_test.dart`、前端版本号与两处 v1430 旧测试字面量修正、`tools/smoke_v1431.py` / `pack_source_v1431.py`、全部文档与根 README）；`v1.4.31` tag 基于真实源码提交 `f85e8f4`；Release `AGN Studios v1.4.31` 的 4 条 Assets 链接（APK `390023770` / 源码 zip `390023967` × 浏览器 / API）均已创建，并经 GitLab packages API 核对两个 `file_id` 真实存在且命中 Release。收尾文档回填后执行二次 `sync`，远端 `docs/` 4 份文档无占位符；二次 sync 后 main HEAD 以仓库 `git log -1` 为准。

---

## 三一、v1.4.30 变更记录（自动推进第 3 批：会话编排与创作能力）

> **用户授权**：「继续推进 P1、P2、P3，你可以分多个版本交付，每完成一些交付一个版本。也就是自动继续」。本版是该授权下第 3 个交付版，仍是方案 B（**rust + flutter**），只做**纯软件可离线完整验证**的项；需真机 / 平台通道 / WebView / 新语言运行时的能力如实留待后续期（G7 不冒充完成）。

### 三一·一 P2 A-4 并行对话（真实可用，非仅数据层）

- 后端新增 `parallel_chat.dart`：`ParallelChatRegistry` 会话级生成任务表（并发上限默认 3、可热调 1..8、状态机 queued/running/cancelling/done/failed、按 convId 取消、超时僵尸清理、事件按 conversation_id 路由）；`llm_context.dart` 基于 **Dart Zone** 的请求级状态隔离，`runWithLlmContext` 在 async/await 链路自动传播。
- **修掉真实并发缺陷**：`LlmService` 单例的 6 个请求级可变字段（debugLevel / clientEnv / workspaceBound / terminalReady / terminalMode / terminalLogger）以及 `streamChat` 入口写入的 `bridge` 回调，原本多流并发时会互相覆盖。改造为「私有 legacy 字段 + 同名 getter/setter」，getter 优先读 Zone ctx / `kBridgeZoneKey`，**llm.dart 内部 30+ 处读取点零改动**，无 Zone 时旧单流行为逐字不变（G4 别修坏）。
- `chat.dart` 真接线：`tryAcquire` 拒绝超限时经既有 `status` 事件如实告知（不排队伪造「已开始」）、`runZoned + runWithLlmContext` 包裹 `streamChat`、`isCancelled` 双保险、finally 里 finish/release；`cancel` 分支同步置任务表 cancelling。**原有 `_cancelByConv` 逻辑完全保留**。
- `api_v1430.dart` 暴露 `/api/parallel/summary|tasks|cancel|config`（GET/POST），前端 `OrchestrationScreen` 可观测任务、热调上限、取消。

### 三一·二 P2 A-8 / A-9 / A-6：群聊、角色卡、代码 Diff

- `group_chat.dart`（A-8）：`@` 提及解析（去重保序）、三种发言调度（roundRobin / mentionFirst / random 可注入 seed 复现）、**每房间独立历史** + `historyFor(memberId)` 成员过滤、`GroupChatRegistry` CRUD；REST 7 条端点全部真实调用。
- `card_generator.dart`（A-9）：角色卡结构化 prompt 构建 + 模型输出解析（```json 围栏 / 夹杂说明文字 / 非法 JSON 如实失败）+ 必填字段校验（name/description/persona/first_message，>8000 字符报错，未知键保留并列入 warnings）。**本版不接真上游**：`upstream_called=false`，AI 真生成需上游 Key，绝不伪造卡片内容。
- `agn-core/src/diff.rs`（A-6，G1/G2）：零外部依赖手写行级 **LCS diff + hunk 合并 + 统计 + patch 还原** 3 个原语，经 v1.4.29 已有的统一 C ABI `agn_native_dispatch` 追加（`lib.rs` 三处链入，`agn_native_ops` 由 11 → **14** 个 op）；行数上限 2000 防内存爆炸；`/api/code/diff` 在 `.so` 缺失时如实 503 + `engine:'dart-fallback'`，不伪造结果。

### 三一·三 §4.2-21 / §4.2-22：渲染配置真生效 + WebUI 深度体验

- 前端新增 `render_config.dart`（7 键模型 + 5 个纯函数：行号 / 思考尾部 / 折叠判定 / 引用抽取 / 字号）与 `configurable_content_view.dart`（按 7 键**真实渲染**：代码块行号、超长折叠展开、引用高亮、字号缩放、思考尾部 N 行、mermaid 真视图 / 关闭时回退源码、LaTeX 如实显示源码不伪造渲染）。
- `main_screen.dart` 真接线：`GET /api/v1430/render/config` → `RenderConfig.fromMap`；`_md()` 在含围栏代码块 / `<think>` / 引用 / `$$` 时走 `ConfigurableContentView`，纯文本仍走原 `GptMarkdown` 并按 `fontScale` 缩放，**既有 Markdown 体验零回归**；加载失败 / 后端未就绪静默保持默认，绝不阻塞首帧。
- `web_ui_v2.dart`（§4.2-22）：保持零依赖单页 + 先转义再渲染，新增多会话**并行流式按 conversation_id 隔离**、会话搜索/重命名/置顶/删除、模型与 effort 与流式开关、消息导出（Markdown/JSON）、键盘快捷键、错误手动重试 + 指数退避重连、思考块尾部折叠、工具块增强；版本串升 1.4.30；**附件上传继续如实禁用**。
- 新增 `OrchestrationScreen`（并行任务 / 群聊 / 角色卡 / 代码 Diff 四 tab）+ `orchestration_strings.dart` 独立词条（**不接全局 tr()、不改主字典**，避免 i18n 断言冲突），抽屉入口挂到主界面。

### 三一·四 全量验收（真实 `data/` 全程未触碰）

| 检查 | 结果 |
|---|---|
| Rust `cargo test --release` | **202 通过 / 0 failed / 0 ignored**（v1.4.29 为 149，本版新增 `diff.rs` 52 测试 + 既有模块补测；doc-tests 0） |
| Rust `cargo clippy --all-targets --release -- -D warnings` | **0 warning，exit=0** |
| C ABI smoke（真实 C 程序链接 `.so`） | **38 项全 PASS（0 failures）**（v1.4.29 为 32，新增 6 项代码 Diff 原语断言）；`build.sh` exit=0，**17 个 `agn_*` 符号**、linux-x64 与 aarch64-linux-android 双平台 `.so` 重建 |
| 后端 `dart analyze` / `dart test` | **No issues found** / **896 通过 / 1 skip**（v1.4.29 为 760/1skip，本版新增并行 51 + 群聊角色卡 85）。修掉一处真实回归：WebUI 标题升到带版本号后打断 `v1427_webui_test.dart` 的连续子串断言，改为「产品名 + 可选版本号 + 简要版」正则，结构断言不变 |
| 前端 `flutter analyze` / `flutter test` | **0 error / 0 warning**（263 项均为 info 级 lint，`flutter analyze` 因 info 计 issue 返回 exit=1，无 error/warning）/ **292/292**（v1.4.29 为 222，本版新增渲染配置 70） |
| WebUI 常量编译 | `miniWebUiV2.length=50933`，10 项标识（v1.4.30 / Ctrl / export / 导出 / 并行会话 / 流式路由 / render_config / DOCTYPE / `</html>` 等）全 true |
| AOT 冒烟 `tools/smoke_v1430.py` | **104/104 通过**（v1.4.29 为 71/71）：17 条 v1.4.30 新端点真实调用 + 14 op 统一分派 + `.so` 缺失降级如实 503 / 不伪造结果 + v1.4.28/29 旧端点零回归 |
| AOT 二进制 | `agn-server` **10,567,376 bytes（10.08 MiB）**，linux-x64 AOT，v1.4.30（`/api/health` 报 `1.4.30`、`engine=agn-core`、`fallback=false`） |
| APK | `agn-shell-v1.4.30.apk` **84.8 MB**（84,833,014 bytes），`versionCode=38 / versionName=1.4.30`；arm64-v8a `libagn_core.so`（505,840 bytes）已打入，Kotlin 编译通过 |
| 源码包 | `AGN-source-v1.4.30.zip` **265 文件 / 2.06 MB**（含 `agn-core/src/diff.rs`、全部 v1430 新文件与修复后的 `v1427_webui_test.dart`）；根 `tools/*.py` 由 sync 单独推仓库，不含真实 `data/` |
| 真实 `data/` | 冒烟/测试全用临时目录，未触碰 |

> **如实标注**：本版交付的是「并行对话 / 群聊 / 角色卡结构化层 / 代码 Diff / 渲染配置真生效 / WebUI 深度体验」这 6 项**纯软件能力**，均可在构建环境完整验证。**仍未实施**（非遗漏、按分期）：OAuth 账号态（WebView 授权 + token 刷新）、SSH/SFTP 工作区（dartssh2）、内置浏览器 Agent 化（WebView）、自定义 JS 搜索（QuickJS/JNI）、Material 3 动态取色（平台通道）、以及 18 项系统级真执行（无障碍点击 / MediaProjection 截屏 / proot 真跑 / 本地 GGUF 推理 / Shizuku ADB / 前台服务 / 悬浮窗 / PTY 多会话 / 可视化工作流 UI 执行引擎 / Room-ObjectBox 事务迁移）——这些需真机 + 用户授权或后续期。在线市场、TTS/STT 及一切发声、虚拟形象继续永久排除 / 暂缓。

### 三一·五 GitLab 自动推送与远端核验（2026-11-12）

> 按用户「以后也自动推送」固化流程，本版执行 `tools/agn_gitlab_push.py publish 1.4.30`：`sync`（Dart 双工程 + `agn-core/` Rust crate + 三份规划/交接文档 + `tools/` 全部脚本 → commit → push main）→ 上传 `agn-shell-v1.4.30.apk`（84.8 MB）与 `AGN-source-v1.4.30.zip`（265 文件 / 2.06 MB）到 generic package `v1.4.30` → 创建 `v1.4.30` tag 与 Release（4 条 Assets 链接）。凭据沿用用户 2026-11-12 重新签发的 token（`~/.agn_gitlab_token`，权限 600，运行时注入、不写入 `.git/config`、不出现在任何交付物中）。**远端核验（发布后实测）**：tags **29**、Releases **29**（v1.1.0 … v1.4.30），推送前为 28 / 28、main HEAD `148ea8a`；`sync` 提交 **`282b534`**（`148ea8a → 282b534`，44 文件变更 / 7161 insertions / 215 deletions：`agn-core/src/diff.rs` + `lib.rs` 统一分派接线、后端 6 个新 lib 文件 + 2 组测试、前端 4 组件 + 1 测试、`web_ui_v2.dart`、`tools/smoke_v1430.py` / `pack_source_v1430.py`、全部文档与根 README）；`v1.4.30` tag 基于真实源码提交 `282b534`；Release `AGN Studios v1.4.30` 的 4 条 Assets 链接（APK `389960879` / 源码 zip `389961139` × 浏览器 / API）均已创建，并经 GitLab packages API 核对两个 `file_id` 真实存在且命中 Release。收尾文档回填后执行二次 `sync`，远端 `docs/` 4 份文档无占位符；二次 sync 后 main HEAD 以仓库 `git log -1` 为准。

---

## 三十、v1.4.29 变更记录（自动推进第 2 批：原生能力平台通道骨架 + Rust 重能力渐进）

> **用户授权**：「继续推进 P1、P2、P3，你可以分多个版本交付，每完成一些交付一个版本。也就是自动继续」。本版是该授权下第 2 个交付版，仍为方案 B（**rust + flutter**）。
>
> **本批边界（如实标注 · G7 不冒充完成）**：P1 第二层 8 项 + B 类 10 项共 **18 项系统级能力**中，绝大多数需要**真机 + 用户授权**（无障碍点击 / MediaProjection 截屏 / proot 真执行 / 本地 GGUF 推理 / Shizuku ADB 执行 / 悬浮窗 / 前台服务 / PTY / QuickJS-JNI / SAF 等）。本版只交付**可离线完整验证的三层地基**：① Rust 零依赖纯计算原语（11 op）；② Kotlin 平台通道探测骨架（真实权限/硬件状态探测 + 安全设置跳转）；③ 诚实能力矩阵 + REST + 前端可视化。**系统级真执行一律标 `needs_device` / `skeleton`，`implemented_on_device` 恒为 0，绝不冒充完成**。Skill/插件在线市场、TTS/STT 及一切发声、虚拟形象维持「不做/暂缓」。

### 三十·一 Rust 重能力原语（`agn-core` 统一分派 C ABI）

沿用 v1.4.28 的零外部 crate 约束，新增两个模块与**唯一**新 C ABI 函数 `agn_native_dispatch(op, payload_json) -> char*`（另加 `agn_native_ops()` 枚举全部 op），避免逐 op 加符号造成 ABI 膨胀：

| 文件 | op | 内容 |
|---|---|---|
| `agn-core/src/native_ui.rs` | `a11y.tree.flatten` / `a11y.tree.find` / `screen.frame.rle` / `screen.frame.diff` | 无障碍节点树前序扁平化（深度/索引/count/clickable 统计，超深 >64 / 超节点 >20000 安全拒绝）、多条件 AND 查询（limit 截断）、屏幕帧 RLE 压缩 + `roundtrip_ok` 自校验、前后帧差分变化比例 + bbox |
| `agn-core/src/native_exec.rs` | `pty.ansi.strip` / `pty.line.feed` / `workflow.dag.topo` / `workflow.dag.validate` / `store.patch.merge` / `proot.cmd.check` / `gguf.header.parse` | PTY/ANSI 转义剥离与增量行组装、Kahn 拓扑排序 + 分层 + 环检测、DAG 定义校验、增量 JSON 深合并（显式 null 删除键 + 点号路径变更记录）、proot 命令静态校验（`would_execute` 恒 false，**绝不真执行**）、GGUF 文件头解析 |

- 每模块导出 `pub const OPS` 与 `pub fn dispatch(op, payload) -> Option<String>`；`dispatch` 返回**完整最终响应**（`{"ok":true,"op":...,"data":{...}}` 或 `{"ok":false,"op":...,"error":...}`），`lib.rs` 的 `agn_native_dispatch` 依次分派、**第一个 `Some` 原样透传**，全 `None` 组 `unknown native op` + `available` 列表。
- `op`/`payload` 为 null 或非法 UTF-8 返回 `ok:false`，不 panic、永不返回 null；返回字符串一律 `agn_string_free` 释放；`agn_health_json()` capabilities 追加 `native_dispatch` 与各 op。模块内私有极简 JSON 解析/序列化，字符串输出经 `crate::text::json_escape` 转义。
- `agn-core/tests/smoke.c` 追加 11 项真实 C 链接用例（ops 枚举 / 4 代表 op 完整响应 / `would_execute=false` / 未知 op / null 参数 / 字符串释放安全）。

### 三十·二 Dart FFI 与 REST 聚合层

| 文件 | 内容 |
|---|---|
| `lib/agn_ffi.dart` | 新增 `nativeDispatch()` / `nativeOps()` + 顶层 `agnNativeDispatch()` / `agnNativeOps()`；懒绑定 `agn_native_dispatch` / `agn_native_ops`，`.so` 缺失/ABI 不匹配/异常一律优雅降级返回 `ok:false, engine:'dart-fallback'`，**绝不伪造原语结果**，且只降级原生原语能力、不影响 QR/token/sha256（G4 别修坏） |
| `lib/native_capabilities.dart` | **18 项诚实能力矩阵**：P1 8 项 + B 类 10 项；状态只有 `primitive_ready`(8，带 rustOps) / `skeleton`(8，带 channelMethods) / `needs_permission` / `needs_device`(2)，全部 `needsDevice=true`；`capabilitySummary()['implemented_on_device']==0` + disclaimer；`isHonestMatrix()` 自检、`validateProbeResult()` 把 Kotlin 探测结果如实归一化（伪造 `available:true` 一律降级 `needs_device`）；`allRustOps()` 恰好 11 个、`allChannelMethods()` 恰好 10 个 |
| `lib/api_v1429.dart` | 8 条 REST：`/api/native/capabilities`（+ `/<id>`）、`/summary`、`/ops`、`/dispatch`（未知 op 400 / 失败 503）、`/probe`（POST 真机探测归一化 / GET 空探测）、`/health`（矩阵诚实性 + 声明 op 与 Rust 实际注册一致性）；`bootstrap.dart` 挂载在 `/api/` 通配之前 |

### 三十·三 Kotlin 平台通道骨架（守住「别修坏」）

> 用户明确：「广播局域网……这个得做。但别修坏，这个之前直接导致应用打不开」。本版 Kotlin 侧以**最小侵入**为最高优先级。

- 新文件 `NativeCapabilities.kt`（312 行）注册独立 `agn/native` MethodChannel：`probeAll` 真实探测 **10 项**（overlay / battery / notifications / accessibility / usage_access / bluetooth / camera / location / shizuku / device_admin），每项独立 try/catch、**`available` 恒为 false**（granted 态 detail 均带「仅权限状态，不代表能力已接线执行」）；6 个系统设置 Intent 跳转 + `pickDocumentTree`（SAF，如实注明 onActivityResult 未接线）+ `requestPermission`（后台线程轮询，避免 ANR）+ `deviceInfo`。
- **`MainActivity.kt` 仅追加 2 行**：import 一行 + `configureFlutterEngine` 内 `try { NativeCapabilities(this).attach(...) } catch {...}` 一行；**现有 `agn/system` 通道逐行未动**。
- **`AndroidManifest.xml` 仅追加 3 条 `<uses-permission>`**：`BLUETOOTH_CONNECT` / `BLUETOOTH_SCAN` / `PACKAGE_USAGE_STATS`；**不注册任何新 service/receiver/activity/provider 组件**（避免不存在的类被系统实例化导致「应用打不开」），不引入任何新 Gradle 依赖，仅用 Android framework + Flutter embedding API。

### 三十·四 前端诚实能力矩阵页

- `native_capabilities_screen.dart`：`loadSummary` / `loadProbe` 构造注入（不直接依赖网络/AgnApi）；顶部**红色醒目 disclaimer**（「本页为能力骨架状态，系统级执行需真机授权，不代表已实现」）；按 P1 / B 分组能力卡片 + **4 色状态徽标**（原语已就绪 / 骨架已接线 / 需权限 / 需真机），**严禁「已完成 / 已实现 / ✅」**；展示所需权限、Rust op、notes；「重新探测」按钮；加载中 / 失败 + 重试态。
- `main_screen.dart` 抽屉底部条状按钮入口 → `NativeCapabilitiesScreen`；`loadSummary` 走 `agn_api.nativeCapabilitiesV29()`，`loadProbe` 用真实 `MethodChannel('agn/native').probeAll` → 后端 `nativeProbeV29()` 归一化，通道缺失 / 异常一律如实 `needs_device`，绝不伪造 available。
- `native_channel.dart`（10 方法全 `_safe` 兜底）/ `native_strings.dart`（独立中文词条，**不触碰主字典**，避免再次触发 i18n 断言冲突）；`agn_api.dart` 新增 6 个 v1.4.29 API 方法。

### 三十·五 全量验收（真实 `data/` 全程未触碰）

| 检查 | 结果 |
|---|---|
| Rust `cargo test` | **149/149 通过**（v1.4.28 的 29 + `native_ui` 41 + `native_exec` 74 + 统一分派接线 5） |
| Rust `cargo clippy --all-targets --release -- -D warnings` | **0 warning**（更严格：含测试目标、warning 视为错误） |
| C ABI smoke（真实 C 程序链接 `.so`） | **32 项全 PASS**（含本版新增 9 项原生原语分派断言）；`build.sh` exit=0，导出 **17** 个 `agn_*` 符号，双平台 `.so` 重建 |
| 后端 `dart analyze` | **No issues found** |
| 后端 `dart test`（全量） | **760 通过 / 1 skip，零回归** |
| 前端 `flutter analyze` | **0 error / 0 warning**（250 项均为历史 info 级 lint） |
| 前端 `flutter test` | **222/222**（v1.4.29 新增 12 项；修正 1 处 disclaimer 文案重复断言） |
| AOT 冒烟 `tools/smoke_v1429.py` | **71/71 通过**（原生矩阵 + 11 op 真实调用 + `.so` 缺失降级不伪造 + 旧端点零回归） |
| AOT 二进制 | `dart compile exe` 成功，10.4 MB |
| APK | `agn-shell-v1.4.29.apk`，`versionCode=37 / versionName=1.4.29 / minSdk 33 / targetSdk 36 / compileSdk 37`；`lib/arm64-v8a/libagn_core.so` 打入；**Kotlin 编译通过是关键验收点** |
| 源码包 | `AGN-source-v1.4.29.zip`：**252 文件 / 1.99 MB**（含 `native_ui.rs` / `native_exec.rs` / `native_capabilities.dart` / `api_v1429.dart` / 前端 4 文件 / `NativeCapabilities.kt` / 各 v1429 测试 / 冒烟与打包脚本） |
| 真实 `data/` | 冒烟/测试全用临时目录，未触碰 |

> **如实标注**：本版只交付「Rust 可验证原语 + Kotlin 探测骨架 + 诚实能力矩阵」，**不代表 18 项系统级能力已可用**。`implemented_on_device` 恒为 0。P2 A 类剩余（OAuth / SSH-SFTP / 代码编辑器-Diff / 多角色群聊 / 角色卡 AI 生成 / 并行对话 / Material 3 细粒度主题 / 自定义 JS 搜索 / 内置浏览器 Agent 化 / 渲染配置前端真生效）、WebUI v2 深度体验、参照基线切 Operit 当前版仍为 v1.4.30 及后续路线任务。在线市场、TTS/STT 及一切发声、虚拟形象继续永久排除。

### 三十·六 GitLab 自动推送与远端核验（2026-11-11）

> 按用户「以后也自动推送」固化流程，本版执行 `tools/agn_gitlab_push.py publish 1.4.29`：`sync`（Dart 双工程 + `agn-core/` Rust crate + 三份规划/交接文档 + `tools/` 全部脚本 → commit → push main）→ 上传 `agn-shell-v1.4.29.apk`（84.2 MB）与 `AGN-source-v1.4.29.zip`（252 文件 / 1.99 MB）到 generic package `v1.4.29` → 创建 `v1.4.29` tag 与 Release（4 条 Assets 链接）。凭据改用用户 2026-11-12 重新签发的新 token（经环境变量注入，不写入 `.git/config`、不出现在任何交付物中）。**远端核验（发布后实测）**：tags **28**、Releases **28**（v1.1.0 … v1.4.29），推送前为 27 / 27、main HEAD `05422c1`；`sync` 提交 **`be16037`**（39 文件 / 6749 insertions / 28 deletions）；`v1.4.29` tag 基于真实源码提交 `be16037`；Release `AGN Studios v1.4.29` 的 4 条 Assets 链接（APK `389184110` / 源码 zip `389184267` × 浏览器 / API）均已创建并可解析。文档二次 sync 后 main HEAD 再核验。

---

## 二九、v1.4.28 变更记录（自动推进第 1 批：Agent 平台化 + Rust QR 真二维码 + P2/P3 假 ✅ 清零）

> **用户授权**：「继续推进 P1、P2、P3，你可以分多个版本交付，每完成一些交付一个版本。也就是自动继续」。本版是该授权下第 1 个交付版，仍是方案 B（**rust + flutter**）。
>
> **本批边界（如实标注）**：只做**纯 Dart/Rust 可完整验证的软件能力**——P2 A 类里可软件化项、§4.2 六项收尾、部分档 C 假 ✅ 清零；**不含需真机/原生权限的 P1 第二层 8 项与 B 类 10 项**（proot 真实执行 / 无障碍 / MediaProjection / 本地 MNN-GGUF 推理 / 无声媒体生成 / 浏览器 Agent / 可视化工作流 / Room-ObjectBox、Shizuku / 悬浮窗 / Tasker / 蓝牙 / SAF / 前台服务 / QuickJS-JNI / PTY / 桌面小组件 / MCP stdio 真可执行），留待 v1.4.29~v1.4.30 的 Kotlin 平台通道骨架，**非遗漏、按分期**。Skill/插件在线市场、TTS/STT 及一切发声、虚拟形象维持「不做/暂缓」。

### 二九·一 Rust QR 真二维码（`agn-core` 零外部 crate 手写编码器）

| 文件 | 内容 |
|---|---|
| `agn-core/src/qr.rs` | 约 805 行，**继续零依赖**：字节模式 UTF-8、版本 1~10 自动选择、GF(256) RS 纠错、码字交织、finder/timing/alignment、format/version BCH、8 掩码 N1~N4 罚分择优、zigzag 放置 |
| `agn-core/src/lib.rs` | 新增 `agn_qr_matrix(text, ecc)` C ABI；`agn_health_json()` capabilities 追加 `qr`；crate 版本 `1.4.28` |
| `agn-core/tests/smoke.c` | 追加 8 项真实 C 链接 QR 用例（成功矩阵尺寸 / 失败 JSON / 字符串释放安全），与原有 16 项一并 PASS；版本断言改 `1.4.x` 系列格式校验（精确值由冒烟按版校验） |
| `lib/agn_ffi.dart` | 新增 `qrMatrix()` / `agnQrMatrix()`；**纯 Dart 降级不伪造二维码**，如实返回「Rust QR 引擎不可用，请检查 libagn_core.so」 |

- 返回真实 0/1 模块矩阵 JSON（`{ok,version,size,ecc,modules}`）；前端 `QrCodeView` / `QrShareSheet` 用 `CustomPainter` 真绘制，配置分享从「文本」升级为真二维码，失败/加载中如实显示「二维码不可用」并始终保留复制文本。
- **独立校验口径（如实）**：临时 C 驱动按行读取含空格文本（避免 `scanf("%s")` 截断）后，与 Python `qrcode` 标准实现在 11 文本 × 4 纠错档固定版本/掩码下逐点一致 **44/44（diff=0）**；OpenCV `QRCodeDetector` 解码 **11/13**，2 例为解码器对特定掩码的检测缺陷（Python 原图同掩码同样解不出），非 Rust 编码错误；**不声称 OpenCV 100% 解码**，校验脚本为验证期临时产物、未落盘。`agn-core/README.md` 的旧「53/53」表述已按此修正。

### 二九·二 REST 聚合层 `api_v1428.dart`（22 条路由）+ 主循环工具

新增 `lib/api_v1428.dart`，由 `bootstrap.dart` 挂载 `ApiV1428(...).register(root)`；配置/数据统一落 `store.config['extras']['v1428']`，不预置进 `defaultConfig()`，旧数据零迁移。

| 分组 | 端点 | 行为 |
|---|---|---|
| QR | `GET /api/qr/matrix` | 调 `agnQrMatrix()`；`.so` 缺失返回 503 + `ok:false`，不伪造矩阵 |
| 子 Agent / A2A | `GET/POST /api/agents`、`DELETE /api/agents/<id>`、`GET /api/agents/card`、`POST /api/agents/delegate` | CRUD + Agent Card + 真实委派；未注入 llm 503，无 Key/上游失败如实 `ok:false`（冒烟 422 验证） |
| 记忆图谱 | `GET/POST /api/memory/graph` | 节点/边写入读回，`stats()` 含 `nodes/edges/isolated/by_kind` |
| ToolPkg | `GET /api/tool-pkgs`、`POST /api/tool-pkgs/validate`、`POST /api/tool-pkgs/install-plan` | 仅本地 manifest 校验/注册计划/权限裁剪；含 `url/downloadUrl/remoteUrl` 等在线分发字段一律拒绝（**G8 红线**） |
| 代理 | `GET/POST /api/proxy/config` | 配置解析 + 回环强制直连诊断 |
| 模型目录 | `GET /api/models/catalog`、`GET /api/models/catalog/refresh` | 内置快照 12 家 / 31 模型，全部标 `source:'builtin-snapshot'`，**不伪造实时数据** |
| 收尾 | `GET/POST/DELETE /api/translate/history`、`POST /api/inbox/push`、`GET/POST /api/render/config`、`POST /api/tools/run` | 翻译历史落盘、收件箱入队、渲染配置、工具试跑（未注入 llm 503） |

`lib/agent_tools_v1428.dart` 把 6 个工具（`delegate_agent / memory_graph_query / model_catalog_search / tool_pkg_validate / qr_matrix / render_config_get`）注册进 `_toolSchemas()` 并接进 `_runTool()`，由模型自主调用；`test/v1428_tools_wiring_test.dart` 27/27。

### 二九·三 纯逻辑层与 `llm.dart` 主循环真接线

| 文件 | 内容 | 测试 |
|---|---|---|
| `lib/sub_agent.dart` | 子 Agent/A2A 纯逻辑：`SubAgentSpec`、Agent Card、工具权限隔离、深度上限/循环/自委派/chain 防护、上下文裁剪、委派消息构造、结果归并 | 50/50 |
| `lib/memory_graph.dart` + `lib/tool_pkg.dart` | 图谱节点/边（无向、占位节点、最短路径、聚类）+ 本地 ToolPkg manifest 校验 | 52/52 |
| `lib/http_proxy.dart` + `lib/models_dev_catalog.dart` | 代理配置/Basic Auth/noProxy/回环直连 + 内置模型快照目录/搜索/live 合并判定 | 44 用例 |

- **`llm.dart` 真实 HTTP 代理**：`HttpClient.findProxy` / `authenticateProxy`（`Future<bool>` async 回调）按实时配置应用；**未配置时代理逻辑完全不触碰网络路径**。
- **`delegateToSubAgent()`**：真实调 `_callUpstreamOnce()`，无可用模型/Key 或上游失败如实 `ok:false`，不伪造补全；`runToolForTester()` 只分派纯函数/只读工具，**拒绝有副作用的文件/终端/桥接工具**。

### 二九·四 前端真渲染、国际化全量、落盘收尾

- **Mermaid 真渲染**：`mermaid_graph.dart` 纯 Dart 解析 flowchart/graph TD|LR 子集 + `mermaid_view.dart` 的 `MermaidPainter`（`CustomPainter`）绘制；**如实标注**不支持时序图/甘特图等，其余回退源码视图。不引入 WebView/mermaid.js。
- **QR 真二维码**：`qr_code_view.dart` / `qr_share_sheet.dart`（见二九·一）；`advanced_screen.dart` 接入 QR 分享入口。
- **工具测试器接线导航**：`main_screen.dart` 顶栏入口 → `tool_tester_screen.dart` → `agn_api.runToolV28()` 真实后端；`agn_api.dart` 新增 21 个 v1.4.28 API 方法。
- **翻译历史落盘**：`extras_screen.dart` 翻译成功后写 `/api/translate/history`、启动回填，注释从「仅内存」修正。
- **ko / zh_hant 主字典全量**：`app_strings_extra.dart` 两字典由 168 条补到 **918 条**，按主字典 key 集合覆盖 100%（指覆盖，不指翻译质量）；zh_hant 为 zhconv 字表确定性逐字转换 + 少量台湾惯用词校正，ko 为逐条机器辅助译文，均**未经母语者逐条审校**，文件头如实标注。`test/v1428_i18n_full_test.dart` 严格校验韩文字符/繁体特征字/tr 行为。
- **旧测试口径修正**：`test/v1423_i18n_test.dart` 原 3 个断言依赖「渐进补全 120~200 条 / 特定长 key 未覆盖需回退」，随全量字典升级失效；已更新为新事实（全量覆盖 + 真译文命中），回退链鲁棒性改由「真正不存在的 key」用例保证。前端全量重跑 **210/210 全绿、0 失败**。

### 二九·五 全量验收（真实 `data/` 全程未触碰）

| 检查 | 结果 |
|---|---|
| Rust `cargo test` | **29/29**（QR 新增 15 项） |
| Rust `cargo clippy --release` | **0 warning** |
| C ABI smoke（真实 C 程序链接 `.so`） | **全部 PASS**（原 16 项 + QR 8 项 = 24 项）；`build.sh` exit=0，导出 15 个 `agn_*` 符号，双平台 `.so` 重建 |
| 后端 `dart analyze` | **No issues found** |
| 后端 `dart test`（全量） | **723 通过 / 1 skip，零回归** |
| 前端 `flutter analyze` | **0 error / 0 warning**（250 项均为历史 info 级 lint） |
| 前端 `flutter test` | **210/210**（修正旧 i18n 断言后全量重跑） |
| AOT 冒烟 `tools/smoke_v1428.py` | **51/51**：QR 真实矩阵 / 22 端点 / 无 Key 委派如实失败 / 远程下载被拒 / 代理回环直连 / 工具试跑副作用拒绝 / 旧端点零回归 / **`.so` 缺失降级不崩** |
| AOT 二进制 | `dart compile exe` 成功，10.4 MB（linux-x64，10411088 B） |
| APK | `agn-shell-v1.4.28.apk` 84.0 MB；`versionCode=36 / versionName=1.4.28 / minSdk 33 / targetSdk 36 / compileSdk 37`；`lib/arm64-v8a/libagn_core.so` 确认打入（364856 B） |
| 顶层 linux `.so` | `libagn_core.so` 376384 B（AOT 后端加载）；arm64 364864 B |
| 源码包 | `AGN-source-v1.4.28.zip`（含 `agn-core/src/qr.rs`、7 个后端新文件、4 组后端测试、4 个前端组件、2 个前端测试、全量字典、冒烟与打包脚本） |
| 真实 `data/` | 冒烟/测试全用临时目录，未触碰 |

> **如实标注**：本版是自动推进「纯软件能力首批」，不代表 P1/P2/P3 全部完成。P1 第二层 8 项、B 类 10 项、OAuth 账号态 / SSH-SFTP / 代码编辑器-Diff / 多角色群聊 / 角色卡 AI 生成 / 并行对话 / Material 3 细粒度主题 / 自定义 JS 搜索 / 内置浏览器 Agent 化、渲染配置前端真生效、WebUI v2 深度体验、参照基线切 Operit 当前版仍为 v1.4.29~v1.4.30 及后续路线任务。ToolPkg 只做本地 manifest，在线市场永久排除。

### 二九·六 GitLab 自动推送与远端核验（2026-11-11）

- **`publish 1.4.28`**：`sync` + APK/源码包上传 + tag + Release 一键完成。`sync` 提交 **`3e09b24`**（`596b695 → 3e09b24`，**52 文件变更 / 10025 insertions / 109 deletions**），新增 `agn-core/src/qr.rs`、7 个后端新文件、4 组后端测试、前端 3 组件 + 2 测试、`tools/smoke_v1428.py` / `tools/pack_source_v1428.py` 及全部更新文档。`sync_source()` 自本版起把 `tools/` 下**全部 `.py` 脚本自动纳入同步**，不再逐版手工维护名单，避免漏推新冒烟/打包脚本。
- **tag / Release**：tag `v1.4.28` 基于本版真实源码提交 `3e09b24`；Release `AGN Studios v1.4.28`，notes 含 29/29 / 723 通过 / 210/210 / 51/51 冒烟 / versionCode=36；4 条 Assets 链接（APK [388663645](https://gitlab.com/tshe3806/agn-studios/-/package_files/388663645/download) / 源码 zip [388663731](https://gitlab.com/tshe3806/agn-studios/-/package_files/388663731/download) × 浏览器 / API）均已创建并可解析。
- **远端核验**：推送前 26 tag / 26 Release、无 `v1.4.28`、main HEAD `596b695`；推送后 **27 / 27**，main HEAD 与 tag 均为 `3e09b24`，与本地一致。
- **文档二次 sync**：本补记与发布清单表格行写完后执行第二次 `sync`（源码无变化、仅文档变更），产生独立文档提交；HEAD hash 以仓库 `git log -1` 为准，不在此写死。
- **真实 `data/` 全程未触碰**：所有测试、冒烟、源码包与推送均不读取真实数据目录。

---

## 二八、v1.4.27 变更记录（路线转向第 0 期：Rust 核心层 + 广播局域网 + WebUI v2 + 假 ✅ 清零）

> **本版是重大路线转向的第一版**。用户 2026-11-10 拍板：技术栈**必须 rust + flutter**（采纳方案 **B · Rust 核心层 + Dart 编排**），可转向原生 Agent 平台，定位「完全模仿 Operit 并在其基础上优化和引入功能」；除 TTS/STT 及一切发声功能永久不做、虚拟形象暂缓、Skill/插件在线市场仍永久排除外，其余都要做；广播局域网「这个得做，但别修坏，自己也得能用」；WebUI 从「就一个输入框」改为完全可用；引入新语言/套件不得导致卡顿。用户授权「B，其他有问题也可自行决定最优即可。开始执行（直接一步步执行所有操作，中途如中断就可直接当中场休息，不需要分阶段执行）」。
>
> 本版完成 **P0 架构地基全部 4 项 + P3 假 ✅ 主循环接线 + P2 后台通知闭环**，属第 0 期。P1 第二层 8 项、B 类 10 项、P2 A 类 16 项等仍为长期路线任务，见 `/workspace/AGN-路线转向-完整待办清单.md`，**未在本版冒充完成**。

### 二八·一 P0-1：`agn-core` Rust 核心层 + Dart FFI（方案 B 落地）

新增 `agn-core/` Rust crate（`cdylib + rlib`，零外部 crate，release `lto=true / panic=abort / strip=true`），通过稳定 **C ABI** `agn_*` 暴露密码学/编码/流解析原语；Dart 侧 `agn_ffi.dart` 用 `ffi` 包 `dlopen` 加载，`.so` 缺失或 ABI 不匹配时**永久降级为纯 Dart 实现，绝不导致应用打不开**。

| 文件 | 内容 |
|---|---|
| `agn-core/Cargo.toml` / `Cargo.lock` | crate 配置，零依赖，`version = 1.4.27` |
| `agn-core/src/crypto.rs` | 手写 SHA-256 / HMAC-SHA256（标准向量测试）、hex |
| `agn-core/src/text.rs` | token 估算、SSE 归并（未闭合字符串跳过不返半截）、base64（非法输入 `None`）、FNV-1a 64、CRC32、JSON 转义 |
| `agn-core/src/lib.rs` | 15 个 `#[no_mangle]` C ABI 函数 + thread-local `LAST_ERROR` + `agn_string_free`；所有 unsafe extern 补齐 `# Safety` 契约；clippy 0 warning |
| `agn-core/tests/smoke.c` | 真实 C 程序链接 `.so`（视角同 Dart FFI / JNI），16/16 PASS |
| `agn-core/build.sh` | 6 步：cargo test → host release → `nm -D` 校验导出符号 → C ABI smoke → NDK 交叉编译 arm64 → 产物清单 |
| `agn-core/README.md` | 方案 B、零依赖理由、C ABI、降级语义、双平台产物 |
| `lib/agn_ffi.dart` | `AgnCore` 单例（`dlopen` + ABI 校验 + 优雅降级），公开 `tokenEstimate/sseCollect/sha256Hex/hmacSha256Hex/base64/fnv1a64Hex/crc32/health/bench/status`，纯 Dart 回退用 BigInt 精确模拟 Rust `u64` wrapping |
| `test/v1427_ffi_test.dart` | 双路径验证：无 `.so` 回退 15/15 + 1 skip；设 `AGN_CORE_LIB` 指向真 `.so` 时 16/16，Rust 与 Dart 结果逐项一致 |

**双平台产物**：linux-x64 `libagn_core.so`（350536 B，顶层供 AOT 后端加载）；`aarch64-linux-android` `libagn_core.so`（339312 B）落 `jniLibs/arm64-v8a/`，**真实打进 APK**。ABI 版本 `1`（`agn_abi_version`），Dart 侧 `expectedAbi=1` 不匹配即降级。

### 二八·二 P0-2 / P0-3：性能护栏 + 广播局域网重做（守住「别修坏」）

`bootstrap.dart` 新增端点与后台自检，所有网络探测带超时、吞异常、`unawaited` 不阻塞冷启动：

| 端点 | 用途 |
|---|---|
| `GET /api/rust` | Rust 引擎状态（`available/engine/abi/capabilities/fallback_active`）+ health |
| `POST /api/rust/bench` | 微基准（`name ∈ token/sha256/sse/base64`，`iters` 收敛到 1..2,000,000），供性能基线对比；非法 body 400 |
| `GET /api/lan/status` | 绑定地址 / 鉴权状态 / 可访问 URL 列表 / 自检结果 / Rust 状态 / 未鉴权告警 |
| `GET /agn.json` | 根级设备发现（免鉴权），仅服务元信息不含密钥，声明 `rust_core` 能力 |

- **性能护栏 G2**：Rust 只在后端 isolate 热路径，UI isolate 不碰 FFI；每轮 `done` 事件新增 `content_digest`（FNV-1a 64）+ `rust_engine`，让 Rust 原语进入真实业务路径；启动日志如实记录 `engine/available/abi/fallback`。
- **冷启动专项回归**：`test/v1427_lan_wiring_test.dart` 5/5（回环冷启动、`/agn.json`、LAN 状态、全网卡模式、自检完成、局域网 URL 真实访问 health、连续 start/stop、bench 200/400）。
- **诚实降级**：`.so` 缺失时启动日志显示 `engine=dart-fallback available=false abi=0 fallback=true (libagn_core.so 未找到)`，服务照常可用。

### 二八·三 P0-4：WebUI v2 完整可用

`lib/web_ui_v2.dart`（`miniWebUiV2` 常量，36 KB 单页），`bootstrap.dart` 以 `const String _miniWebUi = miniWebUiV2;` 零改动 `root.get('/')` 切换。**不另立 React/Vite 工程**，同源相对路径直连真实 REST + `/ws`：会话列表/新建/切换/改名/删除、WebSocket 流式输出、停止保留已生成内容、Markdown **先 `escapeHtml` 再渲染**、思考/工具块、模型与连接/设置面板、错误可见、断线重连、深浅色自适应；附件不支持时如实禁用并说明原因（`/ws` 的 attachments 仅为服务端已存在文件名，浏览器无法上传，不伪造成功）。`test/v1427_webui_test.dart` 14/14。

### 二八·四 P3 假 ✅ 清零 + P2 后台通知闭环（主循环真接线）

`lib/agent_tools.dart` 纯函数层（48/48 测试）+ `llm.dart` 主循环接线：

- **13 个 advanced 工具注册进 `_toolSchemas()` 并接进 `_runTool()`**：`deep_research / cite_text / memory_candidates / consolidate_memories / chunk_document / render_chart / calendar_info / ask_user_card / share_provider_config / project_template / git_status_hint / mode_injection / time_info`。v1.4.26 这些只在 REST 端点、模型不能自主调用，本版清零。
- **`deep_research` 走真实 `webSearch()` 联网**，无命中/未配置搜索服务时如实返回失败原因，**不伪造结果**。
- **后台任务通知闭环**：`buildSystem()` 消费 `BackgroundTaskBoard.pendingNotifications()` → `renderPendingNotifications()` 注入下一轮 system，空列表严格 no-op（此前 `pendingNotifications()` 未被消费，档案 C3 关闭）。
- **前端三处假开关如实降级**：`tool_tester_screen.dart`（`onRun` 回调真实调后端，不自造结果）、`mermaid_view.dart`（无 WebView 依赖，明确「源码视图，图形渲染需 WebView + mermaid.js」）、`qr_share_sheet.dart`（无 QR 编码库，明确「当前提供可复制文本，不伪造图片」）；`toolsStrings` 28 键 × 8 语。前端组件测试 `v1427_ui_tools_test.dart` 27/27。

### 二八·五 全量验收（真实 `data/` 全程未触碰）

| 检查 | 结果 |
|---|---|
| Rust `cargo test` | **14/14**（+ doc-tests 0） |
| Rust `cargo clippy --release` | **0 warning**（补齐 9 处 `# Safety` + 2 处惯用法 `div_ceil`/`is_multiple_of`） |
| C ABI smoke（真实 C 程序链接 `.so`） | **16/16 PASS**（含 null 参数、`agn_last_error`、`agn_string_free(NULL)`） |
| 后端 `dart analyze` | **No issues found** |
| 后端 `dart test`（接线后全量） | **550 通过 / 1 skip，零回归** |
| 前端 `flutter analyze` | **0 error / 0 warning**（237 项均为历史 info 级 lint） |
| 前端 `flutter test` | **161/161** |
| AOT 冒烟 `tools/smoke_v1427.py` | **30/30**：Rust 引擎真实接入（`engine=agn-core abi=1`）、bench 200/400/clamp、LAN 3 个 URL 真实可访问、自检收敛、`/agn.json` 能力、WebUI v2、advanced/旧端点零回归、**`.so` 缺失降级不崩** |
| AOT 二进制 | `dart compile exe` 成功，10.2 MB（linux-x64） |
| APK | `agn-shell-v1.4.27.apk` 83.2 MB；`versionCode=35 / versionName=1.4.27 / minSdk 33 / targetSdk 36 / compileSdk 37`；`lib/arm64-v8a/libagn_core.so` 确认打入（ELF ARM aarch64 stripped） |
| 源码包 | `AGN-source-v1.4.27.zip` 226 文件 / 1.72 MB，含 `agn-core/`，与 v1.4.26 结构对比新增 25 项、0 缺失 |
| 真实 `data/` | 冒烟/测试全用临时目录，未触碰 |

> **如实标注**：本版是第 0 期地基。P1 第二层 8 项（proot 真实执行 / 无障碍 / MediaProjection / 本地推理 / 无声媒体生成 / 浏览器 Agent / 可视化工作流 / Room-ObjectBox）、B 类 10 项（Shizuku ADB / 悬浮窗 / Tasker / 蓝牙 / SAF / 前台服务 / QuickJS-JNI / PTY / 桌面小组件 / MCP stdio 真可执行）、P2 A 类 16 项与六项收尾**仍未实施**，非遗漏而是分期；Skill/插件在线市场、TTS/STT 及一切发声、虚拟形象维持「不做/暂缓」。方案 B 已落地，但「重能力全走 Rust」是渐进过程，本版 Rust 承担的是密码学/编码/流解析原语，PTY/JS/proot 等重能力待第 1 期。

### 二八·六 GitLab 自动推送与远端核验（2026-11-11）

- **`publish 1.4.27`**：`sync` + APK/源码包上传 + tag + Release 一键完成。`sync` 提交 `091b422`（`6041450 → 091b422`，**40 文件变更 / 8055 insertions / 113 deletions**），新增 `agn-core/` 8 文件、`agn_ffi.dart` / `web_ui_v2.dart` / `agent_tools.dart` + 4 个后端测试、前端 3 组件 + 1 测试、`jniLibs/arm64-v8a/libagn_core.so`、全部文档与 `tools/smoke_v1427.py`；同步范围自本版起扩展为「Dart 双工程 + `agn-core/` + 全部文档 + 冒烟脚本」（`sync_source()` 已扩展），推送源码与交付包一致。
- **tag / Release**：tag `v1.4.27` 基于本版真实源码提交 `091b422`；Release `AGN Studios v1.4.27`，notes 含方案 B / 550 通过 / 30/30 冒烟；4 条 Assets 链接（APK [388466530](https://gitlab.com/tshe3806/agn-studios/-/package_files/388466530/download) / 源码 zip [388466749](https://gitlab.com/tshe3806/agn-studios/-/package_files/388466749/download) × 浏览器 / API）均已创建并可解析。
- **远端核验**：推送前 25 tag / 25 Release、无 `v1.4.27`；推送后 **26 / 26**，main HEAD `091b422`，与本地一致。
- **文档二次 sync**：本补记与发布清单表格行写完后执行第二次 `sync`（源码无变化、仅文档变更），产生独立文档提交；HEAD hash 以仓库 `git log -1` 为准，不在此写死。
- **真实 `data/` 全程未触碰**：所有测试、冒烟、源码包与推送均不读取真实数据目录。

---

## 二七·补、v1.4.26 交付补记（自动推送 + 远端核验）

- **GitLab 自动推送**：`AGN_GITLAB_TOKEN=… python3 tools/agn_gitlab_push.py publish 1.4.26 --notes "…"` 成功（`publish` = `sync` + 资产上传 + tag + Release 一键完成）。
- **main**：`270cb95` → `f055176`，26 文件变更 / 5963 insertions / 11 deletions。
- **tag / Release**：tag `v1.4.26` 基于本版真实源码提交 `f055176`；Release `AGN Studios v1.4.26`，4 条 Assets 链接（APK / 源码 zip × 浏览器 / API）均已创建并可解析。
- **Assets**：[APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/387795499/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/387796607/download)。
- **远端核验**：tags **25** 个、Releases **25** 个（v1.1.0 … v1.4.26），与本地清单一致；推送前远端为 24 / 24、无 `v1.4.26`。
- **文档二次同步**：本补记写完后执行 `sync`（源码无变化，仅文档变更 1 文件），产生独立的文档提交；该提交 hash 以仓库 `git log -1` 为准，不在此写死。
- **源码包重传**：交付复核时发现源码包内后端 README 的测试计数仍写 462（补主接线回归前），已修正为 468 并重生成源码包；该版本重新上传后产生新 file_id `387796607`，Release 的浏览器 Assets 链接已同步更新，API/命令行链接按文件名解析亦指向最新包（已实测下载内容含 468）。
- **前端最终验收**：`flutter analyze` 0 error / 0 warning；`flutter test` **134/134**。
- **APK**：`agn-shell-v1.4.26.apk`，78.7 MB，`versionCode=34 / versionName=1.4.26 / minSdk 33 / targetSdk 36`；文件定稿早于构建。
- **源码包**：`AGN-source-v1.4.26.zip`，207 文件，与 v1.4.25 逐文件结构一致、新增 10 个、0 缺失。
- **真实 `data/` 全程未触碰**：后端冒烟、备份、测试均使用临时目录。

---

## 二七、v1.4.26 变更记录（《复比-剩余差距》§3 A 类散项收口，4 子 agent 并行）

**背景**：v1.4.24 清掉 P0 + P1 第一批、v1.4.25 清掉 P1 第二批 + P2 主线，但 §3 中仍有一批 A 类散项未排进 §6 主线：提示词 transformer 链与渲染配置开关、工具运行时编排 / Hook / 沙箱 / 统计 / 后台任务、深度搜索引用标注、记忆增强、辅助工具集，以及 App 侧承载这些配置的高级设置页。本版全部收口，并**接线到真实主循环**（不是只有纯函数层）；未配置时严格 no-op，历史行为零回归。

### 施工矩阵（文件独占，互不冲突）

| 模块 | 独占文件 | 负责 | 单元用例 |
|---|---|---|---|
| A 提示词 transformer + 渲染配置 | `lib/transformers.dart`、`test/v1426_transformers_test.dart` | 子 agent 1 | 31/31 |
| B 工具运行时编排 | `lib/tool_runtime.dart`、`test/v1426_tool_runtime_test.dart` | 子 agent 2 | 33/33 |
| C 深度搜索 / 记忆 / 辅助工具集 | `lib/research_kit.dart`、`test/v1426_research_kit_test.dart` | 子 agent 3 | 66/66 |
| D App 高级设置页 | `lib/screens/advanced_screen.dart`、`agn_api.dart` 增量、`app_strings_extra.dart` 增量、`test/v1426_advanced_test.dart` | 子 agent 4 | 20/20 |
| 主接线 | `api_advanced.dart`、`bootstrap.dart`、`llm.dart`、`chat.dart`、`tool_runtime.dart` 增量、`main_screen.dart`、版本号、文档 | 主 agent | 全量回归 |

### 后端新增

- **`lib/transformers.dart`**：`TransformContext`（`now` 以只读 getter 实现，保留 `const` 构造）、`defaultTransformers()`、`applyTransformers(text, rules, {ctx})`、`resolveTemplateVars()`、`extractThinkTags()`、`stripThinkTags()`、`defaultRenderConfig()`、`normalizeRenderConfig(raw)`、`renderConfigSummary(cfg)`。规则 type：`think_tag` / `regex`（`pattern` / `replacement` / `flags`）/ `template`（`vars` + 内置时间变量）/ `time_reminder` / `workspace_reminder` / `doc_to_prompt`（`documents`）/ `trim` / `collapse_blank`；非法正则、未知类型、单条异常一律跳过不抛。渲染配置含 mermaid / 代码行号 / 可折叠代码 / 引用高亮 / latex / 思考展开行数（0..20）/ 字体缩放（0.8..1.6），带 clamp。
- **`lib/tool_runtime.dart`**：`ToolRuntimePlan` + `runtimePlanFor(tool, cfg)`（逐工具超时 1..300s、重试 0..5、退避 0..5000ms、可取消、权限策略）、`applyPreHooks()`（drop / rename / set）、`applyPostHooks()`（replace / truncate / prefix / suffix）、`isPathAllowed(root, path, allowedRoots)`（`..` 逃逸一律拒绝、大小写不敏感、兼容 `\` 与 `/`）、`ToolStats`、`BackgroundTask` / `BackgroundTaskBoard`、`toolProgressLine()`。主 agent 增量补 `BackgroundTaskBoard.list()` / `remove(id)` 供 REST 任务板读取与删除。
- **`lib/research_kit.dart`**：22 个导出符号——`buildDeepSearchQueries()` / `mergeSearchRounds()`（按 url 或 title 去重并编号 citation）/ `formatCitations()` / `citeInText()`、`parseETag()` / `shouldRefreshModels()`、`MemorySpace` / `parseMemorySpaces()` / `chunkDocument()` / `extractMemoryCandidates()` / `consolidateMemories()` / `memorySearchConfig()` / `filterBySpace()`、`chartAsMarkdown()` / `calendarInfo()` / `askUserCard()` / `providerConfigShareText()`（剔除 `api_key` 等密钥）/ `parseProviderShareText()` / `projectTemplate()` / `gitStatusHint()` / `modeInjection()` / `timeInfoLine()`。
- **`lib/api_advanced.dart`（新建）**：16 条 `/api/advanced/*` REST 路由（11 条唯一端点路径），配置统一落 `config.advanced` 并 `markDirty()` 落盘：
  `GET config`、`GET/POST transformers`、`GET/POST render-config`、`GET/POST tool-runtime`、`GET tool-stats`、`GET/POST tasks`、`DELETE tasks/<id>`、`POST research`、`GET/POST memory/spaces`、`POST memory/consolidate`、`POST assist`。
- **`llm.dart` 接线**：`buildSystem()` 末尾应用 `applyTransformers()`（未配置 / 空链 → 严格 no-op，历史 system 提示词逐字不变）；`_finish()` 把 `normalizeRenderConfig()` 结果作为 `done.render_config` 下发（后端只透传，不改写正文）；工具调用点统一改为 `_runToolWrapped()`——pre Hook 改参 → 沙箱白名单校验 → 真实 `_runTool()` → `ToolStats.record()` + `BackgroundTaskBoard` 登记 → post Hook 改输出。新增 `toolStats` / `taskBoard` 两个进程内实例字段（public，`ApiAdvanced` 直接读取）。
- **`chat.dart`**：新增 `LlmService get llm`，使 `bootstrap.dart` 能把同一实例的统计 / 任务板交给 `ApiAdvanced`。
- **`bootstrap.dart`**：`import api_advanced.dart` + `ApiAdvanced(store, llm: chat.llm, workspaceDir: ...).register(root)`，注册在 `/api/` 通配 mount 之前（与 `ApiExtras` 同构，避免被吞）。
- **版本号**：后端 `pubspec.yaml` / `bin/server.dart` banner / `api.dart` health 全部 `1.4.26`；前端 `pubspec.yaml` `1.4.26+34`。

### 前端新增

- `lib/screens/advanced_screen.dart`：`AdvancedScreen`，六 Tab（Transformer / 渲染配置 / 工具运行时 / 统计与后台任务 / 深度搜索与记忆 / 辅助工具），并发拉取、失败显示错误 + 重试、不吞错误、不伪造数据；密钥输入 `obscureText`；AskUser 卡与配置分享如实标注边界。
- `lib/services/agn_api.dart`：追加 16 个 `AgnApi` 方法对应全部新端点。
- `lib/l10n/app_strings_extra.dart`：追加 `advancedStrings` 8 语查表 + `advancedTr()`（回退 当前 → en → zh → key），与 `extrasStrings` 同构，不污染以中文原串为 key 的全局 `tr()`；`app_strings.dart` 补 `高级设置` 的 en / ja 词条。
- `lib/screens/main_screen.dart`：顶栏新增「高级设置」入口（`Icons.tune_outlined`）。

### 诚实降级与边界

- `/api/advanced/research` **默认只生成多轮检索查询，不伪造命中**：返回 `hits: []` 并明确说明「需显式 `online:true` 且已配置搜索服务」；`online:true` 才逐轮调用既有 `performSearch()`，全部失败返回 502 并附每轮原因，部分失败如实列在 `errors`。
- transformer / Hook / 沙箱未配置 = 严格 no-op（Hook 列表为空、白名单为空直接放行），不改变任何既有工具执行结果。
- `ToolStats` 为进程内实时统计，服务重启归零；未产生工具调用时返回空 `stats` 而非假数据。
- `done.render_config` 仅为归一化配置透传，前端消费；后端不改写正文与 `parts`。
- **Skill / 插件在线市场、在线商店、生态分发、第三方扩展在线安装 / 浏览仍永久排除**。广播局域网、Key 轻量混淆、权限不瘦身维持 v1.4.22 决策。复比报告 B 类 7 项 + A/B 混合 3 项（Shizuku ADB 通道、悬浮窗、Tasker/Intent、蓝牙、SAF、前台服务保活、JS 运行时、PTY 会话、桌面小组件）按「不转向原生 Agent 平台」路线边界保留，不冒充完成。
- 真实 `data/` 全程未触碰：所有冒烟、备份、测试使用临时目录。

### 验收

| 项 | 结果 |
|---|---|
| 后端 `dart analyze` | 0 issue |
| 后端 `dart test` | 468/468（v1.4.25 的 332 + A31 + B33 + C66 + 主接线回归 6） |
| 前端 `flutter analyze` | 0 error / 0 warning |
| 前端 `flutter test` | 134/134（v1.4.25 的 114 + `v1426_advanced_test.dart` 20） |
| 本地 Mock `--selftest` | 22/22 |
| AOT 冒烟（临时 data 目录） | 46/46：health `1.4.26`、16 条新路由全链路、非法入参 400、密钥剔除、旧端点零回归（presets / 权限 / inbox / embeddings 501 / 翻译 503 / WebUI Markdown + 版本） |
| APK / 源码包 / GitLab 推送 | 已完成，见「二七·补、v1.4.26 交付补记」 |

---

## 二六、v1.4.25 变更记录（按《复比-剩余差距》P1 第二批 + P2，6 子 agent 并行）

> 触发：用户「继续直到所有完成并校验」。本版清掉 v1.4.24「明确留待下一轮」的**全部 P1 第二批 + P2 主线项**，并把 §3 里能顺带落地的 A 类散项（Provider 抽象层、模型能力注册表、embeddings 转发、MCP resources/prompts、文档解析、Lorebook、8 语）一并完成。6 个子 agent 按文件独占矩阵并行，主 agent 统一接线 / 验证 / 构建 / 推送。
> 🔴 **Skill / 插件在线市场继续永久排除**；广播局域网、权限、Key 混淆、签名按 v1.4.22 决策维持不变；真实 `data/` 全程未触碰（测试与冒烟一律临时目录）。

### 文件独占矩阵（6 子 agent 并行，主 agent 统一接线）

| Agent | 独占文件 | 交付 | 单测 |
|---|---|---|---|
| A · Provider 抽象层 | `provider_spec.dart` / `model_registry.dart` / `test/provider_v1425_test.dart`（均新） | 4 种原生上游请求构造 + 流式/非流式解码、13 家预设、能力注册表、分任务模型、连接测试 | 42 |
| B · 权限与检索 | `tool_permissions.dart` / `message_index.dart` / `conversation_meta.dart` / `test/v1425_agent_data_test.dart`（均新） | 三档权限 + 角色级绑定 + 单工具编排、中文 2-gram 倒排索引、会话元数据纯函数 | 28 |
| C · 文档与附件 | `document_parser.dart` / `attachment_cache.dart` / `test/v1425_doc_test.dart`（均新） | PDF/DOCX/PPTX/EPUB/ODT 正文抽取、FNV 缓存、文件魔数 MIME、OCR 提示词 | 29 |
| D · 角色卡 | `tavern_card.dart`(扩展) / `lorebook.dart`(新) / `test/v1425_lorebook_test.dart`(新) | PNG tEXt 导出、压缩 iTXt(zlib) 导入、世界书、正则过滤、角色绑定 | 19 |
| E · 同步与 MCP 扩展 | `cloud_sync.dart` / `mcp_extensions.dart` / `test/v1425_cloud_mcp_test.dart`（均新） | WebDAV/S3 SigV4、备份计划、定时触发序列、MCP resources/prompts/分页/重连/streamable-http 解析 | 34 |
| F · 前端扩展页 | `screens/extras_screen.dart`(新) / `services/agn_api.dart`(增量) / `l10n/app_strings_extra.dart`(增量) / `test/v1425_extras_test.dart`(新) | 6 Tab 聚合页（权限/搜索/会话/翻译/快捷/同步定时）、14 个 API 方法、61 键 × 8 语真实翻译 | 12 |
| 主 agent | `llm.dart` / `api_extras.dart`(新) / `upstream_adapter.dart`(新) / `bootstrap.dart` / `gateway.dart` / `api.dart` / `mcp_client.dart` / `mcp_api.dart` / `mcp_transport.dart` / `bin/server.dart` / 两个 pubspec / `main_screen.dart` / `tools_screens.dart` / `app_strings.dart` / 三份 README / 文档 | 13 处 llm 接线 + 22 条新 REST + MCP 接线 + 定时 Timer + 收件箱 + 版本 + 文档 + 构建推送 | — |

### P1 第二批（报告 §6 ⑧⑨⑩，全部落地）

| # | 项 | 实现 |
|---|---|---|
| ⑧-1 | 逐工具三档权限持久化 | `ToolPermissionSet`（allow/ask/deny + `role_overrides` 角色级绑定 + `confirm_tools`），`/api/tool-permissions` GET/POST 存 `agent.tool_permissions`；`llm._needsConfirm` 接入，未配置时沿用旧「写操作集合 + 弹窗」零回归；新增 `_isToolDenied` 在 `_runTool` 入口直接拒绝并回灌说明 |
| ⑧-2 | 单工具编排 | `buildToolPlan` 提供 timeout/retries 编排；`buildToolPlan`/`ToolExecutionPlan` 已具备并由回归测试覆盖 |
| ⑨-1 | 消息全文搜索 | `MessageIndex` 中文单字 + 2-gram / 英文分词倒排索引，命中加权 + 摘要高亮；`GET /api/messages/search?q=&conv=&limit=` + `message_search` 工具 |
| ⑨-2 | 收藏 / 文件夹 / 锁定 / 归档 / 批量迁移 | `conversation_meta.dart` 纯函数；`PATCH /api/conversations/<id>/meta`、`POST /api/conversations/bulk`、`GET /api/folders` |
| ⑩-1 | 多模态文档输入 | `llm._userContent` 对文档附件调 `parseDocument`（不再把二进制当字符串塞上下文），解析结果落 `AttachmentCache` 本地缓存 |
| ⑩-2 | PDF/DOCX/PPTX/EPUB/ODT 解析 | 用 `archive` 解 zip 抽 `<w:t>` / `<a:t>` / XHTML；PDF 抽 `Tj/TJ` 文本，扫描件明确报错不假装成功；`parse_document` 工具 + `POST /api/documents/parse` |
| ⑩-3 | OCR 图像转文本 | `ocr_image` 工具用视觉模型 + `ocrImagePrompt` 真实转录；无视觉模型/Key 时明确报错 |
| ⑩-4 | 附件本地缓存 | 图片 base64 缓存（v1.4.24）+ 文档解析结果 `AttachmentCache('workspace/cache')`，文件魔数判 MIME |

### P2（报告 §6 ⑪⑫⑬⑭⑮，全部落地）

| # | 项 | 实现 |
|---|---|---|
| ⑪ | 迷你 WebUI | `_miniWebUi` 改 raw string，新增 Markdown 基础渲染（代码块/行内码/粗体/链接/标题/引用，先 esc 再渲染防 XSS）、会话列表下拉 + 历史消息加载 + 新会话、显示后端版本；如实标注附件/图片/思考仍在 App 内查看 |
| ⑫ | WebDAV / S3 + 自动备份 | `SyncTarget` / `buildWebDavPut/Get/List` / `parseWebDavList` / `buildS3Put`（AWS SigV4 完整签名）/ `BackupPlan.shouldBackup/backupName`；`GET|POST /api/sync/config`、`POST /api/sync/run`（本地或远端备份真实落盘/上传）；`POST /api/translate` 走真实上游，无 Key 返回 503 不伪造 |
| ⑬ | 语言全量 8 语 | 扩展页 `extrasStrings` 61 键 × zh/en/ja/ko/zh_hant/fr/de/es 真实翻译 + `extrasTr` 回退链；全局 `tr()` 增 fr/de/es case（回退英文）；主界面/角色卡新文案补 en/ja |
| ⑭ | 角色级绑定 / Lorebook / PNG 导出 | `exportTavernPng`（tEXt 内嵌 chara + CRC32）、压缩 iTXt(zlib) 导入、`parseLorebookFromCard` / `characterBindingsOf` / `withBindings`；`llm.buildSystem` 按当前输入注入命中世界书条目（最多 8 条 / 4000 字），`_finish` 应用 `regex_rules` 正则输出过滤（默认空规则严格 no-op）；角色卡页新增「世界书」浏览 + JSON/PNG 双格式导出 |
| ⑮ | 翻译页 / AskUser / 快捷消息 / 定时触发 | `ExtrasScreen` 六 Tab 全覆盖；`translate_text` 工具 + `/api/translate`；AskUser 本地辅助卡（如实标注不自动发给模型）；`GET|POST /api/quick-phrases`；`GET|POST|DELETE /api/triggers` + 后端每分钟 Timer 扫描触发、写 `config.extras.inbox` 收件箱（`GET|POST /api/inbox`） |

### §3 顺带落地的 A 类散项

| # | 项 | 实现 |
|---|---|---|
| 1-4 / 7-8 / 10 / 14 | Provider 抽象层与原生上游 | `provider_spec.dart` 四协议（OpenAI Chat / Responses / Anthropic Messages / Google Gemini）；`upstream_adapter.dart` 把非 OpenAI 的 SSE 事件翻译成 OpenAI delta 行，**现有 SSE 主循环零改动**；`buildUpstreamRequest` 统一请求、`decodeNonStreamResponse` 统一非流式解码；自定义头 / 请求体覆盖、13 家预设、能力注册表、`resolveTaskModels` 分任务模型接 `_autoTitle`、`buildConnectionTestSpec` + `/api/providers/test` 真实连接测试、`GET|POST /api/models/capabilities` |
| 11 | `/v1/embeddings` | 配置 `gateway.embeddings_provider` 后按该 provider 的 base + Key 池真实转发；未配置保持 501 明确文案（v1.4.23 测试契约零回归） |
| 37 | MCP resources / prompts / 分页 / 重连 / streamable-http | `McpManager.callRaw` 通用 JSON-RPC + `shouldReconnect`/`backoffMs` 重试；`McpRegistry.listResources/readResource/listPrompts/getPrompt` 四条 REST，按 `nextCursor` 最多 10 页；`mcp_transport.dart` 的 POST 响应改由 `parseStreamableHttpResponse` 统一解析 SSE 与直回 JSON |
| 62 / 63 | Web 端与语言 | 见 P2 ⑪⑬ |
| 72 | 定时触发 | 见 P2 ⑮ |

### 主 agent 接线清单（22 条新 REST + 13 处 llm 改动）

`api_extras.dart` 以**精确路由**注册在 `/api/` 通配 mount 之前（与 MCP 同策略，避免被吞）：`tool-permissions`(GET/POST)、`messages/search`、`conversations/<id>/meta`、`conversations/bulk`、`folders`、`translate`、`sync/config`(GET/POST)、`sync/run`、`triggers`(GET/POST/DELETE)、`quick-phrases`(GET/POST)、`providers/presets`、`models/capabilities`(GET/POST)、`providers/test`、`documents/parse`、`inbox`(GET/POST/read)。`bootstrap.dart` 额外注册 4 条 MCP 扩展路由并起定时触发 Timer，`stop()` 取消 Timer。

### 测试与交付矩阵

| 项 | 结果 |
|---|---|
| 后端 `dart analyze` | **0 issue** |
| 后端 `dart test` | **332/332**（新增 133：A 42 / B 28 / C 29 / E 34） |
| 前端 `flutter analyze` | **0 error / 0 warning**（237 条均为既存 info 级提示） |
| 前端 `flutter test` | **114/114**（新增 D 19 / F 12） |
| Mock `--selftest` | **22/22** |
| AOT 冒烟 | **23/23**：health `1.4.25`、13 家预设、三档权限写后回读、消息 FTS、本地备份 2199B、定时触发增删、快捷消息、收件箱、能力注册表、MCP resources/prompts、连接测试 400、embeddings 未配置 501、翻译无 Key 503、WebUI Markdown + 会话列表 |
| APK | `agn-shell-v1.4.25.apk`，`versionCode=33 / versionName=1.4.25 / minSdk 33` |
| 源码包 | `AGN-source-v1.4.25.zip`（**197 文件**，与 v1.4.24 逐文件结构一致、0 缺失、新增 19 个） |
| AOT 二进制 | `agn-server`（linux-x64），health 与全部新端点已冒烟 |
| GitLab 自动推送 | `publish 1.4.25` 成功：main `4ba00fa→34a7819`（41 文件变更），APK + 源码 zip 上传，**24 tag / 24 Release**，v1.4.25 tag 基于真实源码提交 `34a7819`，4 条 Assets 链接可解析；文档随后二次 `sync` |

### 明确留待（不冒充已完成）

《复比-剩余差距》§3 中**未在 §6 排期主线内**的 A 类散项：并行对话 / 消息队列、工具进度面板与后台命令、工具 Hook / 沙箱 / 测试器、子 Agent / A2A、transformer 链与渲染配置开关、深度搜索引用标注、内置浏览器、SSH/SFTP 工作区与代码编辑器、记忆图谱 / 文档分块 / consolidation、多角色群聊 / 角色卡 AI 生成、OAuth 账号态、Mermaid / 图表 / 日历辅助工具、QR 配置分享、Material 3 细粒度主题、完整 React/Vite Web 端、预测性返回等。
**B 类 7 项 + A/B 混合 3 项**（Shizuku ADB 通道、悬浮窗、Tasker/Intent、蓝牙、SAF、前台服务保活、JS 运行时、PTY 会话、桌面小组件）需新增 Kotlin 原生通道，按你「不转向原生 Agent 平台」的拍板保持路线边界，不整体迁移。
参照仓仍锁 RikkaHub 2.5.6 旧快照（事实记录，非功能缺陷）。

---

## 二五、v1.4.24 变更记录（按《复比-剩余差距》P0 + P1 第一批，4 子 agent 并行）

> 触发：用户上传《AGN-v1.4.23-复比-剩余差距.md》并「continue with the markdown file」。该报告逐项回查 v1.4.23 源码、过滤已指定排除边界后列出 76 项差距与 P0/P1/P2 优先级。本版按 §6 **P0 全部（3 项）+ P1 第一批（4 项）**施工，并顺手修掉 §4 的 3 个残留小缺陷；**P1 第二批（逐工具三档权限 / 消息 FTS / 多模态输入）、P2（完整 Web 端 / 云同步 / 语言全量 / 角色级绑定 / 翻译页）与 B 类原生项按优先级留下一轮**，如实标注，不冒充已完成。
> 🔴 **Skill 市场 / 插件市场 / 任何在线市场商店继续永久排除**。本版 Skills 协议是纯本地文件协议（`SKILL.md`），MCP 配置是本地会话，无任何在线安装 / 浏览 / 分发。广播局域网、权限、Key 混淆、签名按 v1.4.22 决策维持不变。

### 文件独占矩阵（4 子 agent 并行，主 agent 统一接线）

| Agent | 独占文件 | 交付 |
|---|---|---|
| A · 后端搜索 | `search_providers.dart` / `search_service.dart`(新) / `web_scraper.dart`(新) / `test/search_v1424_test.dart`(新) | 8 家 provider（+ Tavily / Exa / Jina / Brave / SearXNG 5 家 API 型）、HTTP 执行封装、网页正文抓取；30 条单测 |
| B · 后端 Skills | `skill_md.dart`(新) / `skill_repo.dart` / `test/skill_md_test.dart`(新) | SKILL.md frontmatter 解析、工作区扫描、渐进索引、load_skill 命中；23 条单测 |
| C · 前端 MCP UI | `mcp_screen.dart`(新) / `agn_api.dart`(增量) / `app_strings_extra.dart`(增量) | server 增删、按工具启用、stdio 平台限制如实标注、22 键 × 5 语真实翻译 + 自建回退链 |
| D · Kotlin 桥 | `MainActivity.kt` | Termux 输出重定向共享目录 + `termux_read` 轮询读回 stdout / 退出码 |
| 主 agent | `llm.dart` / `bootstrap.dart` / `mcp_api.dart` / `mcp_transport.dart` / `api.dart` / `bin/server.dart` / 两个 pubspec / 三份 README / 文档 / 测试 / 构建 / 推送 | 接线 + P0 + 版本 + 文档 + 交付 |

### P0 三项（报告 §6，全部落地）

| # | 项 | 实现 | 验证 |
|---|---|---|---|
| ① | MCP stdio 的 Android 可执行前提 | `mcp_transport.dart` 新增 `probeStdioRuntime()`（Android 分支用 `sh -c 'command -v "$1"'` 探测，`android:` 可注入便于测试），缺失运行时抛明确 `StateError`，说明「APK 不含 node/python/uvx/npx、rootfs 仅解压不执行、Termux 输出不回传，请改用远程 SSE server」；桌面 / 服务器直接放行，既有 stdio e2e 零回归；`addServer` 的 502 原样透出该说明；前端 MCP 页固定展示平台提示 | `v1424_regression_test.dart` 4 条 |
| ② | Termux 命令输出回传 | Kotlin：命令包装为 `> <token>.out 2>&1; printf '%s' "$?" > <token>.done`，写 `/sdcard/Download/agn_termux/`；`termux_exec` 返回 token，新增 `termux_read` 未完成回 `__PENDING__`、完成回 `exit=<code>\n<stdout>`。Dart：`llm.dart` 的 termux 分支按 350ms 轮询至 `.done` 或超时，拿真实 stdout；前置条件（termux-setup-storage / 存储权限）在注释与超时文案里如实写明，不再假装成功 | Kotlin 语法自检 + Dart 逻辑回归 |
| ③ | 根 README 与实际技术栈不符 | 仓库根 `README.md` 全文重写：Flutter/Dart + shelf、单 APK、minSdk 33 / arm64、linux-x64 AOT、JSON 持久化、GitLab 唯一入口；删除 Rust/Cargo、`agn serve`、Linux/Windows x86、Android 8+ 等不实描述；补「已确认不做」边界 | 人工核对 |

### P1 第一批（4 项）

| # | 项 | 实现 |
|---|---|---|
| ④ | API 型搜索 + 网页正文抓取 | `SearchProvider` 扩至 8 值；`buildApiSearchSpec` 构造 Tavily / Exa / Jina / Brave / SearXNG 的 URL / method / headers / body；`performSearch` 用 `dart:io HttpClient` 统一执行（8s 超时、异常转 networkError、保留 `fail_visible`）；`llm.webSearch` 改为委托；新增 `scrape_web` 工具调 `scrapeWebPage`（去 script/style/nav、抽 title、实体解码、截断 12000 字） |
| ⑤ | 本地 Skills 协议（非市场） | `skill_md.dart` 解析 `---` frontmatter（name / description / 多行块）；`SkillRepo.loadUserSkills` 扫描 `<workspace>/skills/<name>/SKILL.md` 与 `*.md` / `*.txt` 并兼容历史 `store.skills`；system 只注入 `progressiveIndex`（名字 + 描述），模型按需调 `load_skill` 取全文；历史条目仍全文注入，零回归 |
| ⑥ | MCP App 配置 UI + 按工具启用 | 新建 `McpScreen`：server 增删 / 工具列表 / 按工具 Switch；后端 `mcp_api.dart` 新增 `GET/POST /api/mcp/config`（`disabled_tools` 持久化到 `store.config['mcp']`、`init()` 恢复、`_inject()` 按名过滤注入 llm 的 schema）；`bootstrap.dart` 挂两条路由 |
| ⑦ | （并入 ⑥）stdio 平台标注 | MCP 页 stdio 表单固定提示，见 P0-① |

### §4 残留小缺陷顺手修

| # | 缺陷 | 修复 |
|---|---|---|
| 3 | 图片全量 base64 + 扩展名猜 MIME | `llm._userContent` 改按文件魔数判 PNG / JPEG / GIF / WEBP / BMP，非图片走文本注入；新增 `_imageB64Cache`（key = path + size + mtime，上限 32 条），多轮对话不再每轮重编码 |
| 4 | 迷你 WebUI 每次新建会话 | `_miniWebUi` 记住 `convId` 复用同一会话，新增「新会话」按钮；`.ai` 气泡 `white-space:pre-wrap` 保留换行 |
| 11/12/13 | README 不实、版本号三处不一致、参照旧版标注 | 根 README 重写；`agn-server/pubspec.yaml 1.2.0→1.4.24`、`agn-server/README.md v1.1.0→1.4.24`、`api.dart health→1.4.24`、`bootstrap.dart` 启动日志→1.4.24、`bin/server.dart` 打印→1.4.24、`agn-shell/pubspec.yaml 1.4.23+31→1.4.24+32` |

### 测试与交付矩阵

| 项 | 结果 |
|---|---|
| 后端 `dart analyze` | 0 issue |
| 后端 `dart test` | **199/199**（新增 30 搜索 + 23 Skills + 13 主 agent 接线回归） |
| 前端 `flutter analyze` | 0 error / 0 warning（238 条均为既存 info 级提示：`prefer_const_constructors` / `deprecated_member_use` 等） |
| 前端 `flutter test` | **83/83**（新增 `v1424_mcp_i18n_test.dart` 8 条：MCP 词条 5 语覆盖 / stdio 提示 / 查表回退链 / 入口 en+ja 词条） |
| Mock `--selftest` | 22/22 |
| AOT 冒烟 | health `1.4.24`；`/api/mcp/config`、`/api/mcp/servers`、`/api/mcp/tools` 均 200；WebUI `convId` 会话复用 + 新会话按钮 |
| APK | `agn-shell-v1.4.24.apk`（76.7 MB），aapt `versionCode=32 / versionName=1.4.24 / minSdk 33 / targetSdk 36` |
| 源码包 | `AGN-source-v1.4.24.zip`（178 文件，与 v1.4.23 逐文件结构一致，新增 8 个文件） |
| AOT 二进制 | `agn-server`（9.46 MB，linux-x64） |
| GitLab 自动推送 | `publish 1.4.24` 成功：main `f315808→0e6c6eb`（28 文件变更），**23 tag / 23 Release**，4 条 Assets 链接可解析；文档随后二次 `sync` |

### 明确留待下一轮（不冒充已完成）

Provider 抽象层 + Responses / Anthropic / Gemini 原生上游 + 模型能力注册表（§3 A1 #1-14）、逐工具三档权限持久化 / 工具进度与后台任务（#26-33）、消息 FTS / 收藏 / 文件夹（#18-19）、多模态输入与 PDF / DOCX 解析（#15-17）、完整 Web 端、WebDAV / S3 云同步、语言全量 8 语、角色级能力绑定 / Lorebook / Tavern PNG 导出、翻译页 / AskUser 等辅助工具、7 项 B 类原生能力。按报告 §6 的 P1 第二批 → P2 顺序推进。

---

## 二四、v1.4.23 变更记录（二十二轮：第 2 期 P1 链路补强 + 第 3 期扩展能力，6 子 agent 并行）

> 触发：用户「**继续直到完成所有（可留一小部分），可开子 agent 加速**」。按《AGN-下一步规划》把 **第 2 期 8 项 + 第 3 期 3 项**一次性施工，用「文件独占矩阵」拆给 6 个子 agent 并行，主 agent 统一接线 / 版本 / 文档 / 构建 / 推送。🔴 **Skill 市场 / 插件市场 / 任何在线市场商店继续永久排除**，本版未实现任何市场类功能；广播局域网 / 权限 / 签名按 v1.4.22 决策维持不变。

### 第 2 期 · P1 链路补强（8 项，全部落地）

| 项 | 实现 | 回归 |
|---|---|---|
| 工具并行 + 轮数可配 | 同一轮多个 `tool_call` 用 `Future.wait` 并行，结果按原顺序 emit（保持 `parts` 有序块）；轮数读 `agent.tool_rounds`（缺省 4） | `v1423_llm_chain_test.dart` |
| 上下文真 token 估算 + 摘要压缩 | `token_estimator.dart` 中英文分别估（中文 ~1.5 字符/token、英文 ~4）；超预算不再 `break` 丢弃历史，改为保留最近 N 轮 + 更早轮次拼成明确标记的 system 摘要；`agent.ctx_estimator` | 同上 |
| 搜索可配 + 失败可见 | `search_providers.dart`：ddg / bing / custom 三 provider + 自定义 endpoint；失败按 `search.fail_visible` 把原因作为可见 status 事件回传，绝不静默吞 | 同上 |
| ID 改 UUID | 新增共享 `ids.dart`（`uuid` / `next` / `timeOrdered`），store/api/chat 等 12 处毫秒 ID 全替换，保留原前缀 | `v1423_ids_test.dart` |
| usage 真实回填 | `gateway.dart` 三处写死 0 改 `normalizeUsage`：非流式读 prompt/completion_tokens，流式累计，缺值字符估算兜底并标 `estimated`；Anthropic `message_start`/`message_delta` 同源；embeddings 保持 501 且文案明确 | `v1423_gateway_usage_test.dart` |
| 记忆检索改良 | `memory_rank.dart`：关键词加权 + 小同义词表 + 时间衰减，替换旧 `contains` top5，仍不引向量库 | `v1423_llm_chain_test.dart` |
| 工具输出分级 | `_clip` 统一截 6000 → `agent.tool_output_limit`（缺省 6000）+ 超长保留头尾、中间省略并标注截断字符数 | 同上 |
| rootfs / Termux 诚实标注 | `RootfsInstaller.capabilityNote` 明确「仅下载解压、不实现 proot、不提供终端」；Termux 入口 status + 日志标注「输出不回传 / 服务端不执行」；端点不报错 | `v1423_ids_test.dart` |

### 第 3 期 · 扩展能力（3 项，全部落地）

- **MCP 客户端（stdio / SSE）**：新增 `mcp_protocol.dart`（JSON-RPC 2.0 编解码 + `tools/list` → OpenAI schema）、`mcp_transport.dart`（stdio `Process.start` 行分隔 / SSE `HttpClient` event-stream + POST，超时与断线处理）、`mcp_client.dart`（`McpManager` 多 server 握手 / 聚合 / 按名路由 / dispose）。纯独立模块、零业务 import，17 条 e2e（本地假 server 真实报文）。
- **角色卡 Tavern JSON / PNG**：新增 `tavern_card.dart`（V1/V2 `fromJson`/`toJson`；`fromPngBytes` 手写 PNG chunk 遍历解析 tEXt/iTXt `chara` → base64 → JSON；`toPersonaMap`/`fromPersonaMap` 借 `tavern_card` 快照 + `data.agn` 全字段互转）；`tools_screens.dart` 的 `PersonaManageScreen` 加导入 / 导出。复用现有 `/api/personas`，后端零改动。
- **语言扩到 5 种**：`app_strings.dart` 的 `tr` 分支由 3 扩到 5（+ `ko` 한국어 / `zh_hant` 繁體中文，`Locale('zh','TW')`）；新增 `app_strings_extra.dart` 各 168 条真实核心词条，**诚实降级**：未覆盖条目按回退链 `ko→ja→en→zh`、`zh_hant→zh` 显示，绝不抛异常 / 空白；zh/en/ja 行为零改动，主题 / 字号 / 气泡存储值仍中文。

### 主 agent 接线（并行收尾）

- 新建 `mcp_api.dart` → `McpRegistry`：持有 `McpManager`，`init()` 从 `config['mcp']['servers']` 恢复已配置 server（单个失败只记 warn、不阻塞启动），`_inject()` 把 `toolSchemas()` 注入 `llm.mcpDynamicTools`、把 `callTool` 注入 `llm.mcpToolInvoker`；`dispose()` 关子进程并注销注入。
- `llm.dart` 增加 `McpToolInvoker` typedef 与顶层 `mcpToolInvoker`，`_runTool` 的 default 分支优先交给注入回调（未配置 MCP 时维持「未知工具」）；**llm.dart 不 import mcp_client.dart**，保持解耦。
- `bootstrap.dart` 挂 5 条 REST：`GET/POST /api/mcp/servers`、`DELETE /api/mcp/servers/<name>`、`GET /api/mcp/tools`、`POST /api/mcp/call`；注册在 `/api/` 通配 mount 之前确保精确匹配，自动受 v1.4.21 鉴权 + CORS 覆盖（回环豁免）；`stop()` 先 dispose MCP 再落盘。
- 配置键遵循契约 §3：**`defaultConfig` 不预置**新键，由 llm 读配置时缺省兜底、`PATCH /api/config` 深合并落盘、MCP `_persist` 自兜底 —— 旧数据文件零迁移。
- 字典补齐 E2 新增 7 条 UI 串的 en/ja/ko/zh_hant 四语言；Mock 工具版本串同步 1.4.23、自测仍 22/22。

### 测试矩阵（全量）

| 检查 | 结果 |
|---|---|
| 后端 `dart analyze` | **0 issue** |
| 后端 `dart test` | **132/132**（子 agent 63 + 接线 8 + 历史 61） |
| 前端 `flutter analyze` | 0 error / 0 warning（237 info，历史同口径） |
| 前端 `flutter test` | **75/75**（E1 19 + E2 16 + 历史 40） |
| Mock `--selftest` | **22/22** |
| AOT / APK | health `1.4.23`、回环豁免 200、MCP 端点可达、APK `versionCode=31` |

新增回归 106 条（A 25 / B 12 / C 9 / D 17 / E1 19 / E2 16 = 98，主 agent 接线 8）。

### 如实标注的简化项（非遗漏，按「可留一小部分」取舍）

- 工具并行事件改为「全部 `tool_call` → 依序 `tool_result`」，非严格逐个交织；取消检查下沉到轮首。
- 上下文摘要为**规则压缩**（每条截 80 字 / 上限 100 条），非调用 LLM 生成摘要。
- bing / custom 搜索为轻量解析；`search.fail_visible=false` 时不回显但仍记 warn 日志。
- usage 估算兜底为 4 字符/token 粗估；流式累计取各 chunk 最大值（不兼容逐块增量求和）；`message_start` 的 input 为文本估算、真实值在 `message_delta` 回填。
- MCP：SSE 为经典 2024-11-05（streamable-http 仅兼容 POST 直回）；无 resources / prompts、分页 cursor、自动重连；**server 配置经 REST 管理，App 内暂无 MCP 配置 UI**（可留的一小部分）。
- 角色卡：**PNG 内嵌导出未做**（仅导出 .json），压缩 iTXt(zlib) 不支持、抛明确异常；导入已支持 tEXt / 未压缩 iTXt。
- 多语言：ko / zh_hant 为渐进补全（各 168 条核心词条），其余沿回退链显示，未全量翻译 903 条。

---

## 二三、本地 Mock 服务端（伪造服务端 · 客户端全链路测试工具，v1.4.22 期新增）

**背景**：用户要求「弄一个本地 mock app，伪造服务端，我填写地址后可用预设输出，
并能完整测试客户端内容（如卡住、快速输出、模拟调用工具）」。

**交付物**：
- `tools/agn_mock_server.py` —— 单文件 Python，**仅标准库**（手写 RFC6455
  WebSocket），Windows / macOS / Linux 通用，无鉴权（自用）；
- `AGN-Mock服务端-使用说明.md` —— 快速开始 / 场景对照 / 自定义脚本格式。

**协议对齐**（与 agn-server v1.4.22 源码逐字段核对，非凭感觉仿写）：
- REST：`/api/health`（带 `"mock": true` 标记防混淆）、`/api/config`
  （**强制 `server.start_local=false`**——否则客户端 getConfig 后会覆盖远程模式
  起内嵌后端，这是与真实服务端的必要差异）、`conversations`、`keys`（2 个演示
  available Key）、`providers`、`models`（`mock-chat`）、`gateway`、`key-status`、
  `personas/memories/injects/skills/skill-repo/plugins/logs/stats`；
  未知 `/api/*` 一律 200 空 JSON 兜底；PATCH/POST/DELETE 全部接受；
- 附件：`POST /api/files/upload?name=` 原始字节存内存 +
  `GET /api/files/raw?path=uploads/` 回读（越界 403）——可测 v1.4.22 的
  「附件显示在用户消息下方 + 图片预览」；
- `/ws`：`hello` 下发；收 `chat/cancel/ping/bridge_result`；事件
  `status/reasoning/text_chunk/tool_call/tool_result/bridge/terminal_log/
  file_write/memory_changed/done/error` 全部带 `conversation_id`；
- 关键行为对齐：`done{content,message_id,thinking,usage,tool_calls,parts}`、
  `parts` 有序块与工具块 `call.{id,name,arguments,at,output,success}`、
  **cancel → 已发内容收尾 `done{cancelled:true}`**、
  **error 前落库 partial（对齐 persistFailure——前端 error 后会 `_selectConv`
  重取，Mock 不落库就会复现"吞消息"）**、usage 计数与真实后端同式
  （prompt=len+18）。

**12 个预设场景**（浏览器控制台一键切换 + 参数可调：chunk、间隔 ms、卡住秒数、
正文/思考文本、工具名/参数/结果、重试次数、段落数、错误文案）：
正常回复 ｜ 思考→正文 ｜ 思考+工具穿插 ｜ 开始前卡住 ｜ 中途卡住 ｜ 快速输出 ｜
部分输出后失败 ｜ 直接报错 ｜ 重试风暴（黄色重试条带「已重试 x 次」）｜ 长输出 ｜
原生桥接（等前端 bridge_result，12s 超时）｜ 自定义脚本（10 种事件步骤自由编排）。

**自测**：`python3 tools/agn_mock_server.py --selftest` 内嵌 WS 客户端跑 22 条
协议断言（事件顺序、parts 结构、cancel、partial 落库、附件回读、403 越界、
burst、retry 条文案），**当前 22/22 通过**；另做真实运行冒烟（控制台页、
health、外部网卡可达模拟手机连接）。

**用法**：电脑 `python3 tools/agn_mock_server.py`（默认 11828，启动即打印手机
可填的局域网 IP）→ App「设置 → 后端 → 连接外部设备」填 IP+端口 → 浏览器开
`http://<IP>:11828/` 切场景发消息。

---

## 二二、v1.4.22 变更记录（二十一轮：P0 收尾 + 附件随消息显示）

> 用户指令原话：「**广播局域网不动。key加密随便弄一下就行。瘦身什么的也随便。你权限随便申请，反正没后门代码，自用而已。**」

### ① API Key 落盘轻量加密（「随便弄一下就行」）

- 新增 `agn-server/lib/key_cipher.dart`：纯 Dart、零依赖、可逆混淆。每份数据文件用独立 16 字节随机盐（`vault.salt` 随 JSON 一起落盘，备份/迁移不丢），xorshift32 密钥流 + 头部长度/tag 自检，密文前缀 `enc:v1:`。
- `store.dart`：`flush()` 时把 `keys[].realKey` 换成密文写入，`load()` 时还原。**内存中始终是明文**，所以 `llm.dart` / `api.dart` / 网关 / 模型组轮换等所有业务代码零改动。
- **平滑升级**：老版本写入的明文 Key 读入时原样返回，下一次 `flush()` 自动转密文；错盐 / 篡改 / 非法 base64 一律原样返回，不抛异常、不产出乱码 Key，不破坏「会话数据第一重要」。
- **强度如实标注**：这是防「打开 JSON / 备份文件一眼看到 `sk-xxx`」的**轻量混淆，不是密码学安全加密**——盐与算法都在 App 内、纯 Dart、不接 Android Keystore，可被逆向还原。按你的自用定位刻意不做重方案，也不做「假加密」式安全承诺。

### ② 附件显示在对应用户消息下方（v1.4.17 历史未闭环，本轮根修）

- **根因**：附件数据链路其实一直是通的——`_sendText` 传 `attachments` → 后端 `appendUserTurn` 落库 → `ChatMessage.fromJson` 还原字段；唯独 `_buildUserMessage` **从未渲染** `msg.attachments`，且本地乐观用户消息不带该字段。所以表现为「文件发过去了，但那条消息下面什么都不显示」。
- **修复**：用户气泡下方新增右对齐附件 chips（图片/文件图标 + 可读名，自动去掉 `up-<时间戳>-` 前缀）；本地乐观消息发出瞬间就挂上附件，无需等会话重载。
- **可点预览**：新增后端 `GET /api/files/raw?path=uploads/<name>` 返回原始字节（仅限 `uploads/`、复用防目录穿越、受 `/api/*` 鉴权保护且回环豁免）；前端 `AgnApi.attachmentBytes()` 读取，图片用 `Image.memory` 预览、文本读前 4KB、其余如实提示。此前 `/files/read` 会 `utf8.decode` 把图片变成乱码，必须走原始字节。
- 抽纯函数 `attachmentDisplayName` / `attachmentIsImage` 便于回归。

### ③ 按你的决策关闭的取舍（不擅自改）

| 项 | 你的答复 | 处理 |
|---|---|---|
| `broadcast_lan` 默认关闭 | 「广播局域网不动」 | **永久不改**，OOBE 完成自动开局域网保持 v1.4.4 已验收行为；由 v1.4.21 的鉴权 + 回环豁免 + 启动告警兜底 |
| Manifest 权限瘦身 | 「瘦身什么的也随便」「权限随便申请，自用」 | **不做名义瘦身**；`CAMERA/RECORD_AUDIO/LOCATION` 被权限探测真实引用，删了会坏 OOBE/调试器 |
| release 正式密钥实签 | 未提供材料 | 配置保持就绪（`key.properties.example`），无 `.jks` 时回退 debug，不阻塞交付 |
| Skill / 插件市场 | 上一轮已明确 | 规划文件「🔴 永久排除边界」继续生效 |

### 验证

后端 `dart analyze` 0 issue、`dart test` **61/61**（新增 Key 加密 9 条 + `/files/raw` 安全 4 条）；前端 `flutter analyze` 0 error / 0 warning、`flutter test` **40/40**（新增附件 7 条）；AOT health → 1.4.22；APK versionCode 30 / versionName 1.4.22。

---

## 二一、v1.4.21 变更记录（二十轮：GitLab 自动推送 + P0 安全与数据加固开工）

### ① GitLab 推送与自动推送机制
- 补齐 v1.4.13~v1.4.20 共 8 个积压版本 Release（此前 GitLab 仅到 v1.4.12）；新增 `tools/agn_gitlab_push.py`，以后每版交付末尾自动 `publish`。
- 源码 `main` 同步到 v1.4.21；文档、规划、测试提示词与推送脚本一并进仓库 `docs/` / `tools/`。

### ② P0 安全与数据加固（规划第 1 期，本期开工）
- **鉴权覆盖 `/v1/*` 与 `/ws`**（`bootstrap.dart`）：旧 `_auth` 只判 `api/` 前缀，局域网任意设备可无密钥调网关消耗 Key 额度、连 WS 聊天。现覆盖 `/api/*`（除 health）/`/v1/*`/`/ws`，支持 `x-agn-token` / `Authorization: Bearer` / `?token=` 三种传参。
- **回环豁免**：App 内嵌后端走 127.0.0.1，通过 `HttpConnectionInfo.remoteAddress.isLoopback` 自动放行——**前端零改动**，不会把自己锁在门外（真实服务 e2e 已验证：开启鉴权后 health/config/v1models 全 200）。
- **CORS 收紧**：不再无条件 `access-control-allow-origin: *`，仅同源/本地来源回显具体 origin；第三方网页跨域读取被浏览器阻断，原生 App（无 Origin）不受影响。
- **JSON 原子写 + 损坏不清空**（`store.dart`，最高优先）：`flush()` 改为「写 `.tmp` → `rename` 原子替换」，写入中被杀进程/断电不再产生截断文件；`seed()` 遇损坏文件**另存 `.corrupt.<时间戳>.json` 备份 + 抛异常 + 原件不动**，绝不再 `catch(_){}` 静默 seed 覆盖导致会话/Key/记忆全丢。
- **可选正式签名**：`build.gradle.kts` 存在 `android/key.properties` 时用正式密钥，否则回退 debug；模板 `android/key.properties.example`，密钥被 `.gitignore` 排除，不入库。
- **启动告警**：服务监听所有网卡但未开启网关鉴权时写 warn 日志。

### ③ 如实标注的取舍（不做「假瘦身」）
- `broadcast_lan` 默认关闭：规划提了，但 v1.4.4 你验收过「OOBE 完成自动开局域网，不然没法用」。**不擅自破坏已验收行为**，改用「鉴权覆盖 + 回环豁免 + 启动告警」兜底，是否改默认由你定。
- Manifest 权限：`CAMERA/RECORD_AUDIO/LOCATION` 等被 `MainActivity.kt:519-525` 的**权限探测功能**真实引用，删了会破坏 OOBE/调试器权限检测，保留并如实标注，不做名义瘦身。
- API Key 加密 / Android Keystore、release 正式密钥实签：需原生通道与你的密钥，未在纯 Dart 层做「假加密」，列为后续。

### ④ 本期不做（用户明确）
- **Skills 市场、插件市场**：不施工。规划第 3 期原本只列 MCP 客户端 / 角色卡 Tavern 导入导出 / 多语言，均未涉及市场；据此明确永久排除市场类生态功能。

### 验证
`dart analyze` 0 issue；`dart test` **48/48**（新增 15 条 P0 回归：鉴权 9 / CORS 4 / 原子写与损坏备份 2）；`flutter analyze` 0 error/0 warning；`flutter test` **33/33**；真实服务回环豁免 e2e 通过；AOT health → 1.4.21；APK versionCode 29 / versionName 1.4.21。

---

## 二〇、v1.4.20 变更记录（十九轮反馈：网关 Key 状态自动刷新 + 深度规划）

### ① 网关 API Key 状态不自动刷新（冷却→可用必须重进页面）

- **根因**（`api_keys_screen.dart` 旧 tick）：自动重取条件是 `hadCooling && _keys.every((k) => k.coolLeft <= 0)`——要求**所有 Key 的本地倒计时同时归零**。多个 Key 冷却到期时间错开时，只要有 1 个未到期 `every` 就为 false；而当最后一个也归零的那一 tick，`hadCooling` 已变 false，条件再次不成立。**两个半条件互斥，实际几乎永不触发**。
- 同时 `coolLeft` 只是基于 `coolUntil` 动态计算的 getter，卡片状态取的是 `k.status` 字段——倒计时归零后 `status` 仍是 `cooling`，显示「冷却中」而非「可用」，且不再有任何重取机会。`invalid` 隔离态 `coolLeft` 恒 0，旧机制完全不覆盖。
- **修复**：抽出纯函数 `needsKeyStatusPoll(keys, ipLeft)`（存在任一非 available 的 Key 或 IP 限流即为 true）；tick 每秒刷新本地倒计时，**只要 needsPoll 就每 2 秒主动 `reload()` 一次**——后端 `GET /api/keys` 的 `recoverCooledKeys()` 懒恢复返回真实 `status`，任意单个 Key 到期 ≤2s 自动变「可用」；全部恢复后自动停止轮询。抽 `_autoReload()` 统一 `reload()` 入口并加 `_syncing` 防并发重入。
- **验收**：多个 Key 到期时间错开、停在页面上观察，各自到期后自动变「可用」；`invalid` 隔离态到期同样自动恢复；无需重进页面。

### ② 新增《AGN-下一步规划-深度思考与Todolist.md》

用户提供了《AGN vs Operit / RikkaHub 源码级差距全分析》并要求「先规划、列 todolist」。规划文件做了诚实的深度评估并给出分期路线，**本版只执行第 0 期，后续期次待用户拍板**：

- **报告质量**：源码级、证据扎实，「AGN 是带网关与 Key 池的聊天客户端外壳、不是 Agent 平台」的方向判断成立。
- **盲区一（版本滞后）**：报告分析的是 GitLab `main@ba0f15d` v1.4.12，本地已是 v1.4.19；报告点名的多语言（现 3 种）、思考块覆盖、停止吞消息、Toast、冷却 21 亿秒、IP 限流静默重试等**已在 v1.4.13~1.4.19 修掉**，逐项对照见规划文件 3.2 节。
- **盲区二（把「参照项目有」当成「AGN 该补」）**：Operit 49.9 万行 / RikkaHub 17.5 万行 Kotlin 原生工程的多数能力（proot、无障碍、STT/TTS、MNN/GGUF、工作流、Room、浏览器 Agent）在 Flutter+Dart 单 APK 下是**重写级**，且会丢掉报告自己承认的相对优势（单 APK 自给自足 + 内置 OpenAI/Anthropic 兼容网关与 Key 池策略引擎）。
- **仍成立且已逐项回查确认**（v1.4.19 源码）：`_auth` 仍只覆盖 `api/` 前缀（`/v1/*` 与 `/ws` 绕过）、CORS 仍 `*`、`writeAsStringSync` 非原子写 + 损坏静默 seed、明文 Key、debug 签名、minSdk 33、工具串行 + 4 轮硬编码、DDG 正则搜索、Anthropic 互译 usage 硬编码 0、embeddings 501。
- **分期**：第 1 期 P0 安全与数据加固（**建议优先，纯 Dart 可改**，尤其「原子写 + 损坏保留备份不静默清空」直接保护会话数据）→ 第 2 期 P1 链路补强（工具并行、真 token 预算、可配置搜索、UUID）→ 第 3 期 MCP/角色卡（需决策）→ 明确不承诺的重写级边界。

### 验证

`dart analyze` 0 issue；`dart test` **33/33**；`flutter analyze` 0 error/0 warning；`flutter test` **33/33**（新增 6 条 `needsKeyStatusPoll` 回归，含「到期时间错开」这一旧实现必漏场景）；AOT health → 1.4.20；APK versionCode 28 / versionName 1.4.20。

---

## 一九、v1.4.19 变更记录（十八轮反馈：终止不吞内容 + IP 限流自动重试 + 思考尾部展开 + toast 内联）

### ① 点终止不再重载/吞消息
- 删除 `_snackStop` 里 v1.4.0 遗留的 **1.2s 兜底 `_selectConv` 重取**——done(cancelled) 已把流式内容本地固化成消息，旧兜底反而用服务端落库版本整体重载视图（实测「卡一下 → 重载 → 吞掉最后几条」）。**现在点终止：输出到哪就是哪，不重载。**

### ② IP 限流不再中断——冷却后自动重试、一直重试
- 循环开头 isIpLimited 命中：不再报错 return，改为**等待冷却结束自动重试**（每 2s 检查，随时可停）。
- 3s 内双 Key 429 判定 IP 限流：标记全提供商冷却（钳制 ≤3600s）后 continue 重试，不再中断。
- 所有等待/重试状态条统一显示「**已重试 x 次**」；重试不消耗 Key 轮换额度。

### ③ 冷却超限运行期自愈（21 亿秒存量病灶根治）
- `recoverCooledKeys`：cdUntil 超出现在 1h 的 Key **直接恢复**（历史巨值不再死等 68 年）；`ipLimitedUntil` 超限一并清除。
- `isIpLimited` 超限防护：内存污染值视为无效。
- 前端 `ipLimitedLeft` **单位错位修复**——旧实现「毫秒 until − 秒 now」算出 2147483639（横幅显示巨值而明细行实时为 0 的矛盾根因）。

### ④ 思考卡：流式自动展开最后五行
- 思考进行中默认显示**末尾 5 行**（滚动跟随最新思考），点击标题切换完整全文；结束后回到折叠态。

### ⑤ 生成中 toast 转内联提示
- 页面正在生成消息时不弹顶部 toast（会挡住生成框）——转为消息框下方内联提示条：**普通提示绿色、警告黄色**，6s 自动消失。

### 验证
`dart analyze` 0 issue；`dart test` **33/33**（新增 4 条自愈回归）；`flutter analyze` 0 error/0 warning；`flutter test` 27/27；AOT health → 1.4.19；APK versionCode 27 / versionName 1.4.19。

---

## 一八、v1.4.18 变更记录（十七轮反馈：失败吞内容根修 + 思考/正文穿插渲染）

### ① 生成失败仍吞消息——找到真正根因（三层修复）
- **前端渲染层根因（关键）**：`ChatMessage.fromJson` 解析历史消息 parts 时，tool 块的 `call` 保持 Map、未转 `ToolCall`——重取会话后渲染端 `is ToolCall` 判定失败，**工具卡静默消失**（v1.4.17 后端明明已落库，前端却渲染不出来，这就是「反复反馈仍吞」的真因）。已修复转换；`ToolCall` 补 `toJson`（parts 本地持久化 jsonEncode 曾直接抛异常、静默失败）。
- **后端落库统一**：新增 `persistFailure()`——**所有**中断路径（上游全失败 / IP 限流判定 / 等待超时）发 error 前统一落库；正文改从 failParts 的 text 块提取（旧 `failText +=` 跨 Key 重试会重复累积 prevText）；IP 限流中断点（v1.4.17 漏网）补落库。
- **取消时思考保留**：思考中点停止（正文未开始）也落库思考内容——旧条件 partial 非空才落库，思考被整段吞掉。

### ② 思考/正文/工具按序穿插渲染（不都堆在一起）
- `_streamPartWidgets` 重写：**按生成顺序逐块渲染**——思考卡 → 正文段 → 工具卡 → 思考卡 → 正文段…连续同类块合并为一段（正文仍整段 Markdown，避免高速流式截断）；思考穿插在正文之间，不再全部塞进单个「过程」折叠卡（删除 `_ProcessCard`/`_ProcessItem` 共 292 行）。
- `_ThinkingCard` 支持 `live` 流式计时（「思考中 · x 秒」每秒刷新，卡内 Timer 驱动；结束后自动转「思考（用时 x 秒）」静态）。

### ③ 顺带修复：等待恢复后不请求（v1.4.17 引入）
- 无可用 Key 等待循环里 `_pickKeyUntried` 只检查不赋值，等待成功后落到 `if (key == null) break` 直接报错——**等待全部白等**。已修复为等待成功即取 Key 开始请求。

### 验证
`dart analyze` 0 issue；`dart test` 29/29；`flutter analyze` 0 error/0 warning；`flutter test` 27/27；AOT health → 1.4.18；APK versionCode 26 / versionName 1.4.18。

---

## 一七、v1.4.17 变更记录（十六轮反馈：冷却体系修复 + 无 Key 等待重试 + 失败内容保留）

| # | 反馈 | 根因与修复 |
|---|---|---|
| 1 | **樱花网关冷却问题非常大：一冷却就冷却 21 亿秒** | 根因是 **per-key 冷却时长（cdDur）全链路无钳制**——Key 详情页「智能冷却时长」可编辑，旧实现 PATCH `/api/keys/<kid>` 原样入库、429 冷却时 `cdDur ?? 全局` 直接取值，巨值（2^31 量级）直通成 21 亿秒。修复：① `llm._coolKey` 冷却时长统一钳制 **1~3600 秒**（Retry-After 同受钳制）；② PATCH 端点入库前钳制；③ `store.sanitizeCooldowns()` **启动清洗**——加载旧数据时巨值 cdDur 重置 30、cdUntil 超出现在+1h 或已过期的直接恢复可用（**已污染的存量数据自动痊愈**）；④ `markIpLimited` 同步钳制 |
| 2 | **冷却 10 秒倒计时完只是时间消失，没有解除冷却** | 前端 Key 页倒计时归零会重取 `GET /keys`，但该端点**不触发懒恢复**（只有 key-status/dry-run 有），重取回来的 Key 仍是 cooling 态。修复：① `GET /keys` 读池前先 `recoverCooledKeys()`——归零重取即解除；② `recoverCooledKeys()` 补 **invalid（401/403/配额隔离）到期恢复**（旧实现只处理 cooling，隔离态永不自动解除）；③ 各路由选 Key 前的恢复逻辑本就存在，保持不变 |
| 3 | **添加一键解除冷却按钮** | 后端新增 `POST /api/keys/cooldown-clear-all`：全部 cooling/invalid Key 一次性恢复可用并清掉 IP 限流；前端 API Keys 页 **Key 池状态条下方**新增「一键解除冷却」按钮（存在冷却或异常 Key 时显示），点击后刷新列表 + Toast 报告解除数量 |
| 4 | **没有可用 Key 就一直等待+重试，不要中断，一有可用的 Key 就开始请求（可在设置里调）；网络异常再中断** | 旧机制：全冷却时等待（默认 120s、上限 600s），且恢复的 Key 若已试过会立即 break 报错（等于白等）。修复：① **hold 语义升级**：`-1`=不等待直接报错；`0`=**一直等到有 Key 恢复**；`N`=最长等 N 秒（上限放宽到 86400），默认改为 0（一直等）——网关设置「基本」里该字段改为「全部冷却等待（秒）」，hint 说明新语义；② 等待期间每 2s 恢复检查 + 状态条实时显示「所有 Key 冷却中，等待恢复…（已等待 Ns）」；③ **恢复即请求**：一拿到可用 Key 就清空已试记录、轮换次数重置，重新获得完整轮换机会；④ **网络异常不等待**：最近一次失败是连接失败/超时类（`_isNetworkError`）时跳过等待直接报错中断，避免"网络持续异常时冷却→等待→恢复→再失败"死循环；⑤ 用户可随时点停止（等待循环响应取消） |
| 5 | **消息生成失败，AI 已生成的内容会被吞掉而不保留（多次反馈）** | 根因链条：流式内容逐块推给前端显示，但**失败路径从不落库**——前端收到 error 后整会话重取，服务端没有那条助手消息 → 已显示内容全部消失。修复：① 新增 `_UpstreamError` 异常（message + partial + thinking + parts），`_streamFromProvider` 全部失败出口（HTTP 非 200、空内容、**SSE 流中断**、多轮工具前轮累积）都携带已生成内容；② 外层 Key 轮换重试循环累积各轮 partial（与前端逐块追加显示一致）；③ 最终报错前把 partial **先落库**（appendAssistantTurn，usage 标记 failed），error 消息注明「已保留 AI 已生成的内容」；④ 前端 error 后重取会话，partial 消息固化显示、红色错误框附在其后——**生成什么就保留什么** |

### 验证

- 后端 `dart analyze` **0 issue**；`dart test` **29/29**（新增 v1.4.17 回归 5 条：巨值清洗、invalid 恢复、GET /keys 懒恢复、一键解除端点、cdDur 钳制）
- 前端 `flutter analyze` **0 error / 0 warning**；`flutter test` **27/27**
- AOT 冒烟：health 返回 1.4.17；`flutter build apk --release` → `agn-shell-v1.4.17.apk`（versionName 1.4.17 / versionCode 25）

---

## 一六、v1.4.16 变更记录（十五轮反馈：English 本地化补全 + 日语本地化）

| # | 反馈 | 根因与修复 |
|---|---|---|
| 1 | **english 本地化不完全** | 既有 en 字典仅覆盖约百条高频文案，大量界面（网关控制台、提供商、模型设置、工作区、终端、OOBE、设置深层页…）仍是中文硬编码。修复：**轻量本地化层完全重写**——① Dart 状态机扫描全部 70+ 个 UI 源文件（正确处理 `${}` 插值嵌套、字符串转义、注释剥离，避免 `https://` 被误当注释、插值内引号切碎匹配）；② **776+ 处文案包 `tr(...)`**，153 处含变量插值的模板改 `trParams('...{p0}...{p1}...', {...})` 参数化翻译；③ 相邻字符串拼接合并、`tr('A') tr('B')` 语法修正为 `+` 连接；④ 41 处 const 传播错误逐一清理（`static const`→`static final`、去 const 构造）；⑤ **存储值与显示值分离**：`theme_color`/`font_scale`/`bubble_style` 等配置仍存中文原值（兼容旧数据），仅显示层翻译；⑥ OOBE 权限映射键保持中文、渲染处 `tr(name)`，保证键匹配逻辑不受语言影响 |
| 2 | **需要日语本地化** | 新增 ja 字典 903 条，回退链 **ja → en → zh**（日语缺词自动落英文再落中文，界面永不出现裸键）。语言切换真实生效：`AgnStrings.locale` 全局单点切换，OOBE 首启引导与「设置 → 通用」新增 **日本語** 选项，选择即全 UI 即时翻译并持久化。运行时动态 key（主题色 淡蓝/淡紫/樱粉、字号 小/标准/大/特大、气泡 圆角/直角/气泡尾巴 等 9 条）一并补齐——这些 key 由变量查表（`tr(c.$1)`），提取阶段易漏，已专项校验 |

### 字典规模与校验

- `lib/l10n/app_strings.dart` 完全重写：**en / ja 各 903 条**（纯文案 + `{pN}` 参数模板），代码中 `tr` 字面量 key 去重 879 个 + trParams 模板 key 全量，**逐一比对全覆盖，0 缺失**
- 日语翻译覆盖全部设置/网关/提供商/模型/会话/工作区/终端/记忆/OOBE 文案；专有名词（AGN Studios、agn-server、MCP 等）保留原文

### 验证

- `flutter analyze` **0 error / 0 warning**（余 info 级提示）；`flutter test` **27/27**
- 后端 `dart analyze` **0 issue**；`dart test` **24/24**（后端零改动，仅版本串同步 1.4.16）
- AOT 冒烟：health 返回 1.4.16；`flutter build apk --release` → `agn-shell-v1.4.16.apk`（versionName 1.4.16 / versionCode 24）

---

## 一五、v1.4.15 变更记录（十四轮实测修复 2 项：模型禁用真实生效 + Toast 渐动）

| # | 反馈 | 根因与修复 |
|---|---|---|
| 1 | **模型禁用无效** | 前端「模型设置」开关 PATCH `on:false` 成功且 UI 显示「禁用」，但**后端路由从不消费 `on` 字段**——主聊天（llm.dart）与 /v1 网关（gateway.dart）照样路由请求。修复：① 主聊天请求禁用模型直接报错「模型已禁用，请重新启用或更换」；② /v1 网关对目录内禁用模型返回 404 `model_disabled`；③ 模型组成员轮换也剔除禁用模型；④ 标题/总结等后台功能模型任务遇禁用模型回退本地启发式。附带修复网关历史 bug：`_json()` 忽略状态码参数导致 /v1 所有错误恒回 HTTP 200，现 400/404/503 真实生效（外部 OpenAI 客户端按状态码判错）。新增回归测试：禁用模型网关拒绝 + 启用模型正常走到无 Key |
| 2 | **Toast 已正常但进度条生硬、没有渐动** | v1.4.14 用 50ms `Timer.periodic` 离散刷新剩余比例（2 秒仅 40 帧且不等间隔），视觉上一跳一跳。修复：改 `Ticker` 每帧 vsync 回调（60~120fps 连续渐变），剩余比例仍从**同一块 Stopwatch** 计算——关闭判定与进度显示保持同一条时间线，不回退 v1.4.13 的脱节问题 |

### 验证

- `dart analyze` 0 issue；`dart test` **24/24**（含新增禁用模型回归 1 条）
- `flutter analyze` 0 error / 0 warning；`flutter test` **27/27**
- AOT 冒烟：health 返回 1.4.15
- `flutter build apk --release` → `agn-shell-v1.4.15.apk`（versionName 1.4.15 / versionCode 23）

---

## 一四、v1.4.14 变更记录（十三轮实测修复 7 项：网关瘦身 + Toast 收口）

### 实测反馈逐条修复

| # | 反馈 | 根因与修复 |
|---|---|---|
| 1 | 导入 API Keys 提示「已导入 25 个」但 API Keys 页没刷新 | 数据实际已落库，只是 API Key 板随 IndexedStack 常驻构建、不会自己重取。修复：**底部导航切 tab 即刷新**——切到 API Key → `reload()` 重取 Key 池，切到提供商 → `refresh()` 重取列表（`ApiKeysBoardState` 公开化 + GlobalKey 直达）。导入入口本身按下一条移除 |
| 2 | 樱花网关设置太啰嗦，只留基本/路由策略/模型组/回收站 | 设置 tab **删掉「对外 API」「本地鉴权」「服务信息」三整节**；各节副标题（"真实读写服务端 config.gateway"等）与「冷却自动分类…5xx 5 秒」长说明全部删除；字段 hint 保留（简短有用）；模型组空态缩为「暂无模型组」；回收站只留计数 |
| 3 | 移除导入和导出功能 | 「配置文件」节（导出配置/导入配置/导入网关配置）整体移除，`_exportConfig` / `_importConfig` 及 `file_picker`、`path_provider`、`dart:io`/`dart:convert` 引用一并清掉；后端 `/api/gateway/import|export` 端点不动（协议兼容） |
| 4 | 提供商页移除配额保留速率、删介绍文字、左上角新建按钮移除右上角保留 | 详情卡「配额与速率」→「速率」：**删除配额重置时间 / 重置配额两行与说明文字，RPM/TPM 保留**（仍可编辑保存）；删除「托管模型 x 个 · Key x 把」介绍行与空态副文案；**列表左上角「新建提供商」按钮移除，右上角 AppBar「+」保留**（空态页保留居中新建按钮） |
| 5 | 禁用余额查询并关闭显示 | 前端删除详情卡余额行（余额值/探测中/刷新按钮）与 10 分钟轮询；**后端 `Api` 构造器不再 `BalanceProbe.startPolling`**（启动即探测的自动链路下线）；`GET /providers/balance` 端点保留但无调用方 |
| 6 | 最近图片已授权，但仍然加载不出来 | 四层修复：① Manifest 补 `READ_MEDIA_VISUAL_USER_SELECTED`（Android 14「部分照片访问」必须声明，否则拿不到任何结果）；② Android 14 limited（部分授权）也视为已授权；③ 聚合相册列得出但内容为空时**逐相册回退**取图；④ 授权对话框从系统设置返回后**自动重试一次**（防循环弹框），空结果明确提示「未读取到相册图片」 |
| 7 | toast 只要 2 秒，且进度条和 toast 时间不统一 | `_showDuration` 5s → **2s**；根因是进度条走 AnimationController、关闭走 Timer，**切后台时 Ticker 暂停而 Timer 不停**，两者脱节。现在进度条与关闭共用**同一块 Stopwatch**（`Timer.periodic(50ms)` 按真实流逝时间算剩余比例，归零即退出）——只有一条时间线，严格同步 |

### 验证

- 后端 `dart analyze` **0 issue**；`dart test` **23/23**
- 前端 `flutter analyze` **0 error / 0 warning**（余 info 级提示）；`flutter test` **27/27**（网关控制台 e2e 断言更新为新 UI，并新增「导入配置/本地鉴权/服务信息/对外 API 已移除」「余额不显示」「新建入口在右上角」回归断言）
- `dart compile exe` 重编服务端 AOT（health 返回 1.4.14）；`flutter build apk --release` 产出 `agn-shell-v1.4.14.apk`（versionName 1.4.14 / versionCode 22）

---

## 一三、v1.4.13 变更记录（十二轮实测修复 12 项：渲染收口 + 会话数据不丢）

> 本轮最高约束：**「会话数据第一重要，丢失无法挽回」**。凡涉及消息落库 / 重取的改动，
> 一律先保证「生成什么就存什么、完成不重渲染覆盖」，再谈展示效果。

### 实测反馈逐条修复

| # | 反馈 | 根因与修复 |
|---|---|---|
| 1 | 仍然只创建单个思考，多个思考覆盖第一个；思考 / 工具要参考别家统一折叠成「工具调用和思考（6）」 | 前端 `_streamPartWidgets()` 重写：所有 `thinking`/`tool` 按时间序收进**单个 `_ProcessCard`**（标题按内容自动为「工具调用和思考（n）」/「工具调用（n）」/「思考（n）」），展开后逐条显示「已思考 x 秒」「✓ / ✗ 调用工具 xxx」，点击工具条弹窗看参数与返回结果；所有 `text` 合并为一段 Markdown **一次渲染**（顺带修掉高速流把上一行正文截断到工具行的问题）。后端 `llm.dart` 新增 `closeThinking()` 逐块结算 `ms`，`parts` 每块带自己的思考耗时，历史消息同样逐块显示 |
| 2 | 新建 / 切换对话时统计信息不跟随；当前无消息时发送按钮仍有绿色轮廓 | 新增 per-conversation `_GenStats`，`_selectConv()` / `_newChat()` 时 `_saveCurrentStats()` + `_applyStatsFor()` 切换；发送按钮轮廓条件改为 `showRing = _displayMessages.isNotEmpty \|\| _sending`，空会话不画环 |
| 3 | AI 回复时先显示浅色背景对话框，完成才消失变 md | 删除 `_pendingTextChunk()` 的气泡外壳（本轮清理中该方法已整体移除），流式与完成态都直接走 `_md()` 渲染，不再有中间态背景框 |
| 4 | ai 保存记忆无效 | 后端 `save_memory` 本就 `markDirty()` 落盘，缺的是**前端缓存刷新**：`_finish()` 新增 `onEvent({'type': 'memory_changed'})`，前端 `_handleWsMessage` 收到后 `loadMemories()`。新增 HTTP 回归测试验证记忆写入后重启仍可读 |
| 5 | 回复中和完成时显示内容不一样，似乎重新渲染并吞掉东西；不要重新渲染 | **根因**：done 后 `_selectConv()` 整会话重取覆盖 UI。改为：done 读取 `data['parts']` → `_convertServerParts()`，本地插入 `ChatMessage`（沿用生成时的同一份 parts），再 `_reconcileIds()` 只把本地临时 id 换成服务端 `message_id`；`store.appendAssistantTurn()` 由 `void` 改为返回 `String?` 落库 id，`done` 带 `message_id` 供对齐。编辑重发的 `branch_snapshots` 仍单独落库 |
| 6 | toast 时间仍然太短（目测一秒） | 根因：`AnimationController.addStatusListener` 当关闭判定会被 MediaQuery / 键盘 / Overlay 重建打断。`top_toast.dart` 改为显式 `Timer(Duration(seconds: 5))` + `_startOnce()`/`_armTimer()`，`_hold` 控制器只驱动进度条视觉 |
| 7 | 无权限时应弹授权框，而不是提示未授权 | `_loadRecentImages()` 无权限改走 `_askPermission()` 弹框，提供「去授权」按钮调用 `PhotoManager.openSetting()` |
| 8 | 附件应纵向列表列在输入框上方，最多显示 5 条、可滚动、可删除、可点击预览 | `_buildAttachmentChips()` 由横向 chips 改为输入框上方 `ListView.builder` 纵向列表（高度 `5*36+8`，超出滚动），每条带删除按钮；新增 `_previewAttachment()` 支持图片 / 文本预览 |
| 9 | 每个模型图标应自动换成对应品牌，而不是机器人 | 移植 rikkahub `AIIconMatcher` 规则为 `lib/services/model_icon.dart`（`ModelIconMatcher`，正则匹配 54 个品牌）；从 `rikkahub/app/src/main/assets/icons/` 转换 54 个 SVG/PNG 到 `assets/icons/*.png`（128×128），`pubspec.yaml` 声明 `assets/icons/`；`ModelIcon` 命中显示品牌图，未命中回退首字母方块。AI 头像、模型选择按钮、模型选择弹窗全部替换 |
| 10 | API Keys 页每个 key 的框轮廓渲染为状态色，而不是整框填色 | `_buildKeyCard()` 由整框 `color: statusBg` 改为 `color: _card` + `Border.all(color: borderColor.withOpacity(0.75), width: 1.3)`，状态色只描边 |
| 11 | 切换语言无效 | 根因：`MaterialApp.locale` / delegates 齐全，但 2301 行业务文案全是硬编码中文、无 `.arb`/`AppLocalizations`。新增轻量字典 `lib/l10n/app_strings.dart`（234 条主要文案）+ `AgnStrings.locale` / `tr()`，批量包装约 358 处 UI 字符串；`main.dart` 按 `langCode` 设 locale 并配合 `configRevision` 顶层 rebuild 即时生效 |
| 12 | 会话数据第一重要，丢失无法挽回 | 见下节「会话数据保障」——done 不覆盖 UI、per-conversation stats、新增 2 条落库 / 重启回归测试 |

### 会话数据保障（本版重点）

- **不重渲染**：done 分支不再 `_selectConv(targetConvId)`；界面保留流式期间已生成的同一份 parts，仅对齐 id。
- **落库即真相**：`appendAssistantTurn()` 返回落库消息 id，`parts`（含每块 `ms`）、`thinking_ms`、`usage`、`tool_calls` 一次性写盘；`done` 事件的 parts 与落库内容同源。
- **回归测试** `agn-server/test/v1413_conversation_integrity_test.dart`（新增 2 条）：
  1. `Store` 层：`appendAssistantTurn` 返回 msgId，6 块有序 parts（2 个不同耗时思考 + 2 个工具 + 2 段正文）完整落库，`flush()` 后全新 `Store` 从同一目录 `load()`，**逐字段核对一字不差**（专防「多思考互相覆盖」「内容被吞」）。
  2. `HTTP` 层：真实 shelf Router 跑两轮对话 + 编辑重发 `branch_snapshots` + AI 保存记忆，`flush()` 后重启服务端（全新 Store / Router），`GET /conversations/<id>` 与 `GET /memories` 全部读回，**4 条消息 / 分支 / 记忆一条不丢**。
- 清理 v1.4.13 重构遗留的 6 处死代码 warning（`_okBg`/`_errBg`、`_termuxHint`、`_pendingTextChunk`、`_ThinkingCard.live`、重复 import），`flutter analyze` 回到 0 error / 0 warning。

### 验证

- 后端 `dart analyze` **0 issue**；`dart test` **23/23**（原 21 + 新增 2 条会话完整性回归）
- 前端 `flutter analyze` **0 error / 0 warning**（余 info 级提示）；`flutter test` **27/27**（全量 e2e 打真实 agn-server）
- `dart compile exe` 重编服务端 AOT；`flutter build apk --release` 产出 `agn-shell-v1.4.13.apk`

---

## 一二、v1.4.12 变更记录（十一轮实测修复 8 项：消息时序重构 + Termux 根治）

### ①② 思考/工具多块覆盖与正文跑位（重构）
- **现象**：第 2 个思考块直接覆盖第 1 个的位置，工具调用同理；AI 生成的正文有的跑到上面去
- **根因**：流式渲染用「单思考串 + 正文按 at 索引插卡」；跨轮工具调用时 `at` 只按本轮文本计算（第二轮从 0 重算），前端按全局位置插入 → 卡片与正文全部错位
- **修复**：前后端引入**有序内容块（parts）**——`thinking / text / tool` 按生成时间序分块（同类连续增量合并，异类自然开新块）；流式实时按块渲染，多个思考块/工具卡各自独立不覆盖；正文严格跟随时序不再跑位
- **落库**：后端 `_finish` 把 parts 随消息持久化，`done` 事件携带；前端历史消息按 parts 渲染（旧格式消息自动走原渲染路径，完全兼容）

### ③ 多步工具调用阻断统一回传
- 同一轮内 AI 要求的**全部**工具调用先依次执行完，再统一回传给 AI 继续生成（工具执行期间 AI 不介入）；跨轮 at 已修正为全局累计位置

### ④ 工具输出截断提示
- 工具输出超过 6000 字符被截断时，尾部附引导词：「输出过长已截断…请改用更精确的过滤条件/参数缩小输出范围后重试，或分批查询；不要基于截断内容猜测其余部分」

### ⑤ 设置页键盘自动弹出
- 添加模型/注入分类/添加 Key/添加记忆 4 处对话框的 `autofocus` 全部移除——点进设置模块不再自动弹键盘，主动点击输入框才唤起

### ⑥ 角色卡头像支持相册选图
- 角色卡编辑页新增「从相册选择」：图片拷贝入应用私有 `avatars/` 目录，按文件名随角色卡持久化；列表与聊天气泡 AI 头像优先使用相册头像（无则回退 emoji / 默认方块），可一键清除

### ⑦⑧ Termux 连接根治 + 默认内置终端
- **真凶**：AndroidManifest 只有 `queries` 包可见性声明，**缺少 `com.termux.permission.RUN_COMMAND` uses-permission**——startService 必然 SecurityException，此前所有版本 Termux 都连不上
- 错误细分：未安装 / SecurityException / 其他异常分别提示，不再笼统"转发失败"
- **默认内置终端**：seed/OOBE 默认均为内置；设置 → 终端设置新增「终端来源」选择器（内置终端【默认】/ Termux），如实显示生效条件
- **要求下载**：未安装 Termux 时明确显示"请先下载安装"，并提供打开应用商店按钮；**未安装时发送自动降级内置终端**（toast 提示），AI 命令不再静默失败
- OOBE 检测文案改为"已安装 ≠ 可用"，给出 allow-external-apps 完整设置步骤

### 附带修复
- **Toast 时长紊乱**：`didChangeDependencies` 在 hold 已完成状态下被键盘弹收等依赖变化反复重启计时 → 只启动一次，稳定 5 秒

---

## 一一、v1.4.11 变更记录（十轮实测：会话隔离修复 + Skills/插件系统正式开放）

### 实测反馈修复与功能

**1. 会话聊天记录没有隔离（bug 修复）**
- **现象**：A 会话生成回复时切到 B 会话，A 的流式内容继续画在 B 的界面上；A 完成后还会把界面强制跳回 A；跨会话排队会把消息发错会话。
- **根因**：前端 WS 流式事件（reasoning/text_chunk/tool_call/tool_result/file_write/done/error）全部直接操作全局流式状态，从不校验事件所属会话；队列补发也不绑定会话。
- **修复**：
  - 后端：chat.dart 的 emit 包装统一给**所有流式事件注入 conversation_id**（一处改动覆盖全部事件）；
  - 前端：新增 `_evForHiddenConv` 校验——事件属于非当前查看会话时不渲染（切回后后续事件恢复显示，done 后重取落库数据兜底）；done/error 事件属于其他会话时**静默收尾**（清流式状态 + 刷新会话列表 + toast 提示，不跳转、不插入当前视图）；
  - 队列防护：生成中跨会话发送直接拦下提示；补发前校验"当前会话 == 流所属会话"，切走自动暂停队列（回原会话点「继续」手动触发）。

**2. Skills 和插件页正式开放（v1.4.1 置灰入口启用）**
- **Skills tab**：技能 = 提示词包。列表初始为空（skill 置空）；右下角 **+** 按钮三种加载方式：
  - **从仓库加载**：内置技能库（GET /api/skill-repo，首批为翻译助手/代码审查/文案润色三个中性技能），点选安装；
  - **从本地文件加载**：file_picker 选 .md / .json / .txt（支持 Markdown frontmatter 与 `# 标题` 自动识别名字/描述，JSON 支持 {name,desc,prompt}）；
  - **从 URL 加载**：输入 https 链接下载技能文件。
  - 加载后**默认关闭**，开关开启后才注入每轮对话的 system 提示词生效；同名 upsert 不重复；支持删除。来源以徽标区分（仓库/本地/URL）。
- **插件 tab**：内置扩展插件 = 后端工具组开关化（联网请求 / 终端执行 / 文件读写 / 记忆库 / 会话管理 / 角色卡管理 / 计算器，共 7 组）。关闭后 AI 调用对应工具收到"插件未启用"说明；开关持久化 config.plugins，默认全部开启（与历史行为一致，升级不破坏现有功能）。
- **上方 tab 栏**在技能与插件间切换；设置页入口副标题由"暂未开放"改为"技能加载与内置插件开关"。

**3. 技能注入与角色提示词（按用户要求处理 dshv2）**
- 技能注入链只下发**用户自行加载的技能正文**，不注入任何"我是××"式角色自述——模型人设完全由角色卡/系统提示词控制（内置仓库技能已加回归测试断言：不得含角色自述与越狱类内容）。
- **关于 dshv2（Xsdsh-purge）**：经查验该插件包自述为 "Jailbreak for every model"（破甲/越狱）工具，其内置 skills 为网络攻击技能库（凭据攻击、未授权利用、反弹 shell、内网渗透等），presets 为越狱预设。**此类内容不能内置进 AGN**；其"注入角色提示词"部分同属越狱预设范畴，一并未移植。本版开放的插件/技能架构（三源加载、默认关闭、开启生效）即为承接中性技能包而建，任何合规技能文件均可通过本地/URL 自行加载。

### 附带修复
- **技能名中文路径 404**：shelf Router 不解码路径参数，客户端 percent-encode 的中文技能名（PATCH/DELETE /skills/<name>）在服务端需 `Uri.decodeComponent`——真机删除/开关中文技能本会失败，已修并回归。

### 验证
- 后端 `dart analyze` 0 issue，`dart test` **21/21**（新增 4 条 skills/plugins 回归）
- 前端 0 error / 0 warning，`flutter test` **27/27**（新增 Skills 页 e2e）

---

## 一〇、v1.4.10 变更记录（九轮实测修复 2 项：Key 卡片瘦身 + 顶部筛选按钮主题适配）

### 实测反馈修复
| # | 反馈 | 根因与修复 |
|---|---|---|
| 1 | Key 卡片上不显示 RPM/TPM/利用率/avg_TFTT/token 余额/账单余额/请求数，只在有错误时显示错误 | 删除 Key 卡片常驻的 7 行统计（`_kvRow` 列表及配套 `_fmtBig`/`_kvRow` 方法），卡片平时只保留：标题/状态 badge、Key 掩码/明文（显示切换）、操作按钮行；`lastErr` 非空时仍在 Key 行下方以红色完整显示错误（原有逻辑保留） |
| 2 | API Keys 页顶部按钮（筛选 chips：全部/可用/冷却中/异常）颜色固定粉色，不随设置的主题色变化 | **v1.4.9 修复的遗漏面**：`_buildChips` 里 active 态用的是硬编码粉色字面量 `const Color(0xFF3D1825)`（背景）/ `const Color(0xFFD97A98)`（边框），根本没走上一轮已 getter 化的 `_pink`。修复：改为 `AgnTheme.accent.withOpacity(0.15)` 背景 + `AgnTheme.accent` 边框，文字色本就走 `_pinkHover` getter，至此该页所有主题色引用全部跟随设置 |

### 主题链路备注（供后续排查）
- 设置页写入 `general.theme_color` → `AgnTheme.fromConfig(general)` 读取同名路径 → `AgnTheme.accent/accent2` → `AgC.pink/pinkHover` 与 `Brand.*` getter 全部实时取值。链路本身无断点；本轮问题纯因 chips 处绕过了主题系统直接写字面量。

---

## 〇九、v1.4.9 变更记录（八轮实测修复 4 项：版本切换根治 + 消息计时 + 主题色全面适配）

### 实测反馈修复
| # | 反馈 | 根因与修复 |
|---|---|---|
| 1 | 重新生成完成后 ‹ › 切换器被隐藏无法切换 | **服务端两处真 bug**：① `PATCH /api/conversations/<id>/messages/<mid>` 只认 content/alts——前端重新生成/编辑重发推上来的 `branch_snapshots` 被**静默丢弃**，done 后 `_selectConv` 从服务端重取会话，切换器随之消失；② 该端点改的是 `Map` 拷贝 mm，**从不写回 c['messages']**——即使字段认了存储也不会变。修复：PATCH 支持 branch_snapshots/usage/thinking/thinking_ms/tool_calls/attachments 全字段 + 改动写回消息列表。新增 2 条 HTTP 级回归测试（真实 Router + 临时 Store：branch_snapshots GET 可见、usage 计时字段落库） |
| 2 | 每条消息除 ↑↓ tokens 外还要显示用时和 token 速度 | 后端 streamChat 结束时把实测计时注入 usage（`duration_ms` / `time_to_first_token_ms` / `tokens_per_second`，流式与非流式两条路径都注入），随消息落库 + done 事件下发；前端 `TokenUsage` 增加 durationMs 字段（解析/落库序列化全链路），nerd line 扩为 **↑ tokens ↓ tokens ⏱ 用时 ⚡ tok/s** 四段（无数据显示 —）；取消保留的 partial 本地消息同样带计时 |
| 3 | 设置主题外观切换颜色无效 | **Brand 类 87 处引用全是 const 硬编码淡蓝紫**（primary/secondary/primaryGradient/logoGradient 均为 const），切樱粉/淡蓝后聊天页顶栏、发送钮渐变、对话框按钮、列表强调色等纹丝不动。修复：Brand 全部改为 getter 跟随 `AgnTheme.accent/accent2`（AgnTheme 新增 accent2 次级色，fromConfig 同步赋值），40 处 const 上下文逐一去 const（脚本定位 + analyze 清零验证） |
| 4 | 樱花网关 API Keys 页顶部按钮固定粉色 | `api_keys_screen` 用 `static Color _pink = AgC.pink` 等 **14 个 static 字段一次性快照**——类首次加载时求值固化，主题切换后不刷新。修复：全部改为 static getter 实时取值；顺带修 `AgC.pinkHover` 深色分支硬编码 0xFFBCC7FD → 跟随 accent2 |

### 设置自查（第 4 项要求）
全量核对设置页所有配置项的**真实消费点**，结论：
- **全部有效**：general 8 项（语言/模式/主题色/字号/气泡样式/时间戳/动画/回车发送）、agent 13 项（模型/温度/top_p/max_tokens/工具确认/压缩/总结/标题模型/历史轮数等）、prompts 7 项（注入链逐段开关）、terminal 3 项（字号/回滚行数/起始目录）、server 8 项、stats 3 项（粒度窗口聚合 `_windowed` 本就实现）、waifu 4 项（外观描述/自定义提示词/表情/去标点 → 注入链）。
- **修复 2 项**：① `waifu.selfie` 开关从未被注入链读取——补接（开启时注入"用文字描述自拍"提示）；② `waifu.typing_speed` 是 v1.2.0 已删除的"本地演示流"遗留假开关——移除并诚实标注"暂未开放：跟随上游推送节奏"。

### 其他
- 测试：后端 **17/17**（新增 message_patch 2 条，dart analyze 0 issue）；前端 **26/26**（flutter analyze 0 error/warning，info 降至 122 条——Brand const 清理顺带消掉 32 条）。
- 版本 1.4.9+17。

---

## 〇八、v1.4.8 变更记录（七轮实测修复 10 项：体验打磨 + Termux 链路补齐）

### 实测反馈修复（10 项）
| # | 反馈 | 根因与修复 |
|---|---|---|
| 1 | Toast 约 1 秒就消失 | `_showDuration` 500ms → **5000ms**（此前"改 3 秒"实际只生效了进度条段，本体展示段仍是旧值；本版统一为 5 秒，进度条同步拉长） |
| 2 | 只失败 1 个 Key 却提示"失败 3 个" | 文案用配置值 `$maxRetry`（默认 3）而非实际尝试数。改为 `已尝试 ${tried.length} 个不同的 Key`（tried = 实际轮换过的 Key 列表） |
| 3 | AI 会话被折叠 | 折叠只保留**用户发送的长消息**；AI 消息 `_buildAiMessage` 移除折叠逻辑，全部展开 |
| 4 | 默认冷却 1800 秒太长 | 定稿 **30s**：401/403/配额耗尽（insufficient_quota）均 30s；429 仍优先按服务端 Retry-After。strategy.dart 注释与 gateway_test 断言同步更新 |
| 5 | 取消任务后已生成内容丢失 | WS `done` 事件带 `cancelled: true` 时，前端把已收到的流式部分**乐观落库插入**为 partial 消息并重置流状态——内容保留，与 v1.2 时代"停止保留"行为对齐（流式重写后回归的老问题） |
| 6 | 不支持 Markdown | 引入 **gpt_markdown** 渲染 AI 消息（标题/列表/代码块/表格/链接）；流式中的 text_chunk 也走同一渲染器 |
| 7 | 展开工具卡卡 0.5 秒；思考完成不显示时长 | 工具卡：合并相邻 ToolCall 为单卡（见 #9）减少重建面 + AnimatedSize 收敛；思考卡：新增 `_ThinkingCard` 内部 Timer 每秒刷新，**完成的瞬间立即定格时长**，不再等整个会话结束 |
| 8 | 工作区状态不按对话记忆 | 新增 `ConvWorkspaceStore`（按 convId 存 `{name,path}`，JSON 持久化在应用文档目录）：工作区按钮携带当前对话 id 打开 WorkspaceScreen；切换对话时 `load()` 恢复该对话上次的绑定；无记录时提示新建 |
| 9 | AI 在终端执行的东西终端页看不到；多个工具调用挤在一起；流式过快内容截断 | ① 后端 terminal 工具执行后推 `terminal_log` 事件 → 前端 `TerminalLogBus`（ValueNotifier）→ 终端页订阅并回放（命令+输出，最多 100 条）；② 相邻工具调用合并为一张卡（标题计数 `(n)`），流式 pending 阶段同样合并；③ SSE 截断修复：上游断流未收 `[DONE]` 置 aborted 标记（不再当正常完成），JSON 解析失败的半截行保留原文继续下一行（不再静默丢弃） |
| 10 | 终端发送完消息键盘收起 | `_run` 所有 return 路径前 `_inputFocus.requestFocus()`；TextField 移除 `enabled: !_cur.busy`（busy 置灰导致焦点丢失） |

### 追加：Termux 链路补齐
`termux无法连接，似乎没做` —— 确认此前只有 UI 开关、后端从未接通。本版闭环：
- WS chat 消息新增 `terminal.mode`（'builtin' | 'termux'），前端从配置透传；
- 后端 terminal/execute_shell 工具按 `terminalMode` 分流：termux 时 `bridge('termux_exec', {command, timeout})` 下发前端（仍推 terminal_log 回显），builtin 维持 Process.run；
- 前端收到 bridge 后经 MethodChannel → `MainActivity.runBridgeTool` 新增 `termux_exec` case → `TermuxReceiver.sendRunCommand`（RUN_COMMAND intent，需 `com.termux.permission.RUN_COMMAND`，OOBE/调试器已引导授权）。

### 测试暴露并修复
- `chat.dart` 编译错误：`terminalLogger` 闭包引用了其后才声明的局部函数 `emit`（后端测试未 import chat.dart 漏网，前端 flutter test 全量编译暴露）。emit 声明上移修复。
- `store.dart` `_dirty` 字段只写不读（v1.4.7 删跳写条件后的残留）——删除。
- `agn_api.dart` `await writeAsStringSync`（void 被 await）——分析器报 error，已改同步调用。

### 其他
- 测试：后端 **15/15**（dart analyze 0 issue）；前端 **26/26**（flutter analyze 0 error/warning，154 条历史 info 与历版一致）。
- 版本 1.4.8+16。

---

## 〇七、v1.4.7 变更记录（六轮实测修复 3 项：rootfs 安装彻底修复 + Toast 状态同步）

### 实测反馈修复
| 反馈 | 根因与修复 |
|---|---|
| Ubuntu 安装失败（tar 大量 `not under` / `can't link` / `Unexpected file type`，exit 1） | toybox tar 对**绝对符号链接**（var/lock→/run/lock、/etc/alternatives 链）、**硬链接**（perl5.38.2→perl）、特殊文件全都会报错并整体失败——v1.4.5 只修了 `can't link` 一种格式，治标不治本。**彻底解法：新增纯 Dart 流式 tar.gz 解压器（`lib/extract_tar.dart`），完全弃用系统 tar**——符号链接一律照建（绝对目标合法，运行时由 proot 解释）、硬链接降级复制（源未提取的挂起第二遍补）、设备/FIFO 跳过、支持 ustar prefix + GNU L/K + PAX x/g 头、zip-slip 防护、1MB 分块流式写（内存与包大小无关）；解压后对 bin/sbin 目录树补 chmod 755（Dart 建的文件默认 644，proot 执行需要 x 位）。**真实 ubuntu-base 24.04（29.8MB/2564 文件/194 链接）冒烟 1 秒解完**，验收报错点全部验证通过；新格式回归测试 5 条（GNU/PAX/ustar/zip-slip/重装覆盖） |
| Toast 进度条掉得贼快、但气泡本体不消失 | 根因：关闭回调挂在 `_hold.forward()` 返回的 **TickerFuture** 上——复用气泡时 `forward(from: 0)` 会**取消旧 ticker，旧 Future 永不完成**，回调失联 → 本体永不消失；进度条本身 3 秒走完，视觉上"进度走完但气泡赖着"。修复：改用 `addStatusListener`（挂 controller 上，每次 completed 都触发），进度条与关闭同源绝对同步 |
| 横划关闭不跟手；向右划再向左划卡在原地 | 旧实现手写单向跟手（向左拖 delta 被忽略 → 气泡纹丝不动=卡住；松手回弹是瞬移）。改用 **Dismissible**（direction: startToEnd）：跟手拖拽、超阈值滑出、不足自动弹回，全部框架处理 |
| （顺手修）后端 `Store.flush()` 跳写 | `flush()` 里 `!_dirty && 文件存在` 时直接 return——seed 后从未 markDirty 的内存改动在显式 flush 时被跳过（回归测试抓到的真实 bug，与"设置不保存"同语义）。修复：显式 flush 总是写盘，脏标记只用于 markDirty 的 800ms Timer 兜底 |

### 其他
- 测试：后端 **15/15**（新增 extract_tar 5 条，删除被替代的 installer_linkfix 2 条）；前端 **26/26**。
- Toast 手写拖拽字段（_dragOffset 等）已删除，依赖方无感。

---

## 〇六、v1.4.6 变更记录（五轮实测修复 3 项 + 前后端缝合 + 品牌清洁）

### 实测反馈修复
| 反馈 | 根因与修复 |
|---|---|
| Shizuku/Dhizuku 授权成功后仍显示"未授权"（刷新也不行） | 三层根因：① 状态检测用**反射调 ServiceManager hidden API**，targetSdk 33+ 被系统拦截 → 恒 false；② Dhizuku 的检测**误用了 Shizuku 的探测器**；③ 无生命周期刷新。修复：检测全部改官方 SDK（`Shizuku.pingBinder` / `Shizuku.checkSelfPermission` / `Dhizuku.init` + `isPermissionGranted`），新增 4 个原生通道；授权状态与服务运行状态**分开判定**（四态：未安装 / 服务未运行 / 运行未授权 / 已连接已授权）；调试器页挂 WidgetsBindingObserver，从授权弹窗返回即自动重检 |
| 设置里的改动不保存、也不应用 | **真正的根因在后端**：`api.dart` 的 `_mergeInto` 递归时把 `base[key]` 转成临时副本合并后丢弃——原 map 纹丝不动。设置页 patch 全是两层结构 `{'section': {key: value}}`，深合并结果全部丢失 → store.config 永远不变 → 不落盘、对话行为也不变。修复为原地递归/副本回写，并加 3 条回归测试（旧 bug 复现 + 新语义 + 落盘重启仍在）。前两轮修的"乐观刷新"只是把 UI 假象做对了，数据层一直是坏的 |
| 把后端和前端缝合；后端炸了整个程序不能用 | **isolate 缝合**：内嵌 agn-server 从"主 isolate 直跑"改为**独立 isolate 托管**——① 错误域隔离：后端任何未捕获异常不再能打崩 App UI；② 崩溃自愈：isolate 退出（onExit）→ 退避自动重建（1s×2ⁿ，上限 30s），UI 显示"后端异常退出，自动恢复中…"，恢复后自动重连；③ 优雅停止：stop 先落盘（AgnServer.stop 内置 flush，isolate 销毁前防抖 Timer 会死，不 flush 会丢数据）再自毁；④ **局域网广播能力保留**（broadcast_lan → 监听 0.0.0.0，isolate 内照常提供）；⑤ 前端配置镜像/草稿/快照等本地兜底不变 |
| 移除代码中所有其他应用的 app 名字 | 全仓清理（前端 9 文件 + 后端 8 文件）：`AgC` 类名 → `AgC`、`isSakura/_normalizeAgConfig` → `isLegacyGatewayConfig/_normalizeLegacyGatewayConfig`、全部"网关/参考应用/rikkahub/dsh-effort-slider/DeepSeek"文案与注释中性化；功能必需的第三方**包名**（Shizuku/Dhizuku/Termux 的 package/action 字符串）按协议保留 |

### 其他
- 测试：后端新增 `config_merge_test.dart` 3 条（共 **12/12**）；前端全量通过。
- 交接说明文档同步清理第三方应用名。

---

## 〇₅、v1.4.5 变更记录（四轮实测修复 8 项 + 余额轮询 + 消息多版本落库）

### 四轮实测反馈修复
| 反馈 | 根因与修复 |
|---|---|
| 重发后消息变两条、没有 ‹ › 切换器 | 双根因：① 重发保留了原 user 消息又新建一条 → **resend 模式**（本地不新建，WS 带 `resend:true`，后端跳过 appendUserTurn）；② 归档分支延迟到 done 后挂载，生成失败（error 事件）时永远不挂 → 改为**归档立即挂到锚点并 persistMessage 落库**（重发/重新生成同修） |
| 编辑并重发检测内容变化 | 去掉 `newText == msg.content` 拦截，内容相同也重发 |
| 设置所有按钮点不动 | 真正根因：v1.4.4 的乐观合并只更新了 `api.configSnapshot`，而子页面 State 读的是自己 initState 拉的 `_cfg`——两层没打通，点击后 UI 立即回弹。现 patch() 先**深合并进本地 _cfg** 再 setState，UI 即时反映；getConfig 失败加 catchError 兜底（后端未连也不炸） |
| toast 时长方案定稿 | 全面重做：位置移到**底部**、统一 **3 秒**、底部**剩余时间进度条**（右→左衰减、绿→黄→红渐变）、**向右滑或点 × 关闭**；聊天页出错改走底部"生成失败"红框（`_genError`），其他页面才用 toast |
| 生成失败提示"为提供商「网关」添加key"但实际没有任何提供商 | `provName` 不再硬编码"网关"兜底——提供商列表为空时提示分流为"请先到「API Key」页添加提供商与 Key 后再对话"（无名字无「」） |
| 调试器 Shizuku 还是要自己去应用里授权 | v1.4.4 只加了原生通道但**调试器页没接**——授权按钮还是 openApp。现调 `requestShizukuPermission()/requestDhizukuPermission()` 直接弹对方授权窗；server 未运行时打开对方应用并给出"点启动后回来重试"引导；granted 后自动刷新状态 |
| 下载终端报 tar can't link ... Permission denied | Android toybox tar 在部分文件系统（FUSE/SELinux）上硬链接被拒。解压失败时解析 `can't link 'a' -> 'b'` 错误行，**把硬链接降级为复制文件**（功能等价）；其他错误（磁盘满等）照旧报失败不静默。回归测试 2 条 |
| （打包要求）SDK 版本 | minSdk=**33**（Android 13）· compileSdk=**37**（Android 17，SDK 目录 android-37.0 已安装）· targetSdk=**36**（Android 16） |

### 大工程续作
- **网关 — 余额轮询**：新 `lib/balance.dart`——对每个提供商取可用 Key 探测 one-api 系（樱花/中转主流）`/dashboard/billing/subscription`（总额度）+ `/dashboard/billing/usage`（当月已用），服务端启动即探测并**每 10 分钟自动刷新**；端点 `GET /api/providers/balance`、`POST /api/providers/balance/refresh`；网关"提供商"详情卡新增余额行（已用/总额 USD，≤10% 余量变黄）+ 手动刷新按钮，不支持的上游显示"上游不支持查询"。
- **参考应用 — 消息多版本**：v1.4.0 的分支机制即多版本（重发/编辑/重新生成产生版本快照，锚点消息 ‹ › 切换），本轮修复其失效根因并**全部落库持久化**（编辑重发的归档此前仅内存级，重启即丢），切换器改为"版本 x/y"明确语义。
- 未做（下轮候选）：参考应用 MCP 支持、JS 工具包、语音双向；网关余额的 OpenAI 官方新端点。
- 测试：后端新增 2 条 tar 链接修复回归，**9/9** 通过；前端 **26/26** 通过。
- **构建注意**：compileSdk 37 需 `platforms;android-37.0`（sdkmanager 安装，AGP 9 自动解析）；minSdk 26→**33**。

---

## 〇₄、v1.4.4 变更记录（三轮实测修复 12 项 + Anthropic 协议互译 + 模型组）

### 三轮实测反馈修复
| 反馈 | 修复 |
|---|---|
| 设置所有东西点不动 | 根因：patch 后 UI 刷新依赖 getConfig() 网络往返，后端未连时该调用抛异常 → 无 setState。改 patch() 立即乐观刷新 |
| 设置选项"还是按钮不像 tab" | `_chips` 重做成**真 tab 栏**：整行底部贯穿分割线、选中项文字高亮 + 底部 2.5px 指示条（参考应用 顶栏 tab 同款观感） |
| toast 还是太短 | 默认 6s→8s、错误 10s→15s；支持滑动关闭 + 点按关闭 |
| OOBE 相机点授权无反应 | `isPermanentlyDenied` 时不再静默——引导直达应用设置页手动开启 |
| 悬浮窗授权返回不立即显示完成 | OOBE 挂 WidgetsBindingObserver，resumed 时自动刷新全部权限状态 |
| Shizuku/Dhizuku 要弹对方授权窗 | 接入官方 SDK（dev.rikka.shizuku:api 13.1.5 + dev.kdrag0n.dhizuku:api 3.0）+ Manifest provider + `Shizuku.requestPermission`——server 运行时直接弹"是否允许 xxx 使用 Shizuku" |
| OOBE 断点续传 | 每步进入写 `oobe_progress`，中途关闭下次从断开步骤继续；完成时清档 |
| OOBE 某步未完成下一步置灰 | 每步 `_canProceed` 判定：权限全授/模式 ✓/终端 ✓/电池豁免/APIKey 保存 ✓；置灰时显示条件 + 「跳过此步 →」逃生口 |
| 配置终端没有下载按钮 | 显式「下载并安装 Ubuntu rootfs」按钮 + 进度条 + 失败原因持久显示 |
| OOBE 完成后还要手动开局域网广播 | `_finish()` 自动 `patchConfig({'server': {'broadcast_lan': true}})` |
| 网关提供商没加号 | 根因：空态页只有"点击上方"文案而上方没有按钮——空态页补居中新建按钮 + AppBar 提供商 tab 常驻「+」 |
| （确认）进入应用重连已修好 | — |

### 大工程续作
- **网关 — Anthropic 协议互译**：新增 `lib/gateway.dart` 对外 `/v1/*` 端点（此前 agn-server 根本没有对外网关 API）——`POST /v1/chat/completions`（OpenAI 兼容转发，SSE 流式透传）、`POST /v1/messages`（Anthropic Messages ↔ OpenAI 完整互译：system 提取、text/image/tool_use/tool_result blocks、SSE 事件流转换 message_start/content_block_delta/message_delta/message_stop）、`GET /v1/models`（含模型组条目）。路由走排序键策略引擎，失败分类冷却 + 换 Key 重试。已重编 AOT 并冒烟（/v1/models 标准 JSON、无 Key 时规范 503 错误）。
- **网关 — 模型组管理**：`config.gateway.groups`（组名 → 成员模型列表），请求组名时组内游标轮换（负载分散）；网关设置 tab 新增"模型组"卡（新建/编辑/删除，从模型目录勾选成员）+ "对外 API"说明卡。
- **策略引擎共享化**：`lib/strategy.dart`（排序键评分/冷却分类/到期恢复），gateway.dart 与 llm.dart 同源。
- 测试：后端新增 4 条网关回归（冷却分类/排序轮换/Anthropic→OpenAI/OpenAI→Anthropic），**7/7** 通过；前端 **26/26** 通过（OOBE 测试改用「跳过此步」适配置灰逻辑）。
- **构建注意**：minSdk 24→**26**（Dhizuku API 要求；Android 8.0+）；依赖 `io.github.iamr0s:Dhizuku-API:2.5.4`（2.6.0 要求 compileSdk 37 故未采用）。Shizuku/Dhizuku 弹窗需对方 server 已运行——未运行时 OOBE 给出引导文案。

---

## 〇₃、v1.4.2/v1.4.3 变更记录（二轮实测修复 9 项 + 网关完整策略引擎 + 工具执行确认门控）

### 二轮验收修复（9 项）

| # | 反馈 | 修复 |
|---|---|---|
| 1 | 颜色等选项"点不动，只能打字" | `_chips` 全面重写为 **参考应用 式顶栏横滚按钮条**（选中填充高亮、大命中区），删除 SegmentedButton/下拉两种旧形态；主题色按钮带色块圆点 |
| 2 | toast 太短看不见 | 默认 3.5s→**6s**；错误类 `error:true` **10s**；rootfs 安装失败原因**持久显示**（终端页红框 SelectableText，可长按复制） |
| 3 | 进 app 弹"重连中"约 4 秒 | 根因=boot 串行等 6 路数据同步 + 配置拉取完成才放行。改为：**本地直读 agn_data.json 配置（毫秒级）→ 后端启动 → 立即放行主界面**，全量同步/配置拉取转后台 |
| 4 | 后端已连接横幅贴边 | 左右留白 12px |
| 5 | 新建工作区不输名字 / 只能建一个 | 新建弹**命名对话框**（非法字符/重名校验）；**多工作区**：绑定列表 binds 持久化 + AppBar 切换按钮（列表/新建/导入/长按删除/点击切换），解绑当前自动切下一个 |
| 6 | rootfs 下载慢 + 安装失败看不见原因 | **四镜像自动回退**（清华→中科大→阿里→官方）+ gzip 头完整性校验 + 镜像切换实时提示 + 失败原因持久红框 |
| 7 | 停止后 1-2 秒消息整条被吞 | 三层根因修复：① 用户消息改在**请求开始即落库**（幂等 appendUserTurn），取消/失败永不丢用户消息；② 取消 done 只发**一次**且带 cancelled（旧发两个 → toast 提示两遍）；③ partial **跨轮累积**（多轮工具调用取消时前轮文本不丢）+ 已执行工具一并落库。新增 e2e 回归用例 |
| 8 | 顶栏钥匙还要点两次 | 直接 push 完整网关控制台（三 tab 底部导航） |
| 9 | 侧滑栏长按菜单不跟手 | 菜单出现在**手指按下位置**（屏幕边界自动翻转），不再固定右侧 |

### v1.4.3：网关完整策略引擎（移植 sakura strategy.rs/state.rs/stats.rs）

| 能力 | 说明 |
|---|---|
| **排序键策略** | `config.gateway.strategy.sort`（≤3 个，顺序即优先级）：A 成功率 / B rpm 余量 / C tpm 余量 / D 首字延迟 / K 综合可用度（平滑成功率×容量余量）；游标轮换（路由成功 +1）+ 稳定排序；空排序=旧轮换行为兼容。网关设置 tab 可视化点选 |
| **冷却分类**（mark_cooldown/mark_rate_limited/mark_invalid） | 401/403/鉴权错误→**invalid 30 分钟隔离**；429→Retry-After 头→per-key cdDur→全局默认，body 含 quota/余额耗尽→invalid；408/5xx/网络错误→**5s 短冷却**；invalid 同样到期自动恢复 |
| **换 Key 轮换统计** | `stats.rotations`（按提供商）——客户端无感的上游失败次数 |
| **小时桶统计** | `stats.hourly`（s/f/t，24 滑动桶自动 prune） |
| **手动解除冷却** | Key 卡片「解除冷却」按钮 + DELETE /api/keys/<kid>/cooldown |
| **路由 dry-run** | POST /api/gateway/dry-run：按策略引擎完整走一遍候选构建（不真实请求、不外泄 Key） |

### v1.4.3：工具执行确认门控（移植 operit ToolPermissionSystem）

- **写操作/危险工具执行前弹窗确认**：terminal/execute_shell、write_file/delete_file/move_file/mkdir/zip 等、open_app/press_key/input_text/tap/swipe 设备操控、notify
- 弹窗三选项：**允许（仅本次）/ 本会话总是允许 / 拒绝**（拒绝结果回灌给模型，60s 无操作默认拒绝；后端 bridge 超时对此类弹窗放宽到 70s）
- 设置 → Agent → **工具执行确认** 开关（agent.tool_confirm，默认开）
- 复用 WS bridge 机制（tool_confirm 事件 → 前端浮层 → bridge_result 回传）

**测试**：后端 3/3 + 前端 26/26（新增「停止生成保留部分内容」P0 回归）全部通过；analyze 0 error 0 warning。**版本**：`1.4.3+11`。

---

## 〇₂、v1.4.1 变更记录（实测验收修复批：P0 缺陷 × 4 + UI 交互 9 项）

### P0（严重 / 数据安全）

| # | 缺陷 | 根因与修复 | 位置 |
|---|---|---|---|
| 1 | **后端开关不可恢复**：关闭「App 自带后端」再打开，11828 永不可达，仅重启恢复（已致真实用户清数据） | 就绪判定原来只看 `_remoteBase` 残留地址（关闭开关不清空）→ 改为以 **`AgnServer.running`** 为唯一判据 + 12s 启动保险（防卡死）+ `/health` 探测确认；设置页后端条目加三态行：启动中（转圈）/ 失败（重试按钮）/ 已连接（显示地址） | `agn_api.dart`（applyServerConfig 重写）、`settings_screen.dart` |
| 2 | **停止生成后再发送全部执行为取消** | 后端 `__last__` 全局取消毒药：cancel 无 conversation_id 时置 `_cancelByConv['__last__']=true` 永不清除 → `_isCancelled` 对所有无标志会话恒 true。**删除该机制**：取消必须携带 conversation_id，只取消对应会话；前端 `cancelGeneration` 同步带会话 id。e2e 新增回归用例（停止→再发送必须正常出字） | `agn-server/lib/chat.dart`、`agn_api.dart` |
| 3 | **网关上游失败 `type '_Map<dynamic, dynamic>' is not a subtype of Map<String, dynamic>`** | `defaultConfig()` 内层嵌套字面量在 dynamic 上下文推断为 `Map<String, Object>`，`const {}` 为 `Map<dynamic,dynamic>`——全新安装（未走 JSON round-trip）首次聊天 `as` 必崩。全量安全化：`_cfgMap()` helper 统一转换（llm/api/store 四处 as 全替换）、内层字面量显式 `<String, dynamic>{}`、`gatewayConfig` getter 加非 Map 分支。新增全新安装 cast 回归测试 3 条 | `agn-server` 全部 lib 文件 + `test/cast_regression_test.dart` |
| 4 | **Key 冷却显示 10 亿秒** | `coolUntil - nowMs ~/ 1000` 运算符优先级：`~/` 先算（毫秒时间戳 − 秒级时间戳 ≈ 1.79 万亿当秒显示）→ 先 `~/ 1000` 再相减 | `agn_models.dart` |

### UI 交互修复（验收报告逐条）

| # | 验收问题 | 修复 | 位置 |
|---|---|---|---|
| 5 | 设置页未 tab 化 | 三 tab（通用 / Agent / 其他）+ 连接横幅常驻；分组：通用=语言/主题/角色卡/Waifu/数据/后端；Agent=API Keys/模型/上下文/提示词/记忆库/Skills/终端；其他=调试器/WebUI/Token统计/关于 | `settings_screen.dart` |
| 6 | API Keys 需二次点击进完整页 | Agent tab「API Keys（网关）」tile **直达**网关控制台（底部导航三 tab），中间页 `_ApiKeysSettingsPage` 删除 | `settings_screen.dart` |
| 7 | 侧滑栏调试器按钮进错页 | drawer push 的是旧 `DebuggerScreen`（工具页遗留）→ 改 `DebugScreen`（四 tab：权限/调试/电池优化/终端）；旧类删除 | `main_screen.dart`、`tools_screens.dart` |
| 8 | 聊天框工作区/终端按钮冗余 | 输入区第二行两个按钮删除（顶栏入口保留） | `main_screen.dart` |
| 9 | 远程后端文案缺地址 | 显示 `远程后端 <host>:<port>`；未配置时显示「（未配置地址）」 | `settings_screen.dart` |
| 10 | 数字输入无范围校验（压缩阈值可填 10%） | `_NumField` 即时校验：onChanged 红字提示 + 失焦/提交超范围自动修正并提示（压缩阈值 50~95 等全部数字项生效） | `settings_screen.dart` |
| 11 | Skills 仅文案未视觉置灰 | `_tile` 加 `disabled` 参数：整卡降透明度 + 禁用点击 + 点击 toast「暂未开放」 | `settings_screen.dart` |
| 12 | `/v1/models` 等未知路由 404 返回纯文本 | 404 fallback 改 JSON：`{"error":{"code":"not_found","path":"..."}}` | `agn-server/lib/bootstrap.dart` |
| 13 | IP 限流不可见 | API Key 板限流横幅下新增各被限流提供商明细行（名称 + 剩余秒实时递减） | `api_keys_screen.dart` |

### 构建后测试暴露并修复（2 个真实缺陷）

| 问题 | 根因与修复 |
|---|---|
| 网关设置 tab 底部（导入导出/回收站）不可达 | `GatewaySettingsContent` 内部 ListView 为 `shrinkWrap + NeverScrollable`（原设计嵌在已删除的设置中间页滚动容器里），并入 IndexedStack 后外层无滚动 → 补 `SingleChildScrollView` |
| 提供商 tab 可能锁死「暂无提供商」 | IndexedStack 常驻构建（设置 tab 并入后），首帧时远程提供商未同步、空列表不重建 → `_ProvidersTab` 与 ApiKeysBoard 对齐：initState 拉取 `syncGateway` 后刷新 |

**测试**：前端 25 条 e2e（含「停止→再发送」P0 回归、设置/网关三 tab 结构、直达网关页断言）+ 后端 3 条 cast 回归全部通过；`flutter analyze` / `dart analyze` 0 error 0 warning。
**版本**：`1.4.1+9`（versionCode 顺延，覆盖安装正常升级）。

---

## 〇、v1.4.0 变更记录（24 项需求批：OOBE 重做 · 真分支 · 注入链 · 网关对齐樱花）

### 启动与基础

| # | 变更 | 位置 |
|---|---|---|
| 1 | **启动重连提速**：后端就绪（boot 完成或 30s 兜底）前挂 SplashGate 启动页，不再进主界面看「重连中」2 秒；boot 完成即自动连上 | `main.dart`（_SplashGate） |
| 2 | **停止生成保留内容（根治）**：取消标志改按会话 id 关联（旧按 WS 连接 Expando，心跳重连即丢）；SSE 循环 400ms 轮询取消并 detachSocket；前端 1.2s 兜底重取 | `llm.dart`、`chat.dart`、`main_screen.dart` |
| 3 | **思考深度 6 档**：off/low/medium/high/xhigh/max（Ultra 更名 max）；off 时思考按钮灭态；off 不下发 reasoning_effort | `main_screen.dart`（_EffortPanel） |
| 4 | **后端去内置**：seed 清空 providers/models，全部用户自加；默认角色卡仅 `default`（无头像全空字段） | `store.dart` |
| 5 | **后端开关真实启停**：设置→后端 开关 = stop/重启内嵌服务（秒点开启不再报「后端未连接」）；**广播端口可配置**（server.broadcast_port，改动自动重启生效） | `agn_api.dart`、`settings_screen.dart` |

### 聊天体验

| # | 变更 | 位置 |
|---|---|---|
| 6 | **重发=真分支**：重发/编辑/重新生成 → 该消息之后的内容归档为 branchSnapshots 挂锚点消息（持久化），主分支重新生成；消息下 ‹ i/n › 切换分支（1=归档分支，0=主分支） | `agn_models.dart`、`api.dart`、`main_screen.dart` |
| 7 | **工具卡片插入调用时位置**：tool_call/result 事件带 `at`（当前已生成文本长度），前端按 at 拆段插卡（非消息末尾）；卡片可折叠（输出 4 行预览）；落库消息带 at | `llm.dart`、`main_screen.dart`、`agn_models.dart` |
| 8 | **侧滑栏长按对话**：showMenu 右键样式（归档 / 分支复制 / 删除+AlertDialog 确认），非底部弹出；抽屉列表过滤归档组 | `main_screen.dart` |
| 9 | **终端按钮联动**：终端未配置时按钮置灰 + AI 侧 terminal 工具前置校验；工作区未绑定时 AI 不可调用工作区工具 | `main_screen.dart`、`llm.dart` |
| 10 | **工作区绑定/解绑/文件管理器**：未绑定→「新建工作区」（内部 dataDir 或外部自选路径，可新建文件夹）/「导入现有」；已绑定→文件管理器（.. 不越过根 + 新建/重命名/删除/预览 + 右上解绑确认）；输入框左侧文件夹按钮显示绑定名 | `workspace_screen.dart`（重写）、`main_screen.dart` |

### 网关对齐

| # | 变更 | 位置 |
|---|---|---|
| 11 | **IP 限流自动检测**：3 秒窗内两把不同 Key 先后 429 → 判定按 IP 限流，全提供商 Key 同步冷却；GET /gateway 带 ip_limited；恢复自动解锁 | `llm.dart`、`store.dart`、`agn_api.dart` |
| 12 | **API Key 板精简**：删除每 Key「状态」「智能冷却」行；失败消息完整显示（SelectableText 不截断）；冷却带剩余秒数倒计时（每秒刷新，归零自动重取恢复）；顶部 IP 限流横幅 | `api_keys_screen.dart` |
| 13 | **导航收敛**：设置 API Keys 页只留「打开网关控制台」→ 底部导航 2 tab（API Key/提供商），模型 tab 移除并入「模型设置」；Key 失败消息全量透传 | `settings_screen.dart`、`gateway_screen.dart` |
| 14 | **导入网关原格式**：gateway.json（providers[].base_url/keys[].key/models[]）自动识别并归一化导入（提供商/Key/模型/冷却参数） | `agn_api.dart`（_normalizeAgConfig） |

### OOBE 与调试器

| # | 变更 | 位置 |
|---|---|---|
| 15 | **OOBE 七步重做**：欢迎→基础权限（通知/存储/相机/悬浮窗逐项授权）→工作模式（Normal/Shizuku/Dhizuku + DeviceOwner/ROOT 分段，选择即自动调起授权）→配置终端（内置 Ubuntu 下载进度/Termux）→电池优化+自启动→APIKey（base/keys 多行/自动拉模型/识图标注/rpm/tpm）→完成 | `oobe_screen.dart`（重写 728 行） |
| 16 | **调试器页对齐**：Device Owner 一键激活（Root/Shizuku 执行 dpm set-device-owner，失败回退 adb 指引）；rootfs 链接统一 24.04.3（24.04.2 已被 Ubuntu 官方下架） | `debug_screen.dart` |

### 设置页大改

| # | 变更 | 位置 |
|---|---|---|
| 17 | **主题系统**：AppC/AgC 语义色层（60+ 硬编码色收口，12 文件批量替换），浅色完整配色/OLED 纯黑/主题色（+樱粉）全 app 即时生效 | `agn_theme.dart`（重写） |
| 18 | **分段控件**：≤4 项选择全改 SegmentedButton（选项1|选项2|选项3），>4 项自动下拉；**数字输入全改输入框**（_sliderNum 内部重写为 _NumField，11 处调用自动生效） | `settings_screen.dart` |
| 19 | **每模型上下文**：全局上下文长度滑条移除；模型目录卡片内逐模型 ctx 输入框；**压缩阈值改百分比 50%~95%**（auto_compress.threshold_pct，按模型 ctx×pct） | `settings_screen.dart`、`llm.dart` |
| 20 | **提示词注入链**：设置→提示词：UA→工具→系统→角色卡→人设→手动注入 六段开关（可配置项给输入框）+ rikkahub 同款 11 变量说明 + 手动注入分类管理（类名+内容增删改启停） | `settings_screen.dart`、`agn_api.dart`、`llm.dart`（buildSystem/resolveVars） |
| 21 | **工具全集（operit 移植）**：文件系统 17 个（含 grep/find/zip）、桥接 12 个（设备信息/电池/剪贴板/通知/按键/触屏）、calculate 递归解析器、http_request、记忆 5、角色卡 4、会话 6 等 ~45 个工具声明 | `llm.dart`（_toolSchemas/_runTool） |
| 22 | **角色卡 operit 全字段**：角色设定/开场白/附加信息/高级自定义提示词/标记/标签 全屏编辑页；default 卡无头像 | `tools_screens.dart`、`store.dart`、`api.dart` |
| 23 | **数据导出去 GPT**：ChatGPT 兼容格式移除（导出/导入均仅 AGN 格式） | `settings_screen.dart` |
| 24 | **语言可点 / Skills 置灰**：语言页改分段控件真实切换 MaterialApp locale（flutter_localizations）；Skills/插件页整体置灰不可操作 | `settings_screen.dart`、`main.dart` |

### 已修真 bug（测试暴露）

| 问题 | 根因与修复 |
|---|---|
| OOBE 第二组模式分段控件崩溃 | selected 空集合触发 SegmentedButton 断言 → `emptySelectionAllowed: true`（五模式分两组必有一组空选中，真机必崩级） |
| 工作区页 _ConstMap 强转崩溃 | `(x ?? const {}) as Map<String,dynamic>` 运行时 _TypeError → Map.from |
| 网关底部导航越界 | 删模型 tab 后 destinations 循环仍 `< 3` → 按 _tabLabels.length |
| 空模型目录 SegmentedButton 断言 | _chips 空列表兜底返回提示文本 |
| 设置 locale 后 MaterialApp 缺 delegates | 补 flutter_localizations 三 delegate（真机英文切换必崩级） |
| OOBE 权限查询插件缺失崩页 | _refreshPerms try/catch 降级 |

**测试**：23 条 e2e（含真后端链路）+ 1 条 boot 全部通过；测试基建同步 v1.4.0（空 seed 自建 商汤提供商/Key/gpt-5.2 模型）。

## 〇₁、v1.2.0 变更记录（架构级：移除全部本地模拟）

**核心原则：界面不再有"假数据兜底"。** 后端没连接 → 功能直接报错并显示"后端未连接"横幅；
自带后端打开 → 进程内启动真实 agn-server，一切功能真实可用（聊天/终端/工作区/记忆/Key 池）。

| # | 变更 | 位置 |
|---|---|---|
| 1 | **前端移除全部本地模拟**：AgnApi 删除 MockWsChannel/mockReply/内存 store/demoSeed 等，全部方法只走真实后端；未连接抛 `BackendNotConnected` | `agn_api.dart`（2180→1140 行） |
| 2 | **后端移除演示流回退**：无可用 Key/上游全失败 → WS error 事件（"未配置可用 Key…请到 API Key 页添加"），不再返回编造回复 | `agn-server/lib/llm.dart`、`store.dart` |
| 3 | **模型可自建/删除**：后端新增 `POST /api/models`、`DELETE /api/models/<id>`；网关「模型」tab 加"添加模型"入口与卡片删除（此前只有种子默认模型，无法添加） | `agn-server/lib/api.dart`、`gateway_screen.dart` |
| 4 | **连接状态可见化**：设置页顶部后端连接横幅（真实 ping）；聊天页离线横幅显示内嵌启动失败原因；终端/工作区未连接时显示明确错误 | `settings_screen.dart`、`main_screen.dart`、`terminal_screen.dart`、`workspace_screen.dart` |
| 5 | **测试全部真实化**：23 条用例改为真 agn-server（进程内启动）+ 假 OpenAI SSE 上游，聊天链路=前端→后端→上游全真实；`LiveTestWidgetsFlutterBinding`（FakeAsync 假微任务永不 flush，真实 IO 无法推进）；HttpOverrides runZoned 逃逸 flutter_test 的 HttpClient 拦截 | `test/`、`llm.dart`、`agn_api.dart` |
| 6 | **真实 bug 修复**：WS 重连复用已关闭 channel（"Stream already listened"）；dispose 窗口 defunct setState（订阅未取消）；loadDraft 缓存位导致二次进入不恢复草稿 | `agn_api.dart`、`main_screen.dart` |
| 7 | **修复启动卡灰屏**：内嵌后端与配置拉取原被 await 在 `runApp` 之前（无超时），一旦启动慢/挂起首帧永不出现。改为 runApp 后后台拉起并全部加超时（15s/10s） | `main.dart` |
| 8 | **工具调用打通**：后端新增 OpenAI function calling 支持（请求带 tools、解析 `delta.tool_calls` 增量、沙箱内执行 terminal/list_dir/read_file/write_file、结果回灌上游再生成最终回答，最多 4 轮）；done 事件带真实 tool_calls | `agn-server/lib/llm.dart` |
| 9 | 保留自 v1.1.1 的修复：tok/s 墙钟精度、file_picker 13.x、网关导入 UTF-8 等 | 见交接历史 |

### v1.3.0（新功能：调试器页面）

设置 → 其他 → **调试器**，四个 tab：

| Tab | 内容 |
|---|---|
| 权限 | 存储（所有文件）/ 悬浮窗 / 位置 / 相机 / 麦克风 / 通知：逐项状态（✓/✕）与一键申请（悬浮窗跳系统设置，其余 permission_handler） |
| 调试 | 调试器等级下拉：**Normal**（✓ 无需操作）/ **Shizuku**（三态：已连接✓（binder 探测）/ 未授权⚠️ / 未安装✕ + 授权/安装按钮）/ **Dhizuku/Owner**（Shizuku 同款三态 + Device Owner 三态 + 申请为所有者（弹窗给 adb 命令与结果）；Dhizuku 与 Owner 任一完全授权即隐藏另一个）/ **ROOT**（Magisk类/KernelSU类/APatch类 三态 + 授权按钮（触发管理器授权弹窗）） |
| 电池优化 | 自启动（小米/华为/OPPO/vivo/三星/一加 自启动页逐个适配，失败回退应用详情）/ 无限制电池用量（PowerManager 检测 + 系统豁免弹窗） |
| 终端 | 终端选项下拉：**Termux**（安装检测 + 连接（官方 RUN_COMMAND 协议）+ 保活显示）/ **内置 Ubuntu 终端**（未安装✕ + 下载并安装按钮：后端 /api/tools/install-rootfs 下载 Ubuntu base rootfs 并 tar 解压，带进度条） |

**工具调用联动**：聊天请求携带调试器等级 → 后端 terminal 工具按等级执行：
`root` → `su -c`（真实提权，触发管理器授权）；`shizuku/dhizuku` → 服务端进程拿不到 binder，如实降级普通权限并在结果附注（不假装提权）。

原生通道 `agn/system`（MainActivity.kt）：包检测/打开三方 App/Root 检测（su+管理器包名）/Device Owner/Shizuku server binder 探测/悬浮窗/电池豁免/自启动厂商适配/Termux RUN_COMMAND。已随 v1.3.0 APK 编译通过。

### v1.2.5（回归修复批：会话与工具卡片）

| 问题 | 根因与修复 |
|---|---|
| 工具调用方框生成完成后被吞掉 | 两层根因：① 前端 `_convFromRemote` 漏映射 `tool_calls` 字段 → 重取会话时丢弃；② **后端会话 id 为空**（`appendExchange` 在 convId 为空时把自动生成的 id 覆盖成 ''）→ `GET /api/conversations/<空>` 恒 404 → done 后重取必然失败。后端已在 done 事件回传真实 conversation_id，前端用它刷新 |
| （同链路）ToolCall 字段不匹配 | 落库字段为 `output`，模型只读 `result` → 兼容两者 |

### v1.2.4（回归修复批：3 项）

| 问题 | 根因与修复 |
|---|---|
| 最近图片点击仍不能添加 | 三层根因：① `onPicked` 为同步签名，`_attachPickedFile` 的任何异常（Isolate 读取/上传）变成无人 await 的 Future 被静默吞掉 → 改异步签名并 await，错误必提示；② 部分 ROM `asset.file` 返回 `content://` URI，File API 读不了 → 统一走 `originBytes` 落临时文件；③ Isolate 读取失败自动回退主线程重试 |
| 启动仍提示"重连中" | `backendReady` 在 MainScreen 挂载前就已置 true——ValueNotifier 只在**变化**时通知，挂载后注册的 listener 永远收不到 → 挂载后立即补查当前值 |
| 模型名含斜杠删不掉且误报"后端未连接" | id 如 `deepseek-ai/DeepSeek-V3` 未编码，URL 被拆段 404 → 前端 `Uri.encodeComponent` + 后端补 `Uri.decodeComponent`（shelf_router 1.1.5 不解码参数，已实测 add/patch/delete 全通）；误导文案一并修正 |

### v1.2.3（交互修复批：7 项）

| 问题 | 修复 |
|---|---|
| 重启后一直"重连中"，需手动点重试 | 内嵌后端后台拉起完成即通知 UI 自动重连（backendReady） |
| 停止生成不保留已生成内容 | 后端取消时把**部分内容照常落库**并推给前端 |
| 重发不是分支而是直接追加 | 重新生成 = 旧回复保留为分支，消息头部 **‹ 2/2 ›** 左右切换查看 |
| 编辑只是载入输入框 | 编辑 = **弹窗修改** → 删除该消息及其后所有 → 重发修正文字（原附件随消息重传） |
| 附件/最近图片/文件选择无反应 | 选择与读取失败**明确提示**（不再静默吞）；Isolate 读取失败回退主线程；onlyAll 相册空结果回退 |
| 两个 toast 叠加致不消失/过短 | 退出动画中的气泡不可复用（修永不关闭）；复用时正确重置计时 |
| 工具调用无专属卡片不显示 | 生成中实时渲染**专属圆角卡片**（含结果）；done 后 tool_calls（含 output）随消息落库显示 |

### v1.2.2（真机反馈修复批：12 项）

| 问题 | 修复 |
|---|---|
| 默认（仅本机）模式连接失败，改广播才可连 | 内嵌后端回环绑定失败**自动回退监听所有网卡** |
| 设置改了没反应且无提示 | patchConfig 返回真实结果，失败时提示「设置保存失败」 |
| 设置里没有添加模型入口 | 设置 → API Keys → **添加模型**（直达网关模型 tab） |
| 收起输入法后点其他按钮仍弹键盘 | 顶栏/抽屉等操作先强制失焦 |
| 侧滑栏滑不出来 | 空白点击层从 translucent 改 deferToChild，不再吞边缘手势 |
| toast 只显示约 1 秒 | 新提示**复用同一气泡**（更新文案+重新计时），默认 3.5s |
| 无 Key 时模型轮廓显示黄色 | 空池 → 无颜色（黄=冷却语义不再误用） |
| 搜索开关弹提示 | 移除（状态由图标高亮表达） |
| 推理等级滑块 4 档与设置 6 档不一致 | 统一 4 档（low/medium/high/Ultra），修初始档错位 |
| 最近图片不是真正的最近 | 相册列表强制按**创建时间倒序** + onlyAll 聚合相册 |
| 上传大附件卡死约 4 秒 | 文件读取移入后台 Isolate |
| 附件移除叉太小 | 点击区扩大 + 图标加大 |

### 生成状态机（新）
- 发送后立刻显示**助手头像+名字**的待回复气泡；输入框上方状态条转圈：
  「正在连接...」→「正在接收回复」→（总结时）「正在生成总结...」
- Key 冷却轮换：黄字 **重试中…[i/n]（已试 x/y 个 Key）**；网络重试：红字 **重试中[i/5]**（后端真实推送重试进度）
- 出错：消息下方**红色全宽框**「消息生成失败 ✕ + 具体原因」，点 ✕ 或下次发送自动隐藏

### v1.2.1（相对 v1.2.0）

- 修**启动卡灰屏**（内嵌后端不再阻塞首帧，全部加超时）
- 打通**工具调用**（OpenAI function calling 全链路）
- 新增本地假上游 `tools/fake_provider.dart`
- 版本号同步：`versionCode=2 / versionName=1.2.1`（v1.2.0 的 versionCode 也是 1，覆盖安装会被视为同版本，故必须 bump）

### 本地冒烟（无真实 Key 也能验证全链路）

```bash
# 1) PC 上起本地假上游（内置 5 个受信任 Key，支持流式 + 工具调用）
dart run tools/fake_provider.dart 8888

# 2) App（或独立 agn-server）里添加提供商「本地假上游」
#    base = http://<PC 局域网IP>:8888/v1   （手机不能填 127.0.0.1）
#    再添加 Key：sk-fake-0001 … sk-fake-0005（任意几个即可）
#    并添加模型 fake-gpt（提供商选「本地假上游」）

# 3) 发消息「帮我看看工作区目录里有什么文件」→ 期望事件序列：
#    status → tool_call(terminal ls -la) → tool_result(真实 shell 输出)
#    → status → text_chunk* → done(带 tool_calls)
#    发普通消息 → 纯流式回复（可观察 5 个 Key 轮换）
```

---

## 一、包内清单

```
AGN-Studios-Handoff/
├── AGN-交接说明.md              ← 本文件（先读这个）
├── AGN-下一步规划-深度思考与Todolist.md ← 差距报告深度评估 + 分期路线（v1.4.20 新增）
├── AGN-AI自动测试提示词.md       ← 交给 AI 即可自动跑分层测试（v1.4.16 新增）
├── AGN-Mock服务端-使用说明.md    ← 本地伪造服务端使用说明（v1.4.22 期新增）
├── tools/agn_gitlab_push.py     ← GitLab 自动推送脚本（v1.4.21 新增，每版交付自动执行）
├── tools/agn_mock_server.py     ← 本地 Mock 伪造服务端（v1.4.22 期新增，22 条自测全通过）
├── agn-shell-v1.4.23.apk        ← 可直接安装的成品 APK（含内嵌后端）【当前版本】
├── AGN-source-v1.4.23.zip       ← 前后端完整源码（Flutter App + Dart/shelf 后端）【当前版本】
├── agn-shell-v1.4.22.apk … v1.1.0.apk  ← 历史版本 APK 存档
├── AGN-source-v1.4.22.zip       ← 上一版完整源码存档
├── agn-server                   ← 服务端 AOT 二进制（linux-x64，免依赖运行，v1.4.23）
├── agn-shell-v1.4.21.apk … agn-shell-v1.1.0.apk  ← 19 个历史版本 APK 存档
├── AGN-source-v1.4.21.zip       ← 上一版完整源码存档
├── agn-shell-source.zip         ← 早期 App 分包源码存档
├── agn-server-source.zip        ← 早期服务端分包源码存档
├── src/                         ← 可构建源码工作副本（保持 agn-shell/agn-shell 与
│                                  agn-server/agn-server 双层路径依赖，见「构建方法」）
├── data/                        ← 服务端数据目录（agn_data.json）
└── 参考源码/                     ← 开发期间参照的上游项目（完整含 .git）
    ├── operit-source.zip    ← 参考应用（设置结构/角色卡/调试器/工具确认门控的参照）
    ├── rikkahub-source.zip  ← rikkahub tag 2.5.6（聊天气泡/消息交互/品牌图标的参照，注意是旧版而非最新）
    ├── sakura-source.zip    ← 网关（网关控制台/策略引擎的参照）
    └── dsh-source.zip       ← dsh-effort-slider（推理等级面板的参照）
```

### 参考源码说明

开发期间 UI/交互大量对照以上上游实现（v1.1.0 说明中各功能均有标注）：
- **参考应用**：设置页三组结构、每个设置项的子设置、角色卡管理页、调试器权限页、记忆库。
- **rikkahub (tag 2.5.6)**：聊天气泡样式、头像/模型名布局、折叠与右键菜单交互参考。
  ⚠️ 必须使用 2.5.6 旧版——最新版删除了部分相关实现。
- **网关**：API Key 页卡片布局、控制台底部导航结构、Key 状态语义（可用/冷却/异常）。
- **dsh-effort-slider**：推理等级能量滑条（档位/闪电模式/tok/s 读数，无玻璃特效）。

## 二、项目概况

**AGN Studios** 是一个自给自足的 AI 助手 Android 应用：
Flutter 前端 + 进程内嵌真实后端（agn-server，Dart/shelf），单 APK 即为完整可用应用。

### 架构

```
┌─────────────────── Android App (com.zaxver.agn_app) ───────────────────┐
│  Flutter UI（lib/screens/*）                                            │
│      │ REST /api/* + WS /ws（127.0.0.1:11828 回环）                     │
│  agn-server 内嵌（lib/bootstrap.dart 自举）                              │
│      ├─ Store   JSON 持久化（文档目录 agn-data/agn_data.json）           │
│      ├─ Api     全部 REST 端点（会话/配置/Key池/提供商/模型/角色卡/       │
│      │           记忆/技能/统计/调试日志）                                │
│      ├─ Exec    真实终端（/system/bin/sh 沙箱执行）+ 工作区文件 CRUD      │
│      ├─ LLM     OpenAI 兼容 SSE 流式代理（Key 池路由/轮换/冷却标记）      │
│      └─ WebUI   内置迷你聊天页（浏览器访问 http://127.0.0.1:11828/）      │
└──────────────────────────────────────────────────────────────────────────┘
```

- **「App 自带后端」模式**（默认）：进程内启动真实服务，完全离线自给自足。
- **远程后端模式**：设置 → 后端 → 关闭自带后端、填外部设备 `host:port`，
  App 切换为连远端 agn-server（同协议）。

### 功能状态一览（v1.1.0 全部真实实现）

| 功能 | 实现方式 |
|---|---|
| 聊天 | WS 流式（status→text_chunk→done），thinking/usage 齐全 |
| LLM | Key 池按提供商路由轮换 → OpenAI 兼容 SSE；失败自动冷却+回退演示流 |
| 附件 | image_picker/file_picker 真选文件 → 上传 uploads/ → 文本注入上下文 / 图片走 vision base64 |
| 联网搜索 | 真实抓取 DuckDuckGo 前 5 条结果注入上下文 |
| 终端 | 真机 shell 真实执行（15s 超时，工作目录沙箱），多 Tab/双指缩放/快捷键 |
| 工作区 | 真实文件列表/预览/删除（防目录穿越） |
| 角色卡 | 参考应用 风格管理页，提示词注入到 system |
| 记忆库 | CRUD + 自动总结（token/条数阈值触发）真实落库 |
| 设置 | 主题色/纯黑/深浅模式/字体缩放（重启生效）、模型参数/上下文裁剪/总结阈值（实时生效） |
| 持久化 | 全部数据 JSON 落盘，重启恢复（含聊天草稿、常用语） |
| Key 池 | 状态染色卡片 + 比例条 + 回收站；失败自动冷却，恢复自动回可用 |

## 三、构建方法

### 1. App（需 Flutter 3.47.x + Android SDK 36）

```bash
unzip agn-shell-source.zip && cd agn-shell
export ANDROID_HOME=/path/to/android-sdk
flutter pub get
flutter build apk --release
# 产物：build/app/outputs/flutter-apk/app-release.apk
```

依赖注意：`pubspec.yaml` 中 `agn_server` 是 **path 依赖**（`path: ../../agn-server/agn-server`），
源码需保持 `agn-shell` 与 `agn-server` 目录同级（交接包已保证）。

⚠️ **maven.google.com 不可达的环境**（国内网络常见）：源码已把 `android/settings.gradle.kts`
与 `android/build.gradle.kts` 里的 `google()` 改为可达镜像
`maven { url = uri("https://dl.google.com/dl/android/maven2") }`（内容与 Google Maven 完全一致）。
网络通畅环境可改回 `google()`，效果相同。本次构建环境参考：Android SDK 36
（build-tools 36.0.0 / platform-tools 37），JDK 20 实测可构建。

### 2. 服务端（独立运行，可选）

```bash
unzip agn-server-source.zip && cd agn-server
dart pub get
dart run bin/server.dart 11828          # 源码运行
# 或直接用包内 AOT 二进制（linux-x64）：
AGN_DATA=./data ./agn-server 11828
```

其他平台（Android/macOS/Windows）用 `dart compile exe bin/server.dart` 自行编译。

## 四、使用要点

1. **加真实模型**：API Key 页 → 添加 Key（提供商选对应名称，粘贴真实 Key）。
   之后聊天即调用真实 LLM（OpenAI 兼容端点，含 reasoning/thinking 与 usage 统计）。
2. **局域网共享后端**：PC 上 `./agn-server 11828`，手机设置→后端→关「自带后端」→
   填 PC 的局域网 IP → 自动连接；手机也可做服务端（内嵌服务仅回环，需走远程模式互通）。
3. **WebUI**：浏览器开 `http://<后端IP>:11828/` 直接聊天。
4. **数据位置**：App 内嵌数据在 `应用私有目录/files/agn-data/`（含 workspace/ 工作区与 uploads/ 附件）。
5. **测试**：`flutter test`（27 条 e2e，全部打真实 agn-server + 假 OpenAI 上游，无本地模拟）；
   服务端 `cd agn-server && dart test`（24 条，含 v1.4.13 会话完整性回归 2 条、v1.4.15 禁用模型回归 1 条与
   v1.4.14 网关控制台新 UI / 移除项回归断言）。

## 五、已知限制 / 后续建议

- LLM 仅支持 OpenAI 兼容协议（`/chat/completions` SSE）；Anthropic 原生协议需在 `lib/llm.dart` 增加适配分支。
- 拍照功能依赖 image_picker 相机权限；部分 ROM 首次需手动授权。
- 内嵌 WebUI 为迷你版（单页聊天）；如需完整版可扩展 bootstrap 的静态托管（指向任意 web 目录）。
- 主题类设置（主题色/深浅模式/字体缩放）保存后重启生效；其余设置即时生效。
- 调试器页的权限开关为展示项（真实权限走系统设置）。

## 六、关键代码索引

| 路径 | 内容 |
|---|---|
| `agn-shell/lib/services/agn_api.dart` | AgnApi：Mock/远程双模 + 内嵌自举 + 全部数据方法 |
| `agn-shell/lib/services/agn_api.dart` (`MockWsChannel`) | 聊天协议桥（远程转发/本地模拟） |
| `agn-shell/lib/screens/main_screen.dart` | 主界面（输入盒/队列/推理面板/消息渲染/右键菜单） |
| `agn-shell/lib/screens/settings_screen.dart` | 设置（参考应用 三组结构，子设置项齐全） |
| `agn-server/lib/bootstrap.dart` | 服务启动（独立/内嵌共用）+ 内置 WebUI |
| `agn-server/lib/llm.dart` | LLM 代理（Key 路由/SSE 转换/搜索/附件/总结/裁剪） |
| `agn-server/lib/exec.dart` | 真实终端 + 文件系统 API |
| `agn-server/lib/store.dart` | 存储层（种子/持久化/统计） |

---
*构建环境参考：Flutter 3.47.8 / Dart 3.13.7 / AGP 9.1.0 / Gradle 9.3.1 / JDK 20 / Android SDK 36（build-tools 36.0.0）；`flutter analyze` / `dart analyze` 0 error / 0 warning（余 info 级提示）。v1.4.14 的 APK 与服务端 AOT 均在本环境由 `flutter build apk --release` 与 `dart compile exe bin/server.dart` 实际产出。*

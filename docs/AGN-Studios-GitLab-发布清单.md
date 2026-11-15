# AGN Studios — GitLab 发布清单

> 仓库：https://gitlab.com/tshe3806/agn-studios ｜ 项目显示名：**AGN-Studios** ｜ 项目 ID `87869674`
> 首次发布：2026-11-04 21:30 (GMT+8) ｜ **积压补推：2026-11-07 21:19** ｜ **v1.4.21 起每版自动推送（本版 1.4.27）**

## 一、代码提交

| 项目 | 结果 |
|---|---|
| main 分支 | 已同步 v1.4.27 源码（`agn-shell/` + `agn-server/` + **`agn-core/` Rust crate**）、`docs/` 全部文档与 `tools/` 脚本。精确 HEAD 以仓库为准——文档自身也会产生提交，不在本表写死 hash |
| v1.4.27 的 tag 基准 | 路线转向第 0 期源码提交（Rust 核心层 + 广播局域网 + WebUI v2 + 假 ✅ 清零），tag 与源码一致 |
| v1.4.13~v1.4.21 的 tag 基准 | `fca9368` — 首次同步（21:11），这 9 个 tag 均基于此提交 |
| v1.4.22 的 tag 基准 | `6d86f8d` — 该版真实源码提交，tag 与源码一致 |
| v1.4.23 的 tag 基准 | `ef067c1` — 本版真实源码提交（32 文件变更，第 2/3 期 11 项），tag 与源码一致 |
| v1.4.24 的 tag 基准 | `0e6c6eb` — 本版真实源码提交（28 文件变更，复比报告 P0 + P1 第一批），tag 与源码一致 |
| v1.4.25 的 tag 基准 | `34a7819` — 本版真实源码提交（41 文件变更，复比报告 P1 第二批 + P2），tag 与源码一致 |
| v1.4.26 的 tag 基准 | `f055176` — 本版真实源码提交（26 文件变更 / 5963 insertions / 11 deletions；§3 A 类散项收口），tag 与源码一致 |
| 上一 HEAD | `ba0f15d` — feat: 更新至 v1.4.12 最新源码（Flutter App + Dart/shelf 后端） |
| 历史 | 保留（父提交 `c63ca62`），旧 Rust 文件整体替换为最新源码 |
| 顶层结构 | `agn-shell/`、`agn-server/`、**`agn-core/`（v1.4.27 新增 Rust crate）**、`docs/`、`tools/`、`README.md`、`LICENSE`、`.gitignore` |
| 本次新增 | `tools/agn_gitlab_push.py`（自动发布脚本）、`docs/AGN-下一步规划-深度思考与Todolist.md`、`docs/AGN-AI自动测试提示词.md`、4 个后端回归测试文件、`android/key.properties.example`、全套模型图标资源 |
| 根 README | v1.4.24 重写为真实技术栈；v1.4.25 更新功能清单；v1.4.26 增补高级设置；**v1.4.27 改为真实「rust + flutter（方案 B）」技术栈，删除旧「不是 Rust/Cargo 项目」表述，新增 Rust 核心层 / 局域网发现 / WebUI v2 / 假 ✅ 清零说明** |

## 二、历史版本 Release（11 个，一版一 Release）

所有版本均附对应 APK，托管于本项目 GitLab 通用包仓库；登录 GitLab 后点击 Assets 下载。发布过程采用慢速节流（版本间隔 20s + 大文件上传间隔），全程约 46 分钟，未触发限流。

| 版本 | 发布页 | 安装包 | 大小 | 下载 |
|---|---|---|---|---|
| v1.1.0 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.1.0) | `agn-shell-v1.1.0.apk` | 53.7 MB | [下载](https://gitlab.com/tshe3806/agn-studios/-/package_files/384030356/download) |
| v1.2.0 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.2.0) | `agn-shell-v1.2.0.apk` | 55.1 MB | [下载](https://gitlab.com/tshe3806/agn-studios/-/package_files/384051313/download) |
| v1.3.0 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.3.0) | `agn-shell-v1.3.0.apk` | 55.5 MB | [下载](https://gitlab.com/tshe3806/agn-studios/-/package_files/384054879/download) |
| v1.4.0 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.0) | `agn-shell-v1.4.0.apk` | 57.9 MB | [下载](https://gitlab.com/tshe3806/agn-studios/-/package_files/384058364/download) |
| v1.4.1 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.1) | `agn-shell-v1.4.1.apk` | 57.9 MB | [下载](https://gitlab.com/tshe3806/agn-studios/-/package_files/384061291/download) |
| v1.4.7 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.7) | `agn-shell-v1.4.7.apk` | 59.1 MB | [下载](https://gitlab.com/tshe3806/agn-studios/-/package_files/384064903/download) |
| v1.4.8 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.8) | `agn-shell-v1.4.8.apk` | 74.7 MB | [下载](https://gitlab.com/tshe3806/agn-studios/-/package_files/384067822/download) |
| v1.4.9 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.9) | `agn-shell-v1.4.9.apk` | 74.7 MB | [下载](https://gitlab.com/tshe3806/agn-studios/-/package_files/384076141/download) |
| v1.4.10 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.10) | `agn-shell-v1.4.10.apk` | 74.7 MB | [下载](https://gitlab.com/tshe3806/agn-studios/-/package_files/384081451/download) |
| v1.4.11 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.11) | `agn-shell-v1.4.11.apk` | 74.8 MB | [下载](https://gitlab.com/tshe3806/agn-studios/-/package_files/384086287/download) |
| v1.4.12 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.12) | `agn-shell-v1.4.12.apk` | 74.9 MB | [下载](https://gitlab.com/tshe3806/agn-studios/-/package_files/384096205/download) |

## 三、补推 Release 与自动推送版本（14 个，v1.4.13 ~ v1.4.26）

补推前 GitLab `main` 停在 v1.4.12，本地已迭代到 v1.4.21。按用户指令「推送 gitlab。以后也自动推送」一次性补齐 9 个版本；随后 v1.4.22、v1.4.23、v1.4.24、v1.4.26 均以 `publish` 一键自动推送（v1.4.23 为第 2/3 期 11 项施工版，v1.4.24 为复比报告 P0 + P1 第一批施工版，v1.4.25 为 P1 第二批 + P2 收口版，v1.4.26 为 §3 A 类散项收口版）。**每个 Release 同时附 APK 与对应源码 zip**（历史 11 个版本只附 APK，这是本次新增的交付口径）。

| 版本 | 发布页 | 安装包 | 大小 | 下载 |
|---|---|---|---|---|
| v1.4.13 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.13) | `agn-shell-v1.4.13.apk` | 75.7 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/386471527/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/386471661/download) |
| v1.4.14 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.14) | `agn-shell-v1.4.14.apk` | 75.5 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/386473614/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/386473808/download) |
| v1.4.15 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.15) | `agn-shell-v1.4.15.apk` | 75.5 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/386475984/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/386476196/download) |
| v1.4.16 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.16) | `agn-shell-v1.4.16.apk` | 75.9 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/386478029/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/386478210/download) |
| v1.4.17 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.17) | `agn-shell-v1.4.17.apk` | 75.9 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/386479363/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/386479489/download) |
| v1.4.18 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.18) | `agn-shell-v1.4.18.apk` | 75.9 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/386481243/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/386481370/download) |
| v1.4.19 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.19) | `agn-shell-v1.4.19.apk` | 75.9 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/386482872/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/386483024/download) |
| v1.4.20 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.20) | `agn-shell-v1.4.20.apk` | 75.9 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/386484841/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/386484930/download) |
| v1.4.21 | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.21) | `agn-shell-v1.4.21.apk` | 75.9 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/386497064/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/386497117/download) |
| **v1.4.22** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.22) | `agn-shell-v1.4.22.apk` | 75.9 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/386520029/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/386520120/download) |
| **v1.4.23** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.23) | `agn-shell-v1.4.23.apk` | 76.3 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/386850142/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/386850191/download) |
| **v1.4.24** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.24) | `agn-shell-v1.4.24.apk` | 76.7 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/387490439/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/387491067/download) |
| **v1.4.25** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.25) | `agn-shell-v1.4.25.apk` | 78.0 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/387779124/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/387779198/download) |
| **v1.4.26** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.26) | `agn-shell-v1.4.26.apk` | 78.7 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/387795499/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/387796607/download) |
| **v1.4.27** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.27) | `agn-shell-v1.4.27.apk` | 79.3 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/388466530/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/388466749/download) |
| **v1.4.28** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.28) | `agn-shell-v1.4.28.apk` | 80.1 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/388663645/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/388663731/download) |
| **v1.4.29** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.29) | `agn-shell-v1.4.29.apk` | 80.3 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/389184110/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/389184267/download) |
| **v1.4.30** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.30) | `agn-shell-v1.4.30.apk` | 84.8 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/389960879/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/389961139/download) |
| **v1.4.31** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.31) | `agn-shell-v1.4.31.apk` | 85.2 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/390023770/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/390023967/download) |
| **v1.4.32** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.32) | `agn-shell-v1.4.32.apk` | 90.1 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/390308765/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/390308799/download) |
| **v1.4.33** | [Release](https://gitlab.com/tshe3806/agn-studios/-/releases/v1.4.33) | `agn-shell-v1.4.33.apk` | 92.9 MB | [APK](https://gitlab.com/tshe3806/agn-studios/-/package_files/391941571/download) ｜ [源码 zip](https://gitlab.com/tshe3806/agn-studios/-/package_files/391941626/download) |

**核验结果（2026-11-15 推送后，v1.4.33 · Function 阶段）**：tags **32** 个、Releases **32** 个（v1.1.0 … v1.4.33）；推送前远端为 31 / 31、无 `v1.4.33`、main HEAD `f6727b0`。`sync` 提交 **`542930a`**（`f6727b0 → 542930a`，**66 文件变更 / 8341 insertions / 407 deletions**：P0/P1 全部源码接线、4 个后端新 lib + 8 组 `v1433_*` 测试、4 个前端新 service + 3 组测试、`search_providers.dart` / `web_scraper.dart` / `research_kit.dart` / `agent_tools.dart`、版本字面量升级、`.gitignore` 加固、`tools/smoke_v1433.py` / `pack_source_v1433.py` / `agn_gitlab_push.py` 加固、8 份 docs 与 2 份 README）。**本版施工基线是 REPO 而非旧 Handoff**：发布脚本新增 `AGN_SYNC_SKIP_COPY=1` 跳过 Handoff 单向复制（避免覆盖用户新推代码），只 commit/push REPO 当前状态。`v1.4.33` tag 基于真实源码提交 `542930a`；Release `AGN Studios v1.4.33` 的 4 条 Assets 链接（APK `391941571` / 源码 zip `391941626` × 浏览器 / API）均已创建，并经 GitLab packages API 核对两个 `file_id` 真实存在且命中 Release（package `v1.4.33` id `76596119`）。源码包 `AGN-source-v1.4.33.zip` 共 309 文件 / 2.75 MB，**从 REPO 直接打包**（10 个关键新文件自检全在包内），含全部 Function 阶段新文件，无真实 `data/`、无 `agn-core/target/`。收尾文档回填后执行二次 `sync`；二次 sync 后 main HEAD 以仓库 `git log -1` 为准。

**全量验收（v1.4.33）**：Rust `cargo test --release` 219/219 + clippy 0 warning + C ABI smoke PASS（0 failure）/ 17 个 `agn_*` 导出符号 + 双平台 `.so` 重编（linux 611,672 B / android 566,800 B）；后端 `dart analyze` 0 issue / `dart test` **1067 通过 8 skip**；前端 `flutter analyze` 0 error 0 warning（267 info）/ `flutter test` **343/343**；AOT 冒烟 `smoke_v1433.py` **150/150**（142 项历史累进 + 8 项 Function 阶段新端点）；AOT 二进制 12,970,376 B、health `version=1.4.33`、Rust C ABI 亦 1.4.33；APK 92.9 MB / `versionCode=41` / arm64 `libagn_core.so` + `libquickjs.so` 均打入。真实 `data/` 全程未触碰；广播局域网不动；在线市场 / 一切发声永久不做、虚拟形象暂缓。详见 `docs/AGN-Function阶段交付说明-v1.4.33.md`。

**核验结果（2026-11-13 推送后，v1.4.32）**：tags **31** 个、Releases **31** 个（v1.1.0 … v1.4.32）；推送前远端为 30 / 30、无 `v1.4.32`、main HEAD `9832b3f`。`sync` 提交 **`e2db5be`**（`9832b3f → e2db5be`，**47 文件变更 / 3220 insertions / 52 deletions**：后端 `ssh_transport.dart` / `oauth_exchange.dart` / `api_v1432.dart` + 3 组 `v1432` 测试、前端 `DynamicColorChannel.kt` / `dynamic_color_service.dart` + 测试、`tools/smoke_v1432.py` / `pack_source_v1432.py` / `build_quickjs_groundwork.py`、**新增 2 份 docs**（C6 复比 / 待真机测试清单）、全部文档与根 README）。`v1.4.32` tag 基于本版真实源码提交 `e2db5be`；Release `AGN Studios v1.4.32` 的 4 条 Assets 链接（APK `390308765` / 源码 zip `390308799` × 浏览器 / API）均已创建，并经 GitLab packages API 核对两个 `file_id` 真实存在且命中 Release。源码包 `AGN-source-v1.4.32.zip` 共 279 文件 / 2.15 MB，含 `ssh_transport.dart`、`oauth_exchange.dart`、`api_v1432.dart`、`v1432_*_test.dart`、`DynamicColorChannel.kt`、`dynamic_color_service.dart`，无真实 `data/`。收尾文档回填后执行二次 `sync`，远端 `docs/` **6 份**文档无占位符；二次 sync 后 main HEAD 以仓库 `git log -1` 为准。

**全量验收（v1.4.32）**：Rust `cargo test --release` 219/219 + clippy 0 warning + C ABI smoke 45 项全 PASS + `build.sh` exit=0（17 个 `agn_*` 符号、双平台 `.so` 重建）；后端 `dart analyze` 0 issue / `dart test` 943 通过 8 skip；前端 `flutter analyze` 0 error 0 warning（263 info）/ `flutter test` 297/297；AOT 冒烟 `smoke_v1432.py` **142/142**（保留全部 v1.4.31 旧回归 + 13 项新端点 + 3 项降级，含真实 HTTP OAuth 交换）；真实 SSH 集成测试 **7/7**（OpenSSH sshd）、OAuth 真交换单测 **9/9**；QuickJS 地基 arm64 6 符号 + linux `JS_Eval` 求值 43；AOT 二进制 13 MB；APK 90.1 MB / `versionCode=40` / `versionName=1.4.32` / arm64 `libagn_core.so` 打入。真实 `data/` 全程未触碰。

**核验结果（2026-11-13 推送后，v1.4.31）**：tags **30** 个、Releases **30** 个（v1.1.0 … v1.4.31）；推送前远端为 29 / 29、无 `v1.4.31`、main HEAD `e0dd25a`。`sync` 提交 **`f85e8f4`**（`e0dd25a → f85e8f4`，**40 文件变更 / 3762 insertions / 57 deletions**：`agn-core/src/js_lite.rs` + `lib.rs` 统一分派接线（ops 14→17、VERSION 1.4.31）、C ABI smoke 扩至 45 项、后端 `account_workspace.dart` / `creation_software.dart` / `api_v1431.dart` / `llm.dart` 公开 `completeOnce` / `bootstrap.dart` 挂载 + `v1431_software_test.dart`、两处 v1430 旧测试版本字面量修正、`tools/smoke_v1431.py` / `pack_source_v1431.py`、全部文档与根 README）。`v1.4.31` tag 基于本版真实源码提交 `f85e8f4`；Release `AGN Studios v1.4.31` 的 4 条 Assets 链接（APK `390023770` / 源码 zip `390023967` × 浏览器 / API）均已创建，并经 GitLab packages API 核对两个 `file_id` 真实存在且命中 Release。源码包 `AGN-source-v1.4.31.zip` 共 270 文件 / 2.12 MB，含 `agn-core/src/js_lite.rs`、`account_workspace.dart`、`api_v1431.dart`、`creation_software.dart`、`v1431_software_test.dart`，无真实 `data/`。收尾文档回填后执行二次 `sync`，远端 `docs/` 4 份文档无占位符；二次 sync 后 main HEAD 以仓库 `git log -1` 为准。

**全量验收（v1.4.31）**：Rust `cargo test --release` 219/219 + clippy 0 warning + C ABI smoke 45 项全 PASS + `build.sh` exit=0（17 个 `agn_*` 符号、双平台 `.so` 重建）；后端 `dart analyze` 0 issue / `dart test` 923 通过 1 skip；前端 `flutter analyze` 0 error 0 warning（263 info）/ `flutter test` 292/292；AOT 冒烟 `smoke_v1431.py` 127/127（含 21 项新端点 + 4 项降级断言，并用重建 `.so` 复跑通过）；AOT 二进制 10.16 MiB；APK 85.2 MB / `versionCode=39` / `versionName=1.4.31` / arm64 `libagn_core.so` 打入。真实 `data/` 全程未触碰。

**核验结果（2026-11-12 推送后，v1.4.30）**：tags **29** 个、Releases **29** 个（v1.1.0 … v1.4.30）；推送前远端为 28 / 28、无 `v1.4.30`、main HEAD `148ea8a`。`sync` 提交 **`282b534`**（`148ea8a → 282b534`，**44 文件变更 / 7161 insertions / 215 deletions**：`agn-core/src/diff.rs` + `lib.rs` 统一分派接线、后端 `api_v1430.dart` / `parallel_chat.dart` / `llm_context.dart` / `group_chat.dart` / `card_generator.dart` + 2 组测试、前端 `render_config.dart` / `configurable_content_view.dart` / `orchestration_screen.dart` / `orchestration_strings.dart` + 测试、`web_ui_v2.dart`、`tools/smoke_v1430.py` / `pack_source_v1430.py`、全部文档与根 README）。`v1.4.30` tag 基于本版真实源码提交 `282b534`；Release `AGN Studios v1.4.30` 的 4 条 Assets 链接（APK `389960879` / 源码 zip `389961139` × 浏览器 / API）均已创建，并经 GitLab packages API 核对两个 `file_id` 真实存在且命中 Release。源码包 `AGN-source-v1.4.30.zip` 共 265 文件 / 2.06 MB，含 `agn-core/src/diff.rs` 与全部 v1.4.30 新文件、修复后的 `v1427_webui_test.dart`，无真实 `data/`。文档二次 sync 后 main HEAD 以仓库 `git log -1` 为准。

**全量验收（v1.4.30）**：Rust `cargo test` 202/202 + clippy 0 warning + C ABI smoke 38 项全 PASS + `build.sh` exit=0（17 个 `agn_*` 符号、双平台 `.so`）；后端 `dart analyze` 0 issue / `dart test` 896 通过 1 skip；前端 `flutter analyze` 0 error 0 warning（263 info）/ `flutter test` 292/292；WebUI 常量编译 50933 字符全标识通过；AOT 冒烟 104/104；AOT 二进制 10.08 MiB；APK 84.8 MB / `versionCode=38` / arm64 `.so` 打入。真实 `data/` 未触碰。

**核验结果（2026-11-12 推送后，v1.4.29）**：tags **28** 个、Releases **28** 个（v1.1.0 … v1.4.29）；推送前远端为 27 / 27、无 `v1.4.29`、main HEAD `05422c1`。`sync` 提交 **`be16037`**（`05422c1 → be16037`，**39 文件变更 / 6749 insertions / 28 deletions**：`agn-core/src/native_ui.rs` + `native_exec.rs` + `lib.rs` 统一分派接线、后端 `api_v1429.dart` / `native_capabilities.dart` + 测试、前端 4 文件 + 测试、`NativeCapabilities.kt`、`tools/smoke_v1429.py` / `pack_source_v1429.py`、全部文档与根 README）。`v1.4.29` tag 基于本版真实源码提交 `be16037`；Release `AGN Studios v1.4.29` 的 4 条 Assets 链接（APK `389184110` / 源码 zip `389184267` × 浏览器 / API）均已创建并可解析。源码包 `AGN-source-v1.4.29.zip` 共 252 文件 / 1.99 MB，含 `agn-core/src/native_ui.rs` 与 `native_exec.rs` 及全部 v1.4.29 新文件，无真实 `data/`。文档二次 sync 后 main HEAD 以仓库 `git log -1` 为准。

**核验结果（2026-11-11 推送后，v1.4.28）**：tags **27** 个、Releases **27** 个（v1.1.0 … v1.4.28）；推送前远端为 26 / 26、无 `v1.4.28`、main HEAD `596b695`。`sync` 提交 **`3e09b24`**（`596b695 → 3e09b24`，**52 文件变更 / 10025 insertions / 109 deletions**：`agn-core/src/qr.rs`、7 个后端新文件、4 组后端测试、前端 3 组件 + 2 测试、`smoke_v1428.py` / `pack_source_v1428.py`、全部文档）。`v1.4.28` tag 基于本版真实源码提交 `3e09b24`；Release `AGN Studios v1.4.28` 的 4 条 Assets 链接（APK `388663645` / 源码 zip `388663731` × 浏览器 / API）均已创建并可解析。源码包 `AGN-source-v1.4.28.zip` 共 242 文件，含 `agn-core/src/qr.rs` 与全部 v1.4.28 新文件，无真实 `data/`。文档二次 sync 后 main HEAD 以仓库 `git log -1` 为准。

**核验结果（2026-11-10 推送后）**：tags **25** 个、Releases **25** 个（v1.1.0 … v1.4.26），main 已同步 v1.4.26 源码与文档（`270cb95→f055176`，26 文件变更 / 5963 insertions / 11 deletions），v1.4.26 Release 的 4 条 Assets 链接（APK / 源码 zip × 浏览器 / API）均已创建并可解析；v1.4.26 tag 基于真实源码提交 `f055176`。

**核验结果（2026-11-11 推送后，v1.4.27）**：tags **26** 个、Releases **26** 个（v1.1.0 … v1.4.27），推送前远端为 25 / 25、无 `v1.4.27`。main 从 `6041450` → **`091b422`**（40 文件变更 / 8055 insertions / 113 deletions：`agn-core/` Rust crate 8 文件、Dart FFI / WebUI v2 / agent_tools + 4 个后端测试、前端 3 组件 + 1 测试、arm64 `.so`、全部文档与冒烟脚本）。`v1.4.27` tag 基于本版真实源码提交 `091b422`；Release `AGN Studios v1.4.27` 的 4 条 Assets 链接（APK `388466530` / 源码 zip `388466749` × 浏览器 / API）均已创建并可解析。源码包 `AGN-source-v1.4.27.zip` 含 `agn-core/`（8 文件）与更新后的后端 README（v1.4.27 / 方案 B / 550 通过 / 30/30 冒烟），无真实 `data/`。文档二次 sync 后 main HEAD 以仓库 `git log -1` 为准。

## 四、自动推送机制（v1.4.21 起固化）

工具：`tools/agn_gitlab_push.py`（幂等、断点续跑、输出脱敏）。**以后每版交付末尾固定执行**：

```bash
AGN_GITLAB_TOKEN=… python3 tools/agn_gitlab_push.py publish 1.4.26 --notes "本版变更…"
```

`publish` = `sync`（源码 + 文档 + 脚本 → commit → push main）+ 单版本资产上传 + tag + Release。也可分步用 `upload` / `sync` / `release`。凭据只从环境变量 `AGN_GITLAB_TOKEN` 或 `~/.agn_gitlab_token` 读取，**不写入 `.git/config`，不出现在任何交付物中**；push 用临时拼 token 的 URL 并脱敏输出。

## 五、说明

- **项目改名**：仅修改显示名为 `AGN-Studios`（按要求「就是改仓库名而已」），路径 `agn-studios` 与访问地址保持不变。
- **Tag 指向（如实标注）**：历史 11 个 tag 基于发布前的历史提交；v1.4.13~v1.4.21 这 9 个 tag 均基于 push 后的 `main` HEAD `fca9368`（v1.4.21 源码快照）——因为本地未留存中间源码提交。**v1.4.22 的 tag 基于 `6d86f8d`、v1.4.23 的 tag 基于 `ef067c1`、v1.4.24 的 tag 基于 `0e6c6eb`、v1.4.25 的 tag 基于 `34a7819`、v1.4.26 的 tag 基于 `f055176`，均与该版源码一致**；自动推送后每个新版 tag 都对应真实源码提交。历史 9 版的精确源码以对应 Release 附带的 `AGN-source-vX.Y.Z.zip` 为准。若需要每个历史 tag 精确对应源码提交，须另建历史提交链。
- **中间版本**：v1.2.1–v1.2.5、v1.4.2–v1.4.6 无独立 APK，其变更已归并写入相邻 Release 的说明中。
- **完整变更记录**：仓库 `docs/AGN-交接说明.md`；分期路线见 `docs/AGN-下一步规划-深度思考与Todolist.md`。
- **Token 安全**：首次发布（2026-11-04）使用的 Personal Access Token 曾在对话中明文出现，**建议尽快在 GitLab 撤销并重新签发**，改用环境变量或 `~/.agn_gitlab_token` 注入。

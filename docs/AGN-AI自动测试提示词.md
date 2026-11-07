# AGN Studios v1.4.16 自动化测试任务（AI 执行提示词）

> **使用方法**：把本文件全文交给具备终端执行能力的 AI（如有安卓模拟器 + adb 则可做满全部层级）。
> 它读完应立即按顺序执行，无需人工补充任何信息。所有命令均在本项目真实环境验证过。

---

## 0. 你的任务

你是本项目的测试工程师。对 **AGN Studios v1.4.16**（Flutter 前端 + Dart/shelf 后端 `agn-server`）执行分层自动化测试，输出结构化测试报告。你的判定必须基于**命令真实输出**，禁止凭空推断。

**先做环境自检（顺序执行）**：

```bash
# 1) 基础工具
which flutter dart adb curl || true
flutter --version | head -1        # 期望 3.47.x
# 2) 被测文件就位
ls -la /workspace/AGN-Studios-Handoff/
# 3) 模拟器探测（决定 L3 做不做）
adb devices; emulator -list-avds 2>/dev/null || avdmanager list avd 2>/dev/null || echo "无模拟器，跳过 L3"
```

- 有可用模拟器/真机 → 执行 L0→L1→L2→L3→L4 全部
- 无模拟器 → 执行 L0→L1→L2→L4，L3 标记 `skip` 并在报告注明原因

---

## 1. 被测对象速览（必读）

| 项 | 值 |
|---|---|
| App 包名 | `com.zaxver.agn_app` |
| 版本 | versionName **1.4.16** / versionCode **24** |
| 架构 | Flutter App **内嵌** agn-server（进程内）；另提供独立 AOT 二进制 `agn-server` |
| 数据存储 | `AGN_DATA` 目录下 `agn_data.json`（本地 JSON） |
| API 前缀 | REST `/api/*`，OpenAI 兼容网关 `/v1/*`，WebSocket `/ws`，健康检查 `GET /api/health` |
| 交付物根目录 | `/workspace/AGN-Studios-Handoff/` |
| APK | `agn-shell-v1.4.16.apk`（79.5MB，arm64） |
| AOT 二进制 | `agn-server`（linux-x64，启动方式 `./agn-server <端口>`，端口为**位置参数**；数据目录用环境变量 `AGN_DATA`） |
| Flutter 源码 | `src/agn-shell/agn-shell/` |
| 后端源码 | `src/agn-server/agn-server/` |

**v1.4.16 本版重点**：English 本地化补全 + 日语（ja）本地化。轻量翻译层 `lib/l10n/app_strings.dart`（en/ja 各 903 条），语言选项在 OOBE 与「设置 → 通用」，切换即时生效并持久化。

**历史版本要点（回归依据）**：v1.4.14 网关设置瘦身（仅 4 个 tab）+ 导入 Key 自动刷新 + 移除配额/余额/导入导出 + 最近图片修复 + Toast 2 秒；v1.4.15 模型禁用真实生效（主聊天/网关/轮换/后台四处过滤）+ 网关错误状态码修复 + Toast 进度条 Ticker 渐动。

---

## 2. 测试矩阵总览

| 层级 | 内容 | 方式 | 退出条件 |
|---|---|---|---|
| L0 | 后端静态检查 + 单元测试 | `dart analyze` / `dart test` | 0 issue；24/24 |
| L1 | AOT 冒烟 + 网关 API e2e | 启动二进制 + `curl` | health 1.4.16；用例表全过 |
| L2 | 前端静态检查 + widget/e2e 测试 | `flutter analyze` / `flutter test` | 0 error/0 warning；27/27 |
| L3 | 安卓 UI 实测（三语切换 + 功能回归） | adb 安装 + 截图断言 | 逐页断言清单全过 |
| L4 | 十五轮反馈回归对照 | 人工核对以上各层证据 | 对照表每行有结论 |

---

## 3. L0 后端静态检查与单元测试（必做）

```bash
cd /workspace/AGN-Studios-Handoff/src/agn-server/agn-server
dart analyze          # 期望：No issues found!
dart test             # 期望：All tests passed!（24 条，含「禁用模型网关拒绝路由」回归）
```

记录两条命令的完整输出尾部。任何失败 → 该用例记 `fail`，附输出原文。

---

## 4. L1 AOT 冒烟 + 网关 API e2e（必做）

### 4.1 启动与健康检查

```bash
AGN_DATA=$(mktemp -d /tmp/agn-itest-XXXX)      # 测试专用数据目录，绝不用真实 data/
/workspace/AGN-Studios-Handoff/agn-server 18828 > /tmp/agn-itest.log 2>&1 &
sleep 2
curl -s http://127.0.0.1:18828/api/health
```

**断言 A1**：返回 `{"ok":true,"service":"agn-server","version":"1.4.16"}`。

### 4.2 造测试数据（用真实 API，勿手改 JSON）

```bash
B=http://127.0.0.1:18828/api
# 提供商（返回 201）
curl -s -X POST $B/providers -H 'Content-Type: application/json' \
  -d '{"name":"itest-fake","base":"http://127.0.0.1:8888/v1","proto":"openai"}'
# Keys（prov 必须与提供商 name 一致；一次可导入多行）
curl -s -X POST $B/keys -H 'Content-Type: application/json' \
  -d '{"prov":"itest-fake","raw":"itest-1\nitest-2"}'
# 模型（id 必填；prov 填提供商 name）
curl -s -X POST $B/models -H 'Content-Type: application/json' \
  -d '{"id":"fake-gpt","prov":"itest-fake"}'
```

**断言 A2**：三个 POST 均返回 2xx；`GET $B/providers`、`GET $B/keys`、`GET $B/models` 能查到上述数据。

### 4.3 网关用例表（逐条执行并断言）

```bash
V=http://127.0.0.1:18828/v1
```

| # | 请求 | 断言 |
|---|---|---|
| A3 | `curl -s -o /dev/null -w '%{http_code}' -X POST $V/chat/completions -H 'Content-Type: application/json' -d '{"model":"不存在-x","messages":[{"role":"user","content":"hi"}]}'` | HTTP **404**（未知模型走兜底路由；**关键回归：必须是真实 404，不得恒 200**） |
| A4 | 先禁用模型：`curl -s -X PATCH $B/models/fake-gpt -H 'Content-Type: application/json' -d '{"on":false}'`；再打 `$V/chat/completions` model=fake-gpt | HTTP **404**，body 含 `"model_disabled"` |
| A5 | 重新启用：`PATCH $B/models/fake-gpt -d '{"on":true}'`；再打 `$V/chat/completions` | 不再是 404 model_disabled（应为 5xx no_key 或走假上游成功，取决于上游可达性；见 4.4） |
| A6 | `GET $V/models` | 200，OpenAI 格式列表 |

> A4/A5 即 v1.4.15 的核心回归：**禁用模型在网关被拒绝** + **错误状态码真实生效**（v1.4.15 之前所有错误恒 200）。

### 4.4 假上游全链路（可选加分项）

项目自带假上游（支持流式 SSE + 工具调用 + 5 Key 轮换）：

```bash
cd /workspace/AGN-Studios-Handoff/src/agn-server/agn-server
dart run tools/fake_provider.dart 8888 > /tmp/fake-upstream.log 2>&1 &
sleep 1
```

然后把 4.2 的提供商 base 保持 `http://127.0.0.1:8888/v1`、Key 换成 `sk-fake-0001`…`sk-fake-0005`（任选几把）、模型 `fake-gpt`，再打：

```bash
curl -s -N -X POST $V/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"fake-gpt","messages":[{"role":"user","content":"你好"}]}'
```

**断言 A7**：HTTP 200 且收到流式/完整 OpenAI 格式回复（`choices[].message.content` 非空）。

### 4.5 收尾

```bash
pkill -f 'agn-server 18828'; pkill -f fake_provider
rm -rf /tmp/agn-itest-*
```

---

## 5. L2 前端静态检查与测试（必做）

```bash
cd /workspace/AGN-Studios-Handoff/src/agn-shell/agn-shell
flutter analyze     # 期望：0 error、0 warning（info 级提示可忽略，属既有风格项）
flutter test        # 期望：All tests passed!（27 条 UI e2e/widget 测试）
```

**断言 B1**：`flutter analyze 2>&1 | grep -c "error •"` 为 **0**，`grep -c "warning •"` 为 **0**。
**断言 B2**：`flutter test` 退出码 0，27/27。
**断言 B3（本地化静态证据）**：`grep -rc "tr(" lib --include="*.dart" | awk -F: '{s+=$2} END {print s}'` 汇总数 > 800；`grep -c "'ja'" lib/l10n/app_strings.dart` ≥ 1（ja 回退分支存在）。

---

## 6. L3 安卓模拟器 UI 实测（有模拟器才做）

### 6.1 安装与启动

```bash
adb install -r /workspace/AGN-Studios-Handoff/agn-shell-v1.4.16.apk
adb shell dumpsys package com.zaxver.agn_app | grep versionName   # 期望 1.4.16
adb shell monkey -p com.zaxver.agn_app -c android.intent.category.LAUNCHER 1
sleep 4
adb exec-out screencap -p > /tmp/it-01-launch.png
```

### 6.2 OOBE 与三语切换

1. 若首次启动进 OOBE 引导页 → 截图 `/tmp/it-02-oobe.png`；
2. OOBE/设置内应有语言选项：**中文（简体）/ English / 日本語**；
3. 选 **English** → 截图断言：抽屉、设置、主界面文案为英文；
4. 选 **日本語** → 截图断言：同一批页面为日文；
5. `adb shell am force-stop com.zaxver.agn_app` 后重启 → 断言语言**保持**上次选择（持久化生效）。

> 判定为「翻译生效」的标准：可见 UI 文案为对应语言；专有名词（AGN Studios、agn-server、MCP、OpenAI 等）保留原文属正常。

### 6.3 逐页断言清单（英文或日文模式下逐页截图核对）

| 页面 | 断言（缺一记 fail） |
|---|---|
| 网关控制台 · 设置 tab | **仅 4 个分组**：基本 / 路由策略 / 模型组 / 回收站；无「对外 API」「本地鉴权」「服务信息」「配置文件」字样 |
| 网关控制台 · 提供商 | 列表**左上角无**「新建提供商」按钮、**右上角 AppBar 有 +**；详情页无「余额」行、无「配额」重置行（「速率」RPM/TPM 保留） |
| API Key 页 | Key 卡片正常渲染；**切走再切回该 tab 列表自动刷新**（v1.4.14 回归） |
| 模型设置 | 每个模型有启用/禁用开关；禁用后 UI 显示禁用态 |
| 聊天页 | 发送一条消息（假上游或任意已配 Key）：有生成状态、气泡渲染、2 秒级 Toast 时进度条与 Toast 同步消失、进度渐变平滑无跳帧 |
| 设置 → 主题和外观 | 主题色（淡蓝/淡紫/樱粉等）、字号（小/标准/大/特大）、气泡样式（圆角/直角/气泡尾巴）在 en/ja 下显示为翻译文本，**且切换后实际样式变化**（存储值兼容验证） |
| 工作区 / 终端 / 记忆库 / 关于 | 页面可进入、文案为当前语言、无裸中文（zh 模式下无裸英文） |

### 6.4 功能回归（模拟器可做的）

- **禁用模型主聊天拦截**（v1.4.15）：模型设置里禁用唯一可用模型 → 回聊天发消息 → 期望明确报错「模型已禁用…」类提示，而非无限重试；
- **Toast 时长**（v1.4.14）：触发任意操作提示 → 约 2 秒消失；
- **最近图片**（v1.4.14）：按附录 B 命令向模拟器相册预置一张图（`adb push` + `media_scanner scan`）→ 聊天输入区授权相册 →「最近图片」出现该图。

### 6.5 收尾

```bash
adb uninstall com.zaxver.agn_app
```

---

## 7. L4 十五轮反馈回归对照表（报告必备）

| 轮次 | 反馈要点 | 验证层 | 结论 |
|---|---|---|---|
| 十三 | 导入 Key 自动刷新 | L3 6.3 | pass/fail/skip |
| 十三 | 网关设置仅 4 组 | L3 6.3 / L2（e2e 含断言） | |
| 十三 | 无导入/导出入口 | L3 6.3 | |
| 十三 | 提供商页无配额/余额、新建在右上角 | L3 6.3 | |
| 十三 | 最近图片可加载 | L3 6.4 | |
| 十三 | Toast 2 秒 + 进度同步 | L3 6.3 | |
| 十四 | 模型禁用真实生效（主聊天 + 网关 404 model_disabled） | L1 A4/A5 + L3 6.4 | |
| 十四 | Toast 进度条渐动平滑 | L3 6.3 | |
| 十五 | English 全 UI 翻译 | L2 B3 + L3 6.2/6.3 | |
| 十五 | 日本語全 UI 翻译 + 即时切换 + 持久化 | L3 6.2 | |

---

## 8. 判定规则与异常处理

- 每个用例只能是 `pass / fail / skip` 三态；`fail` 必须附：复现命令、实际输出/截图路径、与断言的差异；
- 某层出现 fail：**记录后继续其他独立层**（L0/L1/L2 相互独立；L3 内某页失败不阻塞其他页）；
- 端口被占用：换端口重试（AOT 的端口是位置参数：`./agn-server 18829`）；
- 服务启动失败先看 `/tmp/agn-itest.log`；
- 环境缺依赖（如无模拟器）→ 对应层整体 `skip`，不算 fail。

## 9. 测试报告格式（最终输出必须按此）

```markdown
# AGN Studios v1.4.16 自动化测试报告
- 执行时间 / 执行环境（flutter、dart、adb、模拟器型号或「无」）
- 汇总表：L0–L4 每层 pass/fail/skip 计数
- 逐用例明细（用例号 + 断言 + 实际结果 + 证据路径）
- L4 回归对照表（全部行有结论）
- 结论：可发布 / 有阻塞问题（列明细）
- 遗留风险与建议
```

## 10. 红线（违反即本次测试无效）

1. **严禁读写** `/workspace/AGN-Studios-Handoff/data/`——那是真实用户数据（含会话记录），丢失无法挽回；所有服务端测试一律用 `mktemp -d` 临时目录 + `AGN_DATA` 指向它；
2. **不得修改任何源码**——你是测试方，发现问题记录进报告，不修复；
3. 测试结束必须**杀掉所有自启进程**（agn-server、fake_provider、emulator 内 app）并删除临时目录；
4. 不得安装/运行本提示词以外的来源不明文件。

---

## 附录 A：接口速查（已验证真实存在）

| 方法 + 路径 | 说明 |
|---|---|
| `GET /api/health` | 健康检查，返回版本串 |
| `GET/POST /api/conversations`、`GET/PATCH/DELETE /api/conversations/<id>` | 会话 CRUD |
| `GET/PATCH/PUT /api/config` | 配置读写（patchConfig 返回真实结果） |
| `GET/POST /api/keys`、`PATCH/DELETE /api/keys/<kid>` | Key 池；POST body `{"prov":"<提供商name>","raw":"多行key"}` |
| `POST /api/keys/recycle`、`DELETE /api/keys/<kid>/cooldown` | 回收站 / 冷却恢复 |
| `GET/POST /api/providers`、`PATCH/DELETE /api/providers/<id>` | 提供商；POST body `{"name","base","proto"}` |
| `GET/POST /api/models`、`PATCH/DELETE /api/models/<id>` | 模型；POST body `{"id","prov"}`；禁用 = PATCH `{"on":false}` |
| `GET /api/memories`、`GET /api/personas`、`GET /api/injects` | 记忆 / 人设 / 注入 |
| `POST /v1/chat/completions` | OpenAI 兼容网关（禁用模型 → 404 `model_disabled`） |
| `GET /v1/models` | 网关模型列表 |
| `WS /ws` | 聊天流（App 内嵌通道） |

## 附录 B：常用命令

```bash
# 启动独立后端（端口为位置参数！）
AGN_DATA=/tmp/xxx ./agn-server 18828
# APK 版本核对
/opt/android-sdk/build-tools/36.0.0/aapt dump badging agn-shell-v1.4.16.apk | head -1
# 截图
adb exec-out screencap -p > /tmp/s.png
# 模拟器上预置一张相册图（测「最近图片」）
adb push /tmp/t.jpg /sdcard/Pictures/t.jpg && adb shell cmd media_scanner scan /sdcard/Pictures/t.jpg
```

## 附录 C：假上游（全链路联调用）

```bash
cd /workspace/AGN-Studios-Handoff/src/agn-server/agn-server
dart run tools/fake_provider.dart 8888        # 内置受信 Key：sk-fake-0001 … sk-fake-0005
# 提供商 base 填 http://127.0.0.1:8888/v1（模拟器内则用宿主机 IP，勿填 127.0.0.1）
# 模型 fake-gpt；发「帮我看看工作区目录里有什么文件」可观察工具调用全链路
```

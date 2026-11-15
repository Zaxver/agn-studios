# AGN Studios 下一步规划 —— 深度思考与 Todolist

> **⚠️ v1.4.33 Function 阶段口径更新（2026-11-15）**：本文 §末
> 「T2 WebView 授权页 / T3 浏览器 WebView 真渲染**本版未实现**」「QuickJS-JNI
> 地基已备、JNI 桥未接」「能力矩阵 `implemented_on_device` 恒为 0」「浏览器
> Agent 不建议排期」「8 家搜索」等均为 **v1.4.31~v1.4.32 历史状态**。
> 用户后续新推了大量原生/WebView 代码，v1.4.33 按两份再次分析报告补齐了
> P0 六项接线、P1 深度与 P1-12 搜索升级（12 家 provider、LLM 驱动多轮深度
> 搜索 + 引用标注）。**代码链路已闭环并离线验证；真机渲染 / 授权 / JNI 运行时
> 加载 / 系统级真执行仍待真机，不冒充完成。** 当前准确口径见
> 《AGN-待真机测试清单.md（v1.4.33）》与《AGN-Function阶段交付说明-v1.4.33.md》。
> 本文历史记录原样保留，仅作沿革参考。

> 生成：2026-11-07 ｜ 触发：本轮用户指令（修 Key 状态自动刷新 + 「详细深度思考，先规划，列 todolist」）
> 依据材料：用户粘贴的《AGN Studios vs Operit / RikkaHub —— 源码级功能与逻辑差距全分析》
> 核对基线：**本地工作副本 v1.4.19+27**（注意：不是报告所分析的 GitLab `main@ba0f15d` v1.4.12）
> 核对方式：逐项回查本地源码行号，而非采信报告结论

---

## 一、本轮指令拆解

| # | 指令 | 性质 | 本轮处理 |
|---|---|---|---|
| 1 | 网关 API Key 从冷却→可用不会自动刷新，必须重进页面 | 明确 bug，可立即修 | ✅ 本轮修复并交付 |
| 2 | 详细深度思考，先规划接下来做什么，列 todolist（md 文件） | 要求先给规划 | ✅ 本文件 |
| 3 | 差距全分析报告 | 背景材料 / 长期方向输入 | ✅ 深度评估 → 分期路线，**待你拍板后启动** |

**执行顺序**：先出规划（本文件）→ 立即修 #1 → 测试 → 构建交付 v1.4.20。报告中提出的长期补强**不擅自启动**，因为涉及架构路线选择，需要你先定方向（见第五节）。

> **v1.4.21 更新 —— 用户已拍板（原文：「推送gitlab。以后也自动推送。skill市场和插件市场不做。开始施工」）**
>
> | 原分叉点 | 用户结论 | 已落地 |
> |---|---|---|
> | 是否启动第 1 期（P0 安全加固） | **是，开始施工** | v1.4.21 已完成鉴权覆盖 / 回环豁免 / CORS 收紧 / JSON 原子写 / 损坏备份 / 可选正式签名 / 启动告警，48 条后端回归 |
> | 路线确认 | 继续「单 APK 自给自足 + 内置网关」 | 第 1 期全程未引入 Kotlin 原生模块，定位不变 |
> | 第 2/3 期优先级 | 未指定；但**市场类生态永久排除** | 见下方「永久排除边界」；第 3 期收缩为 MCP / 角色卡 / 多语言三项 |
> | 发布方式 | **每版交付自动推送 GitLab** | 新增 `tools/agn_gitlab_push.py`，`publish` 一键 sync + Release，已固化为交付收尾步骤 |
>
> 结论：第五节「待你拍板」的分叉点 1、2 已关闭，本文件后续不再作为「等待决策」状态；第 1 期已开工，第 2/3 期仍按实际价值排期。

---

## 二、Bug 根因（本轮立即修）

**现象**：Key 冷却到期后，倒计时数字消失，但状态仍是「冷却中」，必须退出重进页面才变「可用」。

**根因**（`agn-shell/lib/screens/api_keys_screen.dart:64-71`）：

```dart
_tick = Timer.periodic(const Duration(seconds: 1), (_) async {
  final hadCooling = _keys.any((k) => k.coolLeft > 0);
  ...
  if (hadCooling && _keys.every((k) => k.coolLeft <= 0)) reload();  // ← 病根
});
```

1. **触发条件恒难成立**：`every(coolLeft <= 0)` 要求**所有** Key 同时归零。多个 Key 冷却到期时间各不相同，只要有 1 个还没到期就永不 reload；而当最后一个也归零的那一 tick，`hadCooling` 已经变 false，条件再次不成立。**两个半条件互斥，实际上几乎永不触发**。
2. **状态字段与倒计时的显示逻辑**：
`coolLeft` 是基于 `coolUntil` 动态算的 getter（`agn_models.dart:339`），但卡片状态取的是 `k.status`（`api_keys_screen.dart:345-353`）。倒计时归零只让 `coolLeft` 变 0，`status` 仍是 `cooling` → 显示「冷却中」而不是「可用」。`status` 只有重取服务端才会变。
3. **`invalid` 态完全不参与**：`coolLeft` 对非 cooling 恒为 0，隔离态 Key 到期恢复永不被这个机制覆盖。
4. **重进页面为什么有效**：`initState → reload()` → `syncRemoteKeys()` → `GET /api/keys`；后端该端点在 v1.4.17 已加 `recoverCooledKeys()` 懒恢复（`api.dart:138-142`），所以只要重取就能拿到正确状态。**链路本身是通的，缺的只是"自动触发重取"**。

**修复方案**（改动集中在前端一个 tick 回调）：

- 每秒 tick 继续刷新倒计时显示（本地计算，无网络开销）；
- 只要页面存在**任一非 `available` 的 Key** 或 IP 限流，就**每 2 秒主动 `reload()` 一次**，由后端懒恢复返回真实 `status`；
- 加 `_syncing` 防并发重入；全部恢复为 available 后自动停止轮询，不产生常驻空请求；
- 不再依赖 `every` 全归零的脆弱条件，任意单个 Key 到期最迟 2 秒内自动变可用。

**验收口径**：17 个 Key 全部冷却、到期时间错开 → 停在页面上观察，每个 Key 到期后各自自动变「可用」；`invalid` 隔离态到期同样自动恢复；全部可用后无轮询请求。

---

## 三、对《差距全分析》的深度评估

### 3.1 先给结论：报告是好报告，但不能用它直接当施工单

分析质量确实高——三仓全量拉取、逐模块阅读、结论带源码路径与行号，方向性判断（**AGN 是「带 API 网关和 Key 池的聊天客户端外壳」，不是 AI Agent 平台**）我认同，第 4 节「少一整套机制而非少个按钮」的归纳也成立。

但它有四处会直接误导规划的盲区，必须先拆掉。

### 3.2 盲区一：版本滞后（最实质的一条）

报告分析的是 GitLab `main@ba0f15d`，自称 v1.4.12；而本地活跃主线已是 **v1.4.19**（用户此前明确过 v1.4.13~v1.4.19 未推送 GitLab，那个仓是交付镜像）。**报告里点名的多个具体缺陷，本地近 7 轮已经修掉了**：

| 报告说法 | 本地 v1.4.19 实际 | 修于 |
|---|---|---|
| 多语言 ❌ 仅 2 种（`main.dart` 硬编码 zh/en） | 中/英/**日** 3 种 + `tr`/`trParams` 全量本地化层（903×2 字典） | v1.4.16 |
| 思考块互相覆盖、堆在一起 | 按生成顺序逐块穿插渲染（思考→正文→工具交错）+ 流式计时、尾部 5 行 | v1.4.18 / 1.4.19 |
| 停止生成吞消息 | 后端统一 `persistFailure` 落库 → 找到真根因（前端 parts 的 `call` 未转 `ToolCall`）→ 删除终止兜底重取，不重载 | v1.4.17→1.4.19 |
| Toast 不消失 / 遮挡消息框 | Ticker 逐帧渐动 2 秒；生成中 toast 转消息框内联提示（绿/黄） | v1.4.15 / 1.4.19 |
| 冷却 21 亿秒、倒计时完不解除 | 全链路钳制 1~3600s + 启动清洗 + 前端单位错位修复 + 运行期自愈 + `invalid` 到期恢复 | v1.4.17 / 1.4.19 |
| IP 限流直接中断、静默重试 | 全部 Key 冷却 10s → 无限自动重试 → 状态条显示「已重试 x 次」 | v1.4.19 |
| 会话导入导出「只剩自有 AGN JSON」 | 用户主动要求**移除**了导入/导出功能 | v1.4.14 |
| 设置假开关、页面啰嗦 | 网关设置瘦身（仅留基本/路由策略/模型组/回收站）、移除配额与余额显示 | v1.4.14 |

所以报告第 5 节那张「缺陷清单」里，UI/状态类条目对当前版本已大面积失效；**仍成立的是下面 3.5 节那些**（我已逐项回查源码确认）。

### 3.3 盲区二：把「参照项目有」当成了「AGN 该补」

报告第 3 节列了 100+ 项缺失，附录还给「覆盖率」打分。但对照对象是 **Operit 49.9 万行 Kotlin / 14 个 Gradle 模块**、**RikkaHub 17.5 万行 Kotlin / 14 个模块 + Room 30 余个迁移**；AGN 是 **2.5 万行 Dart 的单 APK**。其中至少这些不是「加个功能」，而是**重写级**：

- proot Ubuntu 用户空间、PTY 多会话、SSH 工作区
- 无障碍 UI 自动化、MediaProjection 截屏、Shizuku 执行通道、蓝牙全套
- STT/TTS（47 文件 + 6 ASR/11 TTS 控制器）、本地 ONNX VITS
- MNN / llama.cpp GGUF 本地推理、虚拟形象三个原生模块
- 可视化工作流、浏览器 Agent（25 个 `browser_*` 工具）、媒体生成
- Room/ObjectBox 数据层 + 迁移体系、前台服务保活

它们的共同前提是 **JNI / 原生服务 / ContentProvider / PTY / 前台服务**，正是 Flutter + Dart 内嵌后端拿不到的能力（报告第 4 节第 8 点自己也点破了）。照单全收等于宣布重做一个 Kotlin 项目，且会把当前唯一的优势一起丢掉。

### 3.4 盲区三：忽略了 AGN 自己的定位优势

报告第 6 节客观列了 7 条相对优势，但第 8 节的优先级建议完全没呼应它们。最要紧的两条是**两个参照项目都没有**的：

- **单 APK 自给自足**：内嵌真实后端（isolate + 崩溃退避重建），装完即聊，不依赖外部服务；
- **内置 OpenAI/Anthropic 兼容 API 网关 + Key 池策略引擎**：排序键、冷却分类、小时桶统计、IP 限流检测、路由 dry-run、模型组——把手机变成带 Key 池的推理网关。

如果为了补齐原生 Agent 能力而迁 Kotlin / 拆模块，这个「网关 + 单包」定位就没了，而补齐后的产物在 Operit/RikkaHub 面前也没有差异化。**这是路线取舍，不是待办清单**。

### 3.5 盲区四：「镜像仓非活跃开发」结论不该迁移到项目本身

报告第 7 节据「GitLab 仅 26 次提交、README 指向外部 Release」推断这是「一次性搬运」。对**那个 GitLab 仓**成立；但本地主线是 v1.2→v1.4.19 连续 19 个版本、每轮带测试与交付的活跃迭代。结论对载体成立，对工程不成立。

### 3.6 仍成立、且我逐项回查确认过的真差距

以下是**在 v1.4.19 源码里核实仍然存在**的，也是真正值得排期的：

**P0 安全 / 数据安全（纯 Dart 可改，不动架构，性价比最高）**

| 项 | 本地源码证据（v1.4.19 实测） |
|---|---|
| `/v1/*` 与 `/ws` 鉴权绕过 | `bootstrap.dart:164` 仍只判断 `path.startsWith('api/')`；网关与 WS 不匹配 |
| CORS 全开 | `bootstrap.dart:152` 仍 `'access-control-allow-origin': '*'` |
| JSON 非原子写 + 损坏静默清空 | `store.dart:263` 仍 `writeAsStringSync` 直接覆盖；`load()` 的 `catch (_)`（:142）吞异常后重新 seed |
| API Key 明文落盘 | `store.dart` 全量 `jsonEncode` 无加密 |
| release 用 debug 签名 | `build.gradle.kts:39` |
| 权限虚高 / minSdk 33 | `build.gradle.kts:25` `minSdk = 33` |

> 其中「JSON 损坏即静默 seed」与本项目最高约束（**会话数据第一重要、丢失无法挽回**）直接冲突，我认为应排在最前。

**P1 链路断裂（Dart 层可改善，不需要原生能力）**

| 项 | 证据 |
|---|---|
| 工具串行 + 轮数硬编码 | `llm.dart:1135/1147` 串行 `for await _runTool`；`:1386` `static const _maxToolRounds = 4` |
| 搜索脆弱且静默失败 | `llm.dart:395` 仍是 `html.duckduckgo.com` 正则抓取 |
| 上下文字符粗估 | `llm.dart` `c.length ~/ 2 + 8` 预算循环 |
| 记忆字面匹配 | `relevantMemories()` 按 `contains` 计分 top5 |
| Anthropic 互译 usage 假数据 | `gateway.dart:396/490/600` 仍 `{'input_tokens': 0, ...}` |
| embeddings 501 | `gateway.dart:40` |
| ID 毫秒时间戳碰撞、rootfs 只下载不执行、Termux 输出不回传、迷你 WebUI 每次新建会话 | 报告 P1 #7/8/16/17，当前未变 |

**架构天花板项（MCP / 语音 / proot / 无障碍 / 工作流 / 浏览器 / Room / 本地推理）**：确实缺，但性质是「另一个项目」，见第四节边界。

---

## 四、务实分期 Todolist

> 原则：**先保证数据不丢、服务不被白嫖，再改善 Agent 链路质量，最后才谈能力扩张**；每一期都保持「单 APK + 内置网关」定位，不引入 Kotlin 原生模块。

### 第 0 期 — 本轮（✅ 已随 v1.4.20 交付完成）

- [x] 深度思考 + 本规划文件
- [x] 修 API Key 状态自动刷新（周期性主动重取，见第二节）
- [x] 补该 bug 的前端回归测试（6 条 `needsKeyStatusPoll`，`flutter test` 27→33）
- [x] `flutter analyze` / `flutter test` / `dart analyze` / `dart test` 全通过
- [x] 版本号 `1.4.20+28`、后端三处版本串同步、交接说明「二〇」节
- [x] 构建 APK + AOT 冒烟 + 源码包 + 交付

### 第 1 期 — P0 安全与数据加固（✅ v1.4.22 已收口，全部打勾）

- [x] `_auth` 中间件覆盖 `/v1/*` 入站与 `/ws` 升级请求（并一并覆盖 `/api/*`）；`api/health` 保持豁免；三种 token 传参
- [x] CORS 去掉通配符：仅同源 / 本地来源回显具体 origin
- [x] **JSON 原子写**：写 `.tmp` → `rename` 替换；损坏时保留 `.corrupt.<时间戳>.json` 备份 + 抛异常 + 原件不动，绝不静默 seed
- [x] 每条补后端测试（鉴权绕过回归 9 条、CORS 4 条、原子写与损坏备份 2 条；`dart test` 33→48）
- [x] release 正式签名**配置**（`key.properties` 存在则正式密钥，否则回退 debug；模板 `android/key.properties.example`，密钥入库排除）
- [x] 回环豁免（`HttpConnectionInfo.remoteAddress.isLoopback`）——保证鉴权开启后 App 内嵌后端仍可零改动直连；真实服务 e2e 已验证
- [x] 启动告警（监听所有网卡但未开鉴权时写 warn）
> **✅ 第 1 期已收口（v1.4.22，用户逐项拍板）**：原话「广播局域网不动。key加密随便弄一下就行。瘦身什么的也随便。你权限随便申请，反正没后门代码，自用而已。」以下 4 项不再是待办。

- [x] `broadcast_lan` 默认关闭 → **永久不改**（用户明确「广播局域网不动」）。保持 v1.4.4 已验收的「OOBE 完成自动开局域网」，由 v1.4.21 鉴权 + 回环豁免 + 启动告警兜底。以后任何规划都不得再提这一项。
- [x] API Key 落盘不明文 → **按「随便弄一下就行」做轻量混淆**（v1.4.22 新增 `key_cipher.dart`：随机盐随文件、密文前缀、老明文平滑升级、内存明文零改动）。**如实标注：这是防明文可见的混淆，不是密码学安全加密，不接 Android Keystore**——此前「不做假加密」的顾虑因用户明确降级要求而解除，但强度不夸大。
- [x] Manifest 权限瘦身 → **不做名义瘦身**（用户「权限随便申请，自用」）。`CAMERA/RECORD_AUDIO/LOCATION` 被 `MainActivity.kt` 权限探测真实引用，删除会破坏 OOBE/调试器。
- [x] release 正式密钥**实签** → **不再作为待办**：配置已就绪（`key.properties.example`），用户未提供 `.jks` 与口令，无密钥时回退 debug 签名，不阻塞交付。

### 第 2 期 — P1 链路补强（✅ v1.4.23 已完成，8 项全部落地）

- [x] 工具并行执行（`Future.wait`）+ 轮数上限改为可配置
- [x] 上下文预算改真 token 估算（或至少按中英文分别估）+ 超长历史摘要压缩，不再 `break` 丢弃更早历史
- [x] 搜索可配置（至少 2~3 家 + 自定义 endpoint）+ 失败**可见**（当前静默返回空）
- [x] ID 生成改 UUID / 单调递增，消除毫秒碰撞
- [x] Anthropic 互译 usage 回填真实 token 数；`embeddings` 明确 501 文案保留
- [x] 记忆检索改良（同义/关键词加权/时间衰减，仍不引入向量库）
- [x] 工具输出分级（当前 `_clip` 统一截 6000 字符）
- [x] rootfs 与 Termux 入口：诚实标注「仅下载解压 / 不回传输出」，或移除入口，不再让功能名不副实

### 第 3 期 — 扩展能力（✅ v1.4.23 已完成，3 项全部落地）

> 范围已按 v1.4.21 用户指令收缩：**仅以下三项，不含任何市场/商店/在线分发类功能**。

- [x] MCP 客户端：先做 stdio / SSE 两种传输的 Dart 实现（**不必然需要 Kotlin**），工具动态注册进现有 function calling 循环
- [x] 角色卡 Tavern JSON / PNG 导入导出
- [x] 语言扩到 4~5 种（复用 v1.4.16 的 `tr` 层，边际成本低）

### 🔴 永久排除边界（用户 2026-11-07 明确指令，非待办、非延期、不再讨论）

> 原话：**「skill市场和插件市场不做」**。

- **永久排除**：Skills 市场 / Skill 商店、插件市场 / Plugin 商店，以及任何形式的**在线市场、商店、生态分发、第三方扩展在线安装与浏览**能力。
- **理由**：用户明确决策，不因《差距全分析》报告或参照项目（Operit / RikkaHub）拥有同类功能而重新引入；报告中的「扩展生态」类建议一律不采纳。
- **与现有功能的区分**：App 内已存在的「Skills / 提示词包」本地管理（v1.4.11 开放的本地加载与编辑）属于**本地功能**，不是市场，保留且不受本条影响；本条排除的是「在线市场」这一形态。
- **执行约束**：后续任何一期规划、施工、交接说明、测试提示词，均不得把市场类功能列入待办或「待评估」；若某需求疑似命中，先按本条判定为排除，不单独上报请求确认。

### 明确不承诺的边界（不是待办，是取舍）

以下在「保持 Flutter/Dart 单 APK + 内置网关」的定位下**不建议排期**，硬做等于推翻架构且会丢掉相对优势：proot Ubuntu 真实执行、无障碍 UI 自动化、MediaProjection 截屏、STT/TTS 语音、本地 MNN/GGUF 推理、媒体生成、浏览器 Agent、可视化工作流、Room/ObjectBox 迁移体系、虚拟形象。

> 若你希望 AGN 向「原生 Android Agent 平台」演进，那是一次架构重置（新项目级决策），应先单独立项评估，而不是往现有分期里塞。

> **⚠️ 本段已被 2026-11-10 路线转向推翻（保留原文仅为决策留痕，不再作为排期依据）**：用户明确「第二层……是项目意义的存在，除 tts、stt 语音类（整个应用程式完全静音，任何有声音的都可不做）其他我觉得都得做，虚拟形象暂时不做」「可转向原生 agent 平台，应用定位完全就是模仿 operit 并在他基础上优化和引入功能」「我的要求只是必须用 rust+flutter」。即上列 proot / 无障碍 / MediaProjection / 本地推理 / 无声媒体生成 / 浏览器 Agent / 可视化工作流 / Room-ObjectBox 等**全部解禁为待办**（见 `/workspace/AGN-路线转向-完整待办清单.md` P1），仅 **TTS/STT 及一切发声、虚拟形象、Skill/插件在线市场**维持不做/暂缓。**`🔴 永久排除边界`（在线市场）继续生效、未被推翻。**

---

## 五、需要你拍板的分叉点

1. **是否启动第 1 期（P0 安全加固）？** 我的建议是「是」：不改架构、纯 Dart、每项正确都有明确回归测试，且其中「JSON 原子写 + 损坏不静默清空」直接保护你最看重的会话数据。
2. **路线确认**：继续强化「单 APK 自给自足 + 内置推理网关」这个差异化定位（第 1~3 期都在该框架内），还是要转向原生 Agent 能力（需要另立项目）？
3. **第 2/3 期的优先级**：你更在意「工具/Agent 链路质量」还是「MCP/角色卡这类扩展生态」？

**✅ 拍板结果（v1.4.21，用户原文「推送gitlab。以后也自动推送。skill市场和插件市场不做。开始施工」）**：

- 分叉点 1 → **启动第 1 期**，已开工并落地核心七项（见第四节第 1 期打勾项）。
- 分叉点 2 → **继续「单 APK 自给自足 + 内置网关」定位**，不转向原生 Android Agent 平台。
- 分叉点 3 → 扩展生态中的**市场类整体永久排除**（见「🔴 永久排除边界」）；第 3 期仅保留 MCP / 角色卡 / 多语言三项，其优先级仍待定。
- 额外固化 → **每版交付自动推送 GitLab**，`publish` 为交付收尾固定步骤，写入交接说明。

**v1.4.22 补充**：用户追加「广播局域网不动 / key 加密随便弄一下 / 瘦身随便 / 权限随便申请，自用」。第 1 期 4 项挂起已全部关闭（见第四节第 1 期），另补修了 v1.4.17 遗留的「附件显示在用户消息下方」。

本文件状态：**第 0 / 1 / 2 / 3 期全部完成**。

> **v1.4.23 收口（用户「继续直到完成所有（可留一小部分），可开子 agent 加速」）**：第 2 期 8 项 + 第 3 期 3 项共 11 项，用「文件独占矩阵」拆给 6 个子 agent 并行施工，主 agent 统一接线 / 版本 / 文档 / 构建 / 推送。新增回归 106 条，后端 `dart test` 132/132、前端 `flutter test` 75/75。🔴 Skill / 插件市场永久排除边界继续生效，本版未实现任何市场类功能。
>
> **如实保留的一小部分**（非遗漏，按用户「可留一小部分」取舍）：App 内暂无 MCP 配置 UI（server 经 REST 管理）；角色卡 PNG 内嵌导出未做（仅 .json）；ko / zh_hant 为渐进补全（各 168 条核心词条，其余按回退链显示）；MCP 无 resources/prompts/分页/自动重连；上下文摘要为规则压缩而非 LLM 生成。详见《AGN-交接说明.md》「二四」节。

---

> **v1.4.24（用户上传《AGN-v1.4.23-复比-剩余差距.md》并「continue」）**：按报告 §6 优先级推进——**P0 三项全部落地**（MCP stdio 的 Android 可执行前提探测与明确降级、Termux 输出回传、根 README 改真实技术栈）；**P1 第一批四项**（8 家搜索 provider + 网页正文抓取、本地 Skills 协议 SKILL.md + frontmatter + 渐进加载、MCP App 配置 UI + 按工具启用）；顺手修 §4 的图片魔数 MIME / base64 缓存、迷你 WebUI 会话复用、版本号三处一致。4 子 agent 文件独占并行，主 agent 统一接线 / 版本 / 文档 / 构建 / 推送。🔴 市场类永久排除继续生效，本版 Skills 为纯本地文件协议、无任何在线安装 / 浏览 / 分发。
>
> **按报告 §6 留待后续**（不冒充已完成）：Provider 抽象层 + Responses / Anthropic / Gemini 原生上游 + 模型能力注册表（P1 第一批的协议层部分）、逐工具三档权限 / 工具进度与后台任务、消息 FTS / 收藏 / 文件夹、多模态输入与 PDF / DOCX 解析、完整 Web 端、WebDAV / S3 云同步、语言全量 8 语、角色级能力绑定 / Lorebook / Tavern PNG 导出、翻译页 / AskUser 等辅助工具、B 类原生 7 项。本文件「第 0 / 1 / 2 / 3 期全部完成」的结论不变；以上为复比报告新拆出的后续排期项，按 P1 第二批 → P2 顺序推进。

---

## 五·补、v1.4.25 施工收口（按《复比-剩余差距》§6 P1 第二批 + P2）

| 报告项 | 状态 |
|---|---|
| P1 ⑧ 逐工具三档权限持久化 + 工具编排 | ✅ `tool_permissions.dart` + `/api/tool-permissions` + `llm._needsConfirm/_isToolDenied` |
| P1 ⑨ 消息 FTS / 收藏 / 文件夹 | ✅ `message_index.dart` + `conversation_meta.dart` + 4 条 REST + `message_search` 工具 |
| P1 ⑩ 附件缓存 + 多模态输入 + PDF 解析 | ✅ `document_parser.dart` / `attachment_cache.dart` + `parse_document` / `ocr_image` 工具 |
| P2 ⑪ 迷你 WebUI 复用会话 + Markdown | ✅ 会话列表/历史切换 + Markdown 基础渲染 |
| P2 ⑫ WebDAV / S3 + 自动备份 | ✅ `cloud_sync.dart` + `/api/sync/*` |
| P2 ⑬ 语言全量 8 语 | ✅ `extrasStrings` 61 键 × 8 语 + 全局 tr 增 fr/de/es |
| P2 ⑭ 角色级绑定 / Lorebook / Tavern PNG | ✅ `tavern_card.dart` / `lorebook.dart` + 后端注入与输出过滤 |
| P2 ⑮ 翻译页 / 快捷消息 / AskUser / 定时触发 | ✅ `ExtrasScreen` 六 Tab + 后端 Timer + 收件箱 |
| §3 A1 Provider 抽象层 / 原生上游 / 注册表 / 预设 | ✅ `provider_spec.dart` / `model_registry.dart` / `upstream_adapter.dart` |
| §3 A1#11 `/v1/embeddings` | ✅ 条件转发（未配置仍 501 明确文案） |
| §3 A4#37 MCP resources / prompts / 分页 / 重连 | ✅ `mcp_extensions.dart` + `McpManager.callRaw` + 4 条 REST |

🔴 **Skill 市场 / 插件市场 / 在线商店分发永久排除**，本版所有能力均为本地协议与 REST，无任何在线安装 / 浏览 / 分发。广播局域网、权限、Key 混淆、签名维持 v1.4.22 决策。

---

## 五·补二、v1.4.26 收口（§3 A 类散项 + 高级设置页，4 子 agent 并行）

v1.4.25 已把 §6 主线（P0 三项 / P1 ④~⑩ / P2 ⑪~⑮）全部打勾。本版收口 §3 中未排入主线的 A 类散项，并把此前只有纯函数层的能力接线到真实主循环。

| 报告项 | 状态 |
|---|---|
| §3 A2#23 提示词 transformer 链（think 标签 / 正则 / 模板 / 文档前置 / 时间提醒） | 已完成：`transformers.dart` + `buildSystem()` 末尾应用，未配置严格 no-op |
| §3 A2#24 渲染配置开关（Mermaid / 代码行号 / 思考展开行数 / 字体缩放） | 已完成：`normalizeRenderConfig()` + `done.render_config` 下发 + 前端页面读写 |
| §3 A5 工具 Hook / 沙箱 / 测试器 | 已完成：`tool_runtime.dart` pre/post Hook + `isPathAllowed()` 沙箱白名单 + `_runToolWrapped()` 统一包装 |
| §3 A6 工具进度面板 / 后台命令 / 统计 | 已完成：`ToolStats` + `BackgroundTaskBoard` + `/api/advanced/tool-stats` / `/tasks`，前端统计与任务板 Tab |
| §3 A7 深度搜索多轮与引用标注 | 已完成：`research_kit.dart` 多轮查询 / 去重编号 / `formatCitations()` / `citeInText()`；默认不伪造命中 |
| §3 A9 记忆图谱 / 文档分块 / consolidation | 已完成：记忆空间、段落优先分块 + overlap、线索句抽取、按标题归一化合并、检索配置与空间过滤 |
| §3 A10 辅助工具集（图表 / 日历 / AskUser / 配置分享 / 模板 / Git / 时间 / 模式注入） | 已完成：`research_kit.dart` 12 类辅助 + `/api/advanced/assist` 分派，分享串剔除密钥 |
| 模型能力探测 / ETag 刷新判定 | 已完成：`parseETag()` / `shouldRefreshModels()` |
| 角色绑定 UI 与高级设置承载页 | 已完成：`AdvancedScreen` 六 Tab + 顶栏入口 + 8 语独立词条 |

**保留边界**：Skill / 插件在线市场、在线商店、生态分发永久排除；广播局域网、Key 轻量混淆、权限不瘦身维持既有决策。§6「评估后再定」的 B 类 7 项 + A/B 混合 3 项（Shizuku ADB 通道、悬浮窗、Tasker/Intent、蓝牙、SAF、前台服务保活、JS 运行时、PTY 会话、桌面小组件）仍需新增 Kotlin 原生通道，与「不转向原生 Agent 平台」路线冲突，**保持不实施**，不冒充完成。若需真正「全部完成」且包含这些项，须用户明确改路线或单独授权。

---

## 五·补三、v1.4.27 路线转向第 0 期（Rust 核心层 + 广播局域网 + WebUI v2 + 假 ✅ 清零）

> **用户拍板**：方案 **B · Rust 核心层 + Dart 编排**（`agn-core` 以 C ABI `.so` 提供性能/密码学/编码原语，Dart/shelf 继续做 REST/WS/SSE 编排，Flutter 继续做 UI）；「直接一步步执行所有操作，中途如中断就可直接当中场休息，不需要分阶段执行」。完整新待办基线见 `/workspace/AGN-路线转向-完整待办清单.md`。

**第 0 期（P0 架构地基）出口条件全部达成**：

| P0 项 | 状态 | 关键产物 |
|---|---|---|
| P0-1 Rust 形态定型 | ✅ 方案 B 落地 | `agn-core/`（零依赖 C ABI）、`agn_ffi.dart`（dlopen + 优雅降级）、双平台 `.so` 打进 APK |
| P0-2 性能护栏 | ✅ 建立 | Rust 入后端 isolate 热路径、`/api/rust`+`/api/rust/bench` 微基准、`done.content_digest`/`rust_engine`、启动日志 |
| P0-3 广播局域网重做 | ✅ 且「别修坏」 | `/agn.json` 发现、`/api/lan/status`、IPv4 枚举、带超时后台自检；冷启动 e2e 5/5、冒烟局域网 URL 真实可访问 |
| P0-4 WebUI 完整可用 | ✅（简要但对齐） | `web_ui_v2.dart`：会话 CRUD / WS 流式 / 停止 / 思考工具块 / 设置 / 错误可见 / 重连 / 先转义再渲染；14/14 |

**顺带关闭的部分 P2/P3**（不冒充全部）：13 个 advanced 工具注册进主循环 `_toolSchemas()`/`_runTool()`（档案 C1 清零）、`deep_research` 真实联网不伪造命中、后台任务 `pendingNotifications()` 注入 `buildSystem()`（C3 闭环）、工具测试器/Mermaid/QR 三处假开关如实降级。Mermaid 真渲染、QR 真二维码、记忆图谱、ToolPkg、ko/zh_hant 主字典全量、翻译历史落盘等仍属 P2 待办。

**全量验收**：Rust `cargo test` 14/14 + `clippy` 0 warning + C ABI smoke 16/16；后端 `dart analyze` 0 issue、`dart test` **550/1skip**；前端 `flutter analyze` 0 error/0 warning、`flutter test` **161/161**；AOT 冒烟 **30/30**（含 `.so` 缺失降级不崩）；APK `versionCode=35`、源码包 226 文件含 `agn-core/`。真实 `data/` 未触碰。

**🔴 永久排除边界（在线市场）继续生效**；TTS/STT 及一切发声、虚拟形象维持不做/暂缓。**P1 第二层 8 项 + B 类 10 项 + P2 A 类 16 项 + 六项收尾为第 1~3 期长期任务，本版未实施**（非遗漏，按新待办清单分期）。

---

## 五·补四、v1.4.28 自动推进第 1 批（P2 可软件化项 + 六项收尾 + 档 C 清零）

> 用户「继续推进 P1、P2、P3，可以分多个版本交付，每完成一些交付一个版本，也就是自动继续」。本版为第 1 批：**纯 Dart/Rust 可完整验证**的软件能力。完整清单见 `/workspace/AGN-路线转向-完整待办清单.md` §11。

| 清单项 | 状态 | v1.4.28 落地 |
|---|---|---|
| P2 A-1 HTTP 代理 | ✅ | `http_proxy.dart` 配置层 + `llm.dart` 真实 `findProxy`/`authenticateProxy`；回环强制直连；未配置不触碰网络路径 |
| P2 A-3 子 Agent / A2A | ✅（软件层） | `sub_agent.dart` 纯逻辑 + `delegateToSubAgent()` 真实上游 + REST CRUD/Card/委派；无 Key 如实失败 |
| P2 A-10 QR 真二维码 | ✅ | Rust `qr.rs` 零依赖编码器 + C ABI + Dart FFI + 前端 `CustomPainter`；纯 Dart 降级不伪造 |
| P2 A-11 Mermaid 真渲染 | ✅（子集） | `mermaid_graph.dart` + `mermaid_view.dart` flowchart/graph TD\|LR 子集；不支持时序/甘特如实回退 |
| P2 A-12 工具测试器接线 | ✅ | `main_screen.dart` 顶栏入口 → 真实 `/api/tools/run`，副作用工具拒绝 |
| P2 A-13 记忆图谱 | ✅ | `memory_graph.dart` 节点/边/最短路径/聚类 + REST 写入读回 |
| P2 A-14 ToolPkg | ✅（本地） | `tool_pkg.dart` manifest 校验/注册计划/权限裁剪；在线分发字段拒绝（G8） |
| §4.2-17 ko/zh_hant 主字典全量 | ✅ | 168 → 918 条，覆盖 100%（覆盖非质量），字表/机器辅助译文如实标注 |
| §4.2-18 翻译历史落盘 | ✅ | `extras_screen.dart` 写入 + 启动回填 |
| §4.2-19 models.dev 快照 | ✅ | 内置 12 家 / 31 模型，标 `builtin-snapshot`，不伪造实时 |
| §4.2-20 消息队列闭环 | ✅ | `/api/inbox/push` 入队（+ 原有 `buildSystem()` 通知注入） |
| §4.2-21 渲染配置 | ⚠️ 部分 | 后端下发与 REST 写入已全；**前端真生效仍需后续核验**，不冒充完成 |
| §4.2-22 WebUI v2 深度体验 | ⏳ | 留待 v1.4.30 |
| P3 档 C | ✅ 部分 | 22 端点 + 6 主循环工具 + 前端真渲染/真二维码/测试器接线，假 ✅ 进一步清零 |

**全量验收**：Rust `cargo test` 29/29 + `clippy` 0 warning + C ABI smoke 全 PASS + `build.sh` exit=0；后端 `dart analyze` 0 issue、`dart test` 723/1skip；前端 `flutter analyze` 0 error/0 warning（250 info）、`flutter test` 210/210；AOT 冒烟 51/51；APK `versionCode=36` 且 arm64 `.so` 打入；AOT 10.4 MB。真实 `data/` 未触碰。

**旧测试口径修正**：`v1423_i18n_test.dart` 的 3 个「渐进补全」断言随全量字典升级失效，已更新为新事实；新测试 `v1428_i18n_full_test.dart` 严格校验译文质量（韩文字符 / 繁体特征字 / tr 行为）。前端全量重跑 210/210、0 失败。

**仍待后续期**：P1 第二层 8 项 + B 类 10 项（需 Kotlin 平台通道 / 真机权限，v1.4.29）、P2 A 类剩余（OAuth / SSH-SFTP / 代码编辑器-Diff / 多角色群聊 / 角色卡 AI 生成 / 并行对话 / 自定义 JS 搜索 / Material 3 细粒度主题 / 内置浏览器 Agent 化 / 渲染配置前端真生效，v1.4.30）、参照基线切 Operit 当前版。**🔴 永久排除边界（在线市场 / 一切发声 / 虚拟形象）继续生效。**

---

## 五·补五、v1.4.29 自动推进第 2 批（原生能力平台通道骨架 + Rust 重能力渐进）

> 用户「继续推进 P1、P2、P3，可分多版交付、自动继续」第 2 批。承接上一批「P1 第二层 8 项 + B 类 10 项（需 Kotlin 平台通道 / 真机权限，v1.4.29）」的排期。完整清单见 `/workspace/AGN-路线转向-完整待办清单.md` §11。

### 🔴 本版最重要的一条：诚实边界（G7「不冒充完成」）

用户强调「第二层是项目意义的存在，除 TTS/STT 及一切发声外都得做」。但 P1 第二层 8 项 + B 类 10 项的**系统级真执行需要真机 + 用户授权**（无障碍点击 / MediaProjection 截屏 / proot 真跑 / 本地 GGUF 推理 / Shizuku ADB 执行 / 前台服务 / 悬浮窗 / QuickJS-JNI / PTY 多会话等），构建环境无法完整验证。因此本版：

- **只交付可离线完整验证的三层地基**，能力矩阵 `implemented_on_device` 恒为 **0**，状态只有 `primitive_ready / skeleton / needs_permission / needs_device`，**没有 `done` / `implemented` / ✅**。
- **绝不注册会在启动时被系统实例化、但代码尚不存在的组件**（用户：「别修坏，这个之前直接导致应用打不开」）：Kotlin 只做真实权限/硬件状态探测与安全设置跳转，Manifest 只加 3 条 `<uses-permission>`，MainActivity 仅追加 2 行注册。
- 系统级真执行明确留待后续真机版本，**非遗漏、按分期**。

### 三层地基

| 层 | 交付 | 验证 |
|---|---|---|
| ① Rust 重原语 | `agn-core/src/native_ui.rs`（4 op：无障碍树扁平化/查询、帧 RLE/差分）+ `native_exec.rs`（7 op：PTY/ANSI、工作流 DAG 拓扑/环检测、增量写 patch、proot 静态校验、GGUF 头解析），统一 `agn_native_dispatch(op, payload)` C ABI | 模块内完整单测 + `cargo clippy` 0 warning + `tests/smoke.c` 真实 C 链接 11 用例 |
| ② Kotlin 平台通道 | `NativeCapabilities.kt` 独立 `agn/native` 通道，`probeAll` 真实探测 10 项权限/硬件状态（`available` 恒 false）+ 6 系统设置跳转 + SAF/权限/设备信息 | APK 构建实证 Kotlin 编译通过；逐项 try/catch 不崩 |
| ③ 诚实矩阵 + REST + 前端 | `native_capabilities.dart` 18 项矩阵；`api_v1429.dart` 8 条 REST（矩阵 / 分派 / 探测归一化 / 健康自检）；`NativeCapabilitiesScreen` 醒目 disclaimer + 分组卡片 + 4 色状态徽标 | 后端 37 用例、前端 12 用例、AOT 冒烟覆盖全部端点 |

### 18 项能力状态分布

- `primitive_ready`（8 项，带 rustOps）：proot / 无障碍 / MediaProjection / 本地推理 / 可视化工作流 / 存储迁移 / PTY / MCP stdio —— 均为**数据层原语已就绪**，真执行仍需真机。
- `skeleton`（8 项，带 channelMethods）：Shizuku ADB / 悬浮窗 / Tasker / 蓝牙族 / SAF / 前台服务 / 浏览器 Agent / 小组件 —— Kotlin 通道已接线探测/跳转。
- `needs_device`（2 项）：无声媒体生成 / JS 运行时。
- 全部 18 项 `needsDevice == true`。

### 全量验收

Rust `cargo test` **149/149** + `cargo clippy --all-targets --release -- -D warnings` **0 warning** + C ABI smoke **32 项全 PASS** + `build.sh` exit=0（17 个 `agn_*` 符号、双平台 `.so` 重建）；后端 `dart analyze` 0 issue、`dart test` **760/1skip**；前端 `flutter analyze` 0 error/0 warning、`flutter test` **222/222**（修正 1 处 disclaimer 文案重复断言）；AOT 冒烟 `smoke_v1429.py` **71/71**（矩阵 / 11 op 真实调用 / `.so` 缺失降级不伪造 / 旧端点零回归）；APK **84.2 MB**，`versionCode=37 / versionName=1.4.29`、arm64 `.so` 打入、**Kotlin 编译通过**；源码包 **252 文件 / 1.99 MB**；`publish 1.4.29` + 文档二次 sync + 远端核验。真实 `data/` 未触碰。

**仍待 v1.4.30**：P2 A 类剩余（OAuth / SSH-SFTP / 代码编辑器-Diff / 多角色群聊 / 角色卡 AI 生成 / 并行对话 / 自定义 JS 搜索 / Material 3 细粒度主题 / 内置浏览器 Agent 化 / 渲染配置前端真生效）、WebUI v2 深度体验、参照基线切 Operit 当前版。**系统级真执行（后续真机版本）与 🔴 永久排除边界继续生效。**

---

## 五·补六、v1.4.30 自动推进第 3 批（会话编排与创作能力）

> 用户「继续推进 P1、P2、P3，可分多版交付、自动继续」第 3 批。承接 v1.4.29「系统级能力地基已交付、真执行需真机」的排期，本批**只做纯软件可离线完整验证**的 P2 A 类 + 六项收尾，不碰需真机 / WebView / 平台通道 / 新语言运行时的项。完整清单见 `/workspace/AGN-路线转向-完整待办清单.md` §11。

### 🔴 本版最重要的一条：从「配置层」走到「真接线」

核实文件 §4.2-21 在 v1.4.28 只做到后端下发 + REST 写入，前端未真接（标 ⚠️ 部分）；档 C 也反复强调「避免假开关复归」。本版 6 项全部**真接主循环 / REST / 前端渲染**：

- **并行对话不是数据层**：修掉 `LlmService` 单例 6 个请求级字段 + `bridge` 在多流并发时互相覆盖的**真实缺陷**，用 Dart Zone 做请求级隔离（async/await 自动传播，llm.dart 30+ 读取点零改动、单流旧行为逐字不变）。
- **代码 Diff 走 Rust**（G1/G2），不引新 pub 依赖；`.so` 缺失如实 503，不伪造结果。
- **角色卡不伪造内容**：只交付结构化 prompt / 解析 / 校验，`upstream_called=false`，AI 真生成需上游 Key。
- **渲染配置真生效**：`ConfigurableContentView` 按 7 键真渲染，`main_screen._md()` 按内容真切换，纯文本零回归。

### 六项交付

| 清单项 | 交付 | 验证 |
|---|---|---|
| P2 A-4 并行对话 | `parallel_chat.dart` 任务表 + `llm_context.dart` Zone 隔离 + `llm.dart` getter 化 + `kBridgeZoneKey` + `chat.dart` 真接线 | 后端 51 用例（含交错 Zone 零串扰） |
| P2 A-8 多角色群聊 | `group_chat.dart`：@ 解析 / 三策略调度 / 独立历史；REST 7 端点 | 后端 85 用例（与 A-9 合计） |
| P2 A-9 角色卡生成 | `card_generator.dart`：prompt / 解析 / 校验；REST 3 端点 | 同上 85 用例 |
| P2 A-6 代码 Diff | `agn-core/src/diff.rs` 3 op（LCS / stat / patch）链入统一 C ABI；`/api/code/diff` | Rust 单测 + C ABI smoke + AOT 冒烟真实调用 |
| §4.2-21 渲染配置 | `render_config.dart` + `configurable_content_view.dart` + `main_screen` 接线 | 前端 70 用例（含 widget 真生效） |
| §4.2-22 WebUI v2 | `web_ui_v2.dart` 并行流式隔离 / 会话搜索 / 导出 / 快捷键 / 重试 / 重连 | 后端 Dart 常量编译 + AOT 冒烟 WebUI 段 |

配套：`api_v1430.dart`（17 条 REST）、`OrchestrationScreen` 四 tab 页 + 独立词条、`agn_api.dart` 17 个 v30 方法、`tools/smoke_v1430.py` / `pack_source_v1430.py`。

### 全量验收

Rust `cargo test` **202/202**、`cargo clippy --all-targets --release -- -D warnings` **0 warning**、C ABI smoke **38 项全 PASS**、`build.sh` exit=0（17 个 `agn_*` 符号、双平台 `.so` 重建）；后端 `dart analyze` **0 issue** / `dart test` **896 通过 / 1 skip**；前端 `flutter analyze` **0 error / 0 warning**（263 info）/ `flutter test` **292/292**；WebUI 常量编译 50933 字符、10 项标识全 true；AOT 冒烟 `smoke_v1430.py` **104/104**；AOT 二进制 **10.08 MiB**；APK **84.8 MB**（`versionCode=38` / arm64 `.so` 打入）；源码包 **265 文件 / 2.06 MB**。真实 `data/` 未触碰。

> 收尾期间发现并修掉 1 处真实回归：v1.4.30 把 WebUI 标题升级为「AGN WebUI · v1.4.30 · 简要版」，打断了 `v1427_webui_test.dart` 锁定的「AGN WebUI · 简要版」连续子串；已放宽为兼容可选版本号的正则，结构断言不变，后端测试重跑回 896/1skip 全绿。另修正 3 处文档虚写：`/api/render/config` → `/api/v1430/render/config`（后端 README 与路线清单）、`pack_source_v1430.py` 注释声称纳入根 `tools/*.py`（实际由 sync 单独推仓库）。

**v1.4.31 已收口软件侧（无需真机、可离线完整验证）**：OAuth2 账号态、SSH/SFTP 工作区数据层、浏览器 Agent 数据层、自定义 JS 搜索（Rust 子集原语）、Material 3 取色算法、角色卡真上游生成、C5 文档口径修正 —— 详见《AGN-交接说明.md》「三二」节，全量验收 Rust 219/219 + 后端 923/1skip + 前端 292/292 + AOT 冒烟 127/127。

**v1.4.32 已收口（真机侧先行，用户「先尝试，如实在不行就放着我稍后测试」）**：修正两项「需真机」误判 —— 真实 SSH/SFTP 传输（`dartssh2` 纯 Dart，真实 OpenSSH sshd 端到端 7/7）与 OAuth2 token 端点真交换（真实 `HttpClient`，本地真实 HTTP provider 9/9）**均无需 Android 真机**，已真跑通；顺带修掉 `../../etc/passwd` 真实路径穿越缺陷与 chunked→固定 `Content-Length` 兼容问题。C6 参照基线切到 Operit 当前版 v1.12.2（main `7a39941bad80`）并纳入 Operit 2（Rust + Flutter）。Android 12+ 动态取色 Kotlin 通道 + Dart 回落编译验证、QuickJS NDK 交叉编译地基（arm64 `.so` + linux 真求值 43）已交付。详见《AGN-交接说明.md》「三三」节与《AGN-待真机测试清单.md》。全量验收 Rust 219/219 + 后端 943/8skip + 前端 297/297 + AOT 冒烟 142/142 + APK 90.1 MB（versionCode=40）+ 源码包 279 文件 / 2.14 MB。

**仍待真机 / 授权（非遗漏，按分期如实留待）**：WebView 真 OAuth 授权页 UI（T2，**本版未实现**）、浏览器 WebView 真渲染与 Agent 交互（T3，**本版未实现**）、QuickJS-JNI 完整引擎（T4，地基已备、JNI 桥未接）、Android 12+ 壁纸动态取色真机有效性（T1，通道已编译）、18 项系统级真执行（T5）。**🔴 永久排除边界（在线市场 / TTS-STT 及一切发声 / 虚拟形象暂缓）继续生效。**

---

## 六、每期统一验收口径

沿用既有交付闭环，任何一期完成都必须满足：

| 检查 | 标准 |
|---|---|
| 后端 `dart analyze` / `dart test` | 0 issue / 全通过（新增功能必须带回归用例） |
| **Rust `cargo test` / `cargo clippy` / C ABI smoke**（v1.4.27 起） | 全通过 / 0 warning / 真实 C 程序链接 `.so` 验证导出符号；双平台 `.so` 构建成功 |
| 前端 `flutter analyze` / `flutter test` | 0 error / 0 warning / 全通过 |
| AOT 冒烟 | `/api/health` 的 version 与 pubspec 一致；**Rust 引擎真实接入 + `.so` 缺失降级不崩 + 局域网 URL 真实可访问** |
| APK（aapt） | versionCode / versionName 与版本号一致；**`lib/arm64-v8a/libagn_core.so` 确认打入** |
| 交付物 | 成品 APK + 完整源码 zip（含 `agn-core/`）+ AOT 二进制 + 顶层 linux `.so` + 交接说明新增变更节 |
| 性能基线 | 每期发布前 C ABI bench / 冷启动 / 局域网自检基线对比，无回归才允许 publish（G2 不卡顿） |
| 数据安全红线 | **任何改动不得触碰 `data/` 真实用户数据；测试一律用临时目录** |

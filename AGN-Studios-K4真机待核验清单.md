# AGN-Studios v3 审计修复：待核验功能清单（K4）

> 创建：第五十九批收官后（2026-11-26，基于 v3 报告全量推进指令）。
> 口径：**代码级已实现但未经真机核验**的功能全部登记在册。
> 用途：构建恢复后（APK 构建环境当前叫停中），按本清单逐项真机测试并 debug。
> 状态标记：`待核验`（代码+单测已过，等真机）/ `已知风险`（环境依赖，可能需修）

## 〇、总路线图（全量推进，进度 13/20）
| # | 批 | 内容 | 状态 |
|---|---|---|---|
| 1 | 55-59 | P0+P1（B1/B2/401/搜索/Mermaid/图表/统计页） | ✅ 已推 |
| 2 | 60 | P2 B8 消息收藏 UI（REST 已有 UI 无） | ✅ 已推 |
| 3 | 61 | P2 B7 fork 复制附件 | ✅ 已推 |
| 4 | 62 | P2+ 音乐播放（MediaSession 控制） | ✅ 已推 |
| 5 | 63 | P2+ Tasker 集成（trigger_tasker_event 类动作） | ✅ 已推 |
| 6 | 64 | 不完整#12 OAuth 授权页设置入口 | ✅ 已推 |
| 7 | 65 | 不完整#14 快捷消息绑定助手面板 | ✅ 已推 |
| 8 | 66 | 不完整#2 浏览器 Agent 补 8 工具 | ✅ 已推 |
| 9 | 67 | 不完整#22 占位符变量 12 个 | ✅ 已推 |
| 10 | 68 | 不完整#24 QR 扫码导入 Provider | ✅ 已推 |
| 11 | 69 | 不完整#13 用量逐次记录（tag/provider/params/usage） | ✅ 已推 |
| 12 | 70 | 不完整#3 QuickJS Tools 代理+fetch 注入 | ✅ 已推 |
| 13 | 71 | 不完整#8 免费渲染兜底（Firecrawl 模式） | ✅ 已推 |
| 14 | 72 | 第七章 7.4 模型级配置 | ✅ 已推 |
| 15 | 73 | 第七章 7.5 提问卡/授权卡 | ✅ 已推 |
| 16 | 74 | 第七章 7.6 应用名单精细权限 | ✅ 已推 |
| 17 | 75 | 第七章 7.7 A11yKeeper + 7.8 不打扰模式 | ✅ 已推 |
| 18 | 76 | 第七章 7.1 WebUI 完整版（量级大，单列） | ✅ 已推 |
| 19 | 78 | 第七章 7.2 插件生态（调研+渐进） | ✅ 已推 |
| 20 | 77 | 第七章 7.3 订阅登录完整链路 | ✅ 已推 |
| 21 | — | 7.9 终端连接（已确认无需）/ 7.10 PhoneSkill（备查） | ➖ 排除 |

> 注：7.1/7.2/7.3 量级大，将在 60-75 批完成后逐项评估拆批。

## 一、批次修复记录（55 批起）

| 批 | commit | 功能 | 真机核验点 |
|---|---|---|---|
| 55 | `fe751a9` | B1 OAuth vault + B2 版本号 + 401 被动刷新 | ChatGPT/Grok 官方账号授权后直连真出 token；401 自动刷新真触发 |
| 56 | `194407d` | 六家搜索 provider | 各家真 Key 下真实搜索返回（Bocha/Metaso/Serper/Ollama/Tinyfish/RikkaHubSearch） |
| 57 | `db07041` | B6 Mermaid WebView 全量渲染 | WebView 在真机加载 mermaid.min.js 渲染 gantt/class/pie/state/er/mindmap |
| 58 | `ce70e9e` | 图表 scatter/log 轴/多系列 | scatter 散点绘制、log 轴压缩、多系列配色在真机显示 |
| 59 | `4a68f00` | 统计页时间筛选/趋势/热力图/分模型 | 热力图色阶、趋势图、chips 切换真机渲染 |

## 二、既有待核验项（v3 报告标注，未列入批次）

| 项 | 来源 | 核验点 |
|---|---|---|
| QuickJS .so 真加载 | v3 报告 §五末尾 | bootstrap.dart:474 有真机日志证据，但需回归（B12 圈选识屏等依赖） |
| 动态取色真机有效性 | v3 报告 §五末尾 | DEV-01 Material 3 取色在真机壁纸变色跟随 |
| H2 WidgetChannel 小组件 | 第四十一批 | 桌面小组件真挂载+通道回传 |
| B12 圈选识屏 | B12 批 | 悬浮圈选+局部 OCR 真机触控 |
| K3 本地 OCR | 第四十七批 | mlkit 依赖激活后 MlKitOcr 反射链路 |
| M3 后台 Shell | 第四十五批 | 前台服务保活+多并发 shell |
| I5 崩溃自愈 | I5 批 | 渲染异常时降级文案真弹 |
| M2 前台服务 | M2 批 | 切后台继续生成+进度通知 |

## 三、新增批次核验项（本推进序列，随批更新）
（第五十九批后开始，逐批追加）

| 批 | 内容 | 核验点（真机） |
|---|---|---|
| 60 | B8 消息收藏 UI | 消息长按菜单「收藏」→ 抽屉「收藏夹」入口 → 收藏页卡片渲染/角色过滤/长按删除/备注编辑；幂等提示「已在收藏夹中」 |
| 61 | B7 fork 复制附件 | 消息长按「创建分支」→ 新会话消息全字段保留（工具调用/思考/附件）；带附件消息 fork 后删原附件文件，分支内附件仍可预览 |
| 62 | 音乐播放控制（music_* 6 工具） | 需先授权通知访问（系统设置→通知访问→AGN）：①music_play/pause 实际控制音乐 App 播放；②music_status 返回曲目/状态/进度；③music_seek 跳转生效；④music_queue 队列（部分 App 不暴露队列如实报 note）；⑤music_volume 查询/设置系统媒体音量；⑥未授权时 needsPermission 引导，无活跃会话如实报 no_active_session |
| 67 | 占位符变量 12 个 | 高级设置 transformers 配 template 规则后，系统提示词中 {{cur_date}}/{{model_id}}/{{model_name}}/{{locale}}/{{timezone}}/{{system_version}}/{{device_info}}/{{battery_level}}/{{nickname}}/{{user}}/{{char}} 全部解析为真值（clientEnv 快照 + 当前模型）；未注入字段空串 |
| 68 | QR 扫码导入 Provider | API Key 页「添加 Key」→ 扫码按钮：①拍照/相册选含码图 → 码内容自动填入 Key 输入框（多码换行拼接）；②无码图如实报「图中未发现二维码/条码」；③取消返回 null 不填入；④MLKit barcode-scanning 依赖未随构建打包时如实报 qr_unavailable 并引导手动粘贴（构建恢复后 build.gradle.kts 加 implementation("com.google.mlkit:barcode-scanning:17.3.0") 一行即激活，无需改代码） |
| 69 | 用量逐次记录 + 分 provider 对比 | ①发几条消息后统计页出「分提供商用量对比」bar 图（provider 维 + 旧数据归「未知」）；②GET /api/usage/records?provider=xxx&model=xxx&tag=convId&limit=&offset= 逐次查询（长键 t/prompt_tokens/completion_tokens/model/provider/tag）；③aggregate=provider\|model\|tag\|day 聚合视图；④usageLog 逐条含 v（provider）/g（tag=convId）键 |
| 63 | Tasker 集成 | POST /api/tasker/trigger {event, data?} 落收件箱（source=tasker 同构 external trigger）；Tasker 侧 HTTP Request 动作配置该端点即可触发 |
| 64 | OAuth vault 断链核验 | ChatGPT/Grok 官方账号授权（设置页 OAuth 授权入口）→ 换到的 token 落 oauthTokenVault → llm.dart _effectiveApiKey 直取；v1431 换 token 后续请求免手动填 Key |
| 65 | 快捷消息绑定助手面板 | 助手设置绑定快捷消息（quickMessageIds）→ 聊天页优先展示绑定列表；未绑定助手走全局短语（兼容）；非存在短语 id 如实跳过 |
| 66 | 浏览器 Agent 8 新工具 | BrowserAgentScreen 内 browser_fill_form 表单填充 / browser_select_option 下拉选择 / browser_file_upload（如实 needs_manual）/ browser_run_code JS / browser_wait_for 等待 / browser_resize 视口 / browser_network_requests 请求列表 / browser_tabs 多标签；v1433 byName=62（75 批 +A11yKeeper） |
| 70 | QuickJS Tools 代理+fetch 注入 | js_eval sandbox=tools 时注入 fetch（10s 超时/仅 http(s)/256KB 截断）+ Tools.Files（realPath 工作区根内强制/写≤1MB）；sandbox=pure 默认零回归；tool_pkg_runtime 文案升级 |
| 71 | 免费渲染兜底 | web_scraper：已配 Key 走付费通道 → 无 Key 走 r.jina.ai 免费层（free_tier 标注）→ 都失败 rendered:false 如实；免费通道 URL 可注入参数（mock 可测） |
| 72 | 模型级配置 | ①设置页模型编辑：max_output（32K-1M）/input_types/thinking_level 字段；②POST /api/models/fetch {prov} 按提供商拉上游模型列表（免手填 base）；③新对话默认策略 general.new_chat_model = last|default:id；④l10n 三语 |
| 73 | 提问卡/授权卡 | ①config.extras.tool_confirm {enabled,tools} 确认门：名单内工具挂起等人工；②前端授权卡气泡三按钮（允许/本任务不再询问/拒绝）+倒计时；③30 秒超时=拒绝如实落库；④allow_always 会话级记忆；⑤POST /api/chat/confirm 回传 |
| 74 | 应用名单精细权限 | 扩展功能页（工具权限 tab 底部）：①按包名添加应用 + 三态策略（不碰/每一步都确认/照常）；②从「不碰」放宽（含删除）弹「我知道风险，仍然修改」确认；③保存后策略推送 Kotlin 无障碍策略门：前台 App 为 block 时 ui_* 操作返回 blocked_by_policy；④confirm 态当前如实拦截提示需人工（73 批确认协议接入后升级）；⑤策略持久化 config.extras.app_policies，App 重启进扩展页自动重推 |
| 75 | A11yKeeper + 不打扰模式 | 扩展功能页（工具权限 tab 底部，Android 14+ 才显示）：①特权通道四态（Shizuku/Sui/Root/自连 ADB）检测展示（建议 Shizuku，不替用户选）；②「保持通道」开关：开启后 2 秒 tick 查无障碍连接态，断连自动经 Shizuku/su 写 secure.enabled_accessibility_services 重绑（remove 1 秒后 add）；③a11y_keep 工具（AI 可查 status/主动 heal）；④无特权通道时如实报错不伪造；⑤连续 3 次自愈失败自动停手（防刷 settings put），恢复即清零 |
| 78 | 插件生态 AGNP v1 | 扩展功能页新「插件」tab（第 7 个）：①已安装插件列表（GET /api/tool-pkgs）+ 展开式设置面板（GET /api/plugins/<名>/settings）：四型控件（toggle 开关/select 下拉/text 文本/number 数字）+ 保存（POST settings）；②工具调用测试区：选 tool + JSON 参数 + 调用（POST /api/plugins/<名>/invoke）+ 结果 JSON 展示；③执行链（后端 REST → llm.bridgeToolPublic → 前端 WS bridge → QuickJS sandbox:'tools'）：前端在线时真实执行，离线如实报「桥不可用」；④必填设置未配置时 invoke 被 settings_gate 拒绝（错误文案含缺哪项）；⑤安装（POST /api/tool-pkgs/install 带 scripts 字段）后脚本登记 extras.plugin_scripts，篡改源码后 invoke 报 integrity_check；⑥卸载自动清脚本+设置 |
| 76 | WebUI 管理四 tab | 浏览器开 WebUI（局域网 UI 地址）验证：①新四 tab（渠道/模型、人格/技能、记忆库、使用统计）出现在 tab 栏；②渠道/模型：添加渠道（base/名称/协议）→ 获取模型（勾选导入）→ Key 批量添加/删除/冷却管理 → 测试连接；③人格/技能：persona 增删改 + skill 启停/删除/内置仓库安装/GitHub URL 导入；④记忆库：条目增删改查 + 巩固操作；⑤使用统计：usage records 聚合 + 纯 CSS 柱状图渲染；⑥既有九 tab 零回归 |
| 77 | 订阅登录三模式 | OAuthAuthorizeScreen（设置→账号管理进入）：①SegmentedButton 三模式切换（通用 PKCE / ChatGPT 一键授权 / Grok 设备码）；②通用 PKCE 逐字保留（Web+本地回调）；③ChatGPT：一键授权（POST /api/account/chatgpt/auth→回显 verifier）→WebView→exchange；④Grok 设备码：start 展示 user_code + poll 阻塞轮询直到授权；⑤账号管理：列表 + revoke + 检查余额（GET /api/account/<id>/usage：ChatGPT→backend-api/me、Grok→accounts.x.ai/api/user，401 引导重授权）；⑥token 均落 vault 不回显明文 |

## 四、构建后核验流程

1. 按《构建指南.md》构建 APK（构建环境恢复后）
2. 安装真机（Xiaomi 21121119SC / Android 13）
3. 按第一、二、三节逐项核验，失败项 debug 后回写状态
4. 全部通过后本清单归档为 K4-已完成.md
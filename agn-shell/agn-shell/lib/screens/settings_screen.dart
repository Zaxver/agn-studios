/// 设置页 — v0.7.0 参考成熟实现的结构：
/// 通用（语言/主题外观/角色卡/Waifu/数据导出/后端）
/// Agent（API Keys/模型设置/上下文总结/提示词/记忆库/Skills插件/终端设置）
/// 其他（权限/WebUI/Token统计/关于）
///
/// - 不再有「已即时保存」提示：所有开关/输入静默生效（patchConfig 后台写盘）
/// - 网关的「设置」板移到这里（API Keys 子页内嵌 GatewaySettingsContent）
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:image_picker/image_picker.dart';
import 'package:agn_server/skill_importer.dart' show kDefaultGithubMirror;
import '../models/agn_models.dart';
import '../services/agn_api.dart';
import '../services/brand.dart';
import '../services/agn_theme.dart';
import '../services/dynamic_color_service.dart';
import '../services/chat_bg.dart';
import '../services/search_source_config.dart';
import '../services/chat_mode_ui.dart';
import '../services/system_channel.dart';
import '../services/deepseek_zip_import.dart';
// v5 审计 P1-4/P1-5：语音设置归一化（自动朗读 / 语言 / 语速 / 音调）。
import '../services/voice_settings.dart';
// v5 审计 P0-4：云语音 Provider 注册表（下拉候选 + 标签 + Key 提示）。
import '../services/voice_providers.dart'
    show
        kAsrProviderIds,
        kTtsProviderIds,
        voiceProviderLabel,
        voiceProviderKeyHint;
// v4 审计批（第 106 批）：启动进入档位归一化（与 main_screen 启动路径同源）。
import '../services/resume_service.dart';
// v4 需求清单 12-D（第一百零七批）：通知设置页（四类开关 + 前台抑制）。
import '../services/notify_service.dart';
import '../widgets/top_toast.dart';
import '../widgets/chart_view.dart';
import '../widgets/stats_charts.dart';
import 'debug_screen.dart';
import 'gateway_screen.dart';
// v4 需求清单 13-F（第 109 批）：Patch 高权限包管理入口页。
import 'patch_manage_screen.dart';
import 'tools_screens.dart';
import 'webview_screens.dart';
import '../l10n/app_strings.dart';

class SettingsScreen extends StatefulWidget {
  final AgnApi api;
  const SettingsScreen({super.key, required this.api});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

/// v1.4.1：设置主页 tab 化（通用 / Agent / 其他），后端状态横幅常驻顶部。
class _SettingsScreenState extends State<SettingsScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tab = TabController(length: 3, vsync: this);
  AgnApi get api => widget.api;

  void _open(BuildContext context, Widget page) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => page));

  void _showAbout(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bolt, size: 20, color: Brand.blue),
            const SizedBox(width: 6),
            ShaderMask(
              shaderCallback: (b) => Brand.logoGradient.createShader(b),
              child: const Text('AGN Studios',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.white)),
            ),
          ],
        ),
        content: Text(
            api.useRemote
                ? tr('AGN Studios v1.2.0\n\n当前已连接真实后端（agn-server）：对话、Key 池、记忆均持久化在服务端。\n\nAGN Studios 原创 UI')
                : trParams('AGN Studios v1.2.0\n\n当前未连接后端：{p0}\n连接后端后所有功能真实可用（发消息/终端/工作区）。\n\nAGN Studios 原创 UI', {'p0': api.connectionDetail}),
            style: const TextStyle(fontSize: 13, height: 1.6)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child:
                  Text(tr('关闭'), style: TextStyle(color: Brand.primary))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final general = Map<String, dynamic>.from(
        (api.configSnapshot['general'] ?? const {}) as Map);
    final serverCfg = Map<String, dynamic>.from(
        (api.configSnapshot['server'] ?? const {}) as Map);
    final lang = switch (general['language_code'] as String? ?? 'zh') {
      'en' => 'English',
      'ko' => '한국어',
      'zh_hant' => '繁體中文',
      _ => tr('中文（简体）'),
    };
    final themeDesc = [
      (general['pure_black'] == true) ? tr('OLED 纯黑') : tr('深灰背景'),
      general['theme_color'] as String? ?? tr('淡蓝紫'),
      switch (general['theme_mode'] as String? ?? 'dark') {
        'light' => tr('浅色'),
        'system' => tr('跟随系统'),
        _ => tr('深色'),
      },
    ].join(' · ');
    final waifuOn = general['waifu'] == true;
    // v4 审计批（第 106 批）：启动进入副标题（首页 / 上次会话）。
    final startupDesc = ResumeUi.normalizeStartup(
                general['startup_destination']?.toString()) ==
            ResumeUi.lastSession
        ? tr('上次会话')
        : tr('首页');
    final backendDesc = (serverCfg['start_local'] == true)
        ? ((serverCfg['broadcast_lan'] == true) ? tr('App 自带后端 · 局域网') : tr('App 自带后端 · 仅本机'))
        // v1.4.1：远程模式带完整地址；未配置地址时明示（旧显示「:11828」）
        : ((serverCfg['remote_addr'] ?? '') as String).isEmpty
            ? tr('远程后端（未配置地址）')
            : trParams('远程后端 {p0}:{p1}', {'p0': serverCfg['remote_addr'], 'p1': serverCfg['remote_port'] ?? 11828});
    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        title: Text(tr('设置'), style: TextStyle(fontSize: 16)),
      ),
      body: Column(
        children: [
          // v1.2.0：后端连接状态横幅（真实 ping，打开设置页时检查一次）
          FutureBuilder<bool>(
            future: api.ping(),
            builder: (ctx, snap) {
              final ok = snap.data == true;
              final done = snap.connectionState == ConnectionState.done;
              final color = !done
                  ? Colors.grey
                  : ok
                      ? AppC.okStrong
                      : AppC.errStrong;
              final text = !done
                  ? tr('检查后端连接中…')
                  : ok
                      ? trParams('后端已连接 · agn-server（{p0}）', {'p0': api.baseUrl.replaceFirst("http://", "")})
                      : trParams('后端未连接 · {p0}', {'p0': api.connectionDetail});
              return Container(
                // v1.4.2：左右留白（验收：横幅贴边难看）
                margin: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: color.withOpacity(0.35)),
                ),
                child: Row(children: [
                  Container(
                    width: 8, height: 8,
                    decoration:
                        BoxDecoration(color: color, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: color)),
                  ),
                ]),
              );
            },
          ),
          // v1.4.1：tab 分页
          TabBar(
            controller: _tab,
            labelColor: Brand.primary,
            unselectedLabelColor: AppC.fg3,
            labelStyle: TextStyle(fontSize: 13),
            indicatorColor: Brand.primary,
            dividerColor: Colors.transparent,
            tabs: [
              Tab(text: tr('通用')),
              Tab(text: 'Agent'),
              Tab(text: tr('其他')),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tab,
              children: [
                ListView(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                  children: [
            _tile(context, Icons.language, tr('语言'), lang,
                page: _LanguagePage(api: api)),
            _tile(context, Icons.palette_outlined, tr('主题和外观'), themeDesc,
                page: _ThemePage(api: api)),
            _tile(context, Icons.face_outlined, tr('角色卡管理'),
                trParams('{p0} 张角色卡', {'p0': api.personas.length}),
                page: _PersonaPage(api: api)),
            _tile(context, Icons.favorite_border, tr('Waifu模式'),
                waifuOn ? tr('已开启') : tr('关闭'),
                page: _WaifuPage(api: api)),
            _tile(context, Icons.cloud_sync_outlined, tr('数据导出和恢复'), null,
                page: _DataPage(api: api)),
            _tile(context, Icons.dns_outlined, tr('后端'), backendDesc,
                page: _BackendPage(api: api)),
            // v4 审计批（第 106 批）：启动进入（首页 / 上次会话），
            // 与「生成中断续发」弹窗完全独立。
            _tile(context, Icons.open_in_new_outlined, tr('启动进入'),
                startupDesc,
                page: _StartupPage(api: api)),
                  ],
                ),
                ListView(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                  children: [
            // v1.4.1：直达带底部导航的网关页（API Key/提供商/设置 三 tab）
            // ——不再经「打开网关控制台」中间页二次点击
            _tile(context, Icons.vpn_key_outlined, 'API Keys',
                tr('Key 池 · 提供商 · 网关设置'),
                page: GatewayScreen(api: api)),
            _tile(context, Icons.smart_toy_outlined, tr('模型设置'), tr('默认模型 · 参数 · 行为'),
                page: _ModelSettingsPage(api: api)),
            _tile(context, Icons.summarize_outlined, tr('上下文和总结'), tr('自动压缩 · 总结'),
                page: _ContextPage(api: api)),
            _tile(context, Icons.description_outlined, tr('提示词'), tr('系统提示词'),
                page: _PromptPage(api: api)),
            _tile(context, Icons.auto_awesome_outlined, tr('记忆库'),
                trParams('{p0} 条记忆', {'p0': api.memories.length}), page: MemoryScreen(api: api)),
            // v1.4.11：Skills/插件页正式开放（技能三源加载 + 内置插件开关）
            _tile(context, Icons.extension_outlined, tr('Skills和插件'),
                tr('技能加载与内置插件开关'), page: _SkillsPage(api: api)),
            _tile(context, Icons.terminal_outlined, tr('终端设置'), tr('使用自带终端'),
                page: _TerminalPage(api: api)),
            // v1.4.2：工具执行确认门控开关
            _tile(context, Icons.verified_user_outlined, tr('工具执行确认'),
                (((api.configSnapshot['agent'] ?? <String, dynamic>{})
                            as Map)['tool_confirm'] ?? true) == true
                    ? tr('写操作需确认')
                    : tr('已关闭'),
                page: _ToolConfirmPage(api: api)),
            // v4 需求清单十章（第九十三批）：联网搜索源配置——19 源下拉 +
            // Key/端点/回退链，写入 config.search（后端 llm.dart 读取）。
            _tile(context, Icons.travel_explore_outlined, tr('联网搜索源'),
                trParams('搜索源：{p0}', {
                  'p0': (api.configSnapshot['search']
                          as Map?)?['provider'] ??
                      'bing_rss'
                }),
                page: _WebSearchPage(api: api)),
                  ],
                ),
                ListView(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                  children: [
            _tile(context, Icons.bug_report_outlined, tr('调试器'),
                tr('权限 · Shizuku/ROOT · 电池 · 终端'),
                page: DebugScreen(api: api)),
            // v4 需求清单 12-D（第一百零七批）：通知设置入口（四类开关 +
            // 前台抑制说明；应用内提醒管理在扩展功能页「通知与提醒」tab）。
            _tile(context, Icons.notifications_outlined, tr('通知'),
                tr('四类系统通知 · 前台抑制 · 应用内提醒'),
                page: _NotifyPage(api: api)),
            // v5 审计 P1-5：语音设置入口——自动朗读开关 + 语言下拉 +
            // 语速/音调滑条（写入 config.voice，main_screen 语音链路读取）。
            _tile(context, Icons.record_voice_over_outlined, tr('语音'),
                tr('自动朗读 · 语言 · 语速音调'),
                page: _VoicePage(api: api)),
            _tile(context, Icons.login_outlined, 'OAuth 授权',
                'WebView 授权码流程 · PKCE · token 交换',
                page: OAuthAuthorizeScreen(api: api)),
            _tile(context, Icons.web_outlined, '浏览器 Agent',
                'WebView 真渲染 · JS 注入 · 点击/滚动/抽取',
                page: BrowserAgentScreen(api: api)),
            // v1.4.1：「权限设置（AI 能力门控）」空页 tile 删除——系统权限
            // 统一在调试器页（验收：权限页无可操作项）；技能门控随 Skills
            // 置灰暂不开放
            _tile(context, Icons.web_outlined, tr('WebUI配置'), tr('本机回环 · 11828'),
                page: _WebUIPage(api: api)),
            // v4 需求清单 13-F（第 109 批）：Patch 高权限包管理入口。
            // 纯框架——包格式 + 导入/激活/3 秒确认 + 断点续跑执行 + 完成动画。
            _tile(context, Icons.healing_outlined, tr('Patch'),
                tr('高权限包管理 · 可修改应用本体'),
                page: PatchManageScreen(api: api)),
            _tile(context, Icons.leaderboard_outlined, tr('Token统计'), null,
                page: _TokenStatsPage(api: api)),
            _tile(context, Icons.info_outline, tr('关于'), null,
                onTap: () => _showAbout(context)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------- 通用小组件 ----------
  Widget _tile(BuildContext context, IconData icon, String title,
      String? subtitle,
      {Widget? page, VoidCallback? onTap, bool disabled = false}) {
    final tile = ListTile(
      dense: true,
      leading: Icon(icon,
          size: 20, color: disabled ? Colors.grey : Brand.primary),
      title: Text(title,
          style: TextStyle(
              fontSize: 14,
              color: disabled ? AppC.fg3 : null)),
      subtitle: subtitle != null
          ? Text(subtitle,
              style: TextStyle(
                  fontSize: 11,
                  color: disabled ? Colors.grey[700] : Colors.grey[600]))
          : null,
      trailing: disabled
          ? Icon(Icons.lock_outline, size: 15, color: Colors.grey[700])
          : ((page != null || onTap != null)
              ? Icon(Icons.chevron_right, size: 18, color: Colors.grey[700])
              : null),
      // v1.4.1：置灰项点击仅 toast 说明（验收：Skills 入口须视觉禁用）
      onTap: disabled
          ? () => TopToast.show(context, tr('该功能暂未开放'))
          : () {
              if (page != null) {
                _open(context, page);
              } else {
                onTap?.call();
              }
            },
    );
    // 整卡降透明度，与可用项明确区分
    return disabled ? Opacity(opacity: 0.45, child: tile) : tile;
  }
}

// ================================================================
// 子页面通用壳 + 配置 hook
// ================================================================
class _SubScaffold extends StatelessWidget {
  final String title;
  final Widget body;
  final Widget? floatingActionButton;
  const _SubScaffold(
      {required this.title, required this.body, this.floatingActionButton});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        title: Text(title, style: const TextStyle(fontSize: 16)),
      ),
      body: body,
      floatingActionButton: floatingActionButton,
    );
  }
}

mixin _Cfg<T extends StatefulWidget> on State<T> {
  Map<String, dynamic> _cfg = {};

  @override
  void initState() {
    super.initState();
    // 后端未连接时 getConfig 抛 BackendNotConnected——兜底为空表继续用
    // 默认值渲染（patch 会在本地 _cfg 上乐观合并，UI 依旧可点可存）
    api.getConfig().then((c) {
      if (mounted) setState(() => _cfg = c);
    }).catchError((_) {});
  }

  AgnApi get api;

  dynamic cfg(List<String> path, dynamic def) {
    dynamic cur = _cfg;
    for (final p in path) {
      if (cur is Map && cur[p] != null) {
        cur = cur[p];
      } else {
        return def;
      }
    }
    return cur;
  }

  void patch(Map<String, dynamic> p) {
    // v1.4.5（"设置所有按钮点不动"的真正根因）：页面 State 读的是自己
    // initState 拉取的 _cfg，而 v1.4.4 的乐观合并只更新了 api.configSnapshot
    // ——两层没打通，开关点击后 _cfg 不变 → UI 立即回弹，看起来"点不动"。
    // 现在先把 patch 深合并进本地 _cfg，UI 立即反映；后台再同步到后端。
    _mergeInto(_cfg, p);
    if (mounted) setState(() {});
    api.patchConfig(p).then((ok) {
      if (mounted) setState(() {}); // 成功/失败都刷一次（读取后端合并结果）
      if (!ok && mounted) {
        TopToast.show(context, tr('设置保存失败：后端未连接或写入失败'), error: true);
      }
    });
  }

  /// 深合并：src 覆盖 target（嵌套 Map 递归合并，叶子值直接覆盖）
  static void _mergeInto(
      Map<String, dynamic> target, Map<String, dynamic> src) {
    for (final e in src.entries) {
      final cur = target[e.key];
      if (e.value is Map && cur is Map) {
        final merged = Map<String, dynamic>.from(cur);
        _mergeInto(merged, Map<String, dynamic>.from(e.value as Map));
        target[e.key] = merged;
      } else {
        target[e.key] = e.value;
      }
    }
  }
}


// ================================================================
// 通用设置控件（经典风格：节标题 / 开关行 / 数值滑条 / chips / 输入框）
// ================================================================
Widget _secLabel(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(0, 18, 0, 8),
      child: Text(text,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
    );

Widget _secNote(String text) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(text, style: TextStyle(fontSize: 11, color: Colors.grey[600])),
    );

Widget _swTile(String title, String? note, bool value, ValueChanged<bool> on) =>
    SwitchListTile(
      value: value,
      activeColor: Brand.primary,
      contentPadding: EdgeInsets.zero,
      title: Text(title, style: const TextStyle(fontSize: 14)),
      subtitle:
          note != null ? Text(note, style: TextStyle(fontSize: 11, color: Colors.grey[600])) : null,
      onChanged: on,
    );

/// v1.4.0：数字输入改为输入框（需求：不用滑条）。
/// 保持原签名（divisions 忽略），失焦/回车落库并自动 clamp 到 [min,max]。
Widget _sliderNum(String label, int value, int min, int max, int divisions,
    String unit, ValueChanged<int> on) {
  return _NumField(
      label: label, value: value, min: min, max: max, unit: unit, on: on);
}

class _NumField extends StatefulWidget {
  final String label;
  final int value;
  final int min;
  final int max;
  final String unit;
  final ValueChanged<int> on;
  const _NumField(
      {required this.label,
      required this.value,
      required this.min,
      required this.max,
      required this.unit,
      required this.on});
  @override
  State<_NumField> createState() => _NumFieldState();
}

class _NumFieldState extends State<_NumField> {
  late final TextEditingController _ctrl =
      TextEditingController(text: '${widget.value}');
  String? _err; // 即时校验错误（超范围红字提示，验收 C）

  void _validate(String v) {
    final n = int.tryParse(v.trim());
    String? e;
    if (n != null && (n < widget.min || n > widget.max)) {
      e = trParams('超出范围：需在 {p0}~{p1}{p2} 之间', {'p0': widget.min, 'p1': widget.max, 'p2': widget.unit});
    }
    if (e != _err) setState(() => _err = e);
  }

  @override
  void didUpdateWidget(covariant _NumField old) {
    super.didUpdateWidget(old);
    // 外部值变化 → 回显（正在输入时不打断：仅当焦点不在本输入框时同步）
    final focusedHere = FocusManager.instance.primaryFocus?.context
            ?.findAncestorStateOfType<_NumFieldState>() ==
        this;
    if (widget.value != old.value && !focusedHere) {
      _ctrl.text = '${widget.value}';
    }
  }

  void _commit(String v) {
    final n = int.tryParse(v.trim());
    if (n == null) {
      _ctrl.text = '${widget.value}';
      if (_err != null) setState(() => _err = null);
      return;
    }
    if (n < widget.min || n > widget.max) {
      // 超范围 → 自动修正并红字提示（保存修正值，不静默吞）
      final clamped = n.clamp(widget.min, widget.max);
      setState(() => _err =
          trParams('输入 {p0} 超出范围，已修正为 {p1}（限 {p2}~{p3}{p4}）', {'p0': n, 'p1': clamped, 'p2': widget.min, 'p3': widget.max, 'p4': widget.unit}));
      _ctrl.text = '$clamped';
      if (clamped != widget.value) widget.on(clamped);
      return;
    }
    if (_err != null) setState(() => _err = null);
    if (n != widget.value) widget.on(n);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text(widget.label,
                style:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const Spacer(),
            Text('${widget.value} ${widget.unit}',
                style: TextStyle(fontSize: 12, color: Brand.primary)),
          ]),
          const SizedBox(height: 6),
          TextField(
            controller: _ctrl,
            keyboardType: TextInputType.number,
            style: TextStyle(fontSize: 13, color: AppC.fg),
            decoration: InputDecoration(
              isDense: true,
              suffixText: widget.unit,
              suffixStyle: TextStyle(fontSize: 11, color: AppC.fg2),
              filled: true,
              fillColor: AppC.field,
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                      color: _err != null ? AppC.err : AppC.border)),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(
                      color: _err != null ? AppC.err : Brand.primary)),
            ),
            onChanged: _validate,
            onSubmitted: _commit,
            onEditingComplete: () => FocusScope.of(context).unfocus(),
          ),
          const SizedBox(height: 2),
          Text(
              _err ??
                  trParams('范围 {p0}~{p1}{p2}（超出自动修正）', {'p0': widget.min, 'p1': widget.max, 'p2': widget.unit}),
              style: TextStyle(
                  fontSize: 10,
                  color: _err != null ? AppC.err : AppC.fg3)),
        ],
      ),
    );
  }
}

/// v1.4.0：选择控件升级——≤4 项用 Material 分段控件（SegmentedButton），
/// 超过 4 项自动改下拉（需求：分段控件 + 选项太多用下拉）。
/// v1.4.2：全面改横滚按钮条（旧 SegmentedButton/下拉观感像不可点）。
/// v1.4.4：改成**真 tab 栏**样式（验收反馈"还是按钮不像 tab"）——整行底部
/// 1px 分割线贯穿、选项文字居中、选中项文字高亮 + 底部 2.5px 指示条，
/// 与 顶部 tab 栏观感；点击经 [on] 回调后由调用方 setState 刷新。
/// [swatch]：可选的色点（主题色选择在文字左侧显示对应色块圆点）。
Widget _chips(List<(String, String)> items, String current, ValueChanged<String> on,
    {Map<String, Color>? swatch}) {
  // 空目录（如模型未同步/未添加）不渲染（空段断言崩溃）
  if (items.isEmpty) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(tr('（暂无可选项）'),
          style: TextStyle(fontSize: 12, color: AppC.fg3)),
    );
  }
  // 值可能不在目录里（如当前模型已被删）→ 兜底显示原值
  final values = items.map((e) => e.$1).toSet();
  final safeCurrent = values.contains(current) ? current : (items.isNotEmpty ? items.first.$1 : '');
  return Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: SizedBox(
      height: 40,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Expanded(
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 2),
            itemBuilder: (_, i) {
              final it = items[i];
              final sel = it.$1 == safeCurrent;
              return InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () => on(it.$1),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    // 选中项淡色块背景（tab 观感：文字高亮为主，不做胶囊填充）
                    color: sel ? Brand.primary.withOpacity(0.14) : null,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        if (swatch != null && swatch[it.$1] != null) ...[
                          Container(
                            width: 9, height: 9,
                            decoration: BoxDecoration(
                                color: swatch[it.$1], shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 5),
                        ],
                        Text(it.$2,
                            style: TextStyle(
                                fontSize: 12.5,
                                color: sel ? Brand.primary : AppC.fg2,
                                fontWeight: sel
                                    ? FontWeight.w700
                                    : FontWeight.normal)),
                      ]),
                      const SizedBox(height: 3),
                      // tab 选中指示条
                      Container(
                        width: 22,
                        height: 2.5,
                        decoration: BoxDecoration(
                          color: sel ? Brand.primary : Colors.transparent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        // tab 栏底部贯穿分割线
        Container(height: 1, color: AppC.border),
      ]),
    ),
  );
}

Widget _txtField(String label, String hint, String initial, ValueChanged<String> on,
    {int maxLines = 1, bool number = false}) {
  final ctrl = TextEditingController(text: initial);
  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
    const SizedBox(height: 6),
    TextField(
      controller: ctrl,
      maxLines: maxLines,
      keyboardType: number ? TextInputType.number : TextInputType.text,
      onSubmitted: on,
      style: const TextStyle(fontSize: 13, height: 1.4),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(fontSize: 11, color: Colors.grey[600]),
        filled: true,
        fillColor: AppC.card2,
        isDense: true,
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: Color(0xFF262626))),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: Brand.primary)),
      ),
    ),
  ]);
}

// ================================================================
// 通用
// ================================================================
class _LanguagePage extends StatefulWidget {
  final AgnApi api;
  const _LanguagePage({required this.api});
  @override
  State<_LanguagePage> createState() => _LanguagePageState();
}

class _LanguagePageState extends State<_LanguagePage> with _Cfg {
  @override
  AgnApi get api => widget.api;

  /// v1.4.0：语言可点——English 切换 MaterialApp locale（系统组件文案
  /// 立即英文化）；自定义业务文案暂随中文，逐步补充。
  static final _langs = [
    ('zh', tr('中文（简体）')),
    ('en', 'English'),
    ('ja', '日本語'),
    ('ko', '한국어'),
    ('zh_hant', '繁體中文'),
  ];

  @override
  Widget build(BuildContext context) {
    final cur = cfg(['general', 'language_code'], 'zh') as String;
    return _SubScaffold(
      title: tr('语言'),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: SegmentedButton<String>(
              segments: [
                for (final (code, label) in _langs)
                  ButtonSegment(value: code, label: Text(label)),
              ],
              selected: {cur},
              showSelectedIcon: false,
              onSelectionChanged: (s) =>
                  patch({'general': {'language_code': s.first}}),
            ),
          ),
          _secNote(tr('English 会立即切换系统组件语言（日期/选择器/对话框按钮）；业务文案将随版本逐步英文化。')),
        ],
      ),
    );
  }
}

/// v4 审计批（第 106 批）：启动进入设置页——「首页 / 上次会话」单选。
///
/// 写 config.general.startup_destination（'home' 缺省 / 'last'）；
/// main_screen 启动路径用 [ResumeUi.normalizeStartup] +
/// [ResumeUi.resolveStartupConv] 同一套归一规则读取。与本页的
/// 「生成中断续发」弹窗完全独立——弹窗只看消息形态，反馈只在本页。
class _StartupPage extends StatefulWidget {
  final AgnApi api;
  const _StartupPage({required this.api});
  @override
  State<_StartupPage> createState() => _StartupPageState();
}
class _StartupPageState extends State<_StartupPage> with _Cfg {
  @override
  AgnApi get api => widget.api;
  @override
  Widget build(BuildContext context) {
    final cur = ResumeUi.normalizeStartup(
        cfg(['general', 'startup_destination'], ResumeUi.home)?.toString());
    return _SubScaffold(
      title: tr('启动进入'),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _secLabel(tr('启动进入')),
          // v3.32 起 RadioListTile 的 groupValue/onChanged 已弃用——
          // 用 RadioGroup 祖先统一管理选中态（本 Flutter 3.38 环境）。
          RadioGroup<String>(
            groupValue: cur,
            onChanged: (v) {
              if (v == null) return;
              patch({
                'general': {'startup_destination': v}
              });
            },
            child: Column(children: [
              RadioListTile<String>(
                value: ResumeUi.home,
                activeColor: Brand.primary,
                contentPadding: EdgeInsets.zero,
                title: Text(tr('首页'), style: const TextStyle(fontSize: 14)),
                subtitle: Text(tr('进入最近一个会话（默认行为）'),
                    style: TextStyle(fontSize: 11, color: Colors.grey[600])),
              ),
              RadioListTile<String>(
                value: ResumeUi.lastSession,
                activeColor: Brand.primary,
                contentPadding: EdgeInsets.zero,
                title: Text(tr('上次会话'), style: const TextStyle(fontSize: 14)),
                subtitle: Text(tr('回到退出前最后停留的会话'),
                    style: TextStyle(fontSize: 11, color: Colors.grey[600])),
              ),
            ]),
          ),
          FutureBuilder<String>(
            future: ResumeStore.loadLastConvId(),
            builder: (ctx, snap) {
              final id = snap.data ?? '';
              return _secNote(id.isEmpty
                  ? tr('尚无上次会话记录（下次切会话后会记下）')
                  : trParams('当前记录：{p0}', {'p0': id}));
            },
          ),
          _secNote(tr('设置应用启动后进入哪个页面；与「生成中断续发」弹窗互相独立。')),
        ],
      ),
    );
  }
}
class _ThemePage extends StatefulWidget {
  final AgnApi api;
  const _ThemePage({required this.api});
  @override
  State<_ThemePage> createState() => _ThemePageState();
}
class _ThemePageState extends State<_ThemePage> with _Cfg {
  @override
  AgnApi get api => widget.api;
  /// v5 P2-21：气泡颜色自定义 hex 输入控制器。
  final _bubbleColorCtrl = TextEditingController();
  @override
  void dispose() {
    _bubbleColorCtrl.dispose();
    super.dispose();
  }
  static List _colors = [
    (tr('淡蓝紫'), Color(0xFFA5B4FC)),
    (tr('淡蓝'), Color(0xFF93C5FD)),
    (tr('淡紫'), Color(0xFFB9A8F9)),
(tr('樱粉'), Color(0xFFF9A8C9)),
  ];
  // v1.4.34 审计 J3：内置主题预设（id → 显示名；与后端 kThemePresets 对齐）。
  static const List<(String, String)> _themePresetIds = <(String, String)>[
    ('default-lilac', '淡蓝紫（默认）'),
    ('ocean-blue', '海蓝'),
    ('violet-dream', '紫罗兰'),
    ('sakura-pink', '樱粉'),
    ('paper-light', '纸白'),
    ('system-follow', '跟随系统'),
    ('blue-grey-light', '海蓝·纸白'),
    ('sakura-dark', '樱粉·深空'),
  ];
  Future<void> _applyThemePreset(String presetId) async {
    try {
      final r = await api.httpPost('/api/theme-presets/apply',
          body: {'preset_id': presetId});
      if (!mounted) return;
      if (r['ok'] == true) {
        TopToast.show(context, '已应用主题预设');
      } else {
        TopToast.show(context, '预设应用失败：${r['error'] ?? '未知原因'}', error: true);
      }
    } catch (e) {
      if (!mounted) return;
      TopToast.show(context, '预设应用异常：$e', error: true);
    }
  }

  bool _dcBusy = false;
  Map<String, dynamic>? _dcResult;
  /// v4 需求清单 13-D（第一百零五批）：聊天背景选图进行中（防重入）。
  bool _bgBusy = false;

  Future<void> _resolveDynamicColor() async {
    setState(() => _dcBusy = true);
    try {
      final svc = DynamicColorService();
      final r = await svc.resolve(
        dark: cfg(['general', 'theme_mode'], 'dark') == 'dark');
      if (mounted) setState(() => _dcResult = r);
      if (r['dynamic_from_wallpaper'] == true) {
        final scheme = r['scheme'] as Map<String, dynamic>?;
        final roles = scheme?['roles'] as Map?;
        final primary = roles?['primary'];
        if (primary is String && primary.isNotEmpty) {
          patch({'general': {'theme_color': tr('动态取色')}});
          TopToast.show(context,
              '动态取色成功：seed=${r['seed']}，primary=$primary');
        }
      } else {
        TopToast.show(context,
            '未取到壁纸色（${r['reason']}），已回落到静态 seed');
      }
    } catch (e) {
      if (mounted) TopToast.show(context, '取色异常：$e', error: true);
    } finally {
      if (mounted) setState(() => _dcBusy = false);
    }
  }

  /// v4 需求清单 13-D（第一百零五批）：从相册选图 → 立刻拷贝进应用持久
  /// 目录（相册临时文件随时可能被系统清理）→ 配置写相对路径。
  /// 与角色卡头像（`dataDirPath/avatars/`）同构，只是目录换成 `chat_bg/`。
  Future<void> _pickChatBg() async {
    if (_bgBusy) return;
    setState(() => _bgBusy = true);
    try {
      final x = await ImagePicker()
          .pickImage(source: ImageSource.gallery, imageQuality: 85);
      if (x == null) return;
      final dataDir = api.dataDirPath;
      if (dataDir == null || dataDir.isEmpty) {
        if (mounted) {
          TopToast.show(context, tr('应用数据目录不可用，无法保存背景图'),
              error: true);
        }
        return;
      }
      final rel = await ChatBg.copyInto(
        File(x.path),
        Directory('$dataDir/${ChatBg.dirName}'),
        originalName: x.name,
      );
      patch({
        'general': {ChatBg.pathKey: rel}
      });
      if (mounted) TopToast.show(context, tr('已更换聊天背景'));
    } catch (e) {
      if (mounted) {
        TopToast.show(context, trParams('选择失败: {p0}', {'p0': e}),
            error: true);
      }
    } finally {
      if (mounted) setState(() => _bgBusy = false);
    }
  }

  /// 恢复默认背景：清空路径键（图片文件本身保留，避免误删仍在别处引用的
  /// 同一张图；后台清理交给系统存储管理），聊天界面即回到无背景态。
  void _resetChatBg() {
    patch({
      'general': {ChatBg.pathKey: ''}
    });
    TopToast.show(context, tr('已恢复默认背景'));
  }

  /// 蒙层强度滑条：即时预览（本地乐观合并），松手后值已随 patch 落盘。
  void _setChatBgDim(double v) {
    patch({
      'general': {ChatBg.dimKey: double.parse(v.toStringAsFixed(2))}
    });
  }

  /// v4 需求清单 13-D（第一百零五批）：聊天背景设置区——
  /// 缩略图预览（真实读取当前背景文件）+ 相册选图 + 恢复默认 + 暗化蒙层滑条。
  /// [bgExists] 为 false 时（未设置 / 文件已被删除）显示占位图标，文字如实
  /// 说明，绝不冒充"已设置"。
  Widget _buildChatBgSection(
      String bgPath, double bgDim, File? bgFile, bool bgExists) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            // 当前背景缩略图（16:9 预览，裁剪填充）
            Container(
              width: 96,
              height: 54,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: AppC.field,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppC.border, width: 1),
              ),
              child: bgExists && bgFile != null
                  ? Image.file(
                      bgFile,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Center(
                          child: Icon(Icons.broken_image_outlined,
                              size: 20, color: AppC.fgSoft)),
                    )
                  : Center(
                      child: Icon(Icons.image_outlined,
                          size: 20, color: AppC.fgSoft)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    bgExists ? tr('当前背景已设置') : tr('背景未设置'),
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    // 配置了但文件不见了 → 如实告知会按无背景显示
                    (bgPath.isNotEmpty && !bgExists)
                        ? tr('图片文件已失效，聊天界面按无背景显示')
                        : tr('选择一张图片作为聊天界面的背景层'),
                    style: TextStyle(fontSize: 10.5, color: AppC.fg3),
                    maxLines: 3,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: _bgBusy ? null : _pickChatBg,
              icon: _bgBusy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.photo_outlined, size: 16),
              label: Text(tr('从相册选择'), style: const TextStyle(fontSize: 12)),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: bgPath.isEmpty ? null : _resetChatBg,
              child: Text(tr('恢复默认背景'),
                  style: const TextStyle(fontSize: 12)),
            ),
          ],
        ),
        // 蒙层强度滑条：只在有可用背景时有意义（无背景时禁用，避免误解）
        Row(
          children: [
            Text(tr('暗化蒙层'),
                style: TextStyle(fontSize: 12, color: AppC.fg2)),
            Expanded(
              child: Slider(
                value: bgDim,
                min: ChatBg.minDim,
                max: ChatBg.maxDim,
                divisions: 16,
                activeColor: Brand.primary,
                label: bgDim.toStringAsFixed(2),
                onChanged: bgExists ? _setChatBgDim : null,
              ),
            ),
            Text(bgDim.toStringAsFixed(2),
                style: TextStyle(fontSize: 11.5, color: AppC.fg3)),
          ],
        ),
        _secNote(tr('蒙层用于压暗背景，保证气泡文字清晰可读（默认 0.30）')),
      ],
    );
  }

  // v5 P2-21：用户气泡颜色行——预设色块 + 自定义 hex（存 general.bubble_color）。
  Widget _bubbleColorRow() {
    final current = (cfg(['general', 'bubble_color'], '') as String?) ?? '';
    const presets = <(String, String)>[
      ('默认', ''),
      ('青蓝', '#42A5F5'),
      ('翠绿', '#66BB6A'),
      ('琥珀', '#FFA726'),
      ('玫红', '#EC407A'),
      ('紫罗兰', '#7E57C2'),
    ];
    // 解析 hex 供色块显示（非法/空 → null 用描边占位）。
    Color? parse(String hex) {
      var h = hex.startsWith('#') ? hex.substring(1) : hex;
      if (h.length == 6) h = 'FF$h';
      if (h.length != 8) return null;
      final v = int.tryParse(h, radix: 16);
      return v == null ? null : Color(v);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            for (final (name, hex) in presets)
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => patch({'general': {'bubble_color': hex}}),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: current == hex
                        ? AppC.sheet2
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: current == hex
                            ? Brand.primary
                            : AppC.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (hex.isNotEmpty)
                        Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            color: parse(hex),
                            shape: BoxShape.circle,
                          ),
                        )
                      else
                        Icon(Icons.format_color_reset,
                            size: 12, color: AppC.fg3),
                      const SizedBox(width: 5),
                      Text(tr(name),
                          style: TextStyle(
                              fontSize: 12, color: AppC.fg2)),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        // 自定义 hex 输入（#RRGGBB）
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _bubbleColorCtrl,
                style: TextStyle(fontSize: 12.5, color: AppC.fg2),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: tr('自定义 #RRGGBB'),
                  hintStyle:
                      TextStyle(fontSize: 11, color: AppC.fg3),
                  contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 8),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide:
                          const BorderSide(color: Color(0xFF2A2A2A))),
                ),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: () {
                final v = _bubbleColorCtrl.text.trim();
                // 只接受合法 hex（#RRGGBB / RRGGBB），非法如实提示
                var h = v.startsWith('#') ? v.substring(1) : v;
                final okHex = h.length == 6 &&
                    int.tryParse(h, radix: 16) != null;
                if (!okHex) {
                  TopToast.show(context, tr('请输入合法的十六进制颜色（如 #42A5F5）'),
                      error: true);
                  return;
                }
                patch({'general': {'bubble_color': v}});
              },
              child: Text(tr('应用'), style: const TextStyle(fontSize: 12.5)),
            ),
          ],
        ),
        // 当前生效值（含自定义 hex 预览色块）
        if (current.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: parse(current),
                  shape: BoxShape.circle,
                  border: Border.all(color: AppC.border),
                ),
              ),
              const SizedBox(width: 5),
              Text('${tr('当前')}：$current',
                  style: TextStyle(fontSize: 11, color: AppC.fg3)),
            ],
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final pureBlack = cfg(['general', 'pure_black'], true) as bool;
    final mode = cfg(['general', 'theme_mode'], 'dark') as String;
    final color = cfg(['general', 'theme_color'], tr('淡蓝紫')) as String;
    final font = cfg(['general', 'font_scale'], tr('标准')) as String;
    final bubble = cfg(['general', 'bubble_style'], '圆角') as String;
    final ts = cfg(['general', 'show_timestamp'], true) as bool;
    final anim = cfg(['general', 'msg_animation'], true) as bool;
    // v4 第 101 批：chat 模式专属——显示思考过程（默认关）。
    // 读取走 chat_mode_ui.readChatShowThinking（容错 bool/num/字符串，缺省 false）；
    // 写入键 chat_show_thinking，与 main_screen._chatShowThinking 同通道。
    final generalRaw = cfg(['general'], null);
    final chatThinking = readChatShowThinking(
        generalRaw is Map ? Map<String, dynamic>.from(generalRaw) : null);
    // v4 需求清单 13-D（第一百零五批）：聊天背景（相对路径 + 暗化蒙层强度）。
    final bgPath = (cfg(['general', ChatBg.pathKey], '') as String?) ?? '';
    final bgDim = ChatBg.clampDim(cfg(['general', ChatBg.dimKey], ChatBg.defaultDim));
    final bgFile = ChatBg.resolveFile(api.dataDirPath, bgPath);
    final bgExists = bgFile != null && ChatBg.hasBackground(api.dataDirPath, bgPath);
    return _SubScaffold(
      title: tr('主题和外观'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _secLabel(tr('主题预设')),
          // v1.4.34 审计 J3：8 套内置主题预设（一键切换主题色/亮暗/纯黑组合）。
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final (id, name) in _themePresetIds)
                ActionChip(
                  label: Text(name, style: const TextStyle(fontSize: 12)),
                  onPressed: () => _applyThemePreset(id),
                ),
            ],
          ),
          _secLabel(tr('深色模式')),
          _chips([('system', tr('跟随系统')), ('dark', tr('深色')), ('light', tr('浅色'))],
              mode, (v) => patch({'general': {'theme_mode': v}})),
          _secLabel(tr('主题色')),
          _chips([for (final c in _colors) (tr(c.$1), c.$1)], color,
              (v) => patch({'general': {'theme_color': v}}),
              swatch: {for (final c in _colors) c.$1: c.$2}),
          _secLabel('动态取色（Android 12+）'),
          Row(children: [
            ElevatedButton.icon(
              onPressed: _dcBusy ? null : _resolveDynamicColor,
              icon: _dcBusy
                  ? const SizedBox(width: 16, height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.colorize, size: 18),
              label: Text(_dcBusy ? '取色中…' : '从壁纸取色'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Brand.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              ),
            ),
            const SizedBox(width: 12),
            if (_dcResult != null)
              Expanded(child: Text(
                _dcResult!['dynamic_from_wallpaper'] == true
                    ? 'seed: ${_dcResult!['seed']}'
                    : '未取到（${_dcResult!['reason']}）',
                style: TextStyle(fontSize: 11, color: AppC.fg3),
                maxLines: 2, overflow: TextOverflow.ellipsis,
              )),
          ]),
          _secLabel(tr('字体大小')),
          _chips([(tr('小'), '小'), (tr('标准'), '标准'), (tr('大'), '大'), (tr('特大'), '特大')],
              font, (v) => patch({'general': {'font_scale': v}})),
          _secLabel(tr('聊天气泡样式')),
          _chips([(tr('圆角'), '圆角'), (tr('直角'), '直角'), (tr('气泡尾巴'), '气泡尾巴')],
              bubble, (v) => patch({'general': {'bubble_style': v}})),
          // v5 P2-21：用户气泡颜色（预设 + 自定义 hex；空 = 品牌原色）。
          _secLabel(tr('用户气泡颜色')),
          _bubbleColorRow(),
          // v4 需求清单 13-D（第一百零五批）：聊天背景自定义图片。
          _secLabel(tr('聊天背景')),
          _buildChatBgSection(bgPath, bgDim, bgFile, bgExists),
          _secLabel(tr('行为')),
          _swTile(tr('OLED 纯黑背景'), tr('关闭后使用深灰背景，更省电但对比低'), pureBlack,
              (v) => patch({'general': {'pure_black': v}})),
          _swTile(tr('显示消息时间戳'), tr('气泡下方显示发送/接收时间'), ts,
              (v) => patch({'general': {'show_timestamp': v}})),
          _swTile(tr('消息发送动画'), tr('关闭后消息立即上屏（低性能设备推荐）'), anim,
              (v) => patch({'general': {'msg_animation': v}})),
          // v4 第 101 批：chat 模式专属外观（v4 需求清单第六章 + 13-H#10）。
          // chat 模式 = 强制双气泡（微信/QQ 风格左右分列），思考与工具卡默认收起。
          _secLabel(tr('chat 模式')),
          _secNote(tr('chat 会话强制左右双气泡；思考过程与工具调用默认隐藏，保持口语化对话感。')),
          _swTile(
              tr('显示思考过程'),
              tr('chat 模式默认不展示思考块；开启后在气泡内显示可折叠思考卡'),
              chatThinking,
              (v) => patch({
                    'general': {kChatShowThinkingKey: v}
                  })),
        ],
      ),
    );
  }
}

class _PersonaPage extends StatelessWidget {
  final AgnApi api;
  const _PersonaPage({required this.api});

  @override
  Widget build(BuildContext context) {
    // 直接复用 经典风格的独立管理页
    return PersonaManageScreen(api: api);
  }
}

class _WaifuPage extends StatefulWidget {
  final AgnApi api;
  const _WaifuPage({required this.api});
  @override
  State<_WaifuPage> createState() => _WaifuPageState();
}

class _WaifuPageState extends State<_WaifuPage> with _Cfg {
  @override
  AgnApi get api => widget.api;

  @override
  Widget build(BuildContext context) {
    final on = cfg(['general', 'waifu'], false) as bool;
    final desc = cfg(['waifu', 'appearance_desc'], '') as String;
    final prompt = cfg(['waifu', 'custom_prompt'], '') as String;
    final emo = cfg(['waifu', 'emoticons'], true) as bool;
    final selfie = cfg(['waifu', 'selfie'], false) as bool;
    final strip = cfg(['waifu', 'strip_punctuation'], false) as bool;
    return _SubScaffold(
      title: tr('Waifu模式'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _swTile(tr('启用 Waifu 模式'), tr('更亲密的语气、主动关怀与陪伴向回复（注入对应系统提示）'),
              on, (v) => patch({'general': {'waifu': v}})),
          _secLabel(tr('外观描述')),
          _txtField(tr('描述她的外观（随 Waifu 模式注入人设提示词）'),
              tr('例：淡蓝紫色短发，瞳色偏紫，常穿连帽衫…'), desc,
              (v) => patch({'waifu': {'appearance_desc': v}}), maxLines: 3),
          _secLabel(tr('自定义提示词')),
          _txtField(tr('覆盖默认 Waifu 人设的附加提示词'),
              tr('例：说话时偶尔使用颜文字，称呼我为「主人」…'), prompt,
              (v) => patch({'waifu': {'custom_prompt': v}}), maxLines: 3),
          _secLabel(tr('功能')),
          _swTile(tr('启用表情包'), tr('回复中按情绪插入表情包'), emo,
              (v) => patch({'waifu': {'emoticons': v}})),
          _swTile(tr('启用自拍功能'), tr('用户要求照片时，Waifu 用文字描述一张自拍（注入系统提示）'),
              selfie, (v) => patch({'waifu': {'selfie': v}})),
          _swTile(tr('移除标点'), tr('让语气更像聊天，去掉句末句号等'), strip,
              (v) => patch({'waifu': {'strip_punctuation': v}})),
          // v1.4.9：typing_speed 是本地演示流的遗留项（v1.2.0 已删除本地
          // 模拟，流式跟随上游节奏）——移除假开关，诚实标注
          _secNote(tr('打字速度暂未开放：当前流式回复跟随上游模型推送节奏实时显示。')),
        ],
      ),
    );
  }
}

class _DataPage extends StatefulWidget {
  final AgnApi api;
  const _DataPage({required this.api});
  @override
  State<_DataPage> createState() => _DataPageState();
}

class _DataPageState extends State<_DataPage> with _Cfg {
  // v1.4.0：移除 ChatGPT 兼容格式（需求：去掉 GPT 格式），仅保留 AGN 格式
  // v4 审计批（第 104 批）：导出改为服务端权威端点（GET /api/export），
  // 敏感凭据由后端过滤，前端不再自行拼装（旧路径会把 extras.sync 明文带走）。
  final Set<String> _scope = {'chats', 'settings', 'memories', 'personas'};
  bool _busy = false;
  String _targetFormat = 'dshgo';
  @override
  AgnApi get api => widget.api;

  /// 本地文件保存目录（既有先例：应用文档目录 + 时间戳文件名）。
  Future<String> _stampName(String prefix, String ext) async {
    final dir = await getApplicationDocumentsDirectory();
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-')
        .substring(0, 19);
    return '${dir.path}/$prefix-$stamp.$ext';
  }

  String get _stamp => DateTime.now()
      .toIso8601String()
      .replaceAll(':', '-')
      .replaceAll('.', '-')
      .substring(0, 19);

  Future<void> _export() async {
    setState(() => _busy = true);
    try {
      final data = await api.exportAgnData();
      // 按导出范围裁剪（未勾选的不写入文件；note 为敏感项提示，始终保留）
      final scoped = <String, dynamic>{
        'format': data['format'],
        'version': data['version'],
        'exported_at': data['exported_at'],
        if (_scope.contains('settings') && data['config'] != null)
          'config': data['config'],
        if (_scope.contains('chats') && data['conversations'] != null)
          'conversations': data['conversations'],
        if (_scope.contains('memories') && data['memories'] != null)
          'memories': data['memories'],
        if (data['note'] != null) 'note': data['note'],
      };
      final content = const JsonEncoder.withIndent('  ').convert(scoped);
      final path = await _stampName('agn-backup', 'agn.json');
      final f = File(path);
      await f.writeAsString(content);
      if (!mounted) return;
      final n = ((scoped['conversations'] as List?) ?? const []).length;
      TopToast.show(
          context,
          trParams('已导出 {p0} 个对话到：{p1}',
              {'p0': n, 'p1': f.path}));
    } catch (e) {
      if (mounted) {
        TopToast.show(context, trParams('导出失败: {p0}', {'p0': e}),
            error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 导出为其他家格式（dshgo / operit / rikkahub）。
  /// dshgo 返回 files 文本数组（单会话文件），逐个落盘。
  Future<void> _exportToTarget() async {
    setState(() => _busy = true);
    try {
      final r = await api.exportToTargetFormat(
        format: _targetFormat,
        all: true,
      );
      final dir = await getApplicationDocumentsDirectory();
      final files = (r['files'] as List?) ?? const [];
      if (files.isEmpty) {
        // operit / rikkahub 是单文件聚合格式（服务端返回 chats / conversations）
        final data = r['chats'] ?? r['conversations'];
        if (data is List && data.isNotEmpty) {
          final ext = _targetFormat == 'operit' ? 'operit.json' : 'rikka.json';
          final f = File('${dir.path}/agn-$_targetFormat-$_stamp.$ext');
          await f.writeAsString(
              const JsonEncoder.withIndent('  ').convert(data));
          if (!mounted) return;
          TopToast.show(
              context,
              trParams('已导出 {p0} 个对话到：{p1}',
                  {'p0': data.length, 'p1': f.path}));
          return;
        }
        if (!mounted) return;
        TopToast.show(context, tr('无可导出的会话'));
        return;
      }
      var i = 0;
      String? first;
      for (final t in files) {
        i++;
        final f = File('${dir.path}/dshgo-$_stamp-$i.dshgo');
        await f.writeAsString(t as String);
        first ??= f.path;
      }
      if (!mounted) return;
      TopToast.show(
          context,
          files.length == 1
              ? trParams('已导出到：{p0}', {'p0': first ?? ''})
              : trParams('已导出 {p0} 个 .dshgo 文件到：{p1}',
                  {'p0': files.length, 'p1': dir.path}));
    } catch (e) {
      if (mounted) {
        TopToast.show(context, trParams('导出失败: {p0}', {'p0': e}),
            error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    try {
      // file_picker 13.x：静态方法直接返回 List<PlatformFile>；
      // withData/bytes 已移除，统一用 readAsBytes() 跨平台读取
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        // v5 P2-20：新增 zip——DeepSeek 网页端「导出数据」压缩包
        // （chat_sessions/*.json 批量导入）
        allowedExtensions: const ['json', 'zip'],
      );
      if (files.isEmpty) return;
      // v5 P2-20：zip 分流——DeepSeek 网页端导出 ZIP 批量导入
      final zipPath = files.first.path?.toLowerCase() ?? '';
      if (zipPath.endsWith('.zip')) {
        await _importDeepSeekZip(files.first);
        return;
      }
      final bytes = await files.first.readAsBytes();
      final data = jsonDecode(utf8.decode(bytes));
      if (data is! Map<String, dynamic>) {
        if (!mounted) return;
        TopToast.show(context, tr('文件格式不正确（需要 JSON 对象）'));
        return;
      }
      setState(() => _busy = true);
      // 三种来源分流：AGN 自有格式 / DeepSeek 网页端单会话 / 旧版前端备份
      if (data['format'] == 'agn-export') {
        final r = await api.importAgnData(data);
        if (!mounted) return;
        TopToast.show(
            context,
            trParams('导入完成：对话 +{p0}（跳过 {p1}）· 记忆 +{p2}',
                {
                  'p0': r['conversations_imported'] ?? 0,
                  'p1': r['conversations_skipped'] ?? 0,
                  'p2': r['memories_imported'] ?? 0,
                }));
        return;
      }
      if (data['messages'] is List && data['current_message_id'] != null) {
        // DeepSeek 网页端 chat_sessions/<uuid>.json
        final r = await api.importDeepSeekWeb(data);
        if (!mounted) return;
        final c = r['conversation'];
        final title = c is Map ? (c['title'] ?? '') : '';
        final msgN = c is Map ? (c['messages'] ?? 0) : 0;
        TopToast.show(
            context,
            trParams('已导入 DeepSeek 会话「{p0}」（{p1} 条消息）',
                {'p0': title, 'p1': msgN}));
        return;
      }
      // 旧版前端拼装的备份（向后兼容：仍走前端合并逻辑）
      final result = await api.importAllData(data, mergePolicy: 'skip');
      if (!mounted) return;
      TopToast.show(
          context,
          result.ok
              ? trParams('导入完成：对话 +{p0} · 记忆 +{p1} · 角色卡 +{p2}',
                  {
                    'p0': result.conversations,
                    'p1': result.memories,
                    'p2': result.personas,
                  })
              : tr('导入失败'));
    } catch (e) {
      if (mounted) {
        TopToast.show(context, trParams('导入失败: {p0}', {'p0': e}),
            error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// v5 P2-20：DeepSeek 网页端「导出数据」ZIP 批量导入。
  /// 解包 chat_sessions/*.json → 逐会话走既有 /api/import/deepseek
  /// （后端 id 去重 422，批量下逐个如实汇总）。
  Future<void> _importDeepSeekZip(PlatformFile zipFile) async {
    try {
      final zipBytes = await zipFile.readAsBytes();
      final extracted = extractDeepSeekSessionsFromZip(zipBytes);
      if (!mounted) return;
      if (!extracted.hasData) {
        TopToast.show(
            context, tr('ZIP 中未找到 DeepSeek 会话（chat_sessions/*.json）'));
        return;
      }
      setState(() => _busy = true);
      var imported = 0;
      final failed = <String>[];
      final skippedFrags = <String, int>{};
      for (final session in extracted.sessions) {
        try {
          final r = await api.importDeepSeekWeb(session);
          if (r['ok'] == true) {
            imported++;
            final sf = r['skipped_fragments'];
            if (sf is Map) {
              sf.forEach((k, v) {
                final key = k.toString();
                skippedFrags[key] = (skippedFrags[key] ?? 0) + ((v as num?) ?? 0).toInt();
              });
            }
          } else {
            failed.add((session['title'] ?? session['id'] ?? '?').toString());
          }
        } catch (_) {
          failed.add((session['title'] ?? session['id'] ?? '?').toString());
        }
      }
      if (!mounted) return;
      var msg = trParams('DeepSeek ZIP 导入完成：成功 {p0} / {p1} 个会话',
          {'p0': imported, 'p1': extracted.sessions.length});
      if (skippedFrags.isNotEmpty) {
        final totalSkipped = skippedFrags.values.reduce((a, b) => a + b);
        msg += trParams('（跳过 {p0} 个工具/提示片段）', {'p0': totalSkipped});
      }
      if (extracted.skipped.isNotEmpty) {
        msg += trParams('（{p0} 个文件跳过）', {'p0': extracted.skipped.length});
      }
      if (failed.isNotEmpty) {
        msg += trParams('；重复或失败 {p0} 个', {'p0': failed.length});
      }
      TopToast.show(context, msg);
    } catch (e) {
      if (mounted) {
        TopToast.show(context, trParams('导入失败: {p0}', {'p0': e}),
            error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmClearConversations() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('清空所有对话？'), style: TextStyle(fontSize: 15)),
        content: Text(tr('将删除全部会话与消息，且不可恢复。'),
            style: TextStyle(fontSize: 12, color: Colors.grey)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('清空'), style: TextStyle(color: AppC.err)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final n = await api.clearConversations();
    if (!mounted) return;
    TopToast.show(context, trParams('已清空 {p0} 个对话', {'p0': n}));
  }

  Future<void> _confirmResetSettings() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('恢复默认设置？'), style: TextStyle(fontSize: 15)),
        content: Text(tr('将重置模型参数、外观与后端设置为默认值（不清除对话/Key/记忆）。'),
            style: TextStyle(fontSize: 12, color: Colors.grey)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('重置'), style: TextStyle(color: AppC.err)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final ok2 = await api.resetConfig();
    if (!mounted) return;
    TopToast.show(context, ok2 ? tr('已恢复默认设置') : tr('重置失败'));
  }

  @override
  Widget build(BuildContext context) {
    return _SubScaffold(
      title: tr('数据导出和恢复'),
      body: _busy
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _secLabel(tr('导出格式')),
                _secNote(tr('统一使用 AGN 格式（包含完整设置、对话、角色卡与记忆）。')),
                _secLabel(tr('导出内容')),
                for (final (k, t, n) in [
                  ('chats', tr('全部对话'), tr('含消息内容、附件引用与分支结构')),
                  ('personas', tr('角色卡'), tr('角色定义与系统提示词')),
                  ('memories', tr('记忆库'), tr('自动与手动记忆条目')),
                  ('settings', tr('设置'), tr('模型参数、后端、外观等配置')),
                ])
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    activeColor: Brand.primary,
                    value: _scope.contains(k),
                    title: Text(t, style: const TextStyle(fontSize: 14)),
                    subtitle: Text(n,
                        style: TextStyle(
                            fontSize: 11, color: Colors.grey[600])),
                    onChanged: (v) => setState(() {
                      v == true ? _scope.add(k) : _scope.remove(k);
                    }),
                  ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                      backgroundColor: Brand.primary,
                      foregroundColor: Colors.black),
                  onPressed: _export,
                  icon: const Icon(Icons.file_download_outlined, size: 18),
                  label: Text(tr('导出到本地存储')),
                ),
                _secLabel(tr('导出为其他格式')),
                _secNote(tr('转成 dsh-go / Operit / RikkaHub 的格式；'
                    'dsh-go 为单会话文件，多会话逐个保存。')),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.swap_horiz,
                      size: 20, color: Brand.primary),
                  title: Text(tr('导出格式'), style: TextStyle(fontSize: 14)),
                  subtitle: Text(
                      switch (_targetFormat) {
                        'operit' => tr('.operit（Operit 对话格式）'),
                        'rikkahub' => tr('.rikka（RikkaHub 对话格式）'),
                        _ => tr('.dshgo（dsh-go 对话文件）'),
                      },
                      style:
                          TextStyle(fontSize: 11, color: Colors.grey[600])),
                  trailing: const Icon(Icons.chevron_right,
                      size: 18, color: Colors.grey),
                  onTap: () async {
                    final v = await showModalBottomSheet<String>(
                      context: context,
                      backgroundColor: AppC.sheet2,
                      builder: (ctx) => SafeArea(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final (k, t) in [
                              ('dshgo', tr('.dshgo（dsh-go 对话文件）')),
                              ('operit', tr('.operit（Operit 对话格式）')),
                              ('rikkahub', tr('.rikka（RikkaHub 对话格式）')),
                            ])
                              ListTile(
                                dense: true,
                                title: Text(t,
                                    style: const TextStyle(fontSize: 13)),
                                trailing: _targetFormat == k
                                    ? Icon(Icons.check,
                                        size: 16, color: Brand.primary)
                                    : null,
                                onTap: () => Navigator.pop(ctx, k),
                              ),
                          ],
                        ),
                      ),
                    );
                    if (v != null) setState(() => _targetFormat = v);
                  },
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                      backgroundColor: AppC.card2,
                      foregroundColor: Colors.white),
                  onPressed: _exportToTarget,
                  icon: const Icon(Icons.file_upload_outlined, size: 18),
                  label: Text(tr('导出为其他格式')),
                ),
                _secLabel(tr('恢复')),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.restore,
                      size: 20, color: Brand.primary),
                  title: Text(tr('从备份文件恢复'), style: TextStyle(fontSize: 14)),
                  subtitle: Text(tr('选择 .json 备份文件，自动识别格式'),
                      style: TextStyle(
                          fontSize: 11, color: Colors.grey[600])),
                  trailing: const Icon(Icons.chevron_right,
                      size: 18, color: Colors.grey),
                  onTap: _import,
                ),
                _secNote(tr('支持 AGN 自有格式（.agn.json，会话按 id 去重跳过）、'
                    'DeepSeek 网页端导出的单会话 JSON、旧版备份文件。')),
                _secLabel(tr('清理')),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.delete_sweep_outlined,
                      size: 20, color: AppC.err),
                  title: Text(tr('清空所有对话'), style: TextStyle(fontSize: 14)),
                  onTap: _confirmClearConversations,
                ),
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.restart_alt,
                      size: 20, color: AppC.err),
                  title: Text(tr('恢复默认设置'), style: TextStyle(fontSize: 14)),
                  onTap: _confirmResetSettings,
                ),
              ],
            ),
    );
  }
}

class _BackendPage extends StatefulWidget {
  final AgnApi api;
  const _BackendPage({required this.api});
  @override
  State<_BackendPage> createState() => _BackendPageState();
}

class _BackendPageState extends State<_BackendPage> with _Cfg {
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController();
  bool _loaded = false;
  /// v5 P2-18：局域网主动发现扫描状态。
  bool _lanScanning = false;
  int _lanScanDone = 0;
  List<Map<String, dynamic>>? _lanScanResults;

  @override
  AgnApi get api => widget.api;

  @override
  void dispose() {
    _hostCtrl.dispose();
    _portCtrl.dispose();
    super.dispose();
  }

  /// v5 P2-18：扫描同网段 agn-server（/agn.json 主动发现）。扫描中禁点；
  /// 结果弹选择框，选中即写入主机地址 + 端口配置。
  Future<void> _scanLanServers() async {
    if (_lanScanning) return;
    setState(() {
      _lanScanning = true;
      _lanScanDone = 0;
      _lanScanResults = null;
    });
    try {
      final port = int.tryParse(_portCtrl.text.trim()) ?? 11828;
      final found = await api.scanLanAgnServers(port: port, onProgress: (d) {
        if (mounted && (d % 20 == 0 || d == 254)) setState(() => _lanScanDone = d);
      });
      if (!mounted) return;
      setState(() {
        _lanScanning = false;
        _lanScanDone = 254;
        _lanScanResults = found;
      });
      if (found.isEmpty) return;
      final picked = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (ctx) => SimpleDialog(
          backgroundColor: AppC.card,
          title: Text(tr('选择后端'),
              style: TextStyle(fontSize: 15, color: AppC.fg)),
          children: [
            for (final s in found)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, s),
                child: Row(children: [
                  Icon(Icons.dns_outlined, size: 16, color: AppC.link),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('${s['host']}:${s['port']}  ${s['version']}',
                        style: TextStyle(fontSize: 13, color: AppC.fg)),
                  ),
                ]),
              ),
          ],
        ),
      );
      if (!mounted || picked == null) return;
      // 选中即写配置（host/port + 触发既有 patch 链路）
      patch({
        'server': {'remote_addr': picked['host'], 'remote_port': picked['port']}
      });
      if (mounted) {
        TopToast.show(context,
            trParams('已填入 {p0}:{p1}', {'p0': '${picked['host']}', 'p1': '${picked['port']}'}));
      }
    } catch (_) {
      if (mounted) setState(() => _lanScanning = false);
    }
  }

  /// 按钮行 helper（扫描按钮等单行操作区）。
  Widget _btnRow(List<Widget> children) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: children),
      );
  /// v1.4.1：自带后端实时状态行（三态：启动中 / 失败+重试 / 已连接地址）
  Widget _buildBackendStatusRow(bool builtin) {
    if (!builtin) return const SizedBox.shrink();
    if (api.backendStarting) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        child: Row(children: [
          const SizedBox(
              width: 13,
              height: 13,
              child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
          Text(tr('自带后端启动中…'),
              style: TextStyle(fontSize: 12, color: AppC.fg2)),
        ]),
      );
    }
    if (api.embeddedError != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(trParams('启动失败：{p0}', {'p0': api.embeddedError}),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: AppC.err)),
          const SizedBox(height: 6),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AppC.link,
              side: BorderSide(color: AppC.border),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              textStyle: const TextStyle(fontSize: 12),
              minimumSize: const Size(0, 30),
            ),
            onPressed: () async {
              api.applyServerConfig();
              for (var i = 0; i < 40; i++) {
                await Future.delayed(const Duration(milliseconds: 300));
                if (!mounted) return;
                setState(() {});
                if (!api.backendStarting) break;
              }
            },
            icon: const Icon(Icons.refresh, size: 14),
            label: Text(tr('重试启动')),
          ),
        ]),
      );
    }
    if (api.useRemote &&
        (api.remoteBase ?? '').startsWith('http://127.0.0.1')) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        child: Text(trParams('已连接 {p0}', {'p0': api.remoteBase}),
            style: TextStyle(fontSize: 12, color: AppC.ok)),
      );
    }
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    final builtin = cfg(['server', 'start_local'], true) as bool;
    final host = cfg(['server', 'remote_addr'], '') as String;
    final port = cfg(['server', 'remote_port'], 11828) as int;
    final lan = cfg(['server', 'broadcast_lan'], false) as bool;
    final bPort = cfg(['server', 'broadcast_port'], 11828) as int;
    final autoConn = cfg(['server', 'auto_connect'], true) as bool;
    final timeout = cfg(['server', 'timeout'], 10) as int;
    final heartbeat = cfg(['server', 'heartbeat'], 15) as int;
    if (!_loaded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_loaded) {
          setState(() {
            _hostCtrl.text = host;
            _portCtrl.text = '$port';
            _loaded = true;
          });
        }
      });
    }
    return _SubScaffold(
      title: tr('后端'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // v1.4.1（P0 修复）：开关后轮询刷新状态行——启动中…/成功/失败
          // （旧实现只 patch+apply，启动失败或卡住时 UI 永远停在「未连接」）
          _swTile(tr('使用 App 自带后端'), tr('关闭后连接下方填写的远程设备后端'),
              builtin, (v) async {
            patch({'server': {'start_local': v}});
            if (!mounted) return;
            if (v) {
              // 防御版 applyServerConfig 内部互斥（_embeddedStarting + 卡死保险）
              api.applyServerConfig();
              for (var i = 0; i < 40; i++) {
                await Future.delayed(const Duration(milliseconds: 300));
                if (!mounted) return;
                setState(() {});
                if (!api.backendStarting) break;
              }
              if (mounted) {
                TopToast.show(context, api.embeddedError != null
                    ? tr('后端启动失败，见下方错误信息')
                    : tr('后端已启动'));
              }
            } else {
              await api.stopBackend();
              if (mounted) {
                setState(() {});
                TopToast.show(context, tr('后端已停止'));
              }
            }
          }),
          _buildBackendStatusRow(builtin),
          if (!builtin) ...[
            _secLabel(tr('远程后端')),
            _txtField(tr('主机地址'), '192.168.1.100', host,
                (v) => patch({'server': {'remote_addr': v.trim()}})),
            const SizedBox(height: 10),
            _txtField(tr('端口'), '11828', _portCtrl.text,
                (v) {
                  final p = int.tryParse(v.trim());
                  if (p == null || p < 1024 || p > 65535) {
                    TopToast.show(context, tr('端口需在 1024-65535 之间'));
                    return;
                  }
                  patch({'server': {'remote_port': p}});
                }, number: true),
            const SizedBox(height: 10),
            // v5 P2-18：客户端主动发现——扫描同网段 agn-server（此前只有
            // 服务端被动 /agn.json HTTP 发现，客户端无法自动找到后端）。
            _btnRow([
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                    backgroundColor: Brand.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10)),
                icon: _lanScanning
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.wifi_find, size: 16),
                label: Text(
                    _lanScanning
                        ? trParams('扫描中 {p0}/254…', {'p0': '$_lanScanDone'})
                        : tr('扫描局域网'),
                    style: const TextStyle(fontSize: 12)),
                onPressed: _lanScanning ? null : _scanLanServers,
              ),
            ]),
            if (_lanScanResults != null) ...[
              const SizedBox(height: 6),
              _secNote(_lanScanResults!.isEmpty
                  ? tr('未发现同网段 AGN 后端（需手机与后端同 Wi-Fi，且后端广播范围为局域网）')
                  : trParams('发现 {p0} 个 AGN 后端', {'p0': '${_lanScanResults!.length}'})),
            ],
            _secNote(tr('远程设备需运行 agn-server 且与手机同网段。')),
          ],
          _secLabel(tr('广播范围')),
          _chips([('local', tr('仅本机')), ('lan', tr('局域网'))],
              lan ? 'lan' : 'local', (v) => patch({'server': {'broadcast_lan': v == 'lan'}})),
          // v1.4.0：广播端口可配置（默认 11828，改动后自动重启自带后端生效）
          _txtField(tr('广播端口'), '11828', '$bPort', (v) async {
            final p = int.tryParse(v.trim());
            if (p == null || p < 1024 || p > 65535) {
              TopToast.show(context, tr('端口需在 1024-65535 之间'));
              return;
            }
            if (p == bPort) return;
            patch({'server': {'broadcast_port': p}});
            if (builtin && mounted) {
              await api.stopBackend();
              await api.applyServerConfig();
              if (mounted) TopToast.show(context, trParams('已用新端口 {p0} 重启后端', {'p0': p}));
            }
          }, number: true),
          _secNote(tr('局域网广播允许同网段的其他设备发现并连接此后端。')),
          _secLabel(tr('连接行为')),
          _swTile(tr('启动时自动连接'), tr('App 启动后立即连接上次使用的后端'),
              autoConn, (v) => patch({'server': {'auto_connect': v}})),
          _sliderNum(tr('连接超时'), timeout, 3, 30, 9, tr('秒'),
              (v) => patch({'server': {'timeout': v}})),
          _sliderNum(tr('心跳间隔'), heartbeat, 5, 60, 11, tr('秒'),
              (v) => patch({'server': {'heartbeat': v}})),
          _secNote(tr('心跳用于检测断连；间隔越短断连感知越快，但更耗电。')),
        ],
      ),
    );
  }
}

class _ModelSettingsPage extends StatefulWidget {
  final AgnApi api;
  const _ModelSettingsPage({required this.api});
  @override
  State<_ModelSettingsPage> createState() => _ModelSettingsPageState();
}

class _ModelSettingsPageState extends State<_ModelSettingsPage> with _Cfg {
  @override
  AgnApi get api => widget.api;

  double? _temp; // 拖动中的本地值（松手才落库，拖动中实时回显）
  double? _topP;
  bool _fetching = false;
  // 数字输入框控制器（每模型 ctx 等）
  final _ctxCtrls = <String, TextEditingController>{};
  final _numCtrls = <String, TextEditingController>{}; // _numberField 复用

  TextEditingController _ctxCtrl(String id, int def) =>
      _ctxCtrls.putIfAbsent(id, () => TextEditingController(text: '$def'));

  TextEditingController _numCtrl(String label, String init) =>
      _numCtrls.putIfAbsent(
          label, () => TextEditingController(text: init));

  @override
  void dispose() {
    for (final c in _ctxCtrls.values) {
      c.dispose();
    }
    for (final c in _numCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  // ===================== 模型目录管理（v1.4.0 自网关剥离合并至此） =====================
  /// 自动获取模型：遍历已有提供商 + Key，调用上游 /models 拉取列表，弹窗勾选添加
  Future<void> _fetchModels() async {
    if (api.providers.isEmpty) {
      TopToast.show(context, tr('请先在 API Keys 页添加至少一个提供商'));
      return;
    }
    final keys = api.apiKeys;
    if (keys.isEmpty) {
      TopToast.show(context, tr('请先在 API Keys 页添加至少一个 API Key'));
      return;
    }
    // 按提供商分组，取每个提供商的第一个可用 Key
    final Map<String, String> provKeyMap = {};
    for (final p in api.providers) {
      final provName = p['name'] as String;
      final base = (p['base'] as String?) ?? provName;
      final matching = keys.where((k) => k.prov == provName && k.status == 'available');
      if (matching.isNotEmpty) {
        provKeyMap[base] = matching.first.realKey;
      }
    }
    if (provKeyMap.isEmpty) {
      TopToast.show(context, tr('没有可用的 API Key（全部冷却中或异常）'));
      return;
    }
    setState(() => _fetching = true);
    final allModels = <Map<String, dynamic>>[];
    final errors = <String>[];
    try {
      for (final entry in provKeyMap.entries) {
        try {
          final models = await api.fetchUpstreamModels(entry.key, entry.value);
          // 标记来源提供商 base url
          for (final m in models) {
            m['_base'] = entry.key;
          }
          allModels.addAll(models);
        } catch (e) {
          errors.add('${entry.key}: $e');
        }
      }
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
    if (!mounted) return;
    if (allModels.isEmpty) {
      TopToast.show(context, trParams('获取失败：{p0}', {'p0': errors.join('; ')}));
      return;
    }
    // 已有模型 ID 集合
    final existingIds = api.models.map((m) => m['id'] as String).toSet();
    // 过滤掉已有的
    final newModels = allModels.where((m) => !existingIds.contains(m['id'] as String)).toList();
    if (newModels.isEmpty) {
      TopToast.show(context, trParams('获取到 {p0} 个模型，但全部已存在', {'p0': allModels.length}));
      return;
    }
    // 弹窗勾选
    final selected = <String>{};
    selected.addAll(newModels.take(5).map((m) => m['id'] as String));
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: AppC.sheet,
          title: Text(trParams('获取到 {p0} 个模型，勾选要启用的（已按常见模型自动标注识图能力）', {'p0': newModels.length}), style: TextStyle(fontSize: 14)),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: newModels.length,
              itemBuilder: (ctx, i) {
                final m = newModels[i];
                final id = m['id'] as String;
                final vision = m['vision'] == true;
                return CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(id, style: TextStyle(fontSize: 13, color: AppC.fg)),
                  subtitle: Text(m['_base'] as String, style: TextStyle(fontSize: 10, color: Colors.grey[500])),
                  secondary: vision ? Icon(Icons.visibility, size: 14, color: Brand.primary) : null,
                  value: selected.contains(id),
                  onChanged: (v) => setD(() => v == true ? selected.add(id) : selected.remove(id)),
                );
              },
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('取消'))),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(trParams('添加 {p0} 个', {'p0': selected.length}))),
          ],
        ),
      ),
    );
    if (confirmed != true || selected.isEmpty) return;
    // 批量添加选中的模型
    int added = 0;
    for (final m in newModels) {
      final id = m['id'] as String;
      if (!selected.contains(id)) continue;
      // 查找该 base 对应的提供商名
      final base = m['_base'] as String;
      String provName = base;
      for (final p in api.providers) {
        if ((p['base'] as String?) == base || p['name'] == base) {
          provName = p['name'] as String;
          break;
        }
      }
      final ok = await api.addModel(
          id: id, prov: provName, effort: true,
          vision: m['vision'] == true, ctx: 32768);
      if (ok) added++;
    }
    if (!mounted) return;
    TopToast.show(context, trParams('已添加 {p0} 个模型', {'p0': added}));
    setState(() {});
  }

  /// 添加模型对话框（ID / 提供商 / 上下文 / 识图）→ POST /api/models
  /// v3 报告 7.4（第七十二批）：模型详情编辑——名称（模型 ID）/ 上下文长度
  /// （32K~1M 范围校验）/ 最大输出 / 输入类型（文本/文本+图片 开关）/
  /// 思考档位（四档下拉）+「获取模型」按钮（调 /api/models/fetch {prov}
  /// 拉上游列表供选择）。
  Future<void> _showAddModel() async {
    final idCtrl = TextEditingController();
    final ctxCtrl = TextEditingController(text: '32768');
    final maxOutCtrl = TextEditingController(text: '8192');
    String prov = (api.providers.isNotEmpty
        ? api.providers.first['name']
        : tr('默认提供商')) as String;
    bool vision = false;
    String thinkingLevel = 'off';
    var fetching = false;
    var fetched = <Map<String, dynamic>>[];
    String? fetchErr;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: AppC.sheet,
          title: Text(tr('添加模型'), style: TextStyle(fontSize: 15)),
          content: SizedBox(
            width: 320,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(
                  controller: idCtrl,
                  // v1.4.12：不再自动弹键盘（验收：点进设置模块键盘自动弹出，
                  // 干扰浏览；用户主动点击输入框时才唤起）
                  style: TextStyle(fontSize: 13, color: AppC.fg),
                  decoration: InputDecoration(
                      hintText: tr('模型 ID（如 my-model-v1）'), isDense: true),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: prov,
                  dropdownColor: AppC.sheet,
                  style: TextStyle(fontSize: 13, color: AppC.fg),
                  decoration:
                      InputDecoration(labelText: tr('提供商'), isDense: true),
                  items: [
                    for (final p in api.providers)
                      DropdownMenuItem(
                          value: p['name'] as String,
                          child: Text(p['name'] as String)),
                  ],
                  onChanged: (v) => setD(() => prov = v ?? prov),
                ),
                const SizedBox(height: 8),
                Row(children: [
                  Text(tr('从上游获取模型'), style: TextStyle(fontSize: 12, color: AppC.fg2)),
                  const Spacer(),
                  SizedBox(
                    height: 30,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        textStyle: const TextStyle(fontSize: 11),
                      ),
                      onPressed: fetching
                          ? null
                          : () async {
                              setD(() => fetching = true);
                              Object? err;
                              try {
                                fetched =
                                    await api.fetchUpstreamModelsByProv(prov);
                              } catch (e) {
                                err = e;
                                fetched = [];
                              }
                              // 不跨 async gap 使用对话框 context——
                              // 错误文案直接渲染进对话框（状态驱动，无 toast）
                              setD(() {
                                fetching = false;
                                fetchErr = err == null ? null : '$err';
                              });
                            },
                      icon: fetching
                          ? const SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.cloud_download_outlined,
                              size: 14),
                      label: Text(tr('获取模型')),
                    ),
                  ),
                ]),
                if (fetched.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 140),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final f in fetched.take(30))
                          InkWell(
                            onTap: () => setD(() =>
                                idCtrl.text = f['id'] as String? ?? ''),
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(vertical: 4),
                              child: Row(children: [
                                Icon(Icons.chevron_right,
                                    size: 14, color: Brand.primary),
                                const SizedBox(width: 4),
                                Expanded(
                                    child: Text(f['id']?.toString() ?? '',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 12, color: AppC.fg))),
                              ]),
                            ),
                          ),
                      ],
                    ),
                  ),
                if (fetchErr != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                        trParams('获取失败：{p0}', {'p0': fetchErr ?? ''}),
                        style: TextStyle(
                            fontSize: 11, color: AppC.err)),
                  ),
                if (fetched.isEmpty && fetchErr == null && fetching)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(tr('正在获取模型列表…'),
                        style: TextStyle(
                            fontSize: 11, color: AppC.fg3)),
                  ),
                const SizedBox(height: 10),
                TextField(
                  controller: ctxCtrl,
                  keyboardType: TextInputType.number,
                  style: TextStyle(fontSize: 13, color: AppC.fg),
                  decoration: InputDecoration(
                      labelText: tr('上下文长度（tokens，每模型独立，32768~1048576）'),
                      isDense: true),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: maxOutCtrl,
                  keyboardType: TextInputType.number,
                  style: TextStyle(fontSize: 13, color: AppC.fg),
                  decoration: InputDecoration(
                      labelText: tr('最大输出 tokens（模型级，可选）'), isDense: true),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(tr('支持识图（vision）'),
                      style: TextStyle(fontSize: 13)),
                  value: vision,
                  onChanged: (v) => setD(() => vision = v),
                ),
                // 思考档位：六档下拉（off/low/medium/high/xhigh/max，v5 P2-35 与
                // 前端滑条 / 后端 validThinkingLevels 统一口径）
                DropdownButtonFormField<String>(
                  initialValue: thinkingLevel,
                  dropdownColor: AppC.sheet,
                  style: TextStyle(fontSize: 13, color: AppC.fg),
                  decoration: InputDecoration(
                      labelText: tr('思考档位（模型级）'), isDense: true),
                  items: [
                    DropdownMenuItem(
                        value: 'off', child: Text(tr('关闭（不发送推理等级）'))),
                    DropdownMenuItem(value: 'low', child: Text(tr('低'))),
                    DropdownMenuItem(value: 'medium', child: Text(tr('中'))),
                    DropdownMenuItem(value: 'high', child: Text(tr('高'))),
                    DropdownMenuItem(value: 'xhigh', child: Text(tr('超高'))),
                    DropdownMenuItem(value: 'max', child: Text(tr('极限'))),
                  ],
                  onChanged: (v) => setD(() => thinkingLevel = v ?? 'off'),
                ),
              ]),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('取消'))),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('添加'))),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final id = idCtrl.text.trim();
    if (id.isEmpty) {
      if (!mounted) return;
      TopToast.show(context, tr('模型 ID 不能为空'));
      return;
    }
    // v3 报告 7.4：上下文 32K~1M 范围校验（越界拒绝，不静默吞）
    final ctxLen = int.tryParse(ctxCtrl.text.trim()) ?? 32768;
    if (ctxLen < 32768 || ctxLen > 1048576) {
      if (!mounted) return;
      TopToast.show(context, tr('上下文长度须在 32768~1048576 之间'));
      return;
    }
    final maxOut = int.tryParse(maxOutCtrl.text.trim());
    final err = AgnApi.validateModelConfig(
        maxOutput: maxOut,
        inputTypes: vision ? ['text', 'image'] : null,
        thinkingLevel: thinkingLevel);
    if (err != null) {
      if (!mounted) return;
      TopToast.show(context, err, error: true);
      return;
    }
    final added = await api.addModel(
        id: id,
        prov: prov,
        effort: true,
        ctx: ctxLen,
        vision: vision,
        maxOutput: maxOut,
        inputTypes: vision ? ['text', 'image'] : null,
        thinkingLevel: thinkingLevel);
    if (!mounted) return;
    TopToast.show(context, added ? trParams('已添加 {p0}（{p1}）', {'p0': id, 'p1': prov}) : tr('添加失败（后端未连接或已存在）'));
    if (added) setState(() {});
  }

  /// 删除模型（二次确认）
  Future<void> _deleteModel(Map<String, dynamic> m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.sheet,
        title: Text(trParams('删除模型 {p0}？', {'p0': m['id']}), style: const TextStyle(fontSize: 15)),
        content: Text(tr('将从后端模型目录中移除（真实删除）。'),
            style: TextStyle(fontSize: 12)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('删除'), style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (ok != true) return;
    final done = await api.deleteModel(m['id'] as String);
    if (!mounted) return;
    TopToast.show(context, done ? trParams('已删除 {p0}', {'p0': m['id']}) : tr('删除失败（后端异常）'));
    if (done) setState(() {});
  }

  /// 模型目录卡片：ID / 提供商 / 识图 / 启用开关 / 每模型上下文输入 / 删除
  Widget _modelCard(Map<String, dynamic> m) {
    final id = m['id'] as String;
    final on = m['on'] == true;
    final ctx = (m['ctx'] as num?)?.toInt() ?? 32768;
    return Card(
      color: AppC.card2,
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(
                child: Text(id,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: on ? AppC.fg : AppC.fg3)),
              ),
              if (m['vision'] == true)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: Brand.primary.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(tr('识图'),
                        style:
                            TextStyle(fontSize: 10, color: Brand.primary)),
                  ),
                ),
              _modelSwitch(m, on),
              const SizedBox(width: 6),
              GestureDetector(
                onTap: () => _deleteModel(m),
                child: Icon(Icons.delete_outline,
                    size: 17, color: AppC.err.withOpacity(0.8)),
              ),
            ]),
            const SizedBox(height: 4),
            Text(trParams('提供商 {p0}', {'p0': api.providerName(m['prov'] as String)}),
                style: TextStyle(fontSize: 11, color: AppC.fg2)),
            const SizedBox(height: 6),
            Row(children: [
              Text(tr('上下文长度'),
                  style: TextStyle(fontSize: 11, color: Colors.grey)),
              const SizedBox(width: 8),
              SizedBox(
                width: 110,
                child: TextField(
                  controller: _ctxCtrl(id, ctx),
                  keyboardType: TextInputType.number,
                  style: TextStyle(fontSize: 12, color: AppC.fg),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: AppC.field,
                    enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: AppC.border)),
                    focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: Brand.primary)),
                  ),
                  onSubmitted: (v) async {
                    final n = int.tryParse(v.trim());
                    if (n == null || n < 1024) return;
                    await api.updateModel(id, {'ctx': n});
                    if (mounted) TopToast.show(context, trParams('已保存 {p0} 上下文 {p1}', {'p0': id, 'p1': n}));
                  },
                ),
              ),
              const SizedBox(width: 6),
              Text(tr('tokens（自动压缩按此×阈值%）'),
                  style: TextStyle(fontSize: 10, color: Colors.grey)),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _modelSwitch(Map<String, dynamic> m, bool on) {
    return GestureDetector(
      onTap: () async {
        final next = !on;
        final ok = await api.updateModel(m['id'] as String, {'on': next});
        if (!mounted) return;
        if (ok) {
          setState(() {});
          TopToast.show(context, trParams('{p0} 已{p1}', {'p0': m['id'], 'p1': next ? tr('启用') : tr('禁用')}));
        } else {
          TopToast.show(context, tr('操作失败（后端未连接）'), error: true);
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: on
              ? AppC.ok.withOpacity(0.15)
              : (AgnTheme.isLight ? AppC.field : AppC.card),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: on ? AppC.ok : AppC.border),
        ),
        child: Text(on ? tr('启用') : tr('禁用'),
            style: TextStyle(
                fontSize: 11, color: on ? AppC.ok : AppC.fg3)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final model = cfg(['agent', 'selected_model'], '') as String;
    final temp = _temp ?? (cfg(['agent', 'temperature'], 0.7) as num).toDouble();
    final topP = _topP ?? (cfg(['agent', 'top_p'], 0.9) as num).toDouble();
    final maxTok = cfg(['agent', 'max_tokens'], 8192) as int;
    final enterSend = cfg(['general', 'enter_to_send'], true) as bool;
    final stream = cfg(['general', 'stream'], true) as bool;
    // v5 P1-18：三预设回答开关（agent.suggest_replies.enabled，默认仍关
    // ——每回合多一次 LLM 调用是真实 token 成本，默认替用户花钱不妥）。
    final suggestReplies =
        cfg(['agent', 'suggest_replies', 'enabled'], false) as bool;
    final summaryModel = cfg(['agent', 'summary_model'], 'auto') as String;
    final titleModel = cfg(['agent', 'title_model'], 'auto') as String;
    final models = api.models;
    // 功能模型候选：真实模型目录（排除已禁用），auto = 跟随默认模型
    final modelChips = <(String, String)>[
      ('auto', tr('跟随默认')),
      for (final m in models) (m['id'] as String, m['id'] as String),
    ];
    return _SubScaffold(
      title: tr('模型设置'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _secLabel(tr('模型目录（自网关剥离合并，直接调用网关模型）')),
          Row(children: [
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: Brand.primary,
                side: BorderSide(color: Brand.primary),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                textStyle: const TextStyle(fontSize: 12),
              ),
              onPressed: _showAddModel,
              icon: const Icon(Icons.add, size: 16),
              label: Text(tr('添加模型')),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: Brand.primary,
                side: BorderSide(color: Brand.primary),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                textStyle: const TextStyle(fontSize: 12),
              ),
              onPressed: _fetching ? null : _fetchModels,
              icon: _fetching
                  ? const SizedBox(width: 16, height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.cloud_download_outlined, size: 16),
              label: Text(tr('自动获取模型')),
            ),
          ]),
          const SizedBox(height: 8),
          if (models.isEmpty)
            Text(tr('暂无模型：请在 API Keys 页添加提供商与 Key，或点击上方「添加模型」'),
                style: TextStyle(fontSize: 12, color: Colors.grey)),
          ...models.map(_modelCard),
          _secLabel(tr('默认模型')),
          _chips(
              [for (final m in models) (m['id'] as String, api.modelLabel(m['id'] as String))],
              model, (v) => patch({'agent': {'selected_model': v}})),
          // v3 报告 7.4（第七十二批）：新对话默认模型策略——
          // 'last'（沿用上次，缺省）| 'default:<模型id>'（固定默认）
          _secLabel(tr('新对话默认模型')),
          Builder(builder: (_) {
            final raw = (cfg(['general', 'new_chat_model'], 'last') as String)
                .trim();
            final mode = raw.startsWith('default:') && raw.length > 8
                ? 'default'
                : 'last';
            final fixedId = mode == 'default' ? raw.substring(8) : model;
            return Column(children: [
              _chips(
                  [
                    ('last', tr('沿用上次选择')),
                    ('default', tr('固定默认模型')),
                  ],
                  mode,
                  (v) {
                    if (v == 'default') {
                      patch({
                        'general': {
                          'new_chat_model':
                              AgnApi.serializeNewChatModel('default', model),
                        }
                      });
                    } else {
                      patch({'general': {'new_chat_model': 'last'}});
                    }
                  }),
              if (mode == 'default')
                _chips(
                    [
                      for (final m in models)
                        (m['id'] as String, api.modelLabel(m['id'] as String)),
                    ],
                    fixedId,
                    (v) => patch({
                      'general': {
                        'new_chat_model': AgnApi.serializeNewChatModel('default', v),
                      }
                    })),
            ]);
          }),
          _secLabel(tr('生成参数')),
          _numberField('Temperature（0~2）', temp.toStringAsFixed(2), (v) {
            final n = double.tryParse(v);
            if (n == null || n < 0 || n > 2) return;
            patch({'agent': {'temperature': n}});
          }),
          _numberField('Top P（0.1~1）', topP.toStringAsFixed(2), (v) {
            final n = double.tryParse(v);
            if (n == null || n < 0.1 || n > 1) return;
            patch({'agent': {'top_p': n}});
          }),
          _numberField(tr('最大输出 tokens（512~32768）'), '$maxTok', (v) {
            final n = int.tryParse(v);
            if (n == null || n < 512 || n > 32768) return;
            patch({'agent': {'max_tokens': n}});
          }),
          _secLabel(tr('行为')),
          _swTile(tr('回车发送'), tr('关闭时回车换行，仅按钮/长按发送'),
              enterSend, (v) => patch({'general': {'enter_to_send': v}})),
          _swTile(tr('流式输出'), tr('打字机效果逐字显示回复'),
              stream, (v) => patch({'general': {'stream': v}})),
          // v5 P1-18：三预设回答开关（设置页可达性修复——后端
          // shouldGenerateSuggestReplies 要求 enabled==true 但此前无入口）。
          _swTile(tr('预设回答建议'), tr('chat 模式回合结束后预想三条回复'),
              suggestReplies,
              (v) => patch({
                'agent': {'suggest_replies': {'enabled': v}}
              })),
          _secLabel(tr('功能模型（不同任务用不同小模型，选 auto 跟随默认模型）')),
          _secLabel(tr('总结用模型')),
          _chips(modelChips, summaryModel,
              (v) => patch({'agent': {'summary_model': v}})),
          _secLabel(tr('标题生成用模型')),
          _chips(modelChips, titleModel,
              (v) => patch({'agent': {'title_model': v}})),
        ],
      ),
    );
  }

  /// v1.4.0：数字输入改为输入框（需求：不用滑条），失焦/回车落库
  Widget _numberField(String label, String init, ValueChanged<String> onSave) {
    final ctrl = _numCtrl(label, init);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          TextField(
            controller: ctrl,
            keyboardType:
                const TextInputType.numberWithOptions(decimal: true),
            style: TextStyle(fontSize: 13, color: AppC.fg),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: AppC.field,
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: AppC.border)),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: Brand.primary)),
            ),
            onSubmitted: (v) {
              onSave(v);
              TopToast.show(context, tr('已保存'));
            },
          ),
        ],
      ),
    );
  }
}

class _ContextPage extends StatefulWidget {
  final AgnApi api;
  const _ContextPage({required this.api});
  @override
  State<_ContextPage> createState() => _ContextPageState();
}

class _ContextPageState extends State<_ContextPage> with _Cfg {
  @override
  AgnApi get api => widget.api;

  /// v5 P2-19：模型下拉（压缩摘要模型选择；空 = 当前对话模型即默认）。
  /// 模型列表实时拉（getModels），失败如实显示错误不伪造列表。
  Widget _modelDropdown(
      String label, String current, ValueChanged<String> onChanged) {
    return FutureBuilder<List<ModelInfo>>(
      future: api.getModels(),
      builder: (ctx, snap) {
        if (snap.hasError) {
          return _secNote('${tr('模型列表加载失败')}：${snap.error}');
        }
        final models = snap.data ?? const <ModelInfo>[];
        final ids =
            models.map((m) => m.id).where((s) => s.isNotEmpty).toList();
        // 当前值不在列表中（自定义模型）→ 附加展示，避免显示空
        final items = <String>[...ids];
        if (current.isNotEmpty && !items.contains(current)) items.add(current);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 4),
              child: Text(label,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600)),
            ),
            DropdownButtonFormField<String>(
              initialValue: current.isEmpty ? null : current,
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
              hint: Text(tr('默认（随当前对话模型）')),
              items: [
                DropdownMenuItem(value: '', child: Text(tr('默认（随当前对话模型）'))),
                for (final id in items)
                  DropdownMenuItem(value: id, child: Text(id)),
              ],
              onChanged: (v) => onChanged(v ?? ''),
            ),
            const SizedBox(height: 6),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final auto = cfg(['agent', 'auto_compress', 'enabled'], true) as bool;
    // v1.4.0：压缩阈值用百分比（50%~95%），按每个模型自己的上下文长度算
    final pct =
        (cfg(['agent', 'auto_compress', 'threshold_pct'], 80) as num).toInt();
    final keep = cfg(['agent', 'auto_compress', 'keep_recent'], 6) as int;
    // v5 P2-19：软压缩三参数（后端 SoftCompressConfig 全支持，此前 UI 缺失）。
    final softPct = ((cfg(['agent', 'auto_compress', 'soft_threshold_pct'], 50)
                as num?)
            ?.toDouble() ??
        50)
        .round();
    final compressModel =
        (cfg(['agent', 'auto_compress', 'compress_model'], '') as String?)
                ?.trim() ??
            '';
    final sumMaxTokens =
        (cfg(['agent', 'auto_compress', 'summary_max_tokens'], 700) as num)
            .toInt();
    // 总结（token 阈值总结 + 按条数总结）
    final sumOn = cfg(['agent', 'summary', 'enabled'], false) as bool;
    final sumTh = cfg(['agent', 'summary', 'threshold'], 20000) as int;
    final byCount = cfg(['agent', 'summary', 'by_count'], false) as bool;
    final cntTh = cfg(['agent', 'summary', 'count_threshold'], 30) as int;
    final imgTurns = cfg(['agent', 'image_history_turns'], 5) as int;
    final mediaTurns = cfg(['agent', 'media_history_turns'], 3) as int;
    final sumTitle = cfg(['agent', 'summary_title'], tr('对话总结')) as String;
    final rules = cfg(['agent', 'summary_rules'], '') as String;
    return _SubScaffold(
      title: tr('上下文和总结'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _secLabel(tr('上下文')),
          // v1.4.0：全局「最大上下文长度」已移除——上下文长度在
          // 「模型设置 → 模型目录」里按每个模型独立配置
          _secNote(tr('上下文长度已按每个模型独立配置（模型设置 → 模型目录）。')),
          _swTile(tr('自动压缩上下文'), tr('超过模型上下文的阈值百分比时压缩较旧历史'),
              auto, (v) => patch({'agent': {'auto_compress': {'enabled': v}}})),
          if (auto) ...[
            _sliderNum(tr('压缩阈值（占模型上下文）'), pct, 50, 95, 45, '%',
                (v) => patch({'agent': {'auto_compress': {'threshold_pct': v}}})),
            _sliderNum(tr('压缩时保留最近'), keep, 2, 20, 9, tr('条'),
                (v) => patch({'agent': {'auto_compress': {'keep_recent': v}}})),
            // v5 P2-19：软压缩三参数 UI（soft_threshold_pct 滑条 +
            // compress_model 下拉 + summary_max_tokens 滑条）。
            _sliderNum(
                tr('软压缩阈值（占模型上下文）'),
                softPct,
                20,
                (pct - 1).clamp(21, 94),
                30,
                '%',
                (v) => patch({
                  'agent': {
                    'auto_compress': {'soft_threshold_pct': v}
                  }
                })),
            _secNote(tr(
                '超过软阈值先用 AI 生成摘要替换较旧历史（不删消息）；软阈值必须低于压缩阈值')),
            _modelDropdown(
                tr('压缩摘要模型'),
                compressModel,
                (v) => patch({
                  'agent': {
                    'auto_compress': {'compress_model': v}
                  }
                })),
            _sliderNum(tr('摘要最大长度'), sumMaxTokens, 128, 4096, 128,
                ' tokens',
                (v) => patch({
                  'agent': {
                    'auto_compress': {'summary_max_tokens': v}
                  }
                })),
          ],
          _sliderNum(tr('图片历史保留（用户轮数）'), imgTurns, 1, 20, 10, tr('轮'),
              (v) => patch({'agent': {'image_history_turns': v}})),
          _sliderNum(tr('媒体历史保留（用户轮数）'), mediaTurns, 1, 20, 10, tr('轮'),
              (v) => patch({'agent': {'media_history_turns': v}})),
          _secLabel(tr('总结')),
          _swTile(tr('启用自动总结'), tr('对话长度达到阈值时自动生成总结写入记忆库'),
              sumOn, (v) => patch({'agent': {'summary': {'enabled': v}}})),
          if (sumOn) ...[
            _sliderNum(tr('Token 阈值'), sumTh, 4000, 64000, 8, 'tokens',
                (v) => patch({'agent': {'summary': {'threshold': v}}})),
            _swTile(tr('按消息条数总结'), tr('同时按条数触发（适合短消息高频对话）'),
                byCount, (v) => patch({'agent': {'summary': {'by_count': v}}})),
            if (byCount)
              _sliderNum(tr('条数阈值'), cntTh, 10, 200, 10, tr('条'),
                  (v) => patch({'agent': {'summary': {'count_threshold': v}}})),
            _txtField(tr('总结标题'), tr('对话总结'), sumTitle,
                (v) => patch({'agent': {'summary_title': v}})),
            const SizedBox(height: 10),
            _txtField(tr('自定义总结规则'), tr('例：重点保留代码片段与决策理由…'), rules,
                (v) => patch({'agent': {'summary_rules': v}}), maxLines: 3),
          ],
        ],
      ),
    );
  }
}

class _PromptPage extends StatefulWidget {
  final AgnApi api;
  const _PromptPage({required this.api});
  @override
  State<_PromptPage> createState() => _PromptPageState();
}

class _PromptPageState extends State<_PromptPage> with _Cfg {
  final _ctrl = TextEditingController();
  bool _loaded = false;

  @override
  AgnApi get api => widget.api;

  @override
  void initState() {
    super.initState();
    // catchError：后端未连接时不抛未捕获异常（页面保持可交互）
    api.getConfig().then((c) {
      if (!mounted) return;
      setState(() {
        _ctrl.text = ((c['agent'] ?? {})['system_prompt'] ?? '') as String;
        _loaded = true;
      });
    }).catchError((_) {
      if (mounted) setState(() => _loaded = true);
    });
    api.loadInjects().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  // ===================== 手动注入分类管理（类名+内容，可增删改） =====================

  Future<void> _showInjectDialog([Map<String, dynamic>? existing]) async {
    final nameCtrl =
        TextEditingController(text: (existing?['name'] ?? '') as String);
    final contentCtrl =
        TextEditingController(text: (existing?['content'] ?? '') as String);
    bool enabled = (existing?['enabled'] ?? true) == true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: AppC.sheet,
          title: Text(existing == null ? tr('添加注入分类') : tr('编辑注入分类'),
              style: const TextStyle(fontSize: 15)),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: nameCtrl,
              // v1.4.12：不自动弹键盘（用户主动点击输入框才唤起）
              style: TextStyle(fontSize: 13, color: AppC.fg),
              decoration: InputDecoration(
                  labelText: tr('分类名（如：写作规范 / 项目背景）'), isDense: true),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: contentCtrl,
              maxLines: 5,
              style: TextStyle(fontSize: 13, height: 1.4, color: AppC.fg),
              decoration: InputDecoration(
                  hintText: tr('注入内容（拼入系统提示词，支持 {{battery_level}} 等变量）'),
                  isDense: true),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(tr('启用'), style: TextStyle(fontSize: 13)),
              value: enabled,
              onChanged: (v) => setD(() => enabled = v),
            ),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('取消'))),
            TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('保存'))),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final name = nameCtrl.text.trim();
    if (name.isEmpty) {
      TopToast.show(context, tr('分类名不能为空'));
      return;
    }
    if (existing == null) {
      await api.addInject(name, contentCtrl.text, enabled: enabled);
    } else {
      await api.updateInject(existing['id'] as String, {
        'name': name,
        'content': contentCtrl.text,
        'enabled': enabled,
      });
    }
    if (!mounted) return;
    setState(() {});
    TopToast.show(context, tr('已保存注入分类'));
  }

  @override
  Widget build(BuildContext context) {
    final uaOn = cfg(['prompts', 'ua_enabled'], true) as bool;
    final uaText = cfg(['prompts', 'ua_text'], 'AGN2.0/mobile') as String;
    final toolsOn = cfg(['prompts', 'tools_enabled'], true) as bool;
    final sysOn = cfg(['prompts', 'system_enabled'], true) as bool;
    final personaOn = cfg(['prompts', 'persona_enabled'], true) as bool;
    final profileOn = cfg(['prompts', 'user_profile_enabled'], false) as bool;
    final profileText = cfg(['prompts', 'user_profile_text'], '') as String;
    final injectOn = cfg(['prompts', 'inject_enabled'], true) as bool;
    return _SubScaffold(
      title: tr('提示词'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _secLabel(tr('提示词注入链（按顺序拼接为最终系统提示词）')),
          _secNote(tr('用户UA → 工具提示词 → 系统提示词 → 角色卡 → 用户人设 → 手动注入 → 用户消息')),
          _swTile(tr('1 · 用户 UA'), tr('注入用户代理信息（下方文本可自定义）'), uaOn,
              (v) => patch({'prompts': {'ua_enabled': v}})),
          if (uaOn)
            _txtField(tr('UA 文本'), 'AGN2.0/mobile', uaText,
                (v) => patch({'prompts': {'ua_text': v}})),
          _swTile(tr('2 · 工具提示词'), tr('按当前可用工具（终端/工作区等）生成使用说明'),
              toolsOn, (v) => patch({'prompts': {'tools_enabled': v}})),
          _swTile(tr('3 · 系统提示词'), tr('注入下方编辑的系统提示词'), sysOn,
              (v) => patch({'prompts': {'system_enabled': v}})),
          _swTile(tr('4 · 角色卡'), tr('注入当前会话绑定的角色卡设定'), personaOn,
              (v) => patch({'prompts': {'persona_enabled': v}})),
          _swTile(tr('5 · 用户人设'), tr('注入用户画像文本'), profileOn,
              (v) => patch({'prompts': {'user_profile_enabled': v}})),
          if (profileOn)
            _txtField(tr('用户人设'), tr('例：我是安卓开发者，喜欢简洁直接的回答…'),
                profileText, (v) => patch({'prompts': {'user_profile_text': v}}),
                maxLines: 3),
          _swTile(tr('6 · 手动注入'), tr('按分类注入下方管理的自定义提示词'), injectOn,
              (v) => patch({'prompts': {'inject_enabled': v}})),
          const SizedBox(height: 6),
          _secLabel(tr('可用变量（ 同款，注入内容/系统提示词中皆可用）')),
          _secNote('{{cur_date}} {{model_id}} {{model_name}} {{locale}} {{timezone}} {{system_version}} {{device_info}} {{battery_level}} {{nickname}} {{char}} {{user}}'),
          _secLabel(tr('系统提示词（System Prompt）')),
          TextField(
            controller: _ctrl,
            maxLines: 8,
            enabled: _loaded,
            style: TextStyle(fontSize: 13, height: 1.5, color: AppC.fg),
            decoration: InputDecoration(
              hintText: tr('定义 AI 的身份、语气与行为边界…'),
              hintStyle: TextStyle(fontSize: 12, color: Colors.grey[600]),
              filled: true,
              fillColor: AppC.card2,
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: AppC.border)),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: Brand.primary)),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Brand.primary,
                foregroundColor: Colors.black,
              ),
              onPressed: () {
                patch({'agent': {'system_prompt': _ctrl.text}});
                TopToast.show(context, tr('提示词已保存'));
              },
              child: Text(tr('保存系统提示词')),
            ),
          ),
          const SizedBox(height: 6),
          _secLabel(tr('手动注入分类（类名 + 内容，可增删改）')),
          for (final inj in api.injects)
            Card(
              color: AppC.card2,
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                dense: true,
                leading: Icon(Icons.note_add_outlined,
                    size: 18,
                    color: inj['enabled'] == true
                        ? Brand.primary
                        : Colors.grey),
                title: Text('${inj['name']}',
                    style: TextStyle(
                        fontSize: 13,
                        color: inj['enabled'] == true ? AppC.fg : AppC.fg3)),
                subtitle: Text(
                  '${inj['content'] ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AppC.fg2),
                ),
                trailing: PopupMenuButton<String>(
                  icon: Icon(Icons.more_vert,
                      size: 18, color: AppC.fg2),
                  onSelected: (v) async {
                    if (v == 'edit') {
                      _showInjectDialog(inj);
                    } else if (v == 'toggle') {
                      await api.updateInject(
                          inj['id'] as String,
                          {'enabled': !(inj['enabled'] == true)});
                      if (mounted) setState(() {});
                    } else if (v == 'delete') {
                      await api.deleteInject(inj['id'] as String);
                      if (mounted) setState(() {});
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'edit', child: Text(tr('编辑'))),
                    PopupMenuItem(
                        value: 'toggle',
                        child: Text(tr('启用/停用'))),
                    PopupMenuItem(value: 'delete', child: Text(tr('删除'))),
                  ],
                ),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: Brand.primary,
                side: BorderSide(color: Brand.primary),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                textStyle: const TextStyle(fontSize: 12),
              ),
              onPressed: _showInjectDialog,
              icon: const Icon(Icons.add, size: 16),
              label: Text(tr('添加注入分类')),
            ),
          ),
        ],
      ),
    );
  }
}

/// v1.4.11：Skills 和插件管理页（开放 v1.4.1 置灰入口）。
/// - Skills tab：技能=提示词包，从内置仓库/本地文件/URL 三源加载（右下角
///   + 按钮），加载后默认关闭，开启后注入 system 提示词生效。
/// - 插件 tab：内置扩展插件（后端工具组开关），默认开启，关闭后对应工具
///   不可用。
class _SkillsPage extends StatefulWidget {
  final AgnApi api;
  const _SkillsPage({required this.api});
  @override
  State<_SkillsPage> createState() => _SkillsPageState();
}

class _SkillsPageState extends State<_SkillsPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tab = TabController(length: 2, vsync: this);
  List<SkillInfo>? _skills;
  List<Map<String, dynamic>>? _plugins;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // tab 切换时刷新 FAB 显隐（技能 tab 才显示 + 加载按钮）
    _tab.addListener(() {
      if (mounted) setState(() {});
    });
    _reload();
  }

  Future<void> _reload() async {
    final sk = widget.api.getSkills();
    final pl = widget.api.getPlugins();
    final s = await sk;
    final p = await pl;
    if (mounted) {
      setState(() {
        _skills = s;
        _plugins = p;
      });
    }
  }

  Future<void> _toggleSkill(SkillInfo s, bool v) async {
    final ok = await widget.api.toggleSkill(s.name, v);
    if (!mounted) return;
    if (ok) {
      TopToast.show(
          context, v ? trParams('「{p0}」已启用（对下一轮对话生效）', {'p0': s.name}) : trParams('「{p0}」已关闭', {'p0': s.name}));
      await _reload();
    } else {
      TopToast.show(context, tr('保存失败，请检查后端连接'));
    }
  }

  Future<void> _deleteSkill(SkillInfo s) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('删除技能'), style: TextStyle(fontSize: 15)),
        content: Text(trParams('确定删除「{p0}」？', {'p0': s.name}), style: const TextStyle(fontSize: 13)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('删除'), style: TextStyle(color: AppC.err))),
        ],
      ),
    );
    if (yes != true) return;
    try {
      await widget.api.deleteSkill(s.name);
      if (mounted) TopToast.show(context, trParams('已删除「{p0}」', {'p0': s.name}));
    } catch (e) {
      if (mounted) TopToast.show(context, trParams('删除失败: {p0}', {'p0': e}));
    }
    _reload();
  }

  // ---------- 三源加载 ----------

  Future<void> _showLoadSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppC.sheet,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            ListTile(
              leading: Icon(Icons.inventory_2_outlined, color: Brand.primary),
              title: Text(tr('从仓库加载'), style: TextStyle(fontSize: 14)),
              subtitle: Text(tr('内置技能库，按需安装'), style: TextStyle(fontSize: 11.5)),
              onTap: () {
                Navigator.pop(ctx);
                _loadFromRepo();
              },
            ),
            ListTile(
              leading: Icon(Icons.folder_open_outlined, color: Brand.primary),
              title: Text(tr('从本地文件加载'), style: TextStyle(fontSize: 14)),
              subtitle: Text(tr('支持 .md / .json / .txt 技能文件'),
                  style: TextStyle(fontSize: 11.5)),
              onTap: () {
                Navigator.pop(ctx);
                _loadFromFile();
              },
            ),
            ListTile(
              leading: Icon(Icons.link_outlined, color: Brand.primary),
              title: Text(tr('从 URL 加载'), style: TextStyle(fontSize: 14)),
              subtitle: Text(tr('输入 https 链接下载技能文件'),
                  style: TextStyle(fontSize: 11.5)),
              onTap: () {
                Navigator.pop(ctx);
                _loadFromUrl();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// 内置仓库列表 → 点选安装（upsert，默认关闭）
  Future<void> _loadFromRepo() async {
    setState(() => _busy = true);
    List<SkillInfo> repo;
    try {
      repo = await widget.api.getSkillRepo();
    } catch (e) {
      if (mounted) TopToast.show(context, trParams('仓库加载失败: {p0}', {'p0': e}));
      setState(() => _busy = false);
      return;
    }
    setState(() => _busy = false);
    if (!mounted) return;
    final installed = (_skills ?? []).map((s) => s.name).toSet();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppC.sheet,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: EdgeInsets.all(14),
              child: Text(tr('内置技能仓库'),
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            ),
            for (final s in repo)
              ListTile(
                title: Text(s.name, style: const TextStyle(fontSize: 13.5)),
                subtitle: Text(s.description, style: const TextStyle(fontSize: 11.5)),
                trailing: installed.contains(s.name)
                    ? Text(tr('已安装'),
                        style: TextStyle(fontSize: 11, color: Colors.grey))
                    : Icon(Icons.download_outlined, size: 20, color: Brand.primary),
                onTap: () async {
                  try {
                    await widget.api.addSkill(
                        name: s.name,
                        desc: s.description,
                        prompt: s.prompt,
                        source: 'repo');
                    if (ctx.mounted) {
                      Navigator.pop(ctx);
                      TopToast.show(this.context,
                          trParams('「{p0}」已加载（默认关闭，开启后生效）', {'p0': s.name}));
                    }
                    _reload();
                  } catch (e) {
                    if (ctx.mounted) TopToast.show(this.context, trParams('加载失败: {p0}', {'p0': e}));
                  }
                },
              ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  /// 本地文件 → 解析 → 确认入库
    /// v1.4.34 审计 O1：本地文件加载——.zip 走三路导入端点（全量 .md 扫描），
  /// 其余（.md/.json/.txt）保持既有单文件解析路径（零回归）。
  Future<void> _loadFromFile() async {
    try {
      final f = await FilePicker.pickFile(
          type: FileType.custom, allowedExtensions: ['md', 'json', 'txt', 'zip']);
      if (f == null || !mounted) return;
      if (f.path!.toLowerCase().endsWith('.zip')) {
        final bytes = await File(f.path!).readAsBytes();
        setState(() => _busy = true);
        try {
          final zipB64 = base64Encode(bytes);
          final preview = await widget.api.importSkills(zipBase64: zipB64, dryRun: true);
          setState(() => _busy = false);
          if (!mounted) return;
          await _confirmImportPreview(preview, () async {
            setState(() => _busy = true);
            try {
              final done = await widget.api.importSkills(zipBase64: zipB64);
              setState(() => _busy = false);
              if (!mounted) return;
              _afterImport(done);
            } catch (e) {
              if (mounted) {
                setState(() => _busy = false);
                TopToast.show(context, trParams('导入失败: {p0}', {'p0': e}), error: true);
              }
            }
          });
        } catch (e) {
          if (mounted) {
            setState(() => _busy = false);
            TopToast.show(context, trParams('导入失败: {p0}', {'p0': e}), error: true);
          }
        }
        return;
      }
      final raw = await File(f.path!).readAsString();
      await _confirmAndInstall(raw, f.name, 'file');
    } catch (e) {
      if (mounted) TopToast.show(context, trParams('读取失败: {p0}', {'p0': e}));
    }
  }

  /// URL 下载 → 解析 → 确认入库
  Future<void> _loadFromUrl() async {
    final ctrl = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        // v5 P2-10：语义标注——github.com/owner/repo 仓库 URL 走技能文档
        // 导入（tar.gz 内 .md），dsh/npm 插件包请走「扩展功能 → 插件 →
        // npm 安装」。此处不装插件包（装包语义走 tool-pkgs 安装链）。
        title: Text(tr('从 URL 加载技能（GitHub 仓库 → 技能文档；插件包请用扩展页 npm 安装）'),
            style: TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.url,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
              hintText: 'https://…/skill.md',
              hintStyle: TextStyle(fontSize: 12)),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('取消'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: Text(tr('下载'))),
        ],
      ),
    );
    if (url == null || url.isEmpty || !mounted) return;
    // v1.4.34 审计 O1：GitHub 仓库 URL（github.com/owner/repo）→ 走三路
    // 导入端点（tar.gz 下载 + 语义路径过滤），单文件直链保持原路径。
    if (url.contains('github.com/') && !url.toLowerCase().endsWith('.md')) {
      setState(() => _busy = true);
      try {
        final preview = await widget.api.importSkills(githubUrl: url, dryRun: true);
        setState(() => _busy = false);
        if (!mounted) return;
        await _confirmImportPreview(preview, () async {
          setState(() => _busy = true);
          try {
            final done = await widget.api.importSkills(githubUrl: url);
            setState(() => _busy = false);
            if (!mounted) return;
            _afterImport(done);
          } catch (e) {
            if (mounted) {
              setState(() => _busy = false);
              TopToast.show(context, trParams('导入失败: {p0}', {'p0': e}), error: true);
            }
          }
        });
      } catch (e) {
        if (mounted) {
          setState(() => _busy = false);
          TopToast.show(context, trParams('导入失败: {p0}', {'p0': e}), error: true);
        }
      }
      return;
    }
    setState(() => _busy = true);
    try {
      final req = await HttpClient().getUrl(Uri.parse(url));
      final resp = await req.close();
      if (resp.statusCode != 200) {
        throw 'HTTP ${resp.statusCode}';
      }
      final raw = await resp.transform(utf8.decoder).join();
      if (mounted) setState(() => _busy = false);
      await _confirmAndInstall(raw, url.split('/').last, 'url');
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        TopToast.show(context, trParams('下载失败: {p0}', {'p0': e}));
      }
    }
  }

  /// v1.4.34 审计 O1：dry_run 预览确认框——展示将导入的技能列表，
  /// 用户确认后执行 [onConfirm]（真正入库）。
  Future<void> _confirmImportPreview(
      Map<String, dynamic> preview, Future<void> Function() onConfirm) async {
    final ok = preview['ok'] == true;
    if (!ok) {
      if (mounted) {
        TopToast.show(
            context,
            trParams('导入失败: {p0}',
                {'p0': (preview['error'] ?? '未知错误').toString()}),
            error: true);
      }
      return;
    }
    final imported = (preview['imported'] as List? ?? [])
        .map((e) => e is Map ? e : <String, dynamic>{})
        .toList();
    final skipped = (preview['skipped'] as num?)?.toInt() ?? 0;
    final sb = StringBuffer();
    sb.writeln(trParams('将导入 {p0} 个技能：', {'p0': imported.length}));
    for (final s in imported.take(8)) {
      final name = (s['name'] ?? '').toString();
      final path = (s['path'] ?? '').toString();
      sb.writeln('· $name（$path）');
    }
    if (imported.length > 8) {
      sb.writeln(trParams('… 等 {p0} 个', {'p0': imported.length}));
    }
    if (skipped > 0) {
      sb.writeln(trParams('跳过 {p0} 个（空或损坏）', {'p0': skipped}));
    }
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('确认导入技能'), style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 320,
          child: SingleChildScrollView(
            child: Text(sb.toString(),
                style: const TextStyle(fontSize: 12, height: 1.6)),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false), child: Text(tr('取消'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('导入'),
                  style: TextStyle(color: Brand.primary))),
        ],
      ),
    );
    if (go == true) {
      await onConfirm();
    }
  }

  /// v1.4.34 审计 O1：导入完成 toast + 刷新技能列表。
  void _afterImport(Map<String, dynamic> done) {
    final saved = (done['saved'] as num?)?.toInt() ?? 0;
    TopToast.show(
        context, trParams('已导入 {p0} 个技能（默认关闭，请手动开启）', {'p0': saved}));
    _reload();
  }

  /// 解析技能文件并弹确认框（预填名字/描述/正文，可改后入库）
  Future<void> _confirmAndInstall(String raw, String fallbackName, String source) async {
    String name = fallbackName;
    String desc = '';
    var body = raw.trim();
    // .json：{name, desc, prompt}
    if (fallbackName.toLowerCase().endsWith('.json')) {
      try {
        final j = jsonDecode(raw);
        if (j is Map) {
          name = (j['name'] ?? fallbackName).toString();
          desc = (j['desc'] ?? j['description'] ?? '').toString();
          body = (j['prompt'] ?? j['content'] ?? '').toString();
        }
      } catch (_) {}
    } else {
      // Markdown frontmatter（--- name: … desc: … ---）或首个 # 标题
      if (body.startsWith('---')) {
        final end = body.indexOf('\n---', 3);
        if (end > 0) {
          final fm = body.substring(3, end);
          body = body.substring(end + 4).trim();
          for (final line in fm.split('\n')) {
            final i = line.indexOf(':');
            if (i <= 0) continue;
            final k = line.substring(0, i).trim();
            final v = line.substring(i + 1).trim();
            if (k == 'name') name = v;
            if (k == 'desc' || k == 'description') desc = v;
          }
        }
      }
      final h1 = RegExp(r'^#\s+(.+)$', multiLine: true).firstMatch(body);
      if (h1 != null && name == fallbackName) name = h1.group(1)!.trim();
      if ((desc.isEmpty)) {
        final firstPara = body
            .split('\n\n')
            .firstWhere((p) => p.trim().isNotEmpty && !p.startsWith('#'),
                orElse: () => '')
            .replaceAll('\n', ' ')
            .trim();
        if (firstPara.length <= 60) desc = firstPara;
      }
    }
    if (!mounted) return;
    final nameCtrl = TextEditingController(text: name == fallbackName && name.isEmpty ? tr('未命名技能') : name);
    final descCtrl = TextEditingController(text: desc);
    final bodyCtrl = TextEditingController(text: body);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('加载技能'), style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                    labelText: tr('名字'), labelStyle: TextStyle(fontSize: 12)),
              ),
              TextField(
                controller: descCtrl,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                    labelText: tr('描述（可选）'), labelStyle: TextStyle(fontSize: 12)),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 180,
                child: TextField(
                  controller: bodyCtrl,
                  maxLines: null,
                  expands: true,
                  style: const TextStyle(fontSize: 12),
                  decoration: InputDecoration(
                      labelText: tr('技能正文（启用后注入对话）'),
                      labelStyle: TextStyle(fontSize: 12),
                      alignLabelWithHint: true),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: Brand.primary,
                  foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('加载（默认关闭）'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (bodyCtrl.text.trim().isEmpty) {
      TopToast.show(context, tr('技能正文为空，未加载'));
      return;
    }
    try {
      await widget.api.addSkill(
          name: nameCtrl.text.trim().isEmpty ? tr('未命名技能') : nameCtrl.text.trim(),
          desc: descCtrl.text.trim(),
          prompt: bodyCtrl.text,
          source: source);
      if (mounted) TopToast.show(context, tr('技能已加载（默认关闭，开启后生效）'));
      _reload();
    } catch (e) {
      if (mounted) TopToast.show(context, trParams('加载失败: {p0}', {'p0': e}));
    }
  }

  @override
  Widget build(BuildContext context) {
    final loading = _skills == null || _plugins == null;
    return _SubScaffold(
      title: tr('Skills和插件'),
      body: loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : Column(
              children: [
                // 上方 tab 栏：技能 / 插件
                TabBar(
                  controller: _tab,
                  labelColor: Brand.primary,
                  unselectedLabelColor: AppC.fg3,
                  indicatorColor: Brand.primary,
                  labelStyle:
                      const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                  unselectedLabelStyle: TextStyle(fontSize: 13.5),
                  dividerColor: Colors.transparent,
                  tabs: [
                    Tab(text: tr('技能 Skills')),
                    Tab(text: tr('插件')),
                  ],
                ),
                Expanded(
                  child: TabBarView(
                    controller: _tab,
                    children: [
                      _buildSkillsTab(),
                      _buildPluginsTab(),
                    ],
                  ),
                ),
              ],
            ),
      // 右下角加号：三源加载入口（仅技能 tab 展示）
      floatingActionButton: _tab.index == 0
          ? FloatingActionButton(
              heroTag: 'skillsFab',
              backgroundColor: Brand.primary,
              foregroundColor: Colors.white,
              onPressed: _busy ? null : _showLoadSheet,
              child: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.add),
            )
          : null,
    );
  }

  /// v4 R2（第九十五批）：GitHub 拉取镜像设置卡片。
/// 读取 config['github_mirror']（缺省 gh-proxy；空串 = 直连）；
/// 点击弹编辑对话框，保存走既有 patchConfig 通道（PATCH /api/config）。
/// 直连失败自动镜像重试在 agn-server defaultGithubHttpGet（拉取执行方）。
Widget _buildGithubMirrorCard() {
  final raw = widget.api.configSnapshot['github_mirror'];
  final mirror = raw is String ? raw : kDefaultGithubMirror;
  final isDirect = mirror.trim().isEmpty;
  return Card(
    color: AppC.card2,
    margin: const EdgeInsets.only(bottom: 10),
    child: ListTile(
      leading: Icon(
          isDirect ? Icons.cloud_off_outlined : Icons.alt_route_outlined,
          size: 20,
          color: isDirect ? AppC.fg3 : Brand.primary),
      title: Text(tr('GitHub 拉取镜像'),
          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: AppC.fg)),
      subtitle: Text(
          isDirect
              ? tr('未配置：直连 GitHub（失败不重试）')
              : trParams('直连失败自动切换：{p0}', {'p0': mirror}),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11.5, color: AppC.fg3)),
      trailing: Text(tr('修改'),
          style: TextStyle(fontSize: 12, color: Brand.primary)),
      onTap: () => _showGithubMirrorDialog(mirror),
    ),
  );
}
/// v4 R2：GitHub 镜像编辑对话框——输入框（默认占位 gh-proxy）+ 清空 = 直连。
Future<void> _showGithubMirrorDialog(String current) async {
  final ctrl = TextEditingController(text: current);
  final v = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppC.sheet,
      title: Text(tr('GitHub 拉取镜像'), style: const TextStyle(fontSize: 15)),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(
          controller: ctrl,
          keyboardType: TextInputType.url,
          style: TextStyle(fontSize: 13, color: AppC.fg),
          decoration: InputDecoration(
            hintText: 'https://gh-proxy.com/',
            hintStyle: TextStyle(fontSize: 12, color: AppC.fg3),
            labelText: tr('镜像前缀（留空 = 直连）'),
            isDense: true,
          ),
        ),
        const SizedBox(height: 8),
        Text(
            tr('从 GitHub 导入技能时，直连失败会自动用此镜像重试一次。留空 = 直连，失败不重试。'),
            style: TextStyle(fontSize: 11, color: AppC.fg3)),
      ]),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx), child: Text(tr('取消'))),
        TextButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(tr('保存'))),
      ],
    ),
  );
  if (v == null || !mounted) return;
  final ok = await widget.api.patchConfig({'github_mirror': v});
  if (!mounted) return;
  if (ok) {
    setState(() {});
    TopToast.show(context, v.isEmpty ? tr('已切换为直连') : tr('镜像已保存'));
  } else {
    TopToast.show(context, tr('设置保存失败：后端未连接或写入失败'), error: true);
  }
}
Widget _buildSkillsTab() {
    final skills = _skills!;
    if (skills.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.extension_outlined, size: 40, color: AppC.fg3),
            const SizedBox(height: 10),
            Text(tr('暂无技能'),
                style: TextStyle(fontSize: 13.5, color: AppC.fg2)),
            const SizedBox(height: 4),
            Text(tr('点右下角 + 从仓库、本地文件或 URL 加载'),
                style: TextStyle(fontSize: 11.5, color: AppC.fg3)),
            const SizedBox(height: 14),
            _buildGithubMirrorCard(),
          ],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _secNote(tr('技能 = 提示词包。加载后默认关闭；开启后正文注入每轮对话的系统提示词。仅注入技能正文，不注入任何角色自述。')),
        const SizedBox(height: 4),
        _buildGithubMirrorCard(),
        const SizedBox(height: 4),
        for (final s in skills)
          Card(
            color: AppC.card2,
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              title: Row(
                children: [
                  Flexible(
                    child: Text(s.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: AppC.fg)),
                  ),
                  const SizedBox(width: 6),
                  _sourceBadge(s.source),
                ],
              ),
              subtitle: s.description.isEmpty
                  ? null
                  : Text(s.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: AppC.fg3)),
              trailing: SizedBox(
                width: 92,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Switch(
                        value: s.enabled,
                        activeColor: Brand.primary,
                        onChanged: (v) => _toggleSkill(s, v)),
                    GestureDetector(
                      onTap: () => _deleteSkill(s),
                      child: Icon(Icons.delete_outline,
                          size: 19, color: AppC.fg3),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _sourceBadge(String source) {
    final (label, color) = switch (source) {
      'repo' => (tr('仓库'), const Color(0xFF4ADE80)),
      'url' => ('URL', const Color(0xFF93C5FD)),
      'file' => (tr('本地'), const Color(0xFFFBBF24)),
      _ => ('', Colors.grey),
    };
    if (label.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(50),
        border: Border.all(color: color.withOpacity(0.5), width: 0.8),
      ),
      child: Text(label, style: TextStyle(fontSize: 9.5, color: color)),
    );
  }

  Widget _buildPluginsTab() {
    final plugins = _plugins!;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _secNote(tr('内置扩展插件 = AI 工具组开关。关闭后 AI 调用对应工具会收到"未启用"说明；重新开启即恢复。')),
        const SizedBox(height: 4),
        for (final p in plugins)
          Card(
            color: AppC.card2,
            margin: const EdgeInsets.only(bottom: 10),
            child: ListTile(
              title: Text((p['name'] ?? '') as String,
                  style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: AppC.fg)),
              subtitle: Text((p['desc'] ?? '') as String,
                  style: TextStyle(fontSize: 11.5, color: AppC.fg3)),
              trailing: Switch(
                value: p['enabled'] == true,
                activeColor: Brand.primary,
                onChanged: (v) async {
                  try {
                    await widget.api.togglePlugin(p['id'] as String, v);
                    if (mounted) {
                      TopToast.show(context,
                          trParams('「{p0}」已{p1}', {'p0': p['name'], 'p1': v ? tr('开启') : tr('关闭')}));
                    }
                    _reload();
                  } catch (e) {
                    if (mounted) TopToast.show(context, trParams('保存失败: {p0}', {'p0': e}));
                  }
                },
              ),
            ),
          ),
      ],
    );
  }
}

/// v4 需求清单十章（第九十三批）：联网搜索源配置页。
///
/// 后端 store.config['search'] 全键（search_service.dart / llm.dart 读取）：
/// provider / api_key / custom_endpoint / max_results / fail_visible /
/// fallback_providers / aggregate / js_script / js_script_path / js_timeout。
/// 19 个源下拉全部列出；API Key 输入框仅强制/可选 key 型源显示（jina 可选，
/// 标注「匿名可用/填 Key 提额」；其余免 Key 源如实显示无需提示）；
/// custom 源提供 {q} 占位符端点输入；回退链（fallback_providers + aggregate +
/// fail_visible）一并暴露。搜索配置**没有模型字段**（后端各分支硬编码
/// model：perplexity=sonar / zhipu=glm-4-plus），故不加模型输入框。
class _WebSearchPage extends StatefulWidget {
  final AgnApi api;
  const _WebSearchPage({required this.api});
  @override
  State<_WebSearchPage> createState() => _WebSearchPageState();
}

class _WebSearchPageState extends State<_WebSearchPage> with _Cfg {
  @override
  AgnApi get api => widget.api;

  final _keyCtrl = TextEditingController();
  final _endpointCtrl = TextEditingController();
  final _fallbackCtrl = TextEditingController();
  final _jsScriptCtrl = TextEditingController();
  final _jsPathCtrl = TextEditingController();
  final _maxCtrl = TextEditingController();
  bool _loaded = false; // 配置异步回填一次性标志（_BackendPage 同款模式）

  @override
  void dispose() {
    _keyCtrl.dispose();
    _endpointCtrl.dispose();
    _fallbackCtrl.dispose();
    _jsScriptCtrl.dispose();
    _jsPathCtrl.dispose();
    _maxCtrl.dispose();
    super.dispose();
  }

  /// 当前源 id：未知/未配置值如实回落 bing_rss（与后端 resolveSearchProvider
  /// v5 P1-11 后的 default 分支一致——此前为 ddg）。
  String get _currentId =>
      normalizeSearchSourceId(
          (cfg(const ['search', 'provider'], 'bing_rss') ?? 'bing_rss')
              .toString()) ??
      'bing_rss';

  /// 源显示名：id 原样展示（后端配置值就是这些枚举名，不额外造表）。
  String _providerLabel(String id) => id;

  Future<void> _save() async {
    final showsKey = searchSourceShowsKeyInput(_currentId);
    final id = _currentId;
    final patchMap = <String, dynamic>{
      'search': buildSearchConfigPatch(
        providerId: id,
        keyShown: showsKey,
        apiKey: _keyCtrl.text,
        customEndpoint: _endpointCtrl.text,
        maxResults: int.tryParse(_maxCtrl.text.trim()),
      ),
    };
    // 回退链：回退源列表（逗号分隔）非空时写入，空串如实清除配置。
    final fallbackRaw = _fallbackCtrl.text
        .split(',')
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toList();
    patchMap['search']['fallback_providers'] = fallbackRaw;
    // 聚合模式：主源失败后继续合并后续源（后端 aggregate 语义）。
    patchMap['search']['aggregate'] =
        (cfg(const ['search', 'aggregate'], false) ?? false) == true;
    // 失败可见：开关即时读取（_swTile 已即时 patch，这里同步携带保存）。
    patchMap['search']['fail_visible'] =
        (cfg(const ['search', 'fail_visible'], true) ?? true) != false;
    // js 源脚本字段（仅 js 源写入；其他源不覆盖既有脚本配置）。
    if (searchSourceIsJs(id)) {
      patchMap['search']['js_script'] = _jsScriptCtrl.text;
      patchMap['search']['js_script_path'] = _jsPathCtrl.text.trim();
    }
    patch(patchMap);
    if (mounted) {
      TopToast.show(context, tr('保存并立即生效'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final id = _currentId;
    final showsKey = searchSourceShowsKeyInput(id);
    final needsKey = searchSourceNeedsKey(id);
    final hasEndpoint = searchSourceHasEndpoint(id);
    final isJs = searchSourceIsJs(id);
    // 配置异步到达后一次性回填输入框（正在输入时不打断）。
    if (!_loaded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_loaded) {
          setState(() {
            _keyCtrl.text =
                (cfg(const ['search', 'api_key'], '') ?? '').toString();
            _endpointCtrl.text =
                (cfg(const ['search', 'custom_endpoint'], '') ?? '').toString();
            final fb = cfg(const ['search', 'fallback_providers'], null);
            _fallbackCtrl.text = fb is List
                ? fb.map((e) => e.toString()).join(', ')
                : (fb ?? '').toString();
            _jsScriptCtrl.text =
                (cfg(const ['search', 'js_script'], '') ?? '').toString();
            _jsPathCtrl.text =
                (cfg(const ['search', 'js_script_path'], '') ?? '').toString();
            final mr = cfg(const ['search', 'max_results'], 5);
            _maxCtrl.text = (mr is int ? mr : int.tryParse('$mr') ?? 5)
                .clamp(1, 20)
                .toString();
            _loaded = true;
          });
        }
      });
    }
    return _SubScaffold(
      title: tr('联网搜索源'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _secLabel(tr('搜索源')),
          DropdownButton<String>(
            value: id,
            isExpanded: true,
            items: [
              for (final p in kSearchSourceIds)
                DropdownMenuItem(value: p, child: Text(_providerLabel(p))),
            ],
            onChanged: (v) {
              if (v == null) return;
              // 切换源：provider 即时落库，输入框区随切换更新显示。
              patch({'search': {'provider': v}});
            },
          ),
          _secNote(_providerNote(id)),
          const SizedBox(height: 8),
          if (showsKey) ...[
            _secLabel(needsKey
                ? tr('API Key（仅部分搜索源需要）')
                : tr('API Key（可选，匿名可用/填 Key 提额）')),
            TextField(
              controller: _keyCtrl,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: AppC.field,
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: AppC.border)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: Brand.primary)),
              ),
            ),
          ] else
            _secNote(tr('此搜索源无需 API Key')),
          if (hasEndpoint) ...[
            const SizedBox(height: 8),
            _secLabel(id == 'custom'
                ? tr('自定义搜索源（{q} 为关键词占位符，结果按正文解析）')
                : tr('自定义端点（{q} 为关键词占位符）')),
            TextField(
              controller: _endpointCtrl,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: AppC.field,
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: AppC.border)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: Brand.primary)),
              ),
            ),
          ],
          const SizedBox(height: 8),
          _secLabel(tr('搜索结果条数（1-20）')),
          TextField(
            controller: _maxCtrl,
            keyboardType: TextInputType.number,
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: AppC.field,
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: AppC.border)),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: Brand.primary)),
            ),
          ),
          if (isJs) ...[
            const SizedBox(height: 8),
            _secLabel(tr('自定义 JS 脚本（js 源）')),
            TextField(
              controller: _jsScriptCtrl,
              maxLines: 5,
              style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: AppC.field,
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: AppC.border)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: Brand.primary)),
              ),
            ),
            const SizedBox(height: 6),
            _secLabel(tr('脚本路径（工作区相对路径，js 源可选）')),
            TextField(
              controller: _jsPathCtrl,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: AppC.field,
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: AppC.border)),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: Brand.primary)),
              ),
            ),
            _secNote(tr('js 源由脚本驱动（buildRequest/parseResponse），配置脚本后生效')),
          ],
          const SizedBox(height: 8),
          _secLabel(tr('回退搜索源（逗号分隔，全部失败时依序尝试）')),
          TextField(
            controller: _fallbackCtrl,
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              hintText: 'tavily, brave, ddg',
              hintStyle: TextStyle(fontSize: 11, color: Colors.grey[600]),
              isDense: true,
              filled: true,
              fillColor: AppC.field,
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: AppC.border)),
              focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide(color: Brand.primary)),
            ),
          ),
          _secNote(tr('主搜索源失败时按此顺序逐个降级，全部失败如实报错。')),
          _swTile(
              tr('聚合多源结果（主源失败后继续合并后续源）'),
              null,
              (cfg(const ['search', 'aggregate'], false) ?? false) == true,
              (v) => patch({'search': {'aggregate': v}})),
          _swTile(
              tr('失败时在对话中显示原因'),
              null,
              (cfg(const ['search', 'fail_visible'], true) ?? true) != false,
              (v) => patch({'search': {'fail_visible': v}})),
          const SizedBox(height: 12),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: Brand.primary,
              foregroundColor: Colors.white,
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ),
            onPressed: _save,
            icon: const Icon(Icons.save_outlined, size: 18),
            label: Text(tr('保存设置'), style: const TextStyle(fontSize: 13)),
          ),
        ],
      ),
    );
  }

  /// 源详情提示行：key 型源标红提示需填 Key，可选 Key 源如实标注，其余给一句话说明。
  String _providerNote(String id) {
    if (searchSourceNeedsKey(id)) {
      return tr('Web Search 提示：该源需要提供 API Key');
    }
    if (kSearchSourcesOptionalKey.contains(id)) {
      return tr('API Key（可选，匿名可用/填 Key 提额）');
    }
    if (id == 'js') {
      return tr('js 源由脚本驱动（buildRequest/parseResponse），配置脚本后生效');
    }
    return tr('此搜索源无需自定义端点');
  }
}

/// v1.4.2：工具执行确认门控——写操作/设备操控类工具
/// 执行前弹窗确认（允许/拒绝/本会话总是允许），防止 AI 未经允许改文件/操控设备。
class _ToolConfirmPage extends StatefulWidget {
  final AgnApi api;
  const _ToolConfirmPage({required this.api});
  @override
  State<_ToolConfirmPage> createState() => _ToolConfirmPageState();
}

class _ToolConfirmPageState extends State<_ToolConfirmPage> with _Cfg {
  @override
  AgnApi get api => widget.api;

  @override
  Widget build(BuildContext context) {
    final on = cfg(['agent', 'tool_confirm'], true) as bool;
    return _SubScaffold(
      title: tr('工具执行确认'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _swTile(tr('写操作需要确认'), tr('AI 调用终端命令、文件写入/删除、设备操控等工具时，先弹窗征求你的同意'), on, (v) => patch({'agent': {'tool_confirm': v}})),
          const SizedBox(height: 8),
          Text(tr('需要确认的工具：terminal/execute_shell（终端命令）、write_file/delete_file/move_file/mkdir 等（文件写操作）、open_app/press_key/input_text/tap/swipe（设备操控）、notify。'),
              style: TextStyle(fontSize: 12, color: AppC.fg3, height: 1.6)),
          const SizedBox(height: 8),
          Text(tr('确认弹窗提供三个选项：允许（仅本次）、本会话总是允许（当前会话内不再询问该工具）、拒绝（工具将收到拒绝说明，AI 不会执行）。'),
              style: TextStyle(fontSize: 12, color: AppC.fg3, height: 1.6)),
        ],
      ),
    );
  }
}

class _TerminalPage extends StatefulWidget {
  final AgnApi api;
  const _TerminalPage({required this.api});
  @override
  State<_TerminalPage> createState() => _TerminalPageState();
}

// ================================================================
// v4 需求清单 12-D（第一百零七批）：通知设置页
// 四类开关（notify_done / notify_error / notify_confirm / notify_question，
// 写 config.notify.*，默认全开）+ 前台抑制说明。
// 如实边界：这里只写「是否发」的开关；系统级通知权限（Android 13+）在
// OOBE / 调试器页申请，本页只读展示当前状态，不重复弹授权框。
// ================================================================
class _NotifyPage extends StatefulWidget {
  final AgnApi api;
  const _NotifyPage({required this.api});
  @override
  State<_NotifyPage> createState() => _NotifyPageState();
}
class _NotifyPageState extends State<_NotifyPage> with _Cfg {
  @override
  AgnApi get api => widget.api;
  bool? _permGranted;
  bool _permChecked = false;
  @override
  void initState() {
    super.initState();
    NotifyChannel.permission().then((r) {
      if (!mounted) return;
      setState(() {
        _permGranted = r['granted'] == true;
        _permChecked = true;
      });
    });
  }
  @override
  Widget build(BuildContext context) {
    final notifyCfg = cfg(['notify'], null);
    // 归一化快照（缺项 = 默认全开；未知键丢弃）
    final norm = normalizeNotifyConfig(
        notifyCfg is Map ? Map<String, dynamic>.from(notifyCfg) : null);
    final perm = _permChecked
        ? (_permGranted == true
            ? tr('已授予')
            : tr('未授予（Android 13+ 需在系统设置或 OOBE 开启）'))
        : tr('检测中…');
    return _SubScaffold(
      title: tr('通知'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _secLabel(tr('系统通知权限')),
          Text(perm,
              style: TextStyle(fontSize: 12, color: AppC.fg3, height: 1.6)),
          const SizedBox(height: 12),
          _secLabel(tr('四类通知')),
          for (final kind in NotifyKind.values)
            _swTile(
              trParams('通知类：{p0}（{p1}）', {
                'p0': kind.label,
                'p1': kind.wire,
              }),
              kind.wire == 'done'
                  ? tr('回复生成结束时提示（仅 App 在后台时）')
                  : kind.wire == 'error'
                      ? tr('生成失败时提示（仅 App 在后台时）')
                      : kind.wire == 'confirm'
                          ? tr('工具确认卡出现时提示（含前台，30 秒超时）')
                          : tr('AI 反问等你回答时提示（含前台）'),
              norm[kind.settingKey] == true,
              (v) => patch({'notify': {kind.settingKey: v}}),
            ),
          const SizedBox(height: 8),
          _secLabel(tr('前台抑制')),
          _swTile(
              tr('App 在前台时不弹系统通知'),
              tr('你在看着屏幕时，生成完成/出错不再弹横幅（确认卡与 AI 提问仍会提示，避免错过超时）。'),
              norm['suppress_foreground'] == true,
              (v) => patch({'notify': {'suppress_foreground': v}})),
          const SizedBox(height: 8),
          Text(tr('四类说明：生成完成 = 回复结束（仅后台时提示）；生成出错 = 请求失败（仅后台时）；待确认 = 工具确认卡出现（含前台，有 30 秒超时）；等待回答 = AI 反问需要你作答（含前台）。点击通知跳回对应会话。'),
              style: TextStyle(fontSize: 12, color: AppC.fg3, height: 1.6)),
          const SizedBox(height: 8),
          Text(tr('应用内提醒（本地闹钟，一次/每天）在 扩展功能 → 通知与提醒 中管理。'),
              style: TextStyle(fontSize: 12, color: AppC.fg3, height: 1.6)),
        ],
      ),
    );
  }
}

class _TerminalPageState extends State<_TerminalPage> with _Cfg {
  @override
  AgnApi get api => widget.api;

  // v1.4.12：Termux 安装状态（进入页面探测一次）
  bool? _termuxInstalled;

  @override
  void initState() {
    super.initState();
    SystemChannel.isAppInstalled('com.termux')
        .then((v) => mounted ? setState(() => _termuxInstalled = v) : null);
  }

  @override
  Widget build(BuildContext context) {
    final font = cfg(['terminal', 'font_size'], 13) as int;
    final scrollback = cfg(['terminal', 'scrollback'], 2000) as int;
    final cwd = cfg(['terminal', 'cwd'], '~/workspace') as String;
    // v1.4.12：终端模式默认**内置终端**；选 Termux 时如实显示安装状态与
    // 生效条件（未安装→要求下载；已安装→须开启 allow-external-apps）
    final mode = (cfg(['terminal', 'mode'], 'builtin') as String);
    final termuxMode = mode == 'termux';
    return _SubScaffold(
      title: tr('终端设置'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _secLabel(tr('终端来源')),
          SegmentedButton<String>(
            segments: [
              ButtonSegment(
                  value: 'builtin',
                  label: Text(tr('内置终端（默认）'), style: TextStyle(fontSize: 12))),
              ButtonSegment(
                  value: 'termux',
                  label: Text('Termux', style: TextStyle(fontSize: 12))),
            ],
            selected: {termuxMode ? 'termux' : 'builtin'},
            onSelectionChanged: (s) {
              patch({'terminal': {'mode': s.first}});
              setState(() {});
            },
          ),
          const SizedBox(height: 8),
          if (!termuxMode)
            _secNote(tr('当前使用 App 内置终端：命令由内嵌 agn-server 在沙箱工作区内真实执行（bash/sh），历史与输出不经过外部 App。'))
          else ...[
            _secNote(tr('AI 执行的命令将转发到 Termux App 中运行。生效条件：')),
            Text(
              _termuxInstalled == null
                  ? tr('正在检测 Termux 安装状态…')
                  : _termuxInstalled == true
                      ? tr('· 已安装 Termux ✓\n· 还须在 Termux 中执行 echo "allow-external-apps=true" >> ~/.termux/termux.properties 并重启 Termux，否则转发会被拒绝（届时自动改用内置终端）')
                      : tr('· 未检测到 Termux——请先下载安装 Termux；未安装期间 AGN 自动使用内置终端执行命令'),
              style: TextStyle(
                  fontSize: 11.5,
                  height: 1.6,
                  color: _termuxInstalled == true ? AppC.ok : AppC.warn),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () async {
                await SystemChannel.openApp('com.android.vending');
              },
              icon: const Icon(Icons.download_outlined, size: 16),
              label: Text(tr('打开应用商店下载 Termux'),
                  style: TextStyle(fontSize: 12)),
            ),
          ],
          _secLabel(tr('显示')),
          _sliderNum(tr('字体大小'), font, 8, 22, 7, 'pt',
              (v) => patch({'terminal': {'font_size': v}})),
          _sliderNum(tr('回滚缓冲行数'), scrollback, 500, 20000, 8, tr('行'),
              (v) => patch({'terminal': {'scrollback': v}})),
          _secLabel(tr('环境')),
          _txtField(tr('默认工作目录'), '~/workspace', cwd,
              (v) => patch({'terminal': {'cwd': v}})),
          _secNote(tr('命令在此目录下执行（相对工作区根目录，仅限沙箱内的路径生效）。')),
        ],
      ),
    );
  }
}

class _WebUIPage extends StatefulWidget {
  final AgnApi api;
  const _WebUIPage({required this.api});
  @override
  State<_WebUIPage> createState() => _WebUIPageState();
}

class _WebUIPageState extends State<_WebUIPage> with _Cfg {
  @override
  AgnApi get api => widget.api;

  @override
  Widget build(BuildContext context) {
    final on = cfg(['server', 'webui_enabled'], true) as bool;
    // 真实地址：内嵌服务固定监听 127.0.0.1:11828（回环），WebUI 挂在根路径
    final url = api.baseUrl;
    return _SubScaffold(
      title: tr('WebUI配置'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SwitchListTile(
            value: on,
            activeColor: Brand.primary,
            contentPadding: EdgeInsets.zero,
            title: Text(tr('启用 WebUI'), style: TextStyle(fontSize: 14)),
            subtitle: Text(
                on ? tr('浏览器可访问内置 WebUI') : tr('已关闭，根路径返回 404'),
                style: TextStyle(fontSize: 11, color: Colors.grey[600])),
            onChanged: (v) => patch({'server': {'webui_enabled': v}}),
          ),
          const SizedBox(height: 12),
          Card(
            color: AppC.card2,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                          on ? Icons.public : Icons.public_off,
                          size: 18,
                          color: on ? Brand.primary : Colors.grey),
                      const SizedBox(width: 8),
                      Text(tr('服务地址'),
                          style: TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w600)),
                      const Spacer(),
                      Text(on ? tr('运行中') : tr('已停止'),
                          style: TextStyle(
                              fontSize: 11,
                              color: on
                                  ? AppC.ok
                                  : AppC.err)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0D0D0D),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF262626)),
                    ),
                    child: SelectableText(url,
                        style: TextStyle(
                            fontSize: 13,
                            fontFamily: 'monospace',
                            color: Brand.primary)),
                  ),
                  const SizedBox(height: 10),
                  Text(tr('内置 WebUI（会话列表 + 聊天）由本机回环服务直接提供，仅监听 127.0.0.1:11828，同一局域网的其它设备无法访问，也无需配置端口。'),
                      style: TextStyle(
                          fontSize: 11, color: Colors.grey[600], height: 1.6)),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Brand.primary,
                      side: const BorderSide(color: Color(0xFF3A3A3A)),
                    ),
                    icon: const Icon(Icons.copy, size: 16),
                    label: Text(tr('复制地址')),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: url));
                      if (context.mounted) {
                        TopToast.show(context, tr('地址已复制'));
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(trParams('API 文档：GET {p0}/api/status · WS {p1}/ws', {'p0': url, 'p1': url}),
              style: TextStyle(fontSize: 11, color: Colors.grey[600])),
        ],
      ),
    );
  }
}

class _TokenStatsPage extends StatefulWidget {
  final AgnApi api;
  const _TokenStatsPage({required this.api});
  @override
  State<_TokenStatsPage> createState() => _TokenStatsPageState();
}

class _TokenStatsPageState extends State<_TokenStatsPage> with _Cfg {
  Map<String, dynamic>? _stats;

  @override
  AgnApi get api => widget.api;

  @override
  void initState() {
    super.initState();
    widget.api.getStats().then((st) {
      if (mounted) setState(() => _stats = st);
    });
  }

  /// 按统计粒度过滤用量流水，返回窗口内的 (输入, 输出, 请求数)
  ({int prompt, int completion, int requests}) _windowed(
      List<dynamic> log, String gran) {
    if (gran == 'all') {
      final st = _stats!;
      return (
        prompt: (st['total_prompt_tokens'] as num?)?.toInt() ?? 0,
        completion: (st['total_completion_tokens'] as num?)?.toInt() ?? 0,
        requests: (st['total_requests'] as num?)?.toInt() ?? 0,
      );
    }
    return windowedTotals(
        parseUsageLog(log), _granToWindow(gran));
  }

  /// 旧粒度值（all/daily/weekly）→ 新窗口档位映射（daily=今日，weekly=本周）。
  UsageWindow _granToWindow(String gran) {
    switch (gran) {
      case 'daily':
        return UsageWindow.today;
      case 'weekly':
        return UsageWindow.weekly;
      case 'monthly':
        return UsageWindow.monthly;
      default:
        return UsageWindow.all;
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = _stats;
    final gran = cfg(['stats', 'granularity'], 'all') as String;
    final resetNew = cfg(['stats', 'reset_on_new_chat'], false) as bool;
    final warn = cfg(['stats', 'warn_threshold'], 0) as int;
    return _SubScaffold(
      title: tr('Token统计'),
      body: st == null
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _secLabel(tr('统计粒度')),
                _chips([
                  ('all', tr('累计')),
                  ('daily', tr('今日')),
                  ('weekly', tr('本周')),
                  ('monthly', tr('本月')),
                ], gran, (v) {
                  patch({'stats': {'granularity': v}});
                  setState(() {}); // 立即按新粒度重算
                }),
                if (gran != 'all' && ((st['usage_log'] as List?) ?? []).isEmpty)
                  _secNote(tr('当前没有可分时段统计的用量流水（发几条消息后即可按日/按周查看）。')),
                // v3 报告 §二-6（第五十九批）：趋势图 / 热力图 / 分模型对比。
                Builder(builder: (ctx) {
                  final log = (st['usage_log'] as List?) ?? const [];
                  final entries = parseUsageLog(log);
                  if (entries.isEmpty) return const SizedBox.shrink();
                  final w = _granToWindow(gran);
                  final trendJson = buildTrendChartJson(entries, w);
                  final modelJson = buildModelChartJson(entries, w);
                  // v3 报告不完整#13（第六十九批）：分 provider 用量对比。
                  final provJson = buildProviderChartJson(entries, w);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (trendJson != null) ...[
                        _secLabel(tr('用量趋势')),
                        ChartView(code: trendJson, height: 160),
                      ],
                      _secLabel(tr('近 14 天日用量热力图')),
                      UsageHeatmap(entries: entries, days: 14, height: 100),
                      if (modelJson != null) ...[
                        _secLabel(tr('分模型用量对比')),
                        ChartView(code: modelJson, height: 160),
                      ],
                      if (provJson != null) ...[
                        _secLabel(tr('分提供商用量对比')),
                        ChartView(code: provJson, height: 160),
                      ],
                    ],
                  );
                }),
                Builder(builder: (ctx) {
                  final w = _windowed(
                      (st['usage_log'] as List?) ?? const [], gran);
                  return Column(
                    children: [
                      for (final row in [
                        (tr('输入 tokens'), w.prompt),
                        (tr('输出 tokens'), w.completion),
                        (tr('合计 tokens'), w.prompt + w.completion),
                        (tr('请求数'), w.requests),
                      ])
                        Card(
                          color: AppC.card2,
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            dense: true,
                            title: Text(row.$1,
                                style: const TextStyle(fontSize: 13)),
                            trailing: Text('${row.$2}',
                                style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Brand.primary)),
                          ),
                        ),
                    ],
                  );
                }),
                Card(
                  color: AppC.card2,
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    dense: true,
                    title: Text(tr('本次会话 tokens'),
                        style: TextStyle(fontSize: 13)),
                    subtitle: Text(
                        resetNew ? tr('新对话时自动归零') : tr('自本次启动累计'),
                        style: TextStyle(
                            fontSize: 11, color: Colors.grey[600])),
                    trailing: Text('${widget.api.sessionTokens}',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: Brand.primary)),
                  ),
                ),
                if (warn > 0 &&
                    ((st['total_tokens'] as num?)?.toInt() ?? 0) >= warn)
                  Card(
                    color: const Color(0xFF3A2A12),
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      dense: true,
                      leading: const Icon(Icons.warning_amber_rounded,
                          size: 18, color: Color(0xFFFFC107)),
                      title: Text(trParams('累计用量已达 {p0} tokens，超过提醒阈值 {p1}', {'p0': st['total_tokens'], 'p1': warn}),
                          style: const TextStyle(
                              fontSize: 12, color: Color(0xFFFFE0B2))),
                    ),
                  ),
                _secLabel(tr('统计偏好')),
                _swTile(tr('新会话清零当前会话统计'), tr('开启后点「新对话」时本次会话计数归零（累计不变）'),
                    resetNew, (v) {
                  patch({'stats': {'reset_on_new_chat': v}});
                  setState(() {});
                }),
                _sliderNum(tr('用量提醒阈值'), warn, 0, 1000000, 10,
                    warn == 0 ? tr('（关闭）') : 'tokens',
                    (v) => patch({'stats': {'warn_threshold': v}})),
                _secNote(tr('累计用量达到阈值后，统计页与聊天页顶部会给出提醒（0=关闭）。')),
                const SizedBox(height: 12),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppC.err,
                    side: const BorderSide(color: Color(0xFF8A2F2F)),
                  ),
                  onPressed: () async {
                    final ok = await widget.api.resetStats();
                    if (!mounted) return;
                    if (!ok) {
                      TopToast.show(context, tr('清零失败（本地模式无服务端统计）'));
                      return;
                    }
                    final st = await widget.api.getStats();
                    if (!mounted) return;
                    setState(() => _stats = st);
                    TopToast.show(context, tr('统计已清零'));
                  },
                  child: Text(tr('清零统计')),
                ),
              ],
            ),
    );
  }
}

// ================================================================
// v5 审计 P1-4 / P1-5：语音设置页（自动朗读 + 语言 + 语速/音调）
// ================================================================
/// 写 config.voice 段（P1-4 auto_read / P1-5 lang·rate·pitch /
/// P0-4 asr_provider·tts_provider）；main_screen 语音链路读取同一份
/// （voice_settings.normalizeVoiceSettings）。
class _VoicePage extends StatefulWidget {
  final AgnApi api;
  const _VoicePage({required this.api});
  @override
  State<_VoicePage> createState() => _VoicePageState();
}

class _VoicePageState extends State<_VoicePage> with _Cfg {
  @override
  AgnApi get api => widget.api;
  @override
  Widget build(BuildContext context) {
    final vs = normalizeVoiceSettings(cfg(['voice'], null));
    return _SubScaffold(
      title: tr('语音'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _secLabel(tr('语音引擎')),
          // P0-4：ASR Provider 下拉（system/dashscope/volcengine；缺省
          // system=系统引擎方案）。Provider 标签与 Key 提示来自
          // voice_providers.dart 注册表。
          _secNote(tr('识别引擎（ASR Provider）')),
          DropdownButton<String>(
            value: kAsrProviderIds.contains(vs.asrProvider)
                ? vs.asrProvider
                : 'system',
            isExpanded: true,
            items: [
              for (final id in kAsrProviderIds)
                DropdownMenuItem(
                    value: id, child: Text(voiceProviderLabel(id))),
            ],
            onChanged: (v) {
              if (v == null) return;
              patch({'voice': {'asr_provider': v}});
            },
          ),
          _secNote(vs.asrProvider == 'system'
              ? tr('系统引擎（内置免费，零 Key；dsh-go 同款兜底位）')
              : (voiceProviderKeyHint(vs.asrProvider) ?? '')),
          const SizedBox(height: 8),
          _secNote(tr('朗读引擎（TTS Provider）')),
          DropdownButton<String>(
            value: kTtsProviderIds.contains(vs.ttsProvider)
                ? vs.ttsProvider
                : 'system',
            isExpanded: true,
            items: [
              for (final id in kTtsProviderIds)
                DropdownMenuItem(
                    value: id, child: Text(voiceProviderLabel(id))),
            ],
            onChanged: (v) {
              if (v == null) return;
              patch({'voice': {'tts_provider': v}});
            },
          ),
          _secNote(vs.ttsProvider == 'system'
              ? tr('系统引擎（内置免费，零 Key）')
              : (voiceProviderKeyHint(vs.ttsProvider) ??
                  tr('云朗读：Key 缺失或网络失败时自动回退系统引擎'))),
          const SizedBox(height: 8),
          _secLabel(tr('自动朗读')),
          // P1-4：回复完成自动朗读（默认关；RikkaHub
          // TTSAutoPlay.kt + autoPlayTTSAfterGeneration 同款语义）。
          _swTile(
            tr('回复完成自动朗读'),
            tr('每轮回复正常完成时用语音朗读正文（Markdown 先剥离；取消的回复不读）'),
            vs.autoRead,
            (v) => patch({'voice': {'auto_read': v}}),
          ),
          const SizedBox(height: 8),
          _secLabel(tr('识别与朗读语言')),
          // P1-5：语言下拉（BCP-47；ASR 与 TTS 共用——识别到朗读
          // 同一语言，避免中文识别英文朗读的错配）。
          DropdownButton<String>(
            value: kVoiceLangs.any((e) => e.$1 == vs.lang)
                ? vs.lang
                : 'zh-CN',
            isExpanded: true,
            items: [
              for (final (code, label) in kVoiceLangs)
                DropdownMenuItem(value: code, child: Text(label)),
            ],
            onChanged: (v) {
              if (v == null) return;
              patch({'voice': {'lang': v}});
            },
          ),
          _secNote(tr('语音识别与朗读共用该语言（默认跟随简体中文）；系统引擎按语言分派，机型无对应语言数据时如实报错。')),
          const SizedBox(height: 8),
          _secLabel(tr('朗读语速')),
          // P1-5：语速滑条（0.1–3.0，步进 0.05；Kotlin 侧同样 coerce）。
          Row(
            children: [
              Expanded(
                child: Slider(
                  value: vs.rate,
                  min: 0.1,
                  max: 3.0,
                  divisions: 58,
                  activeColor: Brand.primary,
                  label: vs.rate.toStringAsFixed(2),
                  onChanged: (v) => patch({'voice': {'rate': v}}),
                ),
              ),
              Text(vs.rate.toStringAsFixed(2),
                  style: TextStyle(fontSize: 11.5, color: AppC.fg3)),
            ],
          ),
          _secLabel(tr('朗读音调')),
          Row(
            children: [
              Expanded(
                child: Slider(
                  value: vs.pitch,
                  min: 0.1,
                  max: 3.0,
                  divisions: 58,
                  activeColor: Brand.primary,
                  label: vs.pitch.toStringAsFixed(2),
                  onChanged: (v) => patch({'voice': {'pitch': v}}),
                ),
              ),
              Text(vs.pitch.toStringAsFixed(2),
                  style: TextStyle(fontSize: 11.5, color: AppC.fg3)),
            ],
          ),
          _secNote(tr('语速/音调默认 1.0（正常）；范围 0.1–3.0，实时保存，下次朗读生效。')),
        ],
      ),
    );
  }
}


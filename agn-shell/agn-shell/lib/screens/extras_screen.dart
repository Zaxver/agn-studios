/// v1.4.25 聚合扩展功能页：工具权限 / 消息全文搜索 / 会话管理 / 翻译 /
/// 快捷与辅助 / 同步与定时，共 6 个 Tab。
///
/// - initState 并发拉取工具权限、会话列表、会话原始 meta、同步配置、triggers、
///   quick phrases；加载中显示进度圈，任一失败显示错误 + 重试，绝不静默吞掉。
/// - 文案全部走本页自建查表 [tr]（extrasStrings，8 语，回退 当前→en→zh→key），
///   与 v1.4.24 McpScreen 同构，不污染以「中文原串」为 key 的全局 tr() 字典。
/// - 降级/边界如实标注：权限策略只是 Agent 工具调用门控、翻译历史仅内存、
///   AskUser 卡纯本地、密钥存后端配置非密码学安全存储。
library;
import 'dart:async' show unawaited;
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart' show AgnStrings;
import '../l10n/app_strings_extra.dart' show extrasStrings;
import '../models/agn_models.dart' show Conversation;
import '../services/agn_api.dart';
import '../services/agn_theme.dart';
import '../services/device_tool_router.dart' show DeviceToolExecutor;
import '../services/system_channel.dart' show SystemChannel;
// v4 需求清单 12-D（第一百零七批）：通知 / 提醒（四类通知 + 本地提醒列表）。
import '../services/notify_service.dart';
import '../services/a11y_keeper.dart' show globalA11yKeeper;

class ExtrasScreen extends StatefulWidget {
  const ExtrasScreen({super.key});

  @override
  State<ExtrasScreen> createState() => _ExtrasScreenState();
}

class _ExtrasScreenState extends State<ExtrasScreen> {
  final AgnApi _api = AgnApi.instance;

  static const List<String> _policyValues = <String>['allow', 'ask', 'deny'];
  static const List<String> _commonTools = <String>[
    'terminal',
    'shell',
    'file_read',
    'file_write',
    'file_delete',
    'web_search',
    'http_request',
    'memory',
    'workspace',
  ];
  static const List<String> _langValues = <String>[
    'zh', 'en', 'ja', 'ko', 'fr', 'de', 'es',
  ];
  static const List<String> _syncKinds = <String>['local', 'webdav', 's3'];
  static const List<String> _triggerTypes = <String>[
    'daily', 'interval', 'once',
  ];
  static const Map<String, String> _syncFieldLabels = <String, String>{
    'url': 'extras_sync_url',
    'user': 'extras_sync_user',
    'password': 'extras_sync_pass',
    'bucket': 'extras_sync_bucket',
    'region': 'extras_sync_region',
    'ak': 'extras_sync_ak',
    'sk': 'extras_sync_sk',
    'prefix': 'extras_sync_prefix',
    'interval': 'extras_backup_interval',
  };
  bool _loading = true;
  String? _error;

  // v3 审计报告 7.2（第七十八批）：插件生态 AGNP v1（panel 挂载位）。
  // 已安装插件列表 + 每插件设置面板（四型 schema）+ 工具调用测试。
  List<Map<String, dynamic>> _plugins = <Map<String, dynamic>>[];
  bool _pluginsLoaded = false;
  String? _pluginsError;
  final Map<String, List<Map<String, dynamic>>> _pluginSchema =
      <String, List<Map<String, dynamic>>>{};
  final Map<String, Map<String, dynamic>> _pluginValues =
      <String, Map<String, dynamic>>{};
  final Map<String, String?> _pluginSaveMsg = <String, String?>{};
  final Map<String, Map<String, TextEditingController>> _pluginCtrls =
      <String, Map<String, TextEditingController>>{};
  String? _invokePlugin;
  String? _invokeTool;
  final TextEditingController _invokeArgsCtrl =
      TextEditingController(text: '{}');
  String _invokeResult = '';
  bool _invoking = false;
  // v5 P1-13（消费 agn_api 既有 toolPkgInstallPlan + 新增 install-dsh/
  // uninstall 客户端）：插件安装 UI——npm（dsh）安装入口 + 本地
  // manifest（AGNP）安装入口（安装计划预览 → 确认安装）+ 卸载按钮。
  final TextEditingController _dshNameCtrl = TextEditingController();
  final TextEditingController _dshVerCtrl =
      TextEditingController(text: 'latest');
  final TextEditingController _manifestCtrl = TextEditingController();
  bool _installing = false;
  String _installMsg = '';


  // ① 工具权限
  String _defaultPolicy = 'ask';
  Map<String, String> _perTool = <String, String>{};
  // v3 审计报告 7.6（第七十四批）：应用名单精细权限。
  // config.extras.app_policies {包名: block|confirm|allow}；
  // 保存时同时 PATCH /api/config + 推送原生层（Kotlin 策略门）。
  Map<String, String> _appPolicies = <String, String>{};
  final TextEditingController _pkgCtrl = TextEditingController();
  String _addAppPolicy = 'block';
  // v3 审计报告 7.7/7.8（第七十五批）：A11yKeeper「保持通道」开关 +
  // 特权通道四态（Shizuku/Sui/Root/自连 ADB）+ Android 14+ 门槛。
  bool _a11yKeep = false;
  Map<String, dynamic> _channelStatus = <String, dynamic>{};

  // ② 消息搜索
  List<dynamic> _searchHits = <dynamic>[];
  bool _searched = false;

  // ③ 会话管理
  List<Conversation> _conversations = <Conversation>[];
  Map<String, Map<String, dynamic>> _metaById =
      <String, Map<String, dynamic>>{};
  Set<String> _selectedConvIds = <String>{};

  // ④ 翻译
  String _targetLang = 'en';
  String _translated = '';
  final List<String> _translationHistory = <String>[];

  // ⑤ 快捷与辅助
  List<String> _quickPhrases = <String>[];
  final List<TextEditingController> _quickCtrls = <TextEditingController>[];
  // v4 需求清单 12-D（第一百零七批）：⑧ 通知与提醒（本地提醒列表）。
  // 数据在 Kotlin SharedPreferences（NotifyBridge），页面只做增删改 +
  // 展示；到点由 AlarmManager 触发 NotifyReminderReceiver 弹通知。
  List<LocalReminder> _reminders = <LocalReminder>[];
  String _remRepeat = 'once';
  final TextEditingController _remTitleCtrl = TextEditingController();
  final TextEditingController _remBodyCtrl = TextEditingController();
  DateTime _remDate = DateTime.now().add(const Duration(hours: 1));
  TimeOfDay _remTime = TimeOfDay.fromDateTime(
      DateTime.now().add(const Duration(hours: 1)));

  // ⑥ 同步与定时
  String _syncKind = 'local';
  bool _autoBackup = false;
  List<dynamic> _triggers = <dynamic>[];
  String _triggerType = 'daily';

  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _folderCtrl = TextEditingController();
  final TextEditingController _translateCtrl = TextEditingController();
  final TextEditingController _askQuestionCtrl = TextEditingController();
  final TextEditingController _askOptionsCtrl = TextEditingController();
  final TextEditingController _triggerValueCtrl = TextEditingController();
  final Map<String, TextEditingController> _syncCtrls =
      <String, TextEditingController>{
    'url': TextEditingController(),
    'user': TextEditingController(),
    'password': TextEditingController(),
    'bucket': TextEditingController(),
    'region': TextEditingController(),
    'ak': TextEditingController(),
    'sk': TextEditingController(),
    'prefix': TextEditingController(),
    'interval': TextEditingController(),
  };

  late final List<TextEditingController> _allCtrls =
      <TextEditingController>[
    _searchCtrl,
    _folderCtrl,
    _translateCtrl,
    _askQuestionCtrl,
    _askOptionsCtrl,
    _triggerValueCtrl,
    ..._syncCtrls.values,
    _remTitleCtrl,
    _remBodyCtrl,
  ];

  /// 本页文案解析：extras_* 语义键 → 当前语言文案（回退 en → zh → key）。
  /// 用 extrasStrings 自建查表（与 McpScreen.tr 同构），不污染全局字典。
  String tr(String key) {
    final loc = AgnStrings.locale;
    return extrasStrings[loc]?[key] ??
        extrasStrings['en']?[key] ??
        extrasStrings['zh']?[key] ??
        key;
  }

  TextStyle get _fieldStyle =>
      TextStyle(fontSize: 13, color: AgC.textPrimary);

  InputDecoration _dec(String label) => InputDecoration(
        labelText: label,
        labelStyle: TextStyle(fontSize: 12, color: AgC.textSecondary),
        isDense: true,
        border: const OutlineInputBorder(),
      );

  @override
  void initState() {
    super.initState();
    _load();
    // v4 需求清单 12-D（第一百零七批）：本地提醒列表加载（原生通道；
    // 桌面/测试环境 MissingPluginException → 空列表，如实显示暂无）。
    _reloadReminders();
    // v1.4.28 §4.2-18：翻译历史落盘后重启回填；独立拉取，失败不影响整页。
    _loadTranslateHistory();
  }

  /// 拉取后端 config.extras.v1428.translate_history 并回填内存列表。
  /// 端点不存在（旧后端）或网络失败时静默保留内存历史，不弹错、不伪造。
  Future<void> _loadTranslateHistory() async {
    try {
      final r = await _api.translateHistoryV28(limit: 50);
      final items = r['items'];
      if (items is! List) return;
      final texts = <String>[];
      for (final it in items) {
        if (it is Map) {
          final t = (it['translated'] ?? '').toString();
          if (t.isNotEmpty) texts.add(t);
        } else {
          texts.add(it.toString());
        }
      }
      if (!mounted) return;
      setState(() {
        _translationHistory
          ..clear()
          ..addAll(texts);
      });
    } catch (_) {
      // 旧后端无该端点：如实保留「仅内存」现状，不吞主流程、不伪造。
    }
  }

  @override
  void dispose() {
    for (final c in _allCtrls) {
      c.dispose();
    }
    for (final c in _quickCtrls) {
      c.dispose();
    }
    _pkgCtrl.dispose();
    // v3 报告 7.2（第七十八批）：插件 tab 的 controllers。
    for (final m in _pluginCtrls.values) {
      for (final c in m.values) {
        c.dispose();
      }
    }
    _invokeArgsCtrl.dispose();
    // v5 P1-13：安装 UI 控制器清理。
    _dshNameCtrl.dispose();
    _dshVerCtrl.dispose();
    _manifestCtrl.dispose();
    super.dispose();
  }

  // ===================== 数据加载 =====================
  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await Future.wait<dynamic>(<Future<dynamic>>[
        _api.getToolPermissions(),
        _api.getConversations(),
        // getConversations() 的模型转换会丢掉 folder/favorite/locked 等扩展
        // 字段，这里额外取一次原始数据用于展示状态（httpRaw 是现成公开方法）。
        _api.httpRaw('GET', '/api/conversations'),
        _api.getSyncConfig(),
        _api.getTriggers(),
        _api.getQuickPhrases(),
        // v3 审计报告 7.6（第七十四批）：应用名单精细权限
        //（config.extras.app_policies）。
        _api.getConfig(),
      ]);

      final perms = r[0] is Map
          ? Map<String, dynamic>.from(r[0] as Map)
          : <String, dynamic>{};
      final convs = r[1] is List
          ? List<Conversation>.from(r[1] as List)
          : <Conversation>[];
      final rawConv = r[2];
      final sync = r[3] is Map
          ? Map<String, dynamic>.from(r[3] as Map)
          : <String, dynamic>{};
      final triggers = r[4] is List
          ? List<dynamic>.from(r[4] as List)
          : <dynamic>[];
      final quick = r[5] is Map
          ? Map<String, dynamic>.from(r[5] as Map)
          : <String, dynamic>{};

      // 权限：default / per_tool / confirm_tools；confirm_tools 里的工具若未
      // 单独配置，按 ask 展示，保持与后端语义一致。
      final defaultPolicy = _normPolicy(perms['default']);
      final perTool = <String, String>{};
      final pt = perms['per_tool'];
      if (pt is Map) {
        pt.forEach((k, v) {
          perTool[k.toString()] = _normPolicy(v);
        });
      }
      final confirmTools = <String>[];
      final ct = perms['confirm_tools'];
      if (ct is List) {
        for (final e in ct) {
          confirmTools.add(e.toString());
        }
      }
      for (final t in confirmTools) {
        perTool.putIfAbsent(t, () => 'ask');
      }
      // v3 审计报告 7.6（第七十四批）：应用名单精细权限
      //（config.extras.app_policies {包名: block|confirm|allow}）。
      final cfg = r[6] is Map
          ? Map<String, dynamic>.from(r[6] as Map)
          : <String, dynamic>{};
      final extras = cfg['extras'] is Map
          ? Map<String, dynamic>.from(cfg['extras'] as Map)
          : <String, dynamic>{};
      final appPolicies = <String, String>{};
      final ap = extras['app_policies'];
      if (ap is Map) {
        ap.forEach((k, v) {
          final s = v.toString();
          if (s == 'block' || s == 'confirm' || s == 'allow') {
            appPolicies[k.toString()] = s;
          }
        });
      }
      // v3 审计报告 7.7/7.8（第七十五批）：A11yKeeper「保持通道」开关
      //（config.extras.a11y_keep）——断连自动重绑 + 特权通道四态展示。
      if (mounted) {
        setState(() {
          _a11yKeep = extras['a11y_keep'] == true;
        });
        // 通道四态检测（native 检测非 HTTP，独立刷新——失败不影响本页）。
        unawaited(_refreshChannelStatus());
      }

      // 会话扩展元数据：兼容字段挂在顶层或 meta 子对象两种形态。
      final metaById = <String, Map<String, dynamic>>{};
      if (rawConv is Map) {
        final list = rawConv['conversations'];
        if (list is List) {
          for (final item in list) {
            if (item is! Map) continue;
            final c = Map<String, dynamic>.from(item);
            final id = (c['id'] ?? '').toString();
            if (id.isEmpty) continue;
            final nested = c['meta'] is Map
                ? Map<String, dynamic>.from(c['meta'] as Map)
                : <String, dynamic>{};
            metaById[id] = <String, dynamic>{
              'folder': (c['folder'] ?? nested['folder'] ?? '').toString(),
              'favorite': _asBool(c['favorite'] ?? nested['favorite']),
              'locked': _asBool(c['locked'] ?? nested['locked']),
            };
          }
        }
      }

      final kind = sync['kind']?.toString() ?? 'local';
      final syncKind = _syncKinds.contains(kind) ? kind : 'local';
      for (final e in _syncCtrls.entries) {
        e.value.text = (sync[e.key] ?? '').toString();
      }

      final qp = <String>[];
      final items = quick['items'];
      if (items is List) {
        for (final e in items) {
          if (e is Map) {
            qp.add((e['text'] ?? e['phrase'] ?? e['content'] ?? '')
                .toString());
          } else {
            qp.add(e.toString());
          }
        }
      }

      if (!mounted) return;
      setState(() {
        _defaultPolicy = defaultPolicy;
        _perTool = perTool;
        _appPolicies = appPolicies;
        _conversations = convs;
        _metaById = metaById;
        _selectedConvIds = <String>{};
        _syncKind = syncKind;
        _autoBackup = _asBool(sync['auto_backup']);
        _triggers = triggers;
        _quickPhrases = qp;
        _syncQuickCtrls();
        _loading = false;
      });
      // v3 审计报告 7.6（第七十四批）：加载后把策略表推给原生层
      //（App 重启后 Kotlin 侧 appPolicies 清空，这里保证恢复）。
      // 失败不阻断页面（channel_unavailable 属正常降级）。
      unawaited(DeviceToolExecutor.pushAppPolicies(appPolicies));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  // ===================== 通用小工具 =====================
  bool _asBool(Object? v) =>
      v == true || v == 'true' || v == 1 || v == '1';

  String _normPolicy(Object? v) {
    final s = v?.toString() ?? 'ask';
    return _policyValues.contains(s) ? s : 'ask';
  }

  List<String> get _toolNames {
    final names = <String>{..._commonTools, ..._perTool.keys};
    return names.toList()..sort();
  }

  String _policyLabel(String v) {
    switch (v) {
      case 'allow':
        return tr('extras_allow');
      case 'deny':
        return tr('extras_deny');
      default:
        return tr('extras_ask');
    }
  }

  String _triggerLabel(String t) {
    switch (t) {
      case 'interval':
        return tr('extras_trigger_interval');
      case 'once':
        return tr('extras_trigger_once');
      default:
        return tr('extras_trigger_daily');
    }
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    _snack(tr('extras_copied'));
  }

  Widget _note(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline, size: 16, color: Colors.orange),
            const SizedBox(width: 8),
            Expanded(
              child: Text(text,
                  style: const TextStyle(
                      fontSize: 11, color: Colors.orange, height: 1.4)),
            ),
          ],
        ),
      );

  Widget _section(String title, {Widget? trailing}) => Padding(
        padding: const EdgeInsets.fromLTRB(0, 10, 0, 6),
        child: Row(
          children: [
            Expanded(
              child: Text(title,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AgC.textPrimary)),
            ),
            if (trailing != null) trailing,
          ],
        ),
      );

  Widget _empty() => Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Text(tr('extras_empty'),
              style: TextStyle(fontSize: 12, color: AgC.textSecondary)),
        ),
      );

  Widget _btn(String label, VoidCallback? onPressed) => ElevatedButton(
        onPressed: onPressed,
        child: Text(label, style: const TextStyle(fontSize: 12)),
      );

  Widget _errorView() => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(tr('extras_load_error'),
                  style: TextStyle(fontSize: 14, color: AgC.errText)),
              const SizedBox(height: 8),
              Text(_error ?? '',
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AgC.textSecondary)),
              const SizedBox(height: 16),
              _btn(tr('extras_retry'), _load),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 8,
      child: Scaffold(
        backgroundColor: AgC.bg,
        appBar: AppBar(
          backgroundColor: AgC.bg,
          elevation: 0,
          iconTheme: IconThemeData(color: AgC.textPrimary),
          title: Text(tr('extras_title'),
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AgC.textPrimary)),
          actions: [
            IconButton(
              tooltip: tr('extras_retry'),
              icon: Icon(Icons.refresh, color: AgC.textPrimary),
              onPressed: _loading ? null : _load,
            ),
          ],
          bottom: TabBar(
            isScrollable: true,
            labelColor: AgC.textPrimary,
            unselectedLabelColor: AgC.textSecondary,
            indicatorColor: AgC.pink,
            tabs: <Widget>[
              Tab(text: tr('extras_tab_permissions')),
              Tab(text: tr('extras_tab_search')),
              Tab(text: tr('extras_tab_convs')),
              Tab(text: tr('extras_tab_translate')),
              Tab(text: tr('extras_tab_quick')),
              Tab(text: tr('extras_tab_sync')),
              // v3 审计报告 7.2（第七十八批）：插件生态 AGNP v1。
              Tab(text: tr('extras_tab_plugins')),
              // v4 需求清单 12-D（第一百零七批）：通知与提醒。
              Tab(text: tr('extras_tab_notify')),
            ],
          ),
        ),
        body: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) return _errorView();
    return TabBarView(
      children: <Widget>[
        _buildPermissionsTab(),
        _buildSearchTab(),
        _buildConvsTab(),
        _buildTranslateTab(),
        _buildQuickTab(),
        _buildSyncTab(),
        _buildPluginsTab(),
        _buildNotifyTab(),
      ],
    );
  }

  // ===================== ① 工具权限 =====================
  Widget _buildPermissionsTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          // 如实标注：只是 Agent 工具调用门控，不是 Android 系统权限。
          _note(tr('extras_perm_note')),
          Row(
            children: [
              Text(tr('extras_default_policy'),
                  style: TextStyle(fontSize: 13, color: AgC.textPrimary)),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButton<String>(
                  value: _defaultPolicy,
                  isExpanded: true,
                  style: _fieldStyle,
                  items: _policyValues
                      .map((p) => DropdownMenuItem<String>(
                          value: p, child: Text(_policyLabel(p))))
                      .toList(),
                  onChanged: (v) {
                    setState(() {
                      _defaultPolicy = v ?? 'ask';
                    });
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final name in _toolNames)
            Row(
              children: [
                Expanded(
                  child: Text(name,
                      style:
                          TextStyle(fontSize: 12, color: AgC.textPrimary)),
                ),
                DropdownButton<String>(
                  value: _normPolicy(_perTool[name] ?? _defaultPolicy),
                  style: _fieldStyle,
                  items: _policyValues
                      .map((p) => DropdownMenuItem<String>(
                          value: p, child: Text(_policyLabel(p))))
                      .toList(),
                  onChanged: (v) {
                    setState(() {
                      _perTool[name] = v ?? 'ask';
                    });
                  },
                ),
              ],
            ),
          const SizedBox(height: 12),
          _btn(tr('extras_save'), _savePermissions),
          // ================ v3 审计报告 7.6（第七十四批）================
          // 应用名单精细权限：每 App 三态（不碰 / 每一步都确认 / 照常）。
          // 写入 config.extras.app_policies 并推送 Kotlin 策略门
          //（ui_* 操作按前台包名拦截）。从「不碰」放宽时需风险确认。
          const SizedBox(height: 20),
          _note(tr('应用策略说明：对指定应用的自动化操作权限。不碰 = 拒绝 ui 工具操作该应用；每一步都确认 = 操作前需人工确认；照常 = 不限制。')),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _pkgCtrl,
                  style: _fieldStyle,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: tr('应用包名（如 com.tencent.mm）'),
                    hintStyle:
                        TextStyle(fontSize: 12, color: AgC.textTertiary),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              DropdownButton<String>(
                value: _addAppPolicy,
                style: _fieldStyle,
                items: const [
                  DropdownMenuItem(value: 'block', child: Text('不碰')),
                  DropdownMenuItem(value: 'confirm', child: Text('每一步都确认')),
                  DropdownMenuItem(value: 'allow', child: Text('照常')),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() {
                    _addAppPolicy = v;
                  });
                },
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: _addAppPolicyEntry,
                child: Text(tr('添加'), style: const TextStyle(fontSize: 13)),
              ),
            ],
          ),
          for (final pkg in _appPolicies.keys.toList())
            Row(
              children: [
                Expanded(
                  child: Text(pkg,
                      style:
                          TextStyle(fontSize: 12, color: AgC.textPrimary)),
                ),
                DropdownButton<String>(
                  value: _appPolicies[pkg] ?? 'allow',
                  style: _fieldStyle,
                  items: const [
                    DropdownMenuItem(value: 'block', child: Text('不碰')),
                    DropdownMenuItem(value: 'confirm', child: Text('每一步都确认')),
                    DropdownMenuItem(value: 'allow', child: Text('照常')),
                  ],
                  onChanged: (v) => _changeAppPolicy(pkg, v),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline, size: 16),
                  onPressed: () => _removeAppPolicy(pkg),
                ),
              ],
            ),
          // ================ v3 审计报告 7.7/7.8（第七十五批）================
          // A11yKeeper 无障碍自愈「保持通道」开关 + 特权通道四态展示。
          // Android 14+ 才展示（低版本如实隐藏——不打扰模式不可用）。
          if (_channelStatus['android_14_plus'] == true) ...[
            const SizedBox(height: 20),
            _note(tr('保持通道说明：开启后每 2 秒检查无障碍服务连接态，断连时经特权通道自动重绑（需 Shizuku 授权 / Sui / Root / 自连 ADB 任一通道）。建议通道：Shizuku（免 root 授权即可，最简单）。')),
            SwitchListTile(
              value: _a11yKeep,
              onChanged: _toggleA11yKeep,
              title: Text(tr('保持通道（无障碍自愈）'),
                  style: TextStyle(fontSize: 13, color: AgC.textPrimary)),
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
            ),
            const SizedBox(height: 6),
            // 特权通道四态（标出但不替用户选——只检测展示）。
            _note(tr('特权通道（仅展示，不自动选择）：')),
            for (final e in const [
              MapEntry('shizuku', 'Shizuku（免 root 提权）'),
              MapEntry('sui', 'Sui（KernelSU/APatch 附加模块）'),
              MapEntry('root', 'Root（Magisk/KernelSU/APatch）'),
              MapEntry('adb', '自连 ADB（无线调试 5555）'),
            ])
              Row(
                children: [
                  Expanded(
                    child: Text(e.value,
                        style: TextStyle(
                            fontSize: 12, color: AgC.textPrimary)),
                  ),
                  Icon(
                    _channelStatus[e.key] == true
                        ? Icons.check_circle
                        : Icons.remove_circle_outline,
                    size: 14,
                    color: _channelStatus[e.key] == true
                        ? Colors.green
                        : AgC.textTertiary,
                  ),
                ],
              ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: _refreshChannelStatus,
              child: Text(tr('刷新通道状态'), style: const TextStyle(fontSize: 13)),
            ),
          ],
        ],
      );

  Future<void> _savePermissions() async {
    final perTool = <String, String>{};
    for (final name in _toolNames) {
      perTool[name] = _perTool[name] ?? _defaultPolicy;
    }
    final body = <String, dynamic>{
      'default': _defaultPolicy,
      'per_tool': perTool,
      'confirm_tools': _toolNames
          .where((t) => (perTool[t] ?? 'ask') == 'ask')
          .toList(),
    };
    try {
      await _api.setToolPermissions(body);
      if (!mounted) return;
      setState(() {
        _perTool = perTool;
      });
      _snack(tr('extras_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('extras_failed')}: $e');
    }
  }

  // ============ v3 审计报告 7.6（第七十四批）：应用名单精细权限 ============
  void _addAppPolicyEntry() {
    final pkg = _pkgCtrl.text.trim();
    if (pkg.isEmpty) {
      _snack(tr('请输入应用包名'));
      return;
    }
    // 从「不碰」放宽到其他态：风险确认（7.6「我知道风险，仍然修改」）。
    final old = _appPolicies[pkg];
    if (old == 'block' && _addAppPolicy != 'block') {
      _confirmRiskThen(() {
        setState(() {
          _appPolicies[pkg] = _addAppPolicy;
        });
        _saveAppPolicies();
      });
      return;
    }
    setState(() {
      _appPolicies[pkg] = _addAppPolicy;
    });
    _saveAppPolicies();
  }

  void _changeAppPolicy(String pkg, String? v) {
    if (v == null) return;
    final old = _appPolicies[pkg];
    // 从「不碰」放宽：风险确认。
    if (old == 'block' && v != 'block') {
      _confirmRiskThen(() {
        setState(() {
          _appPolicies[pkg] = v;
        });
        _saveAppPolicies();
      });
      return;
    }
    setState(() {
      _appPolicies[pkg] = v;
    });
    _saveAppPolicies();
  }

  void _removeAppPolicy(String pkg) {
    // 删除 = 放宽到「照常」：同样风险确认。
    if (_appPolicies[pkg] == 'block') {
      _confirmRiskThen(() {
        setState(() {
          _appPolicies.remove(pkg);
        });
        _saveAppPolicies();
      });
      return;
    }
    setState(() {
      _appPolicies.remove(pkg);
    });
    _saveAppPolicies();
  }

  /// 放宽风险确认（7.6「我知道风险，仍然修改」）。
  Future<void> _confirmRiskThen(void Function() onConfirm) async {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('修改应用策略'), style: const TextStyle(fontSize: 15)),
        content: Text(
          tr('正在放宽「不碰」策略：该应用将允许 AI 自动化操作（ui 工具可点击/滑动其界面）。放宽规则有风险，请确认您了解后果。'),
          style: const TextStyle(fontSize: 12),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('取消')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('我知道风险，仍然修改')),
          ),
        ],
      ),
    );
    if (go == true) onConfirm();
  }

  Future<void> _saveAppPolicies() async {
    try {
      await _api.patchConfig(<String, dynamic>{
        'extras': <String, dynamic>{'app_policies': _appPolicies},
      });
      // 持久化成功后推送原生策略门（失败不阻断保存——下次启动会重推）。
      await DeviceToolExecutor.pushAppPolicies(_appPolicies);
      if (!mounted) return;
      _snack(tr('extras_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('extras_failed')}: $e');
    }
  }
  // v3 审计报告 7.7/7.8（第七十五批）：A11yKeeper「保持通道」开关——
  // PATCH config.extras.a11y_keep + 同步运行中的 globalA11yKeeper.enabled
  //（2 秒 tick 看守器在 main_screen 启动，开关即时生效）。
  Future<void> _toggleA11yKeep(bool v) async {
    setState(() => _a11yKeep = v);
    try {
      await _api.patchConfig(<String, dynamic>{
        'extras': <String, dynamic>{'a11y_keep': v},
      });
      globalA11yKeeper.enabled = v;
      if (!mounted) return;
      _snack(tr('extras_saved'));
    } catch (e) {
      if (mounted) setState(() => _a11yKeep = !v);
      if (!mounted) return;
      _snack('${tr('extras_failed')}: $e');
    }
  }
  // v3 审计报告 7.8（第七十五批）：特权通道四态刷新（Shizuku/Sui/Root/
  // 自连 ADB + Android 14+ 门槛）。桌面/测试环境返回空 Map——如实展示
  //「检测不可用」，绝不冒充。
  Future<void> _refreshChannelStatus() async {
    final st = await SystemChannel.channelStatus();
    if (mounted) {
      setState(() => _channelStatus = st);
    }
  }
  // ===================== ② 消息全文搜索 =====================
  Widget _buildSearchTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          TextField(
            controller: _searchCtrl,
            style: _fieldStyle,
            decoration: _dec(tr('extras_search_hint')),
            onSubmitted: (_) {
              _doSearch();
            },
          ),
          const SizedBox(height: 8),
          _btn(tr('extras_search_btn'), _doSearch),
          const SizedBox(height: 8),
          if (_searched && _searchHits.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: Text(tr('extras_no_match'),
                    style:
                        TextStyle(fontSize: 12, color: AgC.textSecondary)),
              ),
            ),
          for (final hit in _searchHits) _hitCard(hit),
        ],
      );

  Widget _hitCard(dynamic item) {
    final h = Map<String, dynamic>.from(item as Map);
    final convId = (h['conversationId'] ?? h['conv_id'] ?? '').toString();
    final msgId = (h['messageId'] ?? h['message_id'] ?? '').toString();
    final role = (h['role'] ?? '').toString();
    final snippet = (h['snippet'] ?? h['content'] ?? '').toString();
    return Card(
      color: AgC.card,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        dense: true,
        title: Text('conversationId: $convId',
            style: TextStyle(fontSize: 11, color: AgC.textPrimary)),
        subtitle: Text('messageId: $msgId · role: $role\n$snippet',
            style: TextStyle(fontSize: 11, color: AgC.textSecondary)),
        trailing: IconButton(
          tooltip: tr('extras_copy'),
          icon: Icon(Icons.copy, size: 18, color: AgC.textPrimary),
          onPressed: () {
            _copy(snippet);
          },
        ),
        onTap: () {
          _copy(snippet);
        },
      ),
    );
  }

  Future<void> _doSearch() async {
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) {
      setState(() {
        _searchHits = <dynamic>[];
        _searched = true;
      });
      return;
    }
    try {
      final hits = await _api.searchMessages(q);
      if (!mounted) return;
      setState(() {
        _searchHits = hits;
        _searched = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searchHits = <dynamic>[];
        _searched = true;
      });
      _snack('${tr('extras_failed')}: $e');
    }
  }

  // ===================== ③ 会话管理 =====================
  Widget _buildConvsTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _folderSummary(),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _folderCtrl,
                  style: _fieldStyle,
                  decoration: _dec(tr('extras_folder')),
                ),
              ),
              const SizedBox(width: 8),
              _btn(tr('extras_move_selected'),
                  _selectedConvIds.isEmpty ? null : _bulkMove),
            ],
          ),
          if (_conversations.isEmpty) _empty(),
          for (final c in _conversations) _convCard(c),
        ],
      );

  /// 文件夹统计：本地按 _metaById 现算，不依赖后端聚合接口。
  Widget _folderSummary() {
    final counts = <String, int>{};
    for (final m in _metaById.values) {
      final f = (m['folder'] ?? '').toString();
      final k = f.isEmpty ? '-' : f;
      counts[k] = (counts[k] ?? 0) + 1;
    }
    final parts = counts.entries.map((e) => '${e.key}(${e.value})').toList();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(
        '${tr('extras_folder')}: ${parts.isEmpty ? '-' : parts.join(' · ')}',
        style: TextStyle(fontSize: 12, color: AgC.textSecondary),
      ),
    );
  }

  Widget _convCard(Conversation c) {
    final meta = _metaById[c.id] ?? <String, dynamic>{};
    final folder = (meta['folder'] ?? '').toString();
    final fav = _asBool(meta['favorite']);
    final locked = _asBool(meta['locked']);
    final selected = _selectedConvIds.contains(c.id);
    return Card(
      color: AgC.card,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Checkbox(
                  value: selected,
                  onChanged: (v) {
                    setState(() {
                      if (v == true) {
                        _selectedConvIds.add(c.id);
                      } else {
                        _selectedConvIds.remove(c.id);
                      }
                    });
                  },
                ),
                Expanded(
                  child: Text(
                    c.title.isEmpty ? '-' : c.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(fontSize: 13, color: AgC.textPrimary),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Text(
                '${tr('extras_folder')}: ${folder.isEmpty ? '-' : folder}',
                style:
                    TextStyle(fontSize: 11, color: AgC.textSecondary),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('extras_favorite'),
                        style: TextStyle(
                            fontSize: 12, color: AgC.textPrimary)),
                    value: fav,
                    onChanged: (v) {
                      _toggleMeta(c.id, 'favorite', v == true);
                    },
                  ),
                ),
                Expanded(
                  child: CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('extras_locked'),
                        style: TextStyle(
                            fontSize: 12, color: AgC.textPrimary)),
                    value: locked,
                    onChanged: (v) {
                      _toggleMeta(c.id, 'locked', v == true);
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _toggleMeta(String id, String key, bool value) async {
    final before =
        Map<String, dynamic>.from(_metaById[id] ?? <String, dynamic>{});
    setState(() {
      final m =
          Map<String, dynamic>.from(_metaById[id] ?? <String, dynamic>{});
      m[key] = value;
      _metaById[id] = m;
    });
    try {
      await _api.updateConversationMeta(id, <String, dynamic>{key: value});
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _metaById[id] = before;
      });
      _snack('${tr('extras_failed')}: $e');
    }
  }

  Future<void> _bulkMove() async {
    final folder = _folderCtrl.text.trim();
    final ids = _selectedConvIds.toList();
    try {
      await _api.bulkConversations(<String, dynamic>{
        'ids': ids,
        'action': 'move',
        'folder': folder,
      });
      if (!mounted) return;
      setState(() {
        for (final id in ids) {
          final m = Map<String, dynamic>.from(
              _metaById[id] ?? <String, dynamic>{});
          m['folder'] = folder;
          _metaById[id] = m;
        }
        _selectedConvIds.clear();
      });
      _snack(tr('extras_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('extras_failed')}: $e');
    }
  }

  // ===================== ④ 翻译 =====================
  Widget _buildTranslateTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          TextField(
            controller: _translateCtrl,
            style: _fieldStyle,
            decoration: _dec(tr('extras_input_text')),
            maxLines: 5,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(tr('extras_target_lang'),
                  style:
                      TextStyle(fontSize: 12, color: AgC.textSecondary)),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButton<String>(
                  value: _targetLang,
                  isExpanded: true,
                  style: _fieldStyle,
                  items: _langValues
                      .map((l) => DropdownMenuItem<String>(
                          value: l, child: Text(l)))
                      .toList(),
                  onChanged: (v) {
                    setState(() {
                      _targetLang = v ?? 'en';
                    });
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _btn(tr('extras_translate_btn'), _doTranslate),
          const SizedBox(height: 12),
          _section(tr('extras_result')),
          Card(
            color: AgC.card,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(_translated.isEmpty ? '-' : _translated,
                        style: TextStyle(
                            fontSize: 13, color: AgC.textPrimary)),
                  ),
                  IconButton(
                    tooltip: tr('extras_copy'),
                    icon: Icon(Icons.copy,
                        size: 18, color: AgC.textPrimary),
                    onPressed: () {
                      _copy(_translated);
                    },
                  ),
                ],
              ),
            ),
          ),
          const Divider(),
          _section(tr('extras_history')),
          // v1.4.28 §4.2-18：翻译历史落盘到后端 config.extras.v1428，
          // 重启后由 initState 拉取回填；此前仅内存（如实修正旧标注）。
          _note(tr('extras_history_note')),
          if (_translationHistory.isEmpty) _empty(),
          for (final t in _translationHistory)
            Card(
              color: AgC.card,
              margin: const EdgeInsets.symmetric(vertical: 3),
              child: ListTile(
                dense: true,
                title: Text(t,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(fontSize: 12, color: AgC.textPrimary)),
                trailing: IconButton(
                  tooltip: tr('extras_copy'),
                  icon: Icon(Icons.copy,
                      size: 18, color: AgC.textPrimary),
                  onPressed: () {
                    _copy(t);
                  },
                ),
              ),
            ),
        ],
      );

  Future<void> _doTranslate() async {
    final text = _translateCtrl.text.trim();
    if (text.isEmpty) return;
    try {
      final r = await _api.translateText(text, _targetLang);
      if (!mounted) return;
      setState(() {
        _translated = r;
        _translationHistory.insert(0, r);
      });
      // v1.4.28 §4.2-18：真实落盘（异步、失败不影响本次翻译结果展示）。
      try {
        await _api.addTranslateHistoryV28(text, r, _targetLang);
      } catch (_) {
        // 旧后端/网络失败：内存历史仍可见，如实保留，不弹错打扰。
      }
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('extras_failed')}: $e');
    }
  }

  // ===================== ⑤ 快捷与辅助 =====================
  void _syncQuickCtrls() {
    while (_quickCtrls.length < _quickPhrases.length) {
      _quickCtrls.add(TextEditingController());
    }
    while (_quickCtrls.length > _quickPhrases.length) {
      _quickCtrls.removeLast().dispose();
    }
    for (var i = 0; i < _quickPhrases.length; i++) {
      if (_quickCtrls[i].text != _quickPhrases[i]) {
        _quickCtrls[i].text = _quickPhrases[i];
      }
    }
  }

  List<String> get _askChips => _askOptionsCtrl.text
      .split(',')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  /// 点击预设选项 chip → 把选择结果 append 到当前输入框（纯本地交互）。
  void _appendChoice(String choice) {
    final cur = _askQuestionCtrl.text;
    _askQuestionCtrl.text = cur.isEmpty ? choice : '$cur $choice';
    setState(() {});
  }

  Widget _buildQuickTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _section(tr('extras_tab_quick')),
          for (var i = 0; i < _quickCtrls.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _quickCtrls[i],
                      style: _fieldStyle,
                      decoration: _dec('#${i + 1}'),
                      onChanged: (v) {
                        _quickPhrases[i] = v;
                      },
                    ),
                  ),
                  IconButton(
                    tooltip: tr('extras_delete'),
                    icon: Icon(Icons.delete_outline, color: AgC.errText),
                    onPressed: () {
                      setState(() {
                        _quickPhrases.removeAt(i);
                        _syncQuickCtrls();
                      });
                    },
                  ),
                ],
              ),
            ),
          Row(
            children: [
              Expanded(
                child: _btn(tr('extras_quick_add'), () {
                  setState(() {
                    _quickPhrases.add('');
                    _syncQuickCtrls();
                  });
                }),
              ),
              const SizedBox(width: 12),
              Expanded(child: _btn(tr('extras_save'), _saveQuick)),
            ],
          ),
          const Divider(),
          _section(tr('extras_askuser')),
          // 如实标注：纯本地辅助卡片，不会自动发给模型。
          _note(tr('extras_askuser_note')),
          TextField(
            controller: _askQuestionCtrl,
            style: _fieldStyle,
            decoration: _dec(tr('extras_input_question')),
            maxLines: 2,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _askOptionsCtrl,
            style: _fieldStyle,
            decoration: _dec(tr('extras_preset_options')),
            onChanged: (_) {
              setState(() {});
            },
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            children: [
              for (final c in _askChips)
                ActionChip(
                  label: Text(c,
                      style: TextStyle(
                          fontSize: 12, color: AgC.textPrimary)),
                  onPressed: () {
                    _appendChoice(c);
                  },
                ),
            ],
          ),
        ],
      );

  Future<void> _saveQuick() async {
    final items =
        _quickPhrases.where((p) => p.trim().isNotEmpty).toList();
    try {
      await _api.setQuickPhrases(<String, dynamic>{'items': items});
      if (!mounted) return;
      setState(() {
        _quickPhrases = items;
        _syncQuickCtrls();
      });
      _snack(tr('extras_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('extras_failed')}: $e');
    }
  }

  // ===================== ⑥ 同步与定时 =====================
  Widget _syncField(String key) {
    final label = tr(_syncFieldLabels[key]!);
    // S3 密钥与密码输入框一律 obscureText。
    final obscure = key == 'password' || key == 'ak' || key == 'sk';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: _syncCtrls[key],
        obscureText: obscure,
        style: _fieldStyle,
        decoration: _dec(label),
      ),
    );
  }

  Widget _buildSyncTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          // 如实标注：密钥存后端配置，非密码学安全存储。
          _note(tr('extras_credential_note')),
          Row(
            children: [
              Text(tr('extras_sync_kind'),
                  style:
                      TextStyle(fontSize: 12, color: AgC.textSecondary)),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButton<String>(
                  value: _syncKind,
                  isExpanded: true,
                  style: _fieldStyle,
                  items: _syncKinds
                      .map((k) => DropdownMenuItem<String>(
                          value: k, child: Text(k)))
                      .toList(),
                  onChanged: (v) {
                    setState(() {
                      _syncKind = v ?? 'local';
                    });
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ..._syncFieldLabels.keys.map(_syncField),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('extras_auto_backup'),
                style: TextStyle(fontSize: 13, color: AgC.textPrimary)),
            value: _autoBackup,
            onChanged: (v) {
              setState(() {
                _autoBackup = v;
              });
            },
          ),
          Row(
            children: [
              Expanded(child: _btn(tr('extras_save'), _saveSync)),
              const SizedBox(width: 12),
              Expanded(child: _btn(tr('extras_backup_now'), _backupNow)),
            ],
          ),
          const Divider(),
          _section(tr('extras_triggers')),
          _buildTriggerEditor(),
          if (_triggers.isEmpty) _empty(),
          ..._triggers.map(_triggerTile),
        ],
      );

  Widget _buildTriggerEditor() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButton<String>(
                  value: _triggerType,
                  isExpanded: true,
                  style: _fieldStyle,
                  items: _triggerTypes
                      .map((t) => DropdownMenuItem<String>(
                          value: t, child: Text(_triggerLabel(t))))
                      .toList(),
                  onChanged: (v) {
                    setState(() {
                      _triggerType = v ?? 'daily';
                    });
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _triggerValueCtrl,
                  style: _fieldStyle,
                  decoration: _dec(tr('extras_trigger_value')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _btn(tr('extras_trigger_add'), _addTrigger),
        ],
      );

  Widget _triggerTile(dynamic item) {
    final t = Map<String, dynamic>.from(item as Map);
    final id = (t['id'] ?? '').toString();
    final type = (t['type'] ?? '').toString();
    final value = (t['value'] ?? '').toString();
    return Card(
      color: AgC.card,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        dense: true,
        title: Text(type.isEmpty ? '-' : type,
            style: TextStyle(fontSize: 12, color: AgC.textPrimary)),
        subtitle: Text(value.isEmpty ? '-' : value,
            style: TextStyle(fontSize: 11, color: AgC.textSecondary)),
        trailing: IconButton(
          tooltip: tr('extras_trigger_delete'),
          icon: Icon(Icons.delete_outline, color: AgC.errText),
          onPressed: () {
            _deleteTrigger(id);
          },
        ),
      ),
    );
  }

  Future<void> _saveSync() async {
    final body = <String, dynamic>{
      'kind': _syncKind,
      for (final e in _syncCtrls.entries) e.key: e.value.text,
      'auto_backup': _autoBackup,
    };
    try {
      await _api.setSyncConfig(body);
      if (!mounted) return;
      _snack(tr('extras_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('extras_failed')}: $e');
    }
  }

  Future<void> _backupNow() async {
    try {
      await _api.triggerSyncNow();
      if (!mounted) return;
      _snack(tr('extras_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('extras_failed')}: $e');
    }
  }

  Future<void> _reloadTriggers() async {
    final t = await _api.getTriggers();
    if (!mounted) return;
    setState(() {
      _triggers = t;
    });
  }

  Future<void> _addTrigger() async {
    final value = _triggerValueCtrl.text.trim();
    _triggerValueCtrl.clear();
    try {
      await _api.saveTrigger(<String, dynamic>{
        'type': _triggerType,
        'value': value,
      });
      await _reloadTriggers();
      if (!mounted) return;
      _snack(tr('extras_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('extras_failed')}: $e');
    }
  }


  // ===================== ⑦ 插件（AGNP v1）====================
  // v3 审计报告 7.2（第七十八批）：插件生态 panel 挂载位。
  // 已安装列表（tool-pkgs REST）+ 每插件设置面板（/api/plugins/<n>/settings）
  // + 工具调用测试（/api/plugins/<n>/invoke）。挂载位/风险分级如实展示。
  Future<void> _loadPlugins() async {
    setState(() {
      _pluginsLoaded = false;
      _pluginsError = null;
    });
    try {
      final r = await _api.listToolPkgs();
      final list = r['installed'] is List
          ? List<Map<String, dynamic>>.from(
              (r['installed'] as List).whereType<Map>())
          : <Map<String, dynamic>>[];
      setState(() {
        _plugins = list;
        _pluginsLoaded = true;
      });
    } catch (e) {
      setState(() {
        _pluginsError = e.toString();
        _pluginsLoaded = true;
      });
    }
  }

  Future<void> _loadPluginSettings(String name) async {
    try {
      final r = await _api.pluginSettingsGet(name);
      if (r['ok'] == true) {
        final items = (r['items'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        final values = Map<String, dynamic>.from(
            (r['values'] as Map?) ?? <String, dynamic>{});
        // text 型用 TextEditingController
        final ctrls = <String, TextEditingController>{};
        for (final it in items) {
          if (it['type'] == 'text') {
            final k = it['key']?.toString() ?? '';
            ctrls[k] = TextEditingController(
                text: values[k]?.toString() ?? '');
          }
        }
        setState(() {
          _pluginSchema[name] = items;
          _pluginValues[name] = values;
          _pluginCtrls[name] = ctrls;
        });
      }
    } catch (_) {
      // 面板加载失败不致命：保持既有状态，主列表还可见。
    }
  }

  Future<void> _savePluginSettings(String name) async {
    final vals = <String, dynamic>{};
    final items = _pluginSchema[name] ?? const [];
    for (final it in items) {
      final k = it['key']?.toString() ?? '';
      if (k.isEmpty) continue;
      final type = it['type']?.toString() ?? 'text';
      if (type == 'text') {
        final c = _pluginCtrls[name]?[k];
        if (c != null) vals[k] = c.text;
      } else {
        final v = _pluginValues[name]?[k];
        if (v != null) vals[k] = v;
      }
    }
    try {
      final r = await _api.pluginSettingsSet(name, vals);
      if (!mounted) return;
      setState(() {
        _pluginSaveMsg[name] = r['ok'] == true
            ? tr('extras_saved')
            : '${tr('extras_failed')}: ${r['error'] ?? ''}';
      });
      if (r['ok'] == true) await _loadPluginSettings(name);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _pluginSaveMsg[name] = '${tr('extras_failed')}: $e';
      });
    }
  }

  Future<void> _invokePluginTool() async {
    final pkg = _invokePlugin;
    final tool = _invokeTool;
    if (pkg == null || tool == null) return;
    setState(() {
      _invoking = true;
      _invokeResult = '';
    });
    try {
      dynamic args = <String, dynamic>{};
      try {
        args = jsonDecode(_invokeArgsCtrl.text);
      } catch (_) {}
      final r = await _api.pluginInvoke(
          pkg, tool, args is Map ? Map<String, dynamic>.from(args) : <String, dynamic>{});
      setState(() {
        _invoking = false;
        _invokeResult = const JsonEncoder.withIndent('  ').convert(r);
      });
    } catch (e) {
      setState(() {
        _invoking = false;
        _invokeResult = '调用异常：$e';
      });
    }
  }

  // v5 P1-13：npm（dsh）+ 本地 manifest（AGNP）双安装入口 + 卸载按钮。
  Widget _buildPluginInstallSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('extras_plugins_install'), style: TextStyle(fontSize: 13, color: AgC.textPrimary)),
        const SizedBox(height: 4),
        // —— npm（dsh）安装入口 ——
        Row(
          children: [
            SizedBox(
              width: 150,
              child: TextField(
                controller: _dshNameCtrl,
                style: _fieldStyle,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: tr('extras_plugins_dsh_name'),
                  labelStyle: TextStyle(fontSize: 12, color: AgC.textSecondary),
                ),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 110,
              child: TextField(
                controller: _dshVerCtrl,
                style: _fieldStyle,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: tr('extras_plugins_dsh_ver'),
                  labelStyle: TextStyle(fontSize: 12, color: AgC.textSecondary),
                ),
              ),
            ),
            const SizedBox(width: 8),
            _btn(tr('extras_plugins_install_dsh'), _installDsh),
          ],
        ),
        const SizedBox(height: 8),
        // —— 本地 manifest（AGNP）安装入口 ——
        TextField(
          controller: _manifestCtrl,
          style: _fieldStyle,
          maxLines: 4,
          decoration: InputDecoration(
            isDense: true,
            labelText: tr('extras_plugins_manifest'),
            labelStyle: TextStyle(fontSize: 12, color: AgC.textSecondary),
            hintText: tr('extras_plugins_manifest_hint'),
            hintStyle: TextStyle(fontSize: 11, color: AgC.textTertiary),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            _btn(tr('extras_plugins_install_plan'), _previewInstallPlan),
            const SizedBox(width: 8),
            _btn(tr('extras_plugins_install_btn'), _installManifest),
            const SizedBox(width: 8),
            if (_installing)
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            const SizedBox(width: 8),
            if (_installMsg.isNotEmpty)
              Expanded(
                child: Text(
                  _installMsg,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11,
                      color: _installMsg.startsWith('OK')
                          ? AgC.textSecondary
                          : AgC.errText),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
      ],
    );
  }
  /// v5 P0-11/P0-12：npm（dsh）安装——POST /api/tool-pkgs/install-dsh。
  Future<void> _installDsh() async {
    final name = _dshNameCtrl.text.trim();
    final version = _dshVerCtrl.text.trim();
    if (name.isEmpty || version.isEmpty) {
      setState(() => _installMsg = tr('npm 包名与版本不能为空'));
      return;
    }
    setState(() {
      _installing = true;
      _installMsg = tr('extras_plugins_installing_dsh');
    });
    try {
      final r = await _api.installDsh(name, version);
      if (!mounted) return;
      setState(() {
        _installing = false;
        _installMsg = r['ok'] == true
            ? 'OK: ${r['name'] ?? name}@${r['version'] ?? version}'
            : 'FAIL[${r['stage'] ?? 'install'}]: ${r['error'] ?? (r['errors'] is List && (r['errors'] as List).isNotEmpty ? (r['errors'] as List).first : '安装失败')}';
      });
      if (r['ok'] == true) await _loadPlugins();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _installing = false;
        _installMsg = 'FAIL: $e';
      });
    }
  }
  /// v5 P1-13：本地 manifest 安装计划预览（POST install-plan；既有方法
  /// 首次有调用方）。
  Future<void> _previewInstallPlan() async {
    final m = _parseManifestInput();
    if (m == null) return;
    setState(() => _installing = true);
    try {
      final r = await _api.toolPkgInstallPlan(m);
      if (!mounted) return;
      setState(() {
        _installing = false;
        _installMsg = 'OK plan: ${const JsonEncoder.withIndent('  ').convert(r)}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _installing = false;
        _installMsg = 'FAIL: $e';
      });
    }
  }
  /// v5 P1-13：本地 AGNP manifest 直装（POST install，granted 空集）。
  Future<void> _installManifest() async {
    final m = _parseManifestInput();
    if (m == null) return;
    setState(() {
      _installing = true;
      _installMsg = tr('extras_plugins_installing');
    });
    try {
      final r = await _api.installToolPkg(m);
      if (!mounted) return;
      setState(() {
        _installing = false;
        _installMsg = r['ok'] == true
            ? 'OK: ${r['name'] ?? m['name']}'
            : 'FAIL: ${r['error'] ?? (r['errors'] is List && (r['errors'] as List).isNotEmpty ? (r['errors'] as List).first : '安装失败')}';
      });
      if (r['ok'] == true) await _loadPlugins();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _installing = false;
        _installMsg = 'FAIL: $e';
      });
    }
  }
  Map<String, dynamic>? _parseManifestInput() {
    try {
      final d = jsonDecode(_manifestCtrl.text);
      if (d is Map<String, dynamic>) return d;
    } catch (_) {}
    setState(() => _installMsg = tr('extras_plugins_manifest_bad'));
    return null;
  }
  /// v5 P1-13：卸载（DELETE /api/tool-pkgs/<name>；后端同步清理
  /// 脚本/设置/views + Agent 工具循环）。
  Future<void> _uninstallPlugin(String name) async {
    if (name.isEmpty) return;
    setState(() => _installing = true);
    try {
      final r = await _api.uninstallToolPkg(name);
      if (!mounted) return;
      setState(() {
        _installing = false;
        _installMsg = r['ok'] == true
            ? 'OK uninstalled: $name'
            : 'FAIL: ${r['error'] ?? '卸载失败'}';
      });
      await _loadPlugins();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _installing = false;
        _installMsg = 'FAIL: $e';
      });
    }
  }
  Widget _buildPluginsTab() {
    if (!_pluginsLoaded) {
      _loadPlugins();
      return const Center(child: CircularProgressIndicator());
    }
    if (_pluginsError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(tr('extras_load_error'),
                  style: TextStyle(fontSize: 13, color: AgC.errText)),
              const SizedBox(height: 8),
              _btn(tr('extras_retry'), _loadPlugins),
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        _note(tr('插件说明：本地安装包（tool-pkg）的设置与调用。挂载位声明与风险分级在安装时登记；设置四型（开关/单选/文本/数字）；必填项未配置时调用将被拒绝。')),
        _buildPluginInstallSection(),
        if (_plugins.isEmpty)
          _note(tr('extras_plugins_empty_new')),
        for (final p in _plugins)
          ExpansionTile(
            key: ValueKey('plugin-${p['name']}'),
            title: Text(
              '${p['name']} v${p['version']}',
              style: TextStyle(fontSize: 13, color: AgC.textPrimary),
            ),
            subtitle: Text(
              '${p['description'] ?? ''}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: AgC.textSecondary),
            ),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            children: [
              _buildPluginPanel(p),
              // v5 P1-13：卸载按钮（DELETE /api/tool-pkgs/<name>，
              // 后端同步清理脚本/设置/views + Agent 工具循环）。
              Align(
                alignment: Alignment.centerLeft,
                child: _btn(
                  tr('extras_plugins_uninstall'),
                  () => unawaited(_uninstallPlugin(
                      p['name']?.toString() ?? '')),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildPluginPanel(Map<String, dynamic> p) {
    final name = p['name']?.toString() ?? '';
    final schema = _pluginSchema[name];
    if (schema == null) {
      _loadPluginSettings(name);
      return const Padding(
        padding: EdgeInsets.all(8),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final items = <Widget>[
      // 挂载位/风险/必填等 schema 元信息（原样展示）。
    ];
    for (final it in schema) {
      final k = it['key']?.toString() ?? '';
      final type = it['type']?.toString() ?? 'text';
      final label = it['label']?.toString().isNotEmpty == true
          ? '${it['label']}'
          : k;
      final required = it['required'] == true;
      Widget field;
      switch (type) {
        case 'toggle':
          field = SwitchListTile(
            dense: true,
            title: Text(label,
                style: TextStyle(fontSize: 12, color: AgC.textPrimary)),
            value: (_pluginValues[name]?[k] ?? it['default']) == true,
            onChanged: (v) {
              setState(() {
                _pluginValues[name]?[k] = v;
              });
            },
          );
          break;
        case 'select':
          final options = (it['options'] as List? ?? const [])
              .map((e) => e.toString())
              .toList();
          final rawSel = _pluginValues[name]?[k]?.toString();
          final sel = options.contains(rawSel)
              ? rawSel
              : (options.isNotEmpty ? options.first : null);
          field = Row(
            children: [
              Expanded(
                child: Text(label,
                    style: TextStyle(fontSize: 12, color: AgC.textPrimary)),
              ),
              DropdownButton<String>(
                value: sel,
                items: options
                    .map((o) => DropdownMenuItem<String>(
                          value: o,
                          child: Text(o,
                              style: TextStyle(
                                  fontSize: 12, color: AgC.textPrimary)),
                        ))
                    .toList(),
                onChanged: (v) {
                  if (v == null) return;
                  setState(() {
                    _pluginValues[name]?[k] = v;
                  });
                },
              ),
            ],
          );
          break;
        case 'number':
          field = Row(
            children: [
              Expanded(
                child: Text(label,
                    style: TextStyle(fontSize: 12, color: AgC.textPrimary)),
              ),
              SizedBox(
                width: 120,
                child: TextField(
                  controller: _pluginCtrls[name]?[k] ??
                      TextEditingController(),
                  keyboardType: TextInputType.number,
                  style: _fieldStyle,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '0',
                    hintStyle:
                        TextStyle(fontSize: 12, color: AgC.textTertiary),
                  ),
                ),
              ),
            ],
          );
          break;
        default: // text
          final c = _pluginCtrls[name]?[k];
          field = c == null
              ? const SizedBox.shrink()
              : TextField(
                  controller: c,
                  style: _fieldStyle,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: required ? '$label *' : label,
                    labelStyle:
                        TextStyle(fontSize: 12, color: AgC.textSecondary),
                  ),
                );
      }
      items.add(field);
      items.add(const SizedBox(height: 4));
    }
    items.add(Row(
      children: [
        _btn(tr('extras_save'), () => _savePluginSettings(name)),
        const SizedBox(width: 8),
        if (_pluginSaveMsg[name] != null)
          Expanded(
            child: Text(
              _pluginSaveMsg[name] ?? '',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: AgC.textSecondary),
            ),
          ),
      ],
    ));
    // 工具调用测试区。
    final tools = (p['tools'] as List? ?? const [])
        .map((e) => e.toString())
        .toList();
    items.add(const SizedBox(height: 12));
    items.add(Text(tr('插件工具调用测试'),
        style: TextStyle(fontSize: 12, color: AgC.textPrimary)));
    items.add(const SizedBox(height: 4));
    if (tools.isEmpty) {
      items.add(_note(tr('该包未声明工具。')));
    } else {
      items.add(Row(
        children: [
          Text('Tool:',
              style: TextStyle(fontSize: 12, color: AgC.textSecondary)),
          const SizedBox(width: 8),
          Expanded(
            child: DropdownButton<String>(
              isExpanded: true,
              value: _invokePlugin == name
                  ? (_invokeTool != null && tools.contains(_invokeTool)
                      ? _invokeTool
                      : tools.first)
                  : tools.first,
              items: tools
                  .map((t) => DropdownMenuItem<String>(
                        value: t,
                        child: Text(t,
                            style: TextStyle(
                                fontSize: 12, color: AgC.textPrimary)),
                      ))
                  .toList(),
              onChanged: (v) {
                if (v == null) return;
                setState(() {
                  _invokePlugin = name;
                  _invokeTool = v;
                });
              },
            ),
          ),
        ],
      ));
      items.add(const SizedBox(height: 4));
      items.add(TextField(
        controller: _invokeArgsCtrl,
        style: _fieldStyle,
        maxLines: 3,
        decoration: InputDecoration(
          isDense: true,
          hintText: tr('调用参数（JSON，如 {}）'),
          hintStyle: TextStyle(fontSize: 11, color: AgC.textTertiary),
        ),
      ));
      items.add(const SizedBox(height: 4));
      items.add(Row(
        children: [
          _btn(tr('调用'), _invokePluginTool),
          const SizedBox(width: 8),
          if (_invoking)
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
        ],
      ));
      if (_invokeResult.isNotEmpty) {
        items.add(Container(
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: AgC.card,
            borderRadius: BorderRadius.circular(8),
          ),
          child: SelectableText(
            _invokeResult,
            style: TextStyle(fontSize: 11, color: AgC.textSecondary),
          ),
        ));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: items,
    );
  }

  Future<void> _deleteTrigger(String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AgC.card,
        title: Text(tr('extras_confirm_delete'),
            style: TextStyle(fontSize: 15, color: AgC.textPrimary)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('extras_cancel'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('extras_delete'))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _api.deleteTrigger(id);
      await _reloadTriggers();
      if (!mounted) return;
      _snack(tr('extras_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('extras_failed')}: $e');
    }
  }

  // ===================== ⑧ 通知与提醒（v4 需求清单 12-D · 第一百零七批） =====================
  /// 提醒列表：本地闹钟（一次/每天），存储在 Kotlin SharedPreferences
  /// （NotifyBridge），到点由 AlarmManager 弹通知。页面提供增删改；
  /// 改 = 删旧 + 加新（AlarmManager 无原地更新语义）。
  Widget _buildNotifyTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _note(tr('extras_notify_note')),
          _section(tr('extras_reminders')),
          if (_reminders.isEmpty) _empty(),
          ..._reminders.map(_reminderTile),
          const Divider(),
          _section(tr('extras_reminder_add')),
          _buildReminderEditor(),
        ],
      );

  Widget _reminderTile(LocalReminder r) {
    final now = DateTime.now();
    final expired = reminderExpired(at: r.at, now: now, repeat: r.repeat);
    final dateStr =
        '${r.at.year}-${r.at.month.toString().padLeft(2, '0')}-${r.at.day.toString().padLeft(2, '0')} '
        '${r.at.hour.toString().padLeft(2, '0')}:${r.at.minute.toString().padLeft(2, '0')}';
    return Card(
      color: AgC.card,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        dense: true,
        title: Text(r.title.isEmpty ? tr('extras_empty') : r.title,
            style: TextStyle(fontSize: 12, color: AgC.textPrimary)),
        subtitle: Text(
            '$dateStr · ${r.repeat.label}'
            '${expired ? ' · ${tr('extras_reminder_expired')}' : ''}'
            '${r.body.isEmpty ? '' : '\n${r.body}'}',
            style: TextStyle(fontSize: 11, color: AgC.textSecondary)),
        isThreeLine: r.body.isNotEmpty,
        trailing: IconButton(
          tooltip: tr('extras_delete'),
          icon: Icon(Icons.delete_outline, color: AgC.errText),
          onPressed: () => _deleteReminder(r.id),
        ),
      ),
    );
  }

  Widget _buildReminderEditor() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _remTitleCtrl,
            style: _fieldStyle,
            decoration: _dec(tr('extras_reminder_title')),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _remBodyCtrl,
            style: _fieldStyle,
            decoration: _dec(tr('extras_reminder_body')),
            maxLines: 2,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: DropdownButton<String>(
                  value: _remRepeat,
                  isExpanded: true,
                  style: _fieldStyle,
                  items: <String>['once', 'daily']
                      .map((t) => DropdownMenuItem<String>(
                          value: t, child: Text(parseReminderRepeat(t).label)))
                      .toList(),
                  onChanged: (v) {
                    setState(() {
                      _remRepeat = v ?? 'once';
                    });
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _btn(
                    '${_remDate.year}-${_remDate.month.toString().padLeft(2, '0')}-${_remDate.day.toString().padLeft(2, '0')}',
                    _pickReminderDate),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _btn(
                    '${_remTime.hour.toString().padLeft(2, '0')}:${_remTime.minute.toString().padLeft(2, '0')}',
                    _pickReminderTime),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _btn(tr('extras_reminder_add_btn'), _addReminder),
        ],
      );

  Future<void> _pickReminderDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _remDate,
      firstDate: DateTime.now().subtract(const Duration(days: 1)),
      lastDate: DateTime.now().add(const Duration(days: 365 * 3)),
    );
    if (d != null) setState(() => _remDate = d);
  }

  Future<void> _pickReminderTime() async {
    final t = await showTimePicker(context: context, initialTime: _remTime);
    if (t != null) setState(() => _remTime = t);
  }

  Future<void> _addReminder() async {
    final title = _remTitleCtrl.text.trim();
    if (title.isEmpty) {
      _snack(tr('extras_reminder_need_title'));
      return;
    }
    final at = DateTime(_remDate.year, _remDate.month, _remDate.day,
        _remTime.hour, _remTime.minute);
    final repeat = parseReminderRepeat(_remRepeat);
    // daily：即使今天时刻已过，也如实排到下一个该时刻（明天）。
    final fireAt =
        nextReminderAt(at: at, now: DateTime.now(), repeat: repeat);
    final id = newReminderId(at: fireAt, seed: title);
    final r = await NotifyChannel.schedule(LocalReminder(
      id: id,
      title: title,
      body: _remBodyCtrl.text.trim(),
      at: fireAt,
      repeat: repeat,
    ));
    if (r['ok'] == true) {
      _remTitleCtrl.clear();
      _remBodyCtrl.clear();
      await _reloadReminders();
      if (!mounted) return;
      _snack(r['exact'] == false
          ? tr('extras_reminder_saved_inexact')
          : tr('extras_saved'));
    } else {
      _snack('${tr('extras_failed')}: ${r['error'] ?? ''}');
    }
  }

  Future<void> _deleteReminder(String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AgC.card,
        title: Text(tr('extras_confirm_delete'),
            style: TextStyle(fontSize: 15, color: AgC.textPrimary)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('extras_cancel'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('extras_delete'))),
        ],
      ),
    );
    if (ok != true) return;
    final r = await NotifyChannel.cancel(id);
    if (r['ok'] == true) {
      await _reloadReminders();
      if (!mounted) return;
      _snack(tr('extras_saved'));
    } else {
      _snack('${tr('extras_failed')}: ${r['error'] ?? ''}');
    }
  }

  Future<void> _reloadReminders() async {
    final items = await NotifyChannel.list();
    if (!mounted) return;
    setState(() {
      _reminders = sortReminders(items, DateTime.now());
    });
  }
}

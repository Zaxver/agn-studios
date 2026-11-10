/// v1.4.26 高级设置页：Transformer 规则链 / 渲染配置 / 工具运行时 / 统计与
/// 后台任务 / 深度搜索与记忆 / 辅助工具，共 6 个 Tab。
///
/// - initState 并发拉取 getAdvancedConfig / getToolStats / getBackgroundTasks /
///   getMemorySpaces；加载中显示进度圈，任一失败显示明确错误 + 重试按钮，
///   绝不静默吞错误、绝不显示伪造数据。
/// - 文案全部走本页查表 [tr]（advancedStrings，8 语，回退 当前→en→zh→key），
///   与 v1.4.25 ExtrasScreen 同构，不污染以「中文原串」为 key 的全局 tr()。
/// - 边界如实标注：本地预览不等同后端执行结果、AskUser 卡纯本地、配置分享
///   含密钥需自检、密钥存后端本机配置非密码学安全存储、分块参数仅配置输入。
library;

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart' show AgnStrings;
import '../l10n/app_strings_extra.dart' show advancedTr;
import '../services/agn_api.dart';
import '../services/agn_theme.dart';
import '../widgets/qr_share_sheet.dart' show QrShareSheet;

// ===================== 纯函数（配置解析 / 本地预览） =====================
// 与 UI 解耦，便于单元测试；不依赖 Flutter binding、不访问网络或文件。

/// 把后端 Transformer 规则原始 JSON 规整为 Map 列表。
/// 兼容两种形态：直接 List，或 `{rules: [...]}`；非 List / 缺字段返回空列表，
/// 非 Map 元素被丢弃（不伪造规则）。
List<Map<String, dynamic>> parseRuleList(dynamic raw) {
  final dynamic list = raw is Map ? raw['rules'] : raw;
  if (list is! List) return <Map<String, dynamic>>[];
  final out = <Map<String, dynamic>>[];
  for (final e in list) {
    if (e is Map) out.add(Map<String, dynamic>.from(e));
  }
  return out;
}

/// 把后端 `{xxx:[...]}` 中的列表规整为 Map 列表；非 List 返回空列表，
/// 非 Map 元素被丢弃。
List<Map<String, dynamic>> parseMapList(dynamic raw) {
  if (raw is! List) return <Map<String, dynamic>>[];
  final out = <Map<String, dynamic>>[];
  for (final e in raw) {
    if (e is Map) out.add(Map<String, dynamic>.from(e));
  }
  return out;
}

/// 把 GET /api/advanced/config 的聚合响应规整为稳定的结构。
/// 非 Map 输入返回完整但空的结构，调用方据此如实渲染「暂无内容」而非伪造数据。
Map<String, dynamic> normalizeAdvancedConfig(dynamic raw) {
  if (raw is! Map) {
    return <String, dynamic>{
      'ok': false,
      'transformers': <Map<String, dynamic>>[],
      'render_config': <String, dynamic>{},
      'tool_runtime': <String, dynamic>{},
      'memory_spaces': <Map<String, dynamic>>[],
    };
  }
  final m = Map<String, dynamic>.from(raw);
  final rc = m['render_config'] is Map
      ? Map<String, dynamic>.from(m['render_config'] as Map)
      : <String, dynamic>{};
  final rt = m['tool_runtime'] is Map
      ? Map<String, dynamic>.from(m['tool_runtime'] as Map)
      : <String, dynamic>{};
  final ms = m['memory_spaces'];
  final spaces = ms is Map ? parseMapList(ms['spaces']) : parseMapList(ms);
  return <String, dynamic>{
    'ok': m['ok'] == true,
    'transformers': parseRuleList(m['transformers']),
    'render_config': rc,
    'tool_runtime': rt,
    'memory_spaces': spaces,
  };
}

/// 本地预览：按规则顺序演示简化处理（trim / strip_think / regex / template /
/// doc_to_prompt）。**如实说明：这仅是本地演示，不等同后端执行结果**。
/// 禁用的规则（enabled==false）跳过；非法正则跳过该条且不抛异常。
String applyLocalPreview(String input, List<Map<String, dynamic>> rules) {
  var text = input;
  for (final rule in rules) {
    if (rule['enabled'] == false) continue;
    final type = (rule['type'] ?? '').toString();
    switch (type) {
      case 'trim':
        text = text.trim();
      case 'strip_think':
        text = text.replaceAll(
            RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '');
      case 'regex':
        final pattern = (rule['pattern'] ?? '').toString();
        if (pattern.isEmpty) break;
        try {
          final flags = (rule['flags'] ?? '').toString();
          final re = RegExp(
            pattern,
            caseSensitive: !flags.contains('i'),
            dotAll: flags.contains('s'),
            multiLine: flags.contains('m'),
          );
          final repl = (rule['replacement'] ?? '').toString();
          text = text.replaceAllMapped(re, (_) => repl);
        } catch (_) {
          // 非法正则：本地预览跳过该条，绝不伪造结果。
        }
      case 'template':
        final vars = (rule['vars'] ?? '').toString();
        for (final pair in vars.split(',')) {
          final idx = pair.indexOf('=');
          if (idx <= 0) continue;
          final k = pair.substring(0, idx).trim();
          final v = pair.substring(idx + 1).trim();
          if (k.isEmpty) continue;
          text = text.replaceAll('{{$k}}', v);
        }
      case 'doc_to_prompt':
        final docs = (rule['documents'] ?? '').toString().trim();
        if (docs.isNotEmpty) text = '$docs\n\n$text';
      default:
        break;
    }
  }
  return text;
}

/// 把后端返回的可能为 List / Map / 标量的值转为可展示文本（纯函数）。
String displayValue(Object? v) {
  if (v == null) return '';
  if (v is List) {
    return v.map(displayValue).where((s) => s.isNotEmpty).join('\n');
  }
  if (v is Map) {
    return v.entries
        .map((e) => '${e.key}: ${displayValue(e.value)}')
        .join('\n');
  }
  return v.toString();
}

/// 单条 Transformer 规则的可编辑模型：用独立控制器，排序/增删时文本随规则走。
class _Rule {
  _Rule({this.type = 'trim', this.enabled = true});

  String type;
  bool enabled;
  final TextEditingController pattern = TextEditingController();
  final TextEditingController replacement = TextEditingController();
  final TextEditingController flags = TextEditingController();
  final TextEditingController vars = TextEditingController();
  final TextEditingController documents = TextEditingController();

  static _Rule fromMap(Map<String, dynamic> m) {
    final r = _Rule(
      type: (m['type'] ?? 'trim').toString(),
      enabled: m['enabled'] != false,
    );
    r.pattern.text = (m['pattern'] ?? '').toString();
    r.replacement.text = (m['replacement'] ?? '').toString();
    r.flags.text = (m['flags'] ?? '').toString();
    r.vars.text = (m['vars'] ?? '').toString();
    r.documents.text = (m['documents'] ?? '').toString();
    return r;
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
        'type': type,
        'enabled': enabled,
        'pattern': pattern.text,
        'replacement': replacement.text,
        'flags': flags.text,
        'vars': vars.text,
        'documents': documents.text,
      };

  void dispose() {
    pattern.dispose();
    replacement.dispose();
    flags.dispose();
    vars.dispose();
    documents.dispose();
  }
}

class AdvancedScreen extends StatefulWidget {
  const AdvancedScreen({super.key});

  @override
  State<AdvancedScreen> createState() => _AdvancedScreenState();
}

class _AdvancedScreenState extends State<AdvancedScreen> {
  final AgnApi _api = AgnApi.instance;

  static const List<String> _ruleTypes = <String>[
    'regex',
    'template',
    'doc_to_prompt',
    'strip_think',
    'trim',
  ];
  static const List<String> _assistKinds = <String>[
    'chart',
    'calendar',
    'ask_user',
    'share',
    'template',
    'git',
    'time',
    'mode',
  ];

  bool _loading = true;
  String? _error;

  // ① Transformer
  List<_Rule> _rules = <_Rule>[];
  String _previewInput = '';
  String _previewOutput = '';

  // ② 渲染配置
  bool _stripThink = false;
  bool _templateVars = false;
  bool _trimOutput = false;
  String _renderMaxChars = '0';

  // ③ 工具运行时
  String _runtimePre = '';
  String _runtimePost = '';
  String _runtimeSandbox = '';
  Map<String, dynamic> _perToolPolicy = <String, dynamic>{};

  // ④ 统计与后台任务
  List<Map<String, dynamic>> _stats = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> _tasks = <Map<String, dynamic>>[];
  String _taskName = '';

  // ⑤ 深度搜索与记忆
  List<Map<String, dynamic>> _spaces = <Map<String, dynamic>>[];
  String _spaceName = '';
  String _researchQuery = '';
  String _researchQueries = '';
  String _researchHits = '';
  String _researchCitations = '';
  String _memoryResult = '';
  String _chunkSize = '512';

  // ⑥ 辅助工具
  String _assistKind = 'chart';
  String _assistParam = '';
  String _assistSecret = '';
  String _assistResult = '';

  /// 本页文案解析：advanced_* 语义键 → 当前语言文案（回退 en → zh → key）。
  /// 用 advancedTr(key, AgnStrings.locale) 自建查表，不污染全局字典。
  String tr(String key) => advancedTr(key, AgnStrings.locale);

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
  }

  @override
  void dispose() {
    for (final r in _rules) {
      r.dispose();
    }
    super.dispose();
  }

  // ===================== 数据加载 =====================
  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // 并发拉取聚合配置 / 工具统计 / 后台任务 / 记忆空间；任一失败即报错。
      final r = await Future.wait<dynamic>(<Future<dynamic>>[
        _api.getAdvancedConfig(),
        _api.getToolStats(),
        _api.getBackgroundTasks(),
        _api.getMemorySpaces(),
      ]);
      final config = normalizeAdvancedConfig(r[0]);
      final statsMap = r[1] is Map
          ? Map<String, dynamic>.from(r[1] as Map)
          : <String, dynamic>{};
      final spacesMap = r[3] is Map
          ? Map<String, dynamic>.from(r[3] as Map)
          : <String, dynamic>{};
      final stats = parseMapList(statsMap['stats']);
      final tasks = parseMapList(r[2]);
      final spaces = parseMapList(spacesMap['spaces']);
      if (!mounted) return;
      setState(() {
        _applyData(config, stats, tasks, spaces);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _applyData(
    Map<String, dynamic> config,
    List<Map<String, dynamic>> stats,
    List<Map<String, dynamic>> tasks,
    List<Map<String, dynamic>> spaces,
  ) {
    for (final r in _rules) {
      r.dispose();
    }
    _rules = (config['transformers'] as List)
        .map((m) => _Rule.fromMap(Map<String, dynamic>.from(m as Map)))
        .toList();

    final rc = config['render_config'] as Map<String, dynamic>;
    _stripThink = _asBool(rc['strip_think']);
    _templateVars = _asBool(rc['template_vars']);
    _trimOutput = _asBool(rc['trim']);
    _renderMaxChars = (rc['max_chars'] ?? '0').toString();

    final rt = config['tool_runtime'] as Map<String, dynamic>;
    _runtimePre = _joinLines(rt['pre_hooks'] ?? rt['pre_hook']);
    _runtimePost = _joinLines(rt['post_hooks'] ?? rt['post_hook']);
    _runtimeSandbox =
        _joinLines(rt['sandbox_paths'] ?? rt['allowed_paths']);
    _perToolPolicy = rt['per_tool'] is Map
        ? Map<String, dynamic>.from(rt['per_tool'] as Map)
        : <String, dynamic>{};

    _stats = stats;
    _tasks = tasks;
    _spaces = spaces;
    _previewOutput = '';
    _researchQueries = '';
    _researchHits = '';
    _researchCitations = '';
    _memoryResult = '';
    _assistResult = '';
  }

  // ===================== 通用小工具 =====================
  bool _asBool(Object? v) =>
      v == true || v == 'true' || v == 1 || v == '1';

  String _joinLines(Object? v) {
    if (v is List) {
      return v.map((e) => e.toString()).where((s) => s.isNotEmpty).join('\n');
    }
    return (v ?? '').toString();
  }

  List<String> _splitLines(String s) => s
      .split('\n')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  void _snack(String msg) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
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
          child: Text(tr('advanced_empty'),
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
              Text(tr('advanced_error'),
                  style: TextStyle(fontSize: 14, color: AgC.errText)),
              const SizedBox(height: 8),
              Text(_error ?? '',
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AgC.textSecondary)),
              const SizedBox(height: 16),
              _btn(tr('advanced_retry'), _load),
            ],
          ),
        ),
      );

  // ===================== 框架 =====================
  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 6,
      child: Scaffold(
        backgroundColor: AgC.bg,
        appBar: AppBar(
          backgroundColor: AgC.bg,
          elevation: 0,
          iconTheme: IconThemeData(color: AgC.textPrimary),
          title: Text(tr('advanced_title'),
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AgC.textPrimary)),
          actions: [
            IconButton(
              tooltip: tr('advanced_retry'),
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
              Tab(text: tr('advanced_tab_transformer')),
              Tab(text: tr('advanced_tab_render')),
              Tab(text: tr('advanced_tab_runtime')),
              Tab(text: tr('advanced_tab_stats')),
              Tab(text: tr('advanced_tab_research')),
              Tab(text: tr('advanced_tab_assist')),
            ],
          ),
        ),
        body: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text(tr('advanced_loading'),
                style: TextStyle(fontSize: 12, color: AgC.textSecondary)),
          ],
        ),
      );
    }
    if (_error != null) return _errorView();
    return TabBarView(
      children: <Widget>[
        _buildTransformerTab(),
        _buildRenderTab(),
        _buildRuntimeTab(),
        _buildStatsTab(),
        _buildResearchTab(),
        _buildAssistTab(),
      ],
    );
  }

  // ===================== ① Transformer =====================
  Widget _ruleField(String label, TextEditingController c) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: TextField(
          controller: c,
          style: _fieldStyle,
          decoration: _dec(label),
        ),
      );

  void _moveRule(int i, int d) {
    setState(() {
      final r = _rules.removeAt(i);
      _rules.insert(i + d, r);
    });
  }

  Widget _ruleCard(int i) {
    final r = _rules[i];
    return Card(
      key: ObjectKey(r),
      color: AgC.card,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: DropdownButton<String>(
                    value: _ruleTypes.contains(r.type) ? r.type : 'trim',
                    isExpanded: true,
                    style: _fieldStyle,
                    items: _ruleTypes
                        .map((t) => DropdownMenuItem<String>(
                            value: t, child: Text(t)))
                        .toList(),
                    onChanged: (v) {
                      setState(() {
                        r.type = v ?? 'trim';
                      });
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Text(tr('advanced_enable'),
                    style: TextStyle(
                        fontSize: 11, color: AgC.textSecondary)),
                Checkbox(
                  value: r.enabled,
                  onChanged: (v) {
                    setState(() {
                      r.enabled = v ?? false;
                    });
                  },
                ),
                IconButton(
                  tooltip: tr('advanced_delete'),
                  icon: Icon(Icons.delete_outline,
                      size: 18, color: AgC.errText),
                  onPressed: () {
                    setState(() {
                      _rules.removeAt(i).dispose();
                    });
                  },
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_upward, size: 16),
                  onPressed: i == 0 ? null : () => _moveRule(i, -1),
                ),
                IconButton(
                  icon: const Icon(Icons.arrow_downward, size: 16),
                  onPressed: i == _rules.length - 1
                      ? null
                      : () => _moveRule(i, 1),
                ),
              ],
            ),
            if (r.type == 'regex') ...<Widget>[
              _ruleField(tr('advanced_rule_pattern'), r.pattern),
              _ruleField(tr('advanced_rule_replacement'), r.replacement),
              _ruleField(tr('advanced_rule_flags'), r.flags),
            ],
            if (r.type == 'template')
              _ruleField(tr('advanced_rule_vars'), r.vars),
            if (r.type == 'doc_to_prompt')
              _ruleField(tr('advanced_rule_documents'), r.documents),
          ],
        ),
      ),
    );
  }

  Widget _buildTransformerTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          // 如实标注：本地预览不等同后端执行结果。
          _note(tr('advanced_preview_note')),
          for (var i = 0; i < _rules.length; i++) _ruleCard(i),
          if (_rules.isEmpty) _empty(),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _btn(tr('advanced_add'), () {
                  setState(() {
                    _rules.add(_Rule());
                  });
                }),
              ),
              const SizedBox(width: 8),
              Expanded(child: _btn(tr('advanced_save'), _saveTransformers)),
              const SizedBox(width: 8),
              Expanded(child: _btn(tr('advanced_preview'), _doPreview)),
            ],
          ),
          const Divider(),
          _section(tr('advanced_rule_input')),
          TextFormField(
            initialValue: _previewInput,
            style: _fieldStyle,
            decoration: _dec(tr('advanced_rule_input')),
            maxLines: 3,
            onChanged: (v) {
              _previewInput = v;
            },
          ),
          const SizedBox(height: 8),
          _section(tr('advanced_rule_output')),
          Card(
            color: AgC.card,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_previewOutput.isEmpty ? '-' : _previewOutput,
                  style: TextStyle(fontSize: 12, color: AgC.textPrimary)),
            ),
          ),
        ],
      );

  void _doPreview() {
    final out = applyLocalPreview(
        _previewInput, _rules.map((r) => r.toMap()).toList());
    setState(() {
      _previewOutput = out;
    });
  }

  Future<void> _saveTransformers() async {
    final body = <String, dynamic>{
      'rules': _rules.map((r) => r.toMap()).toList(),
    };
    try {
      await _api.setTransformers(body);
      if (!mounted) return;
      _snack(tr('advanced_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('advanced_failed')}: $e');
    }
  }

  // ===================== ② 渲染配置 =====================
  Widget _buildRenderTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('advanced_render_strip_think'), style: _fieldStyle),
            value: _stripThink,
            onChanged: (v) {
              setState(() {
                _stripThink = v;
              });
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title:
                Text(tr('advanced_render_template_vars'), style: _fieldStyle),
            value: _templateVars,
            onChanged: (v) {
              setState(() {
                _templateVars = v;
              });
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('advanced_render_trim'), style: _fieldStyle),
            value: _trimOutput,
            onChanged: (v) {
              setState(() {
                _trimOutput = v;
              });
            },
          ),
          TextFormField(
            initialValue: _renderMaxChars,
            style: _fieldStyle,
            decoration: _dec(tr('advanced_render_max_chars')),
            keyboardType: TextInputType.number,
            onChanged: (v) {
              _renderMaxChars = v;
            },
          ),
          const SizedBox(height: 12),
          _btn(tr('advanced_save'), _saveRenderConfig),
        ],
      );

  Future<void> _saveRenderConfig() async {
    final body = <String, dynamic>{
      'strip_think': _stripThink,
      'template_vars': _templateVars,
      'trim': _trimOutput,
      'max_chars': int.tryParse(_renderMaxChars) ?? 0,
    };
    try {
      await _api.setRenderConfig(body);
      if (!mounted) return;
      _snack(tr('advanced_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('advanced_failed')}: $e');
    }
  }

  // ===================== ③ 工具运行时 =====================
  Widget _buildRuntimeTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          TextFormField(
            initialValue: _runtimePre,
            style: _fieldStyle,
            decoration: _dec(tr('advanced_runtime_pre_hook')),
            maxLines: 3,
            onChanged: (v) {
              _runtimePre = v;
            },
          ),
          const SizedBox(height: 8),
          TextFormField(
            initialValue: _runtimePost,
            style: _fieldStyle,
            decoration: _dec(tr('advanced_runtime_post_hook')),
            maxLines: 3,
            onChanged: (v) {
              _runtimePost = v;
            },
          ),
          const SizedBox(height: 8),
          TextFormField(
            initialValue: _runtimeSandbox,
            style: _fieldStyle,
            decoration: _dec(tr('advanced_runtime_sandbox')),
            maxLines: 3,
            onChanged: (v) {
              _runtimeSandbox = v;
            },
          ),
          const SizedBox(height: 12),
          _btn(tr('advanced_save'), _saveToolRuntime),
          const Divider(),
          // 逐工具策略预览：只读展示后端 per_tool 配置，不在此伪造策略。
          Row(
            children: [
              Expanded(
                child: Text(tr('advanced_stats_tool'),
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AgC.textSecondary)),
              ),
              Text(tr('advanced_enable'),
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AgC.textSecondary)),
            ],
          ),
          if (_perToolPolicy.isEmpty) _empty(),
          for (final e in _perToolPolicy.entries)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(e.key,
                        style: TextStyle(
                            fontSize: 12, color: AgC.textPrimary)),
                  ),
                  Text(e.value.toString(),
                      style: TextStyle(
                          fontSize: 12, color: AgC.textSecondary)),
                ],
              ),
            ),
        ],
      );

  Future<void> _saveToolRuntime() async {
    final body = <String, dynamic>{
      'pre_hooks': _splitLines(_runtimePre),
      'post_hooks': _splitLines(_runtimePost),
      'sandbox_paths': _splitLines(_runtimeSandbox),
    };
    try {
      await _api.setToolRuntime(body);
      if (!mounted) return;
      _snack(tr('advanced_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('advanced_failed')}: $e');
    }
  }

  // ===================== ④ 统计与后台任务 =====================
  Widget _statsHeader() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(
                child: _tiny(tr('advanced_stats_tool'))),
            Expanded(child: _tiny(tr('advanced_stats_calls'))),
            Expanded(child: _tiny(tr('advanced_stats_success'))),
            Expanded(child: _tiny(tr('advanced_stats_latency'))),
          ],
        ),
      );

  Widget _tiny(String s) => Text(s,
      style: TextStyle(
          fontSize: 11, fontWeight: FontWeight.w600, color: AgC.textSecondary));

  Widget _statRow(Map<String, dynamic> s) {
    final tool = (s['tool'] ?? s['name'] ?? '').toString();
    final calls = (s['calls'] ?? s['count'] ?? '').toString();
    final success = (s['success_rate'] ?? s['success'] ?? '').toString();
    final latency = (s['avg_latency'] ?? s['latency'] ?? s['avg_ms'] ?? '')
        .toString();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
              child: Text(tool.isEmpty ? '-' : tool,
                  style: TextStyle(fontSize: 12, color: AgC.textPrimary))),
          Expanded(
              child: Text(calls.isEmpty ? '-' : calls,
                  style: TextStyle(fontSize: 12, color: AgC.textPrimary))),
          Expanded(
              child: Text(success.isEmpty ? '-' : success,
                  style: TextStyle(fontSize: 12, color: AgC.textPrimary))),
          Expanded(
              child: Text(latency.isEmpty ? '-' : latency,
                  style: TextStyle(fontSize: 12, color: AgC.textPrimary))),
        ],
      ),
    );
  }

  Widget _taskTile(Map<String, dynamic> t) {
    final id = (t['id'] ?? '').toString();
    final name = (t['name'] ?? t['title'] ?? '').toString();
    final status = (t['status'] ?? '').toString();
    return Card(
      color: AgC.card,
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        dense: true,
        title: Text(name.isEmpty ? '-' : name,
            style: TextStyle(fontSize: 12, color: AgC.textPrimary)),
        subtitle: Text(status.isEmpty ? '-' : status,
            style: TextStyle(fontSize: 11, color: AgC.textSecondary)),
        trailing: IconButton(
          tooltip: tr('advanced_delete'),
          icon: Icon(Icons.delete_outline, color: AgC.errText),
          onPressed: () {
            _deleteTask(id);
          },
        ),
      ),
    );
  }

  Widget _buildStatsTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _section(tr('advanced_tab_stats')),
          _statsHeader(),
          if (_stats.isEmpty) _empty(),
          for (final s in _stats) _statRow(s),
          const Divider(),
          _section(tr('advanced_tasks_title')),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  initialValue: _taskName,
                  style: _fieldStyle,
                  decoration: _dec(tr('advanced_task_name')),
                  onChanged: (v) {
                    _taskName = v;
                  },
                ),
              ),
              const SizedBox(width: 8),
              _btn(tr('advanced_add'), _addTask),
            ],
          ),
          if (_tasks.isEmpty) _empty(),
          for (final t in _tasks) _taskTile(t),
        ],
      );

  Future<void> _reloadTasks() async {
    final t = await _api.getBackgroundTasks();
    if (!mounted) return;
    setState(() {
      _tasks = parseMapList(t);
    });
  }

  Future<void> _addTask() async {
    final name = _taskName.trim();
    if (name.isEmpty) return;
    try {
      await _api.addBackgroundTask(<String, dynamic>{'name': name});
      await _reloadTasks();
      if (!mounted) return;
      _snack(tr('advanced_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('advanced_failed')}: $e');
    }
  }

  Future<void> _deleteTask(String id) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AgC.card,
        title: Text(tr('advanced_confirm_delete'),
            style: TextStyle(fontSize: 15, color: AgC.textPrimary)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('advanced_cancel'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('advanced_delete'))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _api.deleteBackgroundTask(id);
      await _reloadTasks();
      if (!mounted) return;
      _snack(tr('advanced_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('advanced_failed')}: $e');
    }
  }

  // ===================== ⑤ 深度搜索与记忆 =====================
  Widget _resultBlock(String title, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AgC.textSecondary)),
            const SizedBox(height: 4),
            Card(
              color: AgC.card,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Text(value.isEmpty ? '-' : value,
                    style:
                        TextStyle(fontSize: 12, color: AgC.textPrimary)),
              ),
            ),
          ],
        ),
      );

  Widget _buildResearchTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          TextFormField(
            initialValue: _researchQuery,
            style: _fieldStyle,
            decoration: _dec(tr('advanced_research_query')),
            onChanged: (v) {
              _researchQuery = v;
            },
          ),
          const SizedBox(height: 8),
          _btn(tr('advanced_research_run'), _doResearch),
          const SizedBox(height: 12),
          _resultBlock(tr('advanced_research_query'), _researchQueries),
          _resultBlock(tr('advanced_research_hits'), _researchHits),
          _resultBlock(tr('advanced_research_citations'), _researchCitations),
          const Divider(),
          _section(tr('advanced_memory_spaces')),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  initialValue: _spaceName,
                  style: _fieldStyle,
                  decoration: _dec(tr('advanced_task_name')),
                  onChanged: (v) {
                    _spaceName = v;
                  },
                ),
              ),
              const SizedBox(width: 8),
              _btn(tr('advanced_add'), () {
                final name = _spaceName.trim();
                if (name.isEmpty) return;
                setState(() {
                  _spaces = <Map<String, dynamic>>[
                    ..._spaces,
                    <String, dynamic>{'name': name},
                  ];
                  _spaceName = '';
                });
              }),
            ],
          ),
          if (_spaces.isEmpty) _empty(),
          for (final s in _spaces)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Text(
                (s['name'] ?? s['id'] ?? '').toString(),
                style: TextStyle(fontSize: 12, color: AgC.textPrimary),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: _btn(tr('advanced_save'), _saveSpaces)),
              const SizedBox(width: 8),
              Expanded(
                  child: _btn(
                      tr('advanced_memory_consolidate'), _consolidate)),
            ],
          ),
          const SizedBox(height: 8),
          _section(tr('advanced_memory_result')),
          Card(
            color: AgC.card,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_memoryResult.isEmpty ? '-' : _memoryResult,
                  style: TextStyle(fontSize: 12, color: AgC.textPrimary)),
            ),
          ),
          const Divider(),
          // 如实标注：文档分块参数仅作配置输入，是否生效取决于后端实现。
          _note(tr('advanced_chunk_note')),
          TextFormField(
            initialValue: _chunkSize,
            style: _fieldStyle,
            decoration: _dec(tr('advanced_chunk_size')),
            keyboardType: TextInputType.number,
            onChanged: (v) {
              _chunkSize = v;
            },
          ),
        ],
      );

  Future<void> _doResearch() async {
    final q = _researchQuery.trim();
    if (q.isEmpty) return;
    try {
      final r = await _api.runDeepResearch(<String, dynamic>{'query': q});
      if (!mounted) return;
      setState(() {
        _researchQueries = displayValue(r['queries']);
        _researchHits = displayValue(r['hits']);
        _researchCitations = (r['citations'] ?? '').toString();
      });
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('advanced_failed')}: $e');
    }
  }

  Future<void> _saveSpaces() async {
    try {
      await _api.setMemorySpaces(<String, dynamic>{'spaces': _spaces});
      if (!mounted) return;
      _snack(tr('advanced_saved'));
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('advanced_failed')}: $e');
    }
  }

  Future<void> _consolidate() async {
    try {
      final r = await _api.consolidateMemories(<String, dynamic>{
        'chunk_size': int.tryParse(_chunkSize) ?? 512,
      });
      if (!mounted) return;
      setState(() {
        _memoryResult = displayValue(r['memories']);
      });
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('advanced_failed')}: $e');
    }
  }

  // ===================== ⑥ 辅助工具 =====================
  Widget _buildAssistTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Row(
            children: [
              Text(tr('advanced_assist_kind'),
                  style:
                      TextStyle(fontSize: 12, color: AgC.textSecondary)),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButton<String>(
                  value: _assistKinds.contains(_assistKind)
                      ? _assistKind
                      : 'chart',
                  isExpanded: true,
                  style: _fieldStyle,
                  items: _assistKinds
                      .map((k) => DropdownMenuItem<String>(
                          value: k, child: Text(k)))
                      .toList(),
                  onChanged: (v) {
                    setState(() {
                      _assistKind = v ?? 'chart';
                    });
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextFormField(
            initialValue: _assistParam,
            style: _fieldStyle,
            decoration: _dec(tr('advanced_assist_param')),
            onChanged: (v) {
              _assistParam = v;
            },
          ),
          const SizedBox(height: 8),
          // 如实标注：密钥存后端本机配置，非密码学安全存储。
          _note(tr('advanced_credential_note')),
          TextFormField(
            initialValue: _assistSecret,
            obscureText: true,
            style: _fieldStyle,
            decoration: _dec(tr('advanced_assist_secret')),
            onChanged: (v) {
              _assistSecret = v;
            },
          ),
          // AskUser 卡：纯本地卡片，不会自动发给模型。
          if (_assistKind == 'ask_user') _note(tr('advanced_askuser_note')),
          // 配置分享：后端配置含密钥，导出前请自行检查。
          if (_assistKind == 'share') _note(tr('advanced_share_note')),
          const SizedBox(height: 12),
          _btn(tr('advanced_assist_run'), _runAssist),
          const SizedBox(height: 12),
          _section(tr('advanced_assist_result')),
          Card(
            color: AgC.card,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_assistResult.isEmpty ? '-' : _assistResult,
                  style: TextStyle(fontSize: 12, color: AgC.textPrimary)),
            ),
          ),
          // v1.4.28 P2-10：把辅助工具结果用后端 Rust QR 引擎生成真实二维码。
          // 注入 getter 走 /api/qr/matrix；接口不可用/无网络时组件如实降级为文本，
          // 绝不伪造二维码图片。敏感值先经 sanitizeShareText 过滤。
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              icon: const Icon(Icons.qr_code_2, size: 16),
              label: const Text('二维码分享'),
              onPressed: _assistResult.isEmpty
                  ? null
                  : () => showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => QrShareSheet(
                          text: _assistResult,
                          getter: (String path) async {
                            final d = await _api.httpRaw('GET', path);
                            return d is Map<String, dynamic>
                                ? d
                                : <String, dynamic>{'ok': false};
                          },
                        ),
                      ),
            ),
          ),
        ],
      );

  Future<void> _runAssist() async {
    try {
      final r = await _api.runAssist(<String, dynamic>{
        'kind': _assistKind,
        'param': _assistParam,
        'secret': _assistSecret,
      });
      if (!mounted) return;
      setState(() {
        final kind = (r['kind'] ?? _assistKind).toString();
        _assistResult = '${tr('advanced_assist_kind')}: $kind\n'
            '${displayValue(r['result'])}';
      });
    } catch (e) {
      if (!mounted) return;
      _snack('${tr('advanced_failed')}: $e');
    }
  }
}

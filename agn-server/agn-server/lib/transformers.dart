/// v1.4.26 §3-A2#23#24 纯函数层：提示词 transformer 链 + 渲染配置开关。
/// 纯 dart:core、零业务依赖、不 import 任何业务文件，便于独立测试与接线。
///
/// 规则以 `Map<String, dynamic>` 描述，`type` 决定行为，`enabled == false` 跳过：
///  * think_tag          : 剥离 <think>…</think> 块并压缩多余空行
///  * regex              : pattern / replacement / flags(i/m)，非法正则跳过
///  * template           : 解析文本内 {{key}}；可选 vars 覆盖 ctx 变量
///  * time_reminder      : 文本末尾追加时间提醒
///  * workspace_reminder : 工作区非空时末尾追加工作区提醒
///  * doc_to_prompt      : documents(List) 前置为【文档 N】块
///  * trim               : 去首尾空白
///  * collapse_blank     : 连续 3+ 换行压成 2 个换行
library;

/// 变换上下文：时间 / 工作区 / 角色 / 自定义变量。
///
/// 注：`DateTime` 无 const 构造，无法同时作为存储字段又支持 const 缺省当前时间，
/// 故 [now] 以只读 getter 提供；对调用方仍是「非空 DateTime 的 ctx.now」。
class TransformContext {
  final DateTime? _nowOverride;
  final String workspaceDir;
  final String userName;
  final String charName;
  // v3 审计不完整#22（第六十七批）：RikkaHub 占位符变量全集 12 个。
  // 设备/模型/用户信息字段——未注入时如实空串（模板渲染为空，不伪造）。
  final String deviceId;
  final String deviceModel;
  final String systemVersion;
  final String locale;
  final String timezone;
  final String batteryLevel;
  final String modelId;
  final String modelName;
  final String nickname;
  final Map<String, String> vars;
  const TransformContext({
    DateTime? now,
    this.workspaceDir = '',
    this.userName = 'user',
    this.charName = 'assistant',
    this.deviceId = '',
    this.deviceModel = '',
    this.systemVersion = '',
    this.locale = '',
    this.timezone = '',
    this.batteryLevel = '',
    this.modelId = '',
    this.modelName = '',
    this.nickname = '',
    this.vars = const <String, String>{},
  }) : _nowOverride = now;
  /// 变换参考时间；未注入时取系统本地当前时间。
  DateTime get now => _nowOverride ?? DateTime.now();
}

// ───────────────────────── 时间 / 模板辅助 ─────────────────────────

const List<String> _kWeekdayCn = <String>['一', '二', '三', '四', '五', '六', '日'];

/// 内置模板变量名；单独调用 resolveTemplateVars 且 vars 未提供时按空串处理。
/// v3 审计不完整#22（第六十七批）：扩到 RikkaHub 12 变量全集——
/// cur_date/model_id/model_name/locale/timezone/system_version/device_info/
/// battery_level/nickname/char/user + 既有 date/time/weekday/user/char。
const Set<String> _kBuiltinKeys = <String>{
  'date',
  'time',
  'weekday',
  'user',
  'char',
  'cur_date',
  'model_id',
  'model_name',
  'locale',
  'timezone',
  'system_version',
  'device_info',
  'battery_level',
  'nickname',
};

final RegExp _kTplVar = RegExp(r'\{\{\s*([A-Za-z0-9_]+)\s*\}\}');
final RegExp _kThinkTag =
    RegExp(r'<think>(.*?)</think>', caseSensitive: false, dotAll: true);
final RegExp _kMultiBlank = RegExp(r'(?:\r?\n){3,}');

String _two(int n) => n.toString().padLeft(2, '0');

String _date(DateTime t) =>
    '${t.year.toString().padLeft(4, '0')}-${_two(t.month)}-${_two(t.day)}';

String _time(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';

String _weekday(DateTime t) => '周${_kWeekdayCn[t.weekday - 1]}';

/// 内置变量由 ctx 提供（自定义 vars 在调用处覆盖）。
Map<String, String> _builtinVars(TransformContext ctx) {
  final t = ctx.now; // 单条链内只读一次，避免跨毫秒不一致
  // v3 审计不完整#22（第六十七批）：RikkaHub 12 变量全集。device_info 为
  // 组合视图（品牌 型号 · 系统版本）；未注入字段如实空串。
  return <String, String>{
    'date': _date(t),
    'time': _time(t),
    'weekday': _weekday(t),
    'user': ctx.userName,
    'char': ctx.charName,
    'cur_date': '${_date(t)} ${_time(t)}',
    'model_id': ctx.modelId,
    'model_name': ctx.modelName,
    'locale': ctx.locale,
    'timezone': ctx.timezone,
    'system_version': ctx.systemVersion,
    'device_info': (ctx.deviceModel.isEmpty && ctx.systemVersion.isEmpty)
        ? ''
        : '${ctx.deviceId.isEmpty ? '' : '${ctx.deviceId} '}${ctx.deviceModel}${ctx.systemVersion.isEmpty ? '' : ' · ${ctx.systemVersion}'}'
            .trim(),
    'battery_level': ctx.batteryLevel,
    'nickname': ctx.nickname,
  };
}

// ───────────────────────── 导出：transformer 链 ─────────────────────────

/// 内置规则链：think_tag → time_reminder → workspace_reminder → trim，全部启用。
List<Map<String, dynamic>> defaultTransformers() => <Map<String, dynamic>>[
      <String, dynamic>{'type': 'think_tag', 'enabled': true},
      <String, dynamic>{'type': 'time_reminder', 'enabled': true},
      <String, dynamic>{'type': 'workspace_reminder', 'enabled': true},
      <String, dynamic>{'type': 'trim', 'enabled': true},
    ];

/// 顺序应用规则；非法正则 / 未知 type / 单条异常均跳过，不抛。
String applyTransformers(String text, List<Map<String, dynamic>> rules,
    {TransformContext? ctx}) {
  final c = ctx ?? const TransformContext();
  var out = text;
  for (final rule in rules) {
    try {
      if (rule['enabled'] == false) continue;
      final type = rule['type'];
      if (type is! String) continue;
      switch (type) {
        case 'think_tag':
          out = stripThinkTags(out);
          break;
        case 'regex':
          out = _applyRegex(out, rule);
          break;
        case 'template':
          out = _applyTemplate(out, rule, c);
          break;
        case 'time_reminder':
          out = _appendTime(out, c);
          break;
        case 'workspace_reminder':
          out = _appendWorkspace(out, c);
          break;
        case 'doc_to_prompt':
          out = _prependDocs(out, rule);
          break;
        case 'trim':
          out = out.trim();
          break;
        case 'collapse_blank':
          out = _collapseBlank(out);
          break;
        default:
          break; // 未知 type 跳过
      }
    } catch (_) {
      continue; // 单条规则异常不影响整条链
    }
  }
  return out;
}

String _applyRegex(String text, Map<String, dynamic> rule) {
  final pattern = (rule['pattern'] ?? '').toString();
  if (pattern.isEmpty) return text;
  final flags = (rule['flags'] ?? '').toString();
  final repl = (rule['replacement'] ?? '').toString();
  final re = RegExp(pattern,
      caseSensitive: !flags.contains('i'), multiLine: flags.contains('m'));
  final dollar = String.fromCharCode(36); // '$'，避免与字符串插值混淆
  return text.replaceAllMapped(re, (m) {
    var s = repl;
    for (var i = 1; i <= 9 && i <= m.groupCount; i++) {
      s = s.replaceAll('$dollar$i', m.group(i) ?? '');
    }
    return s;
  });
}

String _applyTemplate(
    String text, Map<String, dynamic> rule, TransformContext ctx) {
  final merged = <String, String>{..._builtinVars(ctx), ...ctx.vars};
  final extra = rule['vars'];
  if (extra is Map) {
    extra.forEach((k, v) {
      if (k != null) merged[k.toString()] = v?.toString() ?? '';
    });
  }
  return resolveTemplateVars(text, merged);
}

String _appendTime(String text, TransformContext ctx) {
  final t = ctx.now;
  return '$text\n\n【时间】${_date(t)} ${_time(t)}（${_weekday(t)}）';
}

String _appendWorkspace(String text, TransformContext ctx) {
  final dir = ctx.workspaceDir;
  if (dir.isEmpty) return text;
  return '$text\n\n【工作区】当前工作区：$dir';
}

String _prependDocs(String text, Map<String, dynamic> rule) {
  final docs = rule['documents'];
  if (docs is! List || docs.isEmpty) return text;
  final buf = StringBuffer();
  var n = 1;
  for (final d in docs) {
    if (buf.isNotEmpty) buf.write('\n\n');
    buf.write('【文档 ${n++}】\n${d?.toString() ?? ''}');
  }
  final block = buf.toString();
  return text.isEmpty ? block : '$block\n\n$text';
}

String _collapseBlank(String text) => text.replaceAll(_kMultiBlank, '\n\n');

/// 替换 {{key}}：vars 优先；内置变量缺省空串；未知 key 保留原串。
String resolveTemplateVars(String tpl, Map<String, String> vars) =>
    tpl.replaceAllMapped(_kTplVar, (m) {
      final key = m.group(1)!;
      if (vars.containsKey(key)) return vars[key] ?? '';
      if (_kBuiltinKeys.contains(key)) return '';
      return m.group(0)!;
    });

/// 抽取 <think>…</think> 内容（大小写不敏感、支持多行），返回列表。
List<String> extractThinkTags(String text) =>
    _kThinkTag.allMatches(text).map((m) => m.group(1) ?? '').toList();

/// 去掉 <think> 块及其标签，并压缩多余空行。
String stripThinkTags(String text) =>
    _collapseBlank(text.replaceAll(_kThinkTag, '')).trim();

// ───────────────────────── 导出：渲染配置 ─────────────────────────

/// 默认渲染配置。
Map<String, dynamic> defaultRenderConfig() => <String, dynamic>{
      'mermaid': true,
      'code_line_numbers': true,
      'collapsible_code': false,
      'quote_highlight': true,
      'latex': true,
      'think_expand_lines': 5,
      'font_scale': 1.0,
    };

bool _asBool(dynamic v, bool fallback) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    switch (v.toLowerCase().trim()) {
      case 'true':
      case '1':
      case 'yes':
      case 'on':
        return true;
      case 'false':
      case '0':
      case 'no':
      case 'off':
        return false;
    }
  }
  return fallback;
}

int _asInt(dynamic v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.isFinite ? v.round() : fallback;
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

double _asDouble(dynamic v, double fallback) {
  final d = v is num
      ? v.toDouble()
      : (v is String ? double.tryParse(v.trim()) ?? fallback : fallback);
  return d.isFinite ? d : fallback;
}

/// 容错合并：raw 非 Map → 全默认；未知键忽略；font_scale clamp 0.8..1.6；
/// think_expand_lines clamp 0..20；bool 接受 'false'/0/false 等。
Map<String, dynamic> normalizeRenderConfig(dynamic raw) {
  final cfg = defaultRenderConfig();
  if (raw is! Map) return cfg;
  for (final key in cfg.keys.toList()) {
    if (!raw.containsKey(key)) continue;
    final v = raw[key];
    if (key == 'font_scale') {
      cfg[key] =
          _asDouble(v, cfg[key] as double).clamp(0.8, 1.6).toDouble();
    } else if (key == 'think_expand_lines') {
      cfg[key] = _asInt(v, cfg[key] as int).clamp(0, 20).toInt();
    } else {
      cfg[key] = _asBool(v, cfg[key] as bool);
    }
  }
  return cfg;
}

/// 一行中文摘要，供设置页显示。
String renderConfigSummary(Map<String, dynamic> cfg) {
  final c = normalizeRenderConfig(cfg);
  String on(String key) => (c[key] as bool) ? '开' : '关';
  return 'Mermaid ${on('mermaid')} · '
      '行号 ${on('code_line_numbers')} · '
      'LaTeX ${on('latex')} · '
      '折叠 ${on('collapsible_code')}';
}

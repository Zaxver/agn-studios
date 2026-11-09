/// v1.4.25 世界书 / Lorebook 与正则输出过滤 —— 纯 Dart 实现。
library;

/// 一条世界书条目。
class LorebookEntry {
  final String content;
  final List<String> keys;
  final int order;
  final bool enabled;
  final bool constant;

  const LorebookEntry({
    required this.content,
    this.keys = const [],
    this.order = 0,
    this.enabled = true,
    this.constant = false,
  });

  /// 容错构造：keys 可为 List 或逗号分隔字符串；enabled 缺省 true，
  /// order 兼容 int / num / 数字字符串，constant 缺省 false。
  factory LorebookEntry.fromMap(Map<String, dynamic> m) {
    final keyRaw = m['keys'];
    final List<String> keys;
    if (keyRaw is List) {
      keys = keyRaw.map((k) => k.toString()).toList();
    } else if (keyRaw is String) {
      keys = keyRaw
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
    } else {
      keys = <String>[];
    }
    return LorebookEntry(
      content: (m['content'] ?? '').toString(),
      keys: keys,
      order: _toInt(m['order']),
      enabled: _toBool(m['enabled'], fallback: true),
      constant: _toBool(m['constant'], fallback: false),
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
        'content': content,
        'keys': List<String>.from(keys),
        'order': order,
        'enabled': enabled,
        'constant': constant,
      };
}

int _toInt(dynamic v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? 0;
  return 0;
}

bool _toBool(dynamic v, {required bool fallback}) {
  if (v == null) return fallback;
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.toLowerCase().trim();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no' || s.isEmpty) return false;
  }
  return fallback;
}

/// 解析世界书：raw 可为 `{'entries':[...]}` / List / null。
/// 过滤 disabled 条目，返回按 order 升序、同 order 按 content 长度降序的列表。
List<LorebookEntry> parseLorebook(dynamic raw) {
  final List<dynamic> source;
  if (raw is Map) {
    source = raw['entries'] is List
        ? List<dynamic>.from(raw['entries'] as List)
        : <dynamic>[];
  } else if (raw is List) {
    source = List<dynamic>.from(raw);
  } else {
    return <LorebookEntry>[];
  }

  final entries = <LorebookEntry>[];
  for (final e in source) {
    if (e is! Map) continue;
    final entry = LorebookEntry.fromMap(Map<String, dynamic>.from(e));
    if (entry.enabled) entries.add(entry);
  }
  entries.sort((a, b) {
    final byOrder = a.order.compareTo(b.order);
    if (byOrder != 0) return byOrder;
    return b.content.length.compareTo(a.content.length);
  });
  return entries;
}

/// 命中世界书条目：constant=true 恒命中；否则 keys 中任一项（大小写不敏感）
/// 被 context 包含即命中。命中按 order 升序，累计 content 长度不超过
/// [maxChars]，最多 [maxEntries] 条。
List<LorebookEntry> matchLorebook(
  List<LorebookEntry> entries,
  String context, {
  int maxEntries = 8,
  int maxChars = 4000,
}) {
  final lower = context.toLowerCase();
  bool isHit(LorebookEntry e) {
    if (e.constant) return true;
    for (final k in e.keys) {
      if (k.isEmpty) continue;
      if (lower.contains(k.toLowerCase())) return true;
    }
    return false;
  }

  final hits = entries.where(isHit).toList()
    ..sort((a, b) => a.order.compareTo(b.order));

  final out = <LorebookEntry>[];
  var used = 0;
  for (final e in hits) {
    if (out.length >= maxEntries) break;
    if (used + e.content.length > maxChars) continue;
    out.add(e);
    used += e.content.length;
  }
  return out;
}

/// 渲染命中条目：`【世界书 / Lorebook】\n- <content>\n...`；空列表返回 ''。
String renderLorebook(List<LorebookEntry> hits) {
  if (hits.isEmpty) return '';
  final lines = <String>['【世界书 / Lorebook】'];
  for (final e in hits) {
    lines.add('- ${e.content}');
  }
  return lines.join('\n');
}

/// 逐条顺序应用正则替换规则。rules 每项可含
/// `{pattern, replacement, flags:'i'|'m'|'', enabled:bool}`。
/// 非法正则跳过（不抛）；enabled=false 跳过；replacement 支持 `$0..$9`
/// 反向引用与 `$$` 转义。
String applyRegexFilters(String text, List<Map<String, dynamic>> rules) {
  var out = text;
  for (final rule in rules) {
    if (rule['enabled'] == false) continue;
    final pattern = (rule['pattern'] ?? '').toString();
    if (pattern.isEmpty) continue;
    final replacement = (rule['replacement'] ?? '').toString();
    final flags = (rule['flags'] ?? '').toString();

    final RegExp regex;
    try {
      regex = RegExp(
        pattern,
        caseSensitive: !flags.contains('i'),
        multiLine: flags.contains('m'),
      );
    } catch (_) {
      continue; // 非法正则，跳过该条
    }
    try {
      out = out.replaceAllMapped(regex, (m) => _expand(replacement, m));
    } catch (_) {
      continue;
    }
  }
  return out;
}

/// 手动展开 replacement 中的 `$1..$9` / `$0` / `$$`。
String _expand(String replacement, Match m) {
  final buf = StringBuffer();
  var i = 0;
  while (i < replacement.length) {
    final c = replacement[i];
    if (c == r'$' && i + 1 < replacement.length) {
      final next = replacement[i + 1];
      if (next == r'$') {
        buf.write(r'$');
        i += 2;
        continue;
      }
      final code = next.codeUnitAt(0);
      if (code >= 0x30 && code <= 0x39) {
        final group = code - 0x30;
        if (group == 0) {
          buf.write(m.group(0) ?? '');
        } else if (group <= m.groupCount) {
          buf.write(m.group(group) ?? '');
        }
        i += 2;
        continue;
      }
    }
    buf.write(c);
    i += 1;
  }
  return buf.toString();
}

/// 输出后处理管线：按顺序应用 [regexRules]。
class OutputPipeline {
  final List<Map<String, dynamic>> regexRules;

  /// 占位字段（预留扩展点），恒为 null。
  final LorebookEntry Function(String)? unused;

  const OutputPipeline({this.regexRules = const []}) : unused = null;

  String process(String text) => applyRegexFilters(text, regexRules);
}

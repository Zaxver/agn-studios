// v1.4.26 纯函数工具集：深度搜索/引用标注、模型能力探测、记忆增强、辅助工具集。
// 仅依赖 dart:convert / dart:math，零业务依赖。由主 agent 接线，本文件不接线。
library;

import 'dart:convert';
import 'dart:math' as math;

// ---------------------------------------------------------------------------
// 内部通用小工具
// ---------------------------------------------------------------------------

String _s(dynamic v) => v == null ? '' : (v is String ? v : v.toString());

int _toInt(dynamic v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

double _toDouble(dynamic v, double fallback) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim()) ?? fallback;
  return fallback;
}

bool _toBool(dynamic v, bool fallback) {
  if (v is bool) return v;
  if (v is String) {
    final t = v.trim().toLowerCase();
    if (t == 'true' || t == '1' || t == 'yes') return true;
    if (t == 'false' || t == '0' || t == 'no') return false;
  }
  if (v is num) return v != 0;
  return fallback;
}

String _two(int n) => n.toString().padLeft(2, '0');

String _firstValue(dynamic v) {
  if (v is List) return v.isEmpty ? '' : _s(v.first);
  return _s(v);
}

/// 把任意值转成可被 jsonEncode 的结构，避免畸形输入抛异常。
dynamic _jsonSafe(dynamic v) {
  if (v == null || v is bool || v is num || v is String) return v;
  if (v is List) return v.map(_jsonSafe).toList();
  if (v is Map) {
    return v.map((k, val) => MapEntry(_s(k), _jsonSafe(val)));
  }
  return _s(v);
}

/// 容错地把任意 Map（键值可为动态类型）转成 Map<String, dynamic> 副本。
Map<String, dynamic> _asMap(dynamic v) {
  if (v is! Map) return <String, dynamic>{};
  final out = <String, dynamic>{};
  v.forEach((k, val) {
    out[_s(k)] = val;
  });
  return out;
}

// ---------------------------------------------------------------------------
// 深度搜索 / 引用
// ---------------------------------------------------------------------------

const List<String> _kDeepSuffixes = <String>[' 详解', ' 最新', ' 对比', ' 教程'];

/// 生成多轮检索查询：首条为原串，其后循环追加后缀；rounds 夹到 1..5，去空白。
List<String> buildDeepSearchQueries(String query, {int rounds = 3}) {
  final q = query.trim();
  if (q.isEmpty) return <String>[];
  final r = math.min(5, math.max(1, rounds));
  final out = <String>[q];
  for (var i = 1; i < r; i++) {
    out.add('$q${_kDeepSuffixes[(i - 1) % _kDeepSuffixes.length]}');
  }
  return out;
}

/// 多轮结果按 url（url 为空则按 title）去重，最多 maxResults 条，并编号 citation。
List<Map<String, dynamic>> mergeSearchRounds(
  List<List<Map<String, dynamic>>> rounds, {
  int maxResults = 12,
}) {
  final cap = math.max(0, maxResults);
  final seen = <String>{};
  final out = <Map<String, dynamic>>[];
  outer:
  for (final dynamic round in rounds) {
    if (round is! List) continue;
    for (final dynamic item in round) {
      if (out.length >= cap) break outer;
      if (item is! Map) continue;
      final m = _asMap(item);
      final url = _s(m['url']).trim();
      final title = _s(m['title']).trim();
      final key = url.isEmpty ? 't:$title' : 'u:$url';
      if (seen.contains(key)) continue;
      seen.add(key);
      m['citation'] = out.length + 1;
      out.add(m);
    }
  }
  return out;
}

/// 把带 citation 编号的结果格式化为 '[1] title — url\nsnippet\n...' 文本。
String formatCitations(List<Map<String, dynamic>> hits) {
  if (hits.isEmpty) return '';
  final buf = StringBuffer();
  for (var i = 0; i < hits.length; i++) {
    final m = _asMap(hits[i]);
    final title = _s(m['title']);
    final url = _s(m['url']).trim();
    final snippet = _s(m['snippet']);
    final cit = _toInt(m['citation'], i + 1);
    if (i > 0) buf.write('\n');
    buf.write('[$cit] $title');
    if (url.isNotEmpty) buf.write(' — $url');
    buf.write('\n$snippet');
  }
  return buf.toString();
}

/// 在 text 中出现的 hit.title（前 12 字）后追加 [citation] 标记，最多标记 8 处。
String citeInText(String text, List<Map<String, dynamic>> hits) {
  if (text.isEmpty || hits.isEmpty) return text;
  var result = text;
  var marks = 0;
  for (var i = 0; i < hits.length && marks < 8; i++) {
    final m = _asMap(hits[i]);
    final title = _s(m['title']).trim();
    if (title.isEmpty) continue;
    final prefix = title.length > 12 ? title.substring(0, 12) : title;
    final idx = result.indexOf(prefix);
    if (idx < 0) continue;
    final cit = _toInt(m['citation'], i + 1);
    final end = idx + prefix.length;
    result = result.substring(0, end) + '[$cit]' + result.substring(end);
    marks++;
  }
  return result;
}

// ---------------------------------------------------------------------------
// 模型能力探测
// ---------------------------------------------------------------------------

/// 取 etag 值（去 W/ 前缀与引号）；headers 可为 Map 或 'etag: xxx\n...' 字符串。
String? parseETag(dynamic headers) {
  var raw = '';
  if (headers is Map) {
    for (final e in headers.entries) {
      if (_s(e.key).toLowerCase() == 'etag') {
        raw = _firstValue(e.value);
        break;
      }
    }
  } else if (headers is String) {
    for (final line in headers.split(RegExp(r'\r\n|\n|\r'))) {
      final idx = line.indexOf(':');
      if (idx < 0) continue;
      if (line.substring(0, idx).trim().toLowerCase() == 'etag') {
        raw = line.substring(idx + 1).trim();
        break;
      }
    }
  } else {
    return null;
  }
  var v = raw.trim();
  if (v.toUpperCase().startsWith('W/')) v = v.substring(2).trim();
  if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
    v = v.substring(1, v.length - 1);
  }
  return v.isEmpty ? null : v;
}

/// 到期（nowMs-lastMs >= intervalHours 小时）或远端 ETag 变化则刷新。
bool shouldRefreshModels(int lastMs, int nowMs,
    {int intervalHours = 24, String? remoteETag, String? localETag}) {
  if (lastMs <= 0) return true;
  if (nowMs - lastMs >= intervalHours * 3600 * 1000) return true;
  if (remoteETag != null &&
      remoteETag.isNotEmpty &&
      remoteETag != localETag) {
    return true;
  }
  return false;
}

// ---------------------------------------------------------------------------
// 记忆增强
// ---------------------------------------------------------------------------

class MemorySpace {
  final String id;
  final String name;
  final String desc;

  const MemorySpace({required this.id, required this.name, this.desc = ''});

  Map<String, dynamic> toJson() =>
      <String, dynamic>{'id': id, 'name': name, 'desc': desc};
}

/// raw 为 List / Map 容错解析，缺省返回默认空间列表。
List<MemorySpace> parseMemorySpaces(dynamic raw) {
  final fallback = <MemorySpace>[
    const MemorySpace(id: 'default', name: '默认', desc: ''),
  ];
  var source = <dynamic>[];
  if (raw is List) {
    source = raw;
  } else if (raw is Map) {
    final m = _asMap(raw);
    if (m['spaces'] is List) {
      source = List<dynamic>.from(m['spaces'] as List);
    } else if (m.containsKey('id') || m.containsKey('name')) {
      source = <dynamic>[raw];
    } else {
      return fallback;
    }
  } else {
    return fallback;
  }
  final out = <MemorySpace>[];
  for (final dynamic item in source) {
    final m = _asMap(item);
    final rawName = _s(m['name']).trim();
    final rawId = _s(m['id']).trim();
    final id = rawId.isEmpty ? rawName : rawId;
    if (id.isEmpty) continue;
    out.add(MemorySpace(
      id: id,
      name: rawName.isEmpty ? id : rawName,
      desc: _s(m['desc']).trim(),
    ));
  }
  return out.isEmpty ? fallback : out;
}

/// 段落优先切分，长段按 chunkChars 切；相邻块带 overlap 字重叠；空文本返回空。
/// index 从 0 起；每项含 {index, text, chars}。
List<Map<String, dynamic>> chunkDocument(String text,
    {int chunkChars = 800, int overlap = 80}) {
  if (text.trim().isEmpty) return <Map<String, dynamic>>[];
  final cc = math.max(1, chunkChars);
  var ov = math.max(0, overlap);
  if (ov >= cc) ov = cc - 1;
  final paras = <String>[];
  for (final p in text.split(RegExp(r'\r\n|\n|\r'))) {
    final t = p.trim();
    if (t.isNotEmpty) paras.add(t);
  }
  if (paras.isEmpty) return <Map<String, dynamic>>[];
  final full = paras.join('\n');
  final out = <Map<String, dynamic>>[];
  var index = 0;
  var start = 0;
  while (start < full.length) {
    var end = math.min(start + cc, full.length);
    if (end < full.length) {
      final nl = full.lastIndexOf('\n', end - 1);
      if (nl > start && (nl + 1 - start) > ov) {
        end = nl + 1; // 段落边界优先
      }
    }
    final piece = full.substring(start, end);
    out.add(<String, dynamic>{
      'index': index,
      'text': piece,
      'chars': piece.length,
    });
    index++;
    if (end >= full.length) break;
    start = end - ov;
  }
  return out;
}

const List<String> _kCueWords = <String>[
  '我叫', '我是', '我喜欢', '记住', '以后', '偏好', '重要', '别忘了',
  '记得', '务必', '请记住', '我习惯', '最关键', '最重要', '我的名字', '我住在',
];
final RegExp _kMyIsRe = RegExp(r'我的.{1,24}是');

bool _hasCue(String s) {
  for (final c in _kCueWords) {
    if (s.contains(c)) return true;
  }
  return _kMyIsRe.hasMatch(s);
}

/// 抽含线索词的句子（按 。！？\n 分句），去重、每条截 80 字、最多 maxCandidates 条。
List<String> extractMemoryCandidates(String conversation,
    {int maxCandidates = 6}) {
  if (conversation.trim().isEmpty) return <String>[];
  final cap = math.max(0, maxCandidates);
  if (cap == 0) return <String>[];
  final out = <String>[];
  final seen = <String>{};
  for (final raw in conversation.split(RegExp(r'[。！？!?\r\n]+'))) {
    if (out.length >= cap) break;
    final s = raw.trim();
    if (s.isEmpty || !_hasCue(s)) continue;
    final cut = s.length > 80 ? s.substring(0, 80) : s;
    if (seen.contains(cut)) continue;
    seen.add(cut);
    out.add(cut);
  }
  return out;
}

/// 按 title 归一化（trim+小写）分组，同组合并 content（去重、换行拼接）并计数 count。
Map<String, dynamic> consolidateMemories(List<Map<String, dynamic>> items) {
  final order = <String>[];
  final groups = <String, Map<String, dynamic>>{};
  var total = 0;
  for (final dynamic raw in items) {
    if (raw is! Map) continue;
    final m = _asMap(raw);
    total++;
    final title = _s(m['title']).trim();
    final key = title.toLowerCase();
    if (!groups.containsKey(key)) {
      order.add(key);
      groups[key] = <String, dynamic>{
        'title': title,
        'contents': <String>[],
        'count': 0,
      };
    }
    final g = groups[key]!;
    final content = _s(m['content']).trim();
    final contents = g['contents'] as List<String>;
    if (content.isNotEmpty && !contents.contains(content)) {
      contents.add(content);
    }
    g['count'] = (g['count'] as int) + 1;
  }
  final merged = <Map<String, dynamic>>[];
  for (final key in order) {
    final g = groups[key]!;
    merged.add(<String, dynamic>{
      'title': g['title'],
      'content': (g['contents'] as List<String>).join('\n'),
      'count': g['count'],
    });
  }
  return <String, dynamic>{
    'merged': merged,
    'removed': total - merged.length,
  };
}

/// 记忆检索配置：带 clamp 的默认值合并。
Map<String, dynamic> memorySearchConfig(dynamic cfg) {
  final m = cfg is Map ? _asMap(cfg) : <String, dynamic>{};
  int clampInt(dynamic v, int fb, int lo, int hi) =>
      math.min(hi, math.max(lo, _toInt(v, fb)));
  double clampDouble(dynamic v, double fb, double lo, double hi) =>
      math.min(hi, math.max(lo, _toDouble(v, fb)));
  return <String, dynamic>{
    'top_k': clampInt(m['top_k'], 5, 1, 20),
    'title_weight': clampDouble(m['title_weight'], 3.0, 0.0, 10.0),
    'tag_weight': _toDouble(m['tag_weight'], 2.5),
    'body_weight': _toDouble(m['body_weight'], 1.0),
    'half_life_days': clampInt(m['half_life_days'], 30, 1, 365),
    'synonyms': _toBool(m['synonyms'], true),
  };
}

/// 只留 space==spaceId 或（spaceId=='default' 且 space 为空）的条目。
List<Map<String, dynamic>> filterBySpace(
    List<Map<String, dynamic>> items, String spaceId) {
  final out = <Map<String, dynamic>>[];
  for (final dynamic raw in items) {
    if (raw is! Map) continue;
    final m = _asMap(raw);
    final space = _s(m['space']).trim();
    if (space == spaceId || (spaceId == 'default' && space.isEmpty)) {
      out.add(m);
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// 辅助工具集
// ---------------------------------------------------------------------------

/// table / bar / list 三种 Markdown 图表；空数据返回 '（无数据）'。
String chartAsMarkdown(String type, List<Map<String, dynamic>> data) {
  if (data.isEmpty) return '（无数据）';
  final t = type.trim().toLowerCase();
  String cell(dynamic v) =>
      _s(v).replaceAll('|', r'\|').replaceAll('\n', ' ');
  if (t == 'table') {
    final keys = _asMap(data[0]).keys.toList();
    if (keys.isEmpty) return '（无数据）';
    final buf = StringBuffer();
    buf.writeln('| ${keys.map(cell).join(' | ')} |');
    buf.writeln('| ${keys.map((_) => '---').join(' | ')} |');
    for (final dynamic raw in data) {
      final m = _asMap(raw);
      buf.writeln('| ${keys.map((k) => cell(m[k])).join(' | ')} |');
    }
    return buf.toString().trimRight();
  }
  if (t == 'bar') {
    final labels = <String>[];
    final rawVals = <String>[];
    final nums = <double>[];
    var maxVal = 0.0;
    for (final dynamic raw in data) {
      final m = _asMap(raw);
      labels.add(_s(m['label']));
      rawVals.add(_s(m['value']));
      final v = _toDouble(m['value'], 0);
      nums.add(v);
      if (v > maxVal) maxVal = v;
    }
    final buf = StringBuffer();
    for (var i = 0; i < nums.length; i++) {
      final bars = maxVal > 0 ? (nums[i] / maxVal * 20).round() : 0;
      final n = math.min(20, math.max(0, bars));
      final bar = '█' * n;
      buf.writeln('${labels[i]}: $bar ${rawVals[i]}');
    }
    return buf.toString().trimRight();
  }
  // list 及其它未知类型统一按列表渲染
  final buf = StringBuffer();
  for (final dynamic raw in data) {
    final m = _asMap(raw);
    buf.writeln('- ${_s(m['label'])}: ${_s(m['value'])}');
  }
  return buf.toString().trimRight();
}

/// 日历信息：date / weekday / week / quarter / days_in_month / is_weekend。
Map<String, dynamic> calendarInfo(DateTime now) {
  const weekdays = <String>['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  final dayOfYear = now.difference(DateTime(now.year, 1, 1)).inDays + 1;
  final week = (dayOfYear / 7).ceil();
  final daysInMonth = DateTime(now.year, now.month + 1, 0).day;
  return <String, dynamic>{
    'date': '${now.year}-${_two(now.month)}-${_two(now.day)}',
    'weekday': weekdays[now.weekday - 1],
    'week': week,
    'quarter': ((now.month - 1) ~/ 3) + 1,
    'days_in_month': daysInMonth,
    'is_weekend': now.weekday >= 6,
  };
}

/// 生成 '【请用户选择】question\n- A. opt ...\n（请选择编号或自行输入）' 文本。
String askUserCard(String question, List<String> options) {
  final q = question.trim();
  final buf = StringBuffer('【请用户选择】$q');
  for (var i = 0; i < options.length; i++) {
    final label = i < 26 ? String.fromCharCode(65 + i) : '${i + 1}';
    buf.write('\n- $label. ${options[i]}');
  }
  buf.write('\n（请选择编号或自行输入）');
  return buf.toString();
}

const String _kSharePrefix = 'AGNCFG1:';

/// 把 {name,base,protocol,models} 编码成 AGNCFG1:<base64url 无填充>；剔除 api_key 等密钥。
String providerConfigShareText(Map<String, dynamic> cfg) {
  final payload = <String, dynamic>{
    'name': _jsonSafe(cfg['name']),
    'base': _jsonSafe(cfg['base']),
    'protocol': _jsonSafe(cfg['protocol']),
    'models': _jsonSafe(cfg['models'] ?? <dynamic>[]),
  };
  final b64 = base64Url
      .encode(utf8.encode(jsonEncode(payload)))
      .replaceAll(RegExp(r'=+$'), '');
  return '$_kSharePrefix$b64';
}

/// 解析 AGNCFG1 分享文本；失败返回 {'error': '...'}，绝不抛。
Map<String, dynamic> parseProviderShareText(String text) {
  try {
    if (!text.startsWith(_kSharePrefix)) {
      return <String, dynamic>{'error': '不是 AGNCFG1 配置分享文本'};
    }
    final b64 =
        text.substring(_kSharePrefix.length).replaceAll(RegExp(r'\s'), '');
    final pad = (4 - b64.length % 4) % 4;
    final decoded = utf8.decode(base64Url.decode(b64 + ('=' * pad)));
    final dynamic obj = jsonDecode(decoded);
    if (obj is! Map) {
      return <String, dynamic>{'error': '配置内容不是对象'};
    }
    final m = _asMap(obj);
    return <String, dynamic>{
      'name': _s(m['name']),
      'base': _s(m['base']),
      'protocol': _s(m['protocol']),
      'models': m['models'] ?? <dynamic>[],
    };
  } catch (e) {
    return <String, dynamic>{'error': '解析失败：$e'};
  }
}

Map<String, dynamic> _tpl(
        String name, Map<String, String> files, String note) =>
    <String, dynamic>{'name': name, 'files': files, 'note': note};

/// 项目模板：flutter/dart/python/web/node/blank；blank 仅 README.md。
Map<String, dynamic> projectTemplate(String kind) {
  switch (kind.trim().toLowerCase()) {
    case 'flutter':
      return _tpl('Flutter 应用', <String, String>{
        'README.md': '# Flutter 应用\n\n由 AGN Studios 项目模板生成。',
        'pubspec.yaml':
            'name: flutter_app\nenvironment:\n  sdk: ^3.0.0\ndependencies:\n  flutter:\n    sdk: flutter\n',
        'lib/main.dart':
            "import 'package:flutter/material.dart';\n\nvoid main() => runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('Hello')))));\n",
      }, '含 pubspec.yaml 与 lib/main.dart 的最小 Flutter 工程');
    case 'dart':
      return _tpl('Dart 命令行', <String, String>{
        'README.md': '# Dart 命令行\n\n由 AGN Studios 项目模板生成。',
        'pubspec.yaml': 'name: dart_cli\nenvironment:\n  sdk: ^3.0.0\n',
        'bin/main.dart': "void main(List<String> args) => print('Hello Dart');\n",
      }, '含 pubspec.yaml 与 bin/main.dart 的最小 Dart 工程');
    case 'python':
      return _tpl('Python 脚本', <String, String>{
        'README.md': '# Python 脚本\n\n由 AGN Studios 项目模板生成。',
        'main.py': 'def main():\n    print("Hello Python")\n\n\nif __name__ == "__main__":\n    main()\n',
        'requirements.txt': '# 在此填写依赖\n',
      }, '含 main.py 与 requirements.txt 的最小 Python 工程');
    case 'web':
      return _tpl('静态网页', <String, String>{
        'README.md': '# 静态网页\n\n由 AGN Studios 项目模板生成。',
        'index.html':
            '<!doctype html>\n<html><body><h1>Hello Web</h1><script src="main.js"></script></body></html>\n',
        'main.js': "console.log('Hello Web');\n",
      }, '含 index.html 与 main.js 的最小静态站点');
    case 'node':
      return _tpl('Node.js 应用', <String, String>{
        'README.md': '# Node.js 应用\n\n由 AGN Studios 项目模板生成。',
        'package.json':
            '{\n  "name": "node-app",\n  "version": "1.0.0",\n  "main": "index.js"\n}\n',
        'index.js': "console.log('Hello Node');\n",
      }, '含 package.json 与 index.js 的最小 Node 工程');
    case 'blank':
      return _tpl('空白项目', <String, String>{
        'README.md': '# 空白项目\n\n由 AGN Studios 项目模板生成。',
      }, '仅含一个 README.md 的空白项目');
    default:
      return _tpl('空白项目', <String, String>{
        'README.md': '# 空白项目\n\n由 AGN Studios 项目模板生成。',
      }, '未知模板类型，回退为空白模板');
  }
}

/// 把 `git status --short` 原文转成中文摘要：统计 M/A/D/?? 与分支提示。
String gitStatusHint(String raw) {
  if (raw.trim().isEmpty) return '工作区干净';
  var m = 0, a = 0, d = 0, u = 0;
  String? branch;
  for (final line in raw.split(RegExp(r'\r\n|\n|\r'))) {
    if (line.trim().isEmpty) continue;
    if (line.startsWith('## ')) {
      final rest = line.substring(3).trim();
      final b = rest.split('...').first.trim().split(RegExp(r'\s+')).first;
      if (b.isNotEmpty) branch = b;
      continue;
    }
    final code = line.substring(0, math.min(2, line.length));
    if (code.startsWith('??')) {
      u++;
      continue;
    }
    for (var i = 0; i < code.length; i++) {
      switch (code.codeUnitAt(i)) {
        case 77: // M
          m++;
          break;
        case 65: // A
          a++;
          break;
        case 68: // D
          d++;
          break;
      }
    }
  }
  final buf = StringBuffer();
  if (branch != null) buf.write('分支：$branch；');
  buf.write('修改 $m 处，新增 $a 处，删除 $d 处，未跟踪 $u 处');
  return buf.toString();
}

/// 按模式注入文本：cfg = {modes:{mode: '注入文本'}}；未命中/空 mode 返回 ''。
String modeInjection(String mode, Map<String, dynamic> cfg) {
  final m = mode.trim();
  if (m.isEmpty) return '';
  final dynamic modes = cfg['modes'];
  if (modes is! Map) return '';
  final map = _asMap(modes);
  final dynamic v = map[m];
  return v == null ? '' : _s(v);
}

/// '现在是 YYYY-MM-DD HH:mm（周X），第 Q 季度'。
String timeInfoLine(DateTime now) {
  final info = calendarInfo(now);
  return '现在是 ${info['date']} ${_two(now.hour)}:${_two(now.minute)}'
      '（${info['weekday']}），第 ${info['quarter']} 季度';
}

// ---------------------------------------------------------------------------
// v1.4.33 P1-12：LLM 驱动多轮深度搜索 + 引用标注
// 纯逻辑状态机，零 IO、零网络、零上游依赖，全部由调用方注入回调。
// 旧 buildDeepSearchQueries / mergeSearchRounds / formatCitations / citeInText
// 逐字保留，作为「无 LLM 时的确定性兜底」（G4 别修坏）。
// ---------------------------------------------------------------------------

const int kDeepSearchMaxRounds = 5;

/// LLM 规划出的查询集合。[fromLlm]=false 表示回落确定性兜底，如实标注。
class PlannedQueries {
  final List<String> queries;
  final bool fromLlm;
  final String? fallbackReason;
  const PlannedQueries(this.queries,
      {this.fromLlm = false, this.fallbackReason});
}

/// 解析 LLM 输出的下一轮查询。兼容 JSON 数组、```json 围栏、编号/项目符号行、
/// 普通每行一条；去空、去包裹引号、去重、clamp 1..maxRounds。
///
/// 空 / 畸形 / 非数组 → 回落 [deterministicFallback]（默认
/// [buildDeepSearchQueries]），并置 fromLlm:false + fallbackReason，
/// **绝不伪造「LLM 已规划」**。LLM 明确输出 `[]` 表示无需继续（fromLlm:true）。
PlannedQueries parsePlannedQueries(
  String llmOutput, {
  String fallbackQuery = '',
  int maxRounds = 3,
  List<String>? deterministicFallback,
}) {
  final cap = math.min(kDeepSearchMaxRounds, math.max(1, maxRounds));
  final fb = deterministicFallback ??
      buildDeepSearchQueries(fallbackQuery, rounds: cap);
  PlannedQueries fallback(String reason) => PlannedQueries(
        fb.take(cap).toList(),
        fromLlm: false,
        fallbackReason: reason,
      );

  var raw = llmOutput.trim();
  if (raw.isEmpty) return fallback('LLM 未返回内容');
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```', caseSensitive: false)
      .firstMatch(raw);
  if (fence != null) raw = fence.group(1)!.trim();

  final parsed = <String>[];
  if (raw.startsWith('[')) {
    try {
      final j = jsonDecode(raw);
      if (j is! List) return fallback('LLM 输出不是数组');
      if (j.isEmpty) {
        return const PlannedQueries(<String>[], fromLlm: true);
      }
      for (final e in j) {
        final s = _s(e).trim();
        if (s.isNotEmpty) parsed.add(s);
      }
    } catch (_) {
      return fallback('LLM 输出 JSON 解析失败');
    }
  } else {
    for (final line in const LineSplitter().convert(raw)) {
      var s = line.trim().replaceFirst(
          RegExp(r'^(?:\d+[\.\)、]\s*|[-*•]\s+)'), '').trim();
      if (s.length >= 2 &&
          ((s.startsWith('"') && s.endsWith('"')) ||
              (s.startsWith("'") && s.endsWith("'")))) {
        s = s.substring(1, s.length - 1).trim();
      }
      if (s.isEmpty || s.startsWith('{') || s.startsWith('}')) continue;
      parsed.add(s);
    }
  }

  final seen = <String>{};
  final out = <String>[];
  for (final s in parsed) {
    if (seen.add(s) && out.length < cap) out.add(s);
  }
  if (out.isEmpty) return fallback('LLM 输出无可用查询');
  return PlannedQueries(out, fromLlm: true);
}

/// 构造给 LLM 的「下一轮检索规划」消息（纯函数）。
/// 把上一轮命中摘要喂回 LLM 驱动多轮；要求只输出 JSON 数组，不编造事实。
List<Map<String, dynamic>> buildDeepSearchPlanMessages({
  required String query,
  required int round,
  required int maxRounds,
  required List<Map<String, dynamic>> priorHits,
  int maxHints = 6,
}) {
  final hints = <String>[];
  for (final h in priorHits.take(maxHints)) {
    final m = _asMap(h);
    final title = _s(m['title']).trim();
    final url = _s(m['url']).trim();
    if (title.isEmpty && url.isEmpty) continue;
    hints.add('- ${title.isEmpty ? url : title}'
        '${url.isNotEmpty ? '（$url）' : ''}');
  }
  final cap = math.min(kDeepSearchMaxRounds, math.max(1, maxRounds));
  final remain = math.max(1, cap - round);
  final sys = '你是检索规划器。根据用户的原始问题与已获得的检索结果，'
      '规划下一轮更有针对性的搜索查询，用于补齐信息缺口、交叉验证、寻找一手来源。'
      '只输出一个 JSON 字符串数组，最多 $remain 条，不要输出解释、不要编造事实。'
      '若已无必要继续，输出 []。';
  final user = <String>[
    '原始问题：$query',
    '当前是第 $round/$cap 轮之后的规划。',
    if (hints.isEmpty)
      '已获得命中：无（请换角度检索，不要假装已有结果）。'
    else
      '已获得命中：\n${hints.join('\n')}',
    '请输出下一轮查询的 JSON 数组。',
  ].join('\n');
  return <Map<String, dynamic>>[
    <String, dynamic>{'role': 'system', 'content': sys},
    <String, dynamic>{'role': 'user', 'content': user},
  ];
}

/// 生成引用映射表，并可选在回答文本中按 url / title 命中处标注 [n]。
/// 纯函数；未命中的引用如实计入 unmatched，不伪造标注。
Map<String, dynamic> annotateCitationReport(
  List<Map<String, dynamic>> hits, {
  String answerText = '',
  int maxMarks = 12,
}) {
  final map = <Map<String, dynamic>>[];
  for (var i = 0; i < hits.length; i++) {
    final m = _asMap(hits[i]);
    map.add(<String, dynamic>{
      'citation': _toInt(m['citation'], i + 1),
      'title': _s(m['title']),
      'url': _s(m['url']),
      'snippet': _s(m['snippet']),
    });
  }
  var annotated = answerText;
  var marks = 0;
  var unmatched = 0;
  if (answerText.isNotEmpty) {
    for (final e in map) {
      if (marks >= maxMarks) break;
      final title = (e['title'] as String).trim();
      final url = (e['url'] as String).trim();
      var hit = false;
      for (final k in <String>[
        if (url.isNotEmpty) url,
        if (title.length >= 4) title,
      ]) {
        final needle = k.length > 24 ? k.substring(0, 24) : k;
        final idx = annotated.indexOf(needle);
        if (idx < 0) continue;
        final end = idx + needle.length;
        annotated = '${annotated.substring(0, end)}'
            '[${e['citation']}]${annotated.substring(end)}';
        marks++;
        hit = true;
        break;
      }
      if (!hit) unmatched++;
    }
  }
  return <String, dynamic>{
    'citation_map': map,
    'annotated_text': annotated,
    'citation_count': map.length,
    'marks_applied': marks,
    'unmatched': unmatched,
  };
}

/// 多轮深度搜索报告（如实标注 LLM 规划 / 兜底 / 无命中不伪造）。
class DeepSearchReport {
  final String query;
  final List<String> queries;
  final List<Map<String, dynamic>> perRound;
  final List<Map<String, dynamic>> hits;
  final String citationsText;
  final Map<String, dynamic> citationReport;
  final int llmPlannedRounds;
  final int fallbackRounds;
  final List<String> fallbackReasons;

  const DeepSearchReport({
    required this.query,
    required this.queries,
    required this.perRound,
    required this.hits,
    required this.citationsText,
    required this.citationReport,
    required this.llmPlannedRounds,
    required this.fallbackRounds,
    required this.fallbackReasons,
  });

  bool get hasHits => hits.isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'query': query,
        'rounds': perRound.length,
        'queries': queries,
        'per_round': perRound,
        'hits': hits,
        'citations_text': citationsText,
        'citation_count': citationReport['citation_count'],
        'citation_map': citationReport['citation_map'],
        'llm_planned_rounds': llmPlannedRounds,
        'fallback_rounds': fallbackRounds,
        'fallback_reasons': fallbackReasons,
        'has_hits': hasHits,
        'honest_note': '多轮查询由 LLM 规划或确定性后缀兜底；命中完全来自注入的 '
            'search 执行器，无命中即如实返回空，绝不伪造。引用编号由 '
            'mergeSearchRounds 稳定分配。',
      };

  /// 供工具结果回灌的可见文本（无命中如实说明，不伪造引用）。
  String toVisibleText() {
    if (!hasHits) {
      return '深度搜索未获得可用命中（共 ${perRound.length} 轮）：'
          '${fallbackReasons.isEmpty ? '检索执行器未返回命中' : fallbackReasons.join(' / ')}。'
          '未伪造任何结果或引用。';
    }
    final modes = llmPlannedRounds > 0
        ? 'LLM 规划 $llmPlannedRounds 轮 / 兜底 $fallbackRounds 轮'
        : '确定性后缀兜底 $fallbackRounds 轮（未启用 LLM 规划）';
    return '深度搜索完成（${perRound.length} 轮 / ${hits.length} 条命中，$modes）'
        '\n\n$citationsText';
  }
}

/// LLM 驱动多轮深度搜索状态机（纯逻辑，零 IO）。
///
/// - [plan]：可选 LLM 规划回调（返回文本）；null / 异常 / 输出畸形 → 确定性
///   后缀兜底，并在报告里如实标注 fallback_reasons。
/// - [search]：每轮检索回调（返回命中列表）；null / 异常 → 该轮空命中，
///   **绝不伪造**。
/// - 不联网、不调用真实上游；全部注入，便于离线端到端验证。
class DeepSearchPlanner {
  final String query;
  final int maxRounds;
  final int maxResults;
  final Future<String?> Function(List<Map<String, dynamic>> messages)? plan;
  final Future<List<Map<String, dynamic>>> Function(String q)? search;

  const DeepSearchPlanner({
    required this.query,
    this.maxRounds = 3,
    this.maxResults = 12,
    this.plan,
    this.search,
  });

  Future<DeepSearchReport> run() async {
    final cap = math.min(kDeepSearchMaxRounds, math.max(1, maxRounds));
    final deterministic = buildDeepSearchQueries(query, rounds: cap);
    final queue = <String>[query];
    final used = <String>[];
    final allRounds = <List<Map<String, dynamic>>>[];
    final perRound = <Map<String, dynamic>>[];
    final fallbackReasons = <String>[];
    var llmRounds = 0;
    var fallbackRounds = 0;
    var lastFromLlm = false;

    for (var round = 1; round <= cap && queue.isNotEmpty; round++) {
      final q = queue.removeAt(0);
      used.add(q);
      List<Map<String, dynamic>> hits = <Map<String, dynamic>>[];
      String? roundError;
      if (search == null) {
        roundError = '未提供检索执行器（本轮无命中，未伪造）';
      } else {
        try {
          hits = (await search!(q)).map(_asMap).toList();
        } catch (e) {
          roundError = '检索执行失败: $e';
        }
      }
      allRounds.add(hits);
      perRound.add(<String, dynamic>{
        'round': round,
        'query': q,
        'hit_count': hits.length,
        'source': round == 1
            ? 'original'
            : (lastFromLlm ? 'llm' : 'deterministic'),
        if (roundError != null) 'error': roundError,
      });
      if (round >= cap) break;

      if (plan == null) {
        if (round < deterministic.length) queue.add(deterministic[round]);
        fallbackRounds++;
        lastFromLlm = false;
        if (fallbackReasons.isEmpty) {
          fallbackReasons.add('未注入 LLM 规划器，使用确定性后缀兜底');
        }
        continue;
      }

      final prior = <Map<String, dynamic>>[
        for (final r in allRounds) ...r,
      ];
      final msgs = buildDeepSearchPlanMessages(
          query: query, round: round, maxRounds: cap, priorHits: prior);
      String? out;
      try {
        out = await plan!(msgs);
      } catch (e) {
        fallbackReasons.add('LLM 规划异常: $e');
      }
      final pq = parsePlannedQueries(
        out ?? '',
        fallbackQuery: query,
        maxRounds: cap,
        deterministicFallback: <String>[
          if (round < deterministic.length) deterministic[round],
        ],
      );
      lastFromLlm = pq.fromLlm;
      if (pq.fromLlm) {
        llmRounds++;
      } else {
        fallbackRounds++;
        if (pq.fallbackReason != null) {
          fallbackReasons.add(pq.fallbackReason!);
        }
      }
      // LLM 明确输出 []（fromLlm:true 且空）→ 判定无需继续，停止多轮。
      if (pq.fromLlm && pq.queries.isEmpty) break;
      for (final nq in pq.queries) {
        if (used.length + queue.length >= cap) break;
        if (nq.trim().isEmpty || used.contains(nq) || queue.contains(nq)) {
          continue;
        }
        queue.add(nq);
      }
    }

    final merged = mergeSearchRounds(allRounds, maxResults: maxResults);
    final cites = formatCitations(merged);
    final citationReport = annotateCitationReport(merged);
    return DeepSearchReport(
      query: query,
      queries: used,
      perRound: perRound,
      hits: merged,
      citationsText: cites,
      citationReport: citationReport,
      llmPlannedRounds: llmRounds,
      fallbackRounds: fallbackRounds,
      fallbackReasons: fallbackReasons,
    );
  }
}

// ───────── v1.4.34 审计 L9：图表显示卡片（chart_display） ─────────
/// 生成结构化图表卡片：fenced ```chart JSON 块（type/title/data/total），
/// 前端 Markdown 管线解析后渲染为真图表（fl_chart 等）。
/// 纯函数、零网络、零依赖；数据点带数值校验（非数字 value 拒绝，如实标注），
/// 空数据返回标注说明而非伪造空图。
/// 对标 RikkaHub ChartDisplayTool；与 render_chart（纯 Markdown 文本）
/// 的分工：本工具生成结构化卡片，render_chart 生成文本表格/条形图。
String chartDisplay(
    String type, String title, List<Map<String, dynamic>> data) {
  final t = type.trim().toLowerCase();
  final known = t == 'bar' || t == 'pie' || t == 'line';
  final chartType = known ? t : 'bar';
  final note = known ? null : '未知图表类型「$type」，按 bar 渲染';
  final points = <Map<String, dynamic>>[];
  final issues = <String>[];
  for (var i = 0; i < data.length; i++) {
    final m = data[i];
    final label = _s(m['label']).trim();
    final v = _toDouble(m['value'], double.nan);
    if (label.isEmpty) {
      issues.add('第${i + 1}条缺 label');
      continue;
    }
    if (v.isNaN) {
      issues.add('第${i + 1}条「$label」的 value 非数字');
      continue;
    }
    points.add(<String, dynamic>{'label': label, 'value': v});
  }
  final payload = <String, dynamic>{
    'type': chartType,
    'title': title.trim(),
    'data': points,
    if (points.isNotEmpty) 'total': points.length,
    if (note != null) 'note': note,
    if (issues.isNotEmpty) 'invalid_points': issues,
  };
  return '```chart\n${jsonEncode(payload)}\n```';
}

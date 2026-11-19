/// v1.4.28 P2-3「子 Agent / A2A / 任务委派」纯函数逻辑层。
///
/// 本文件为纯逻辑层，真实递归执行由 llm.dart 接线。
/// 这里只提供：配置解析、A2A Agent Card 生成、工具权限判定、委派合法性校验、
/// 隔离消息构造、确定性委派规划、结果归并。零 IO / 零网络 / 零外部依赖，
/// 不执行真实子循环、不发起任何网络请求、不伪造 Agent 端点 URL。
/// 仅依赖 dart:core / dart:convert；所有输入允许为 null / 错类型，安全返回不抛异常。
library;
// 审计 2026-11 bug #8：版本字段收敛为全局常量（单一真源）。
import 'version.dart';

import 'dart:convert';

/// 委派递归深度缺省值。
const int kDefaultMaxDepth = 3;

/// 子 Agent 单次执行超时缺省值（毫秒）；本层不做真实计时，仅随配置透传。
const int kDefaultTimeoutMs = 30000;

/// 委派链长度上限：超过即拒绝，作为防无限递归的硬兜底。
const int kMaxDelegationChain = 16;

/// 归并结果 summary 的截断长度（字符）。
const int kSummaryMaxChars = 500;

/// 注入子 Agent 的 context 摘要最大长度（字符）。
const int kContextMaxChars = 600;

/// 单个子 Agent 的静态描述（不可变）。
class SubAgentSpec {
  final String id;
  final String name;
  final String description;
  final String system;
  final List<String> tools;
  final int maxDepth;
  final int timeoutMs;
  final List<String> permissions;

  const SubAgentSpec({
    this.id = '',
    this.name = '',
    this.description = '',
    this.system = '',
    this.tools = const <String>[],
    this.maxDepth = kDefaultMaxDepth,
    this.timeoutMs = kDefaultTimeoutMs,
    this.permissions = const <String>[],
  });

  /// 容错解析：字段缺失 / null / 错类型均回落安全缺省，绝不抛异常。
  /// 兼容少量 snake_case / 别名键，便于直接吃配置 Map。
  factory SubAgentSpec.fromJson(Map<String, dynamic> json) {
    return SubAgentSpec(
      id: _asString(json['id']),
      name: _asString(json['name']),
      description: _asString(json['description'] ?? json['desc']),
      system: _asString(
          json['system'] ?? json['systemPrompt'] ?? json['system_prompt']),
      tools: List<String>.unmodifiable(_asStringList(json['tools'])),
      maxDepth:
          _asInt(json['maxDepth'] ?? json['max_depth'], kDefaultMaxDepth),
      timeoutMs: _asInt(
          json['timeoutMs'] ?? json['timeout_ms'] ?? json['timeout'],
          kDefaultTimeoutMs),
      permissions: List<String>.unmodifiable(
          _asStringList(json['permissions'] ?? json['perms'])),
    );
  }

  /// 序列化为可再次 [fromJson] 的配置形态；列表返回可变副本。
  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'description': description,
        'system': system,
        'tools': List<String>.from(tools),
        'maxDepth': maxDepth,
        'timeoutMs': timeoutMs,
        'permissions': List<String>.from(permissions),
      };
}

/// 把任意动态值解析为 [SubAgentSpec]；非法 / 无意义输入返回 null。
///
/// 接受：[SubAgentSpec] 原样、Map（键名统一 toString 归一）、对象 JSON 字符串。
/// 拒绝：null、数字、数组、非对象 JSON、非法 JSON、以及 id/name 均为空的空壳。
SubAgentSpec? parseSubAgentSpec(dynamic v) {
  if (v is SubAgentSpec) return v;
  dynamic decoded = v;
  if (v is String) {
    try {
      decoded = jsonDecode(v);
    } catch (_) {
      return null;
    }
  }
  if (decoded is! Map) return null;
  final normalized = <String, dynamic>{};
  decoded.forEach((dynamic key, dynamic value) {
    normalized[key.toString()] = value;
  });
  final spec = SubAgentSpec.fromJson(normalized);
  if (spec.id.trim().isEmpty && spec.name.trim().isEmpty) return null;
  return spec;
}

/// 生成 A2A 协议风格的 Agent Card。
///
/// skills 来自 [agents]，仅透传真实配置字段；不伪造任何 url / endpoint。
/// capabilities 如实标注：本层不提供流式 / 推送能力（false），仅声明委派规划能力。
Map<String, dynamic> a2aAgentCard({
  required String name,
  required String description,
  required List<SubAgentSpec> agents,
  String version = agnSoftwareVersion,
}) {
  final skills = <Map<String, dynamic>>[];
  for (final dynamic a in agents) {
    if (a is! SubAgentSpec) continue;
    skills.add(<String, dynamic>{
      'id': a.id,
      'name': a.name,
      'description': a.description,
      'tags': List<String>.from(a.tools),
    });
  }
  return <String, dynamic>{
    'name': name,
    'description': description,
    'version': version,
    'capabilities': <String, dynamic>{
      'streaming': false,
      'pushNotifications': false,
      'stateTransitionHistory': false,
      'delegation': true,
    },
    'skills': skills,
  };
}

/// 工具权限判定：
/// - permissions 为空 → 全部允许；
/// - `'*'`（或含 `*` 的 glob）→ 通配允许；
/// - `-toolName` → 排除，优先级高于任何允许规则；
/// - 其余情况按白名单精确 / glob 匹配，未命中则拒绝。
bool isToolAllowed(SubAgentSpec spec, String tool) {
  final perms = spec.permissions;
  if (perms.isEmpty) return true;
  final t = tool.trim();

  // 排除规则优先。
  for (final dynamic p in perms) {
    if (p is! String) continue;
    final rule = p.trim();
    if (rule.length > 1 && rule.startsWith('-')) {
      if (_globMatch(rule.substring(1).trim(), t)) return false;
    }
  }
  // 允许规则。
  for (final dynamic p in perms) {
    if (p is! String) continue;
    final rule = p.trim();
    if (rule.isEmpty || rule.startsWith('-')) continue;
    if (_globMatch(rule, t)) return true;
  }
  return false;
}

/// 委派合法性校验：防无限递归 / 循环 / 自委派 / 链过长。
/// 恒返回 `{ok: bool, reason: String}`，绝不抛异常。
Map<String, dynamic> validateDelegation({
  required String parentId,
  required String childId,
  required int depth,
  required int maxDepth,
  required List<String> chain,
}) {
  if (parentId.trim().isEmpty || childId.trim().isEmpty) {
    return _deny('委派标识为空：parentId 或 childId 不能为空');
  }
  if (parentId == childId) {
    return _deny('禁止自委派：parentId 与 childId 相同');
  }
  if (depth > maxDepth) {
    return _deny('超过递归深度上限：depth($depth) > maxDepth($maxDepth)');
  }
  if (chain.contains(childId)) {
    return _deny('检测到循环委派：childId 已在委派链中');
  }
  if (chain.length > kMaxDelegationChain) {
    return _deny(
        '委派链长度超过上限：${chain.length} > $kMaxDelegationChain');
  }
  return const <String, dynamic>{'ok': true, 'reason': '校验通过'};
}

/// 构造隔离子 Agent 的消息列表（role/content 结构）。
///
/// 隔离约定：system 仅含 spec.system + 最小委派说明 +（可选）截断的 context 摘要；
/// [history] 属于父 Agent 会话，刻意完全不注入，避免完整历史泄漏。
/// 本层不执行真实子循环，真实执行由 llm.dart 接线。
List<Map<String, dynamic>> buildDelegationMessages({
  required String task,
  required SubAgentSpec spec,
  String? context,
  List<Map<String, dynamic>>? history,
}) {
  final label =
      spec.name.trim().isNotEmpty ? spec.name.trim() : spec.id.trim();
  final sysParts = <String>[];
  if (spec.system.trim().isNotEmpty) sysParts.add(spec.system.trim());
  sysParts.add('【子 Agent 委派】'
      '${label.isEmpty ? '子 Agent' : '「$label」'}'
      '仅处理本次任务；父会话历史与工具权限已隔离，请勿请求完整上下文。');
  if (context != null && context.trim().isNotEmpty) {
    sysParts.add(
        '【上下文摘要】${_summarize(context.trim(), kContextMaxChars)}');
  }
  // [history] 有意不读取、不注入：它是隔离边界外的内容，零泄漏。
  return <Map<String, dynamic>>[
    <String, dynamic>{'role': 'system', 'content': sysParts.join('\n')},
    <String, dynamic>{'role': 'user', 'content': task},
  ];
}

/// 确定性委派规划：按 name/description/id/tools 与任务关键词的匹配打分，
/// 取最高分 agent 的 id（无 id 时回退 name）；平票取列表中靠前者；无匹配返回 null。
/// 纯确定性，无随机、无 IO。
String? planDelegation(String task, List<SubAgentSpec> agents) {
  final kws = _keywords(task);
  if (kws.isEmpty || agents.isEmpty) return null;
  String? bestId;
  var bestScore = 0;
  for (final dynamic a in agents) {
    if (a is! SubAgentSpec) continue;
    final id = a.id.trim();
    final name = a.name.trim();
    final identifier = id.isNotEmpty ? id : name;
    if (identifier.isEmpty) continue;
    final score = _scoreAgent(a, kws);
    if (score > bestScore) {
      bestScore = score;
      bestId = identifier;
    }
  }
  return bestId;
}

/// 归并子 Agent 执行结果为统一结构。summary 为 output 截断到 500 字符。
Map<String, dynamic> mergeDelegationResult({
  required String agentId,
  required String task,
  required bool ok,
  required String output,
  int elapsedMs = 0,
}) {
  return <String, dynamic>{
    'agentId': agentId,
    'task': task,
    'ok': ok,
    'output': output,
    'elapsedMs': elapsedMs,
    'summary': _summarize(output, kSummaryMaxChars),
  };
}

// ───────────────────────── 私有辅助 ─────────────────────────

Map<String, dynamic> _deny(String reason) =>
    <String, dynamic>{'ok': false, 'reason': reason};

String _asString(dynamic v, [String fallback = '']) {
  if (v == null) return fallback;
  if (v is String) return v;
  return v.toString();
}

int _asInt(dynamic v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

List<String> _asStringList(dynamic v) {
  if (v is String) return <String>[v];
  if (v is! List) return <String>[];
  final out = <String>[];
  for (final dynamic e in v) {
    if (e == null) continue;
    out.add(e.toString());
  }
  return out;
}

/// 仅支持 `*` 作为任意串的通配匹配；`'*'` 自身匹配一切。
bool _globMatch(String pattern, String value) {
  if (pattern == '*' || pattern == value) return true;
  if (!pattern.contains('*')) return false;
  final parts = pattern.split('*');
  final first = parts.first;
  if (!value.startsWith(first)) return false;
  var idx = first.length;
  for (var i = 1; i < parts.length - 1; i++) {
    final seg = parts[i];
    if (seg.isEmpty) continue;
    final found = value.indexOf(seg, idx);
    if (found < 0) return false;
    idx = found + seg.length;
  }
  final last = parts.last;
  if (last.isEmpty) return true;
  if (!value.endsWith(last)) return false;
  return value.length >= idx + last.length;
}

const Set<String> _stopWords = <String>{
  'the', 'a', 'an', 'of', 'to', 'and', 'or', 'is', 'are', 'please', 'help',
  'me', 'my', 'do', 'with', 'for', 'this', 'that', '帮我', '请帮', '一下',
  '一个', '这个', '那个', '进行', '相关', '需要', '可以', '以及', '我的',
};

/// 从任务抽取确定性关键词：ASCII 词（长度 ≥ 2，去停用词）+ CJK 二元组。
List<String> _keywords(String task) {
  final lower = task.toLowerCase();
  final seen = <String>{};
  final out = <String>[];
  for (final m in RegExp(r'[a-z0-9_]+').allMatches(lower)) {
    final w = m.group(0)!;
    if (w.length < 2 || _stopWords.contains(w)) continue;
    if (seen.add(w)) out.add(w);
  }
  for (final m in RegExp(r'[\u4e00-\u9fff]+').allMatches(lower)) {
    final run = m.group(0)!;
    if (run.length == 1) {
      if (seen.add(run)) out.add(run);
    } else {
      for (var i = 0; i < run.length - 1; i++) {
        final bg = run.substring(i, i + 2);
        if (_stopWords.contains(bg)) continue;
        if (seen.add(bg)) out.add(bg);
      }
    }
  }
  return out;
}

int _scoreAgent(SubAgentSpec a, List<String> kws) {
  final name = a.name.toLowerCase();
  final desc = a.description.toLowerCase();
  final id = a.id.toLowerCase();
  final tools = a.tools.map((t) => t.toLowerCase()).join(' ');
  var score = 0;
  for (final kw in kws) {
    if (name.contains(kw)) {
      score += 3;
    } else if (desc.contains(kw)) {
      score += 2;
    } else if (id.contains(kw) || tools.contains(kw)) {
      score += 1;
    }
  }
  return score;
}

/// 截断到 [maxChars] 字符；超长时末位用 '…' 标注，且不切断 UTF-16 代理对。
String _summarize(String text, int maxChars) {
  if (maxChars <= 0) return '';
  if (text.length <= maxChars) return text;
  var cut = maxChars - 1;
  if (cut > 0 && cut < text.length) {
    final u = text.codeUnitAt(cut - 1);
    if (u >= 0xD800 && u <= 0xDBFF) cut -= 1;
  }
  if (cut <= 0) return '…';
  return '${text.substring(0, cut)}…';
}

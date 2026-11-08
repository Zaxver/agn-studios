/// v1.4.23 链路核心纯函数集（一）：token 估算 / 上下文压缩 / 工具输出分级 /
/// 并行工具编排。纯 Dart SDK、零业务依赖、不 import 任何业务文件，便于独立测试。
library;

import 'dart:math' as math;

// ───────────────────────── 1) token 估算 ─────────────────────────

/// 真 token 估算（替代旧的 `c.length ~/ 2 + 8` 粗估）。
/// 中文（表意文字）按约 1.5 字符/token，英文（拉丁字母/数字）按约
/// 4 字符/token，标点/空白按约 2 字符/token；代码块内字符与标点适度加权。
/// 同字符数下中文估算明显高于英文（中文更「贵」），据此做上下文预算。
int estimateTokens(String text) {
  if (text.isEmpty) return 0;
  var cjk = 0;
  var latin = 0;
  var other = 0;
  var codeChars = 0;
  var inCode = false;
  for (final line in text.split('\n')) {
    final t = line.trim();
    if (t.startsWith('```')) {
      inCode = !inCode;
      other += t.length;
      continue;
    }
    for (final r in line.runes) {
      if (_isCjk(r)) {
        cjk++;
      } else if (_isLatin(r)) {
        latin++;
      } else {
        other++;
      }
      if (inCode) codeChars++;
    }
    other++; // 换行符按标点计
  }
  final base = cjk / 1.5 + latin / 4.0 + other / 2.0;
  final weighted = base + codeChars * 0.10; // 代码块/标点加权
  return weighted < 1 ? 1 : weighted.ceil();
}

/// 旧粗估（供 agent.ctx_estimator='legacy' 复现旧行为；不含消息开销）。
int legacyEstimateTokens(String text) => text.length ~/ 2;

/// 按配置选择估算器：'legacy' 用旧粗估，其余（含默认 'auto'）用真估算。
int Function(String) estimatorFor(String mode) =>
    mode.toLowerCase() == 'legacy' ? legacyEstimateTokens : estimateTokens;

bool _isCjk(int r) =>
    (r >= 0x4E00 && r <= 0x9FFF) ||
    (r >= 0x3400 && r <= 0x4DBF) ||
    (r >= 0x3040 && r <= 0x30FF) ||
    (r >= 0xAC00 && r <= 0xD7AF) ||
    (r >= 0xF900 && r <= 0xFAFF);

bool _isLatin(int r) =>
    (r >= 0x41 && r <= 0x5A) ||
    (r >= 0x61 && r <= 0x7A) ||
    (r >= 0x30 && r <= 0x39);

// ───────────────────────── 2) 上下文压缩 ─────────────────────────

/// 上下文压缩结果。
class HistoryCompression {
  /// 保留原文的消息（时间正序，原字段如 attachments 一并保留）。
  final List<Map<String, dynamic>> recent;

  /// 更早轮次的压缩摘要文本（已含明确标记）；无更早历史时为 ''。
  final String summary;

  const HistoryCompression(this.recent, this.summary);

  bool get hasSummary => summary.isNotEmpty;
}

/// 按 token 预算压缩历史：保留最近若干轮原文，更早轮次不再 `break` 丢弃，
/// 而是拼成一条明确标记的 system 摘要（不伪造 AI 发言）。
/// [messages] 时间正序；[maxTokens] 为「最近原文」的 token 预算。
HistoryCompression compressHistoryMessages(
  List<Map<String, dynamic>> messages, {
  required int maxTokens,
  int keepRecentTurns = 6,
  int perMessageOverhead = 8,
  int summarySnippetChars = 80,
  int summaryMaxEntries = 100,
  int Function(String)? estimate,
}) {
  if (messages.isEmpty) return const HistoryCompression(<Map<String, dynamic>>[], '');
  final est = estimate ?? estimateTokens;

  // 轮切分：一条 role='user' 开启新一轮。
  final turnOf = <int>[];
  var turn = -1;
  for (final m in messages) {
    if (m['role'] == 'user' || turn < 0) turn++;
    turnOf.add(turn);
  }
  final recentTurnStart = math.max(0, turn - keepRecentTurns + 1);
  final candidateIdx = <int>[
    for (var i = 0; i < messages.length; i++)
      if (turnOf[i] >= recentTurnStart) i,
  ];

  // 从最新往前按预算保留（预算放不下的并入摘要，不丢弃）。
  final kept = <int>{};
  var used = 0;
  for (var k = candidateIdx.length - 1; k >= 0; k--) {
    final i = candidateIdx[k];
    final c = (messages[i]['content'] ?? '') as String;
    final cost = est(c) + perMessageOverhead;
    if (used + cost > maxTokens && kept.isNotEmpty) continue;
    used += cost;
    kept.add(i);
  }
  final recent = <Map<String, dynamic>>[
    for (var i = 0; i < messages.length; i++)
      if (kept.contains(i)) messages[i],
  ];
  final older = <Map<String, dynamic>>[
    for (var i = 0; i < messages.length; i++)
      if (!kept.contains(i)) messages[i],
  ];
  return HistoryCompression(
    recent,
    older.isEmpty
        ? ''
        : _buildSummary(older, summarySnippetChars, summaryMaxEntries),
  );
}

String _buildSummary(
    List<Map<String, dynamic>> older, int snippetChars, int maxEntries) {
  final buf = StringBuffer();
  buf.writeln('以下为较早对话的压缩摘要（按时间顺序，非逐字记录；'
      '仅为上下文参考，不代表任何助手的原话或当前发言）：');
  final shown = math.min(older.length, maxEntries);
  for (var i = 0; i < shown; i++) {
    final m = older[i];
    final role = (m['role'] ?? '').toString();
    final label = role == 'user'
        ? '用户'
        : (role == 'assistant' ? '助手' : (role.isEmpty ? '记录' : role));
    final c =
        ((m['content'] ?? '') as String).replaceAll(RegExp(r'\s+'), ' ').trim();
    if (c.isEmpty) continue;
    final snippet =
        c.length > snippetChars ? '${c.substring(0, snippetChars)}…' : c;
    buf.writeln('- $label：$snippet');
  }
  if (older.length > shown) {
    buf.writeln('- …（另有 ${older.length - shown} 条更早记录，'
        '为控制上下文长度未逐条展开）');
  }
  return buf.toString().trimRight();
}

// ───────────────────────── 3) 工具输出分级 ─────────────────────────

/// 短结果原样；超长保留头尾 + 中间省略标记（含被截断字符数），不一刀切。
/// 返回文本长度不超过 [limit]（省略标记计入）。
String gradeToolOutput(String text, int limit) {
  if (limit <= 0 || text.length <= limit) return text;
  if (limit < 60) return '${text.substring(0, limit - 1)}…';
  const reserve = 56; // 预留省略标记空间
  final body = limit - reserve; // 头 + 尾总长
  final headLen = (body * 0.6).floor();
  final tailLen = body - headLen;
  final omitted = text.length - headLen - tailLen;
  final marker =
      '\n\n…（中间省略 $omitted 字符，原输出共 ${text.length} 字符）…\n\n';
  final out =
      '${text.substring(0, headLen)}$marker${text.substring(text.length - tailLen)}';
  return out.length <= limit ? out : out.substring(0, limit);
}

// ───────────────────────── 4) 并行工具编排 ─────────────────────────

/// 同一轮多个 tool_call 并行执行；Dart 的 Future.wait 保证返回结果列表与
/// [calls] 同序——先按原顺序收集结果，再依序 emit（保持事件顺序）。
Future<List<R>> runToolsInOrder<C, R>(
  List<C> calls,
  Future<R> Function(C call) run,
) =>
    Future.wait<R>(<Future<R>>[for (final c in calls) run(c)]);

/// 一轮并行工具调用的有序编排结果。
class ParallelToolRound {
  /// 依序 emit 的事件：先全部 tool_call（原顺序），再全部 tool_result（同一顺序）。
  final List<Map<String, dynamic>> events;

  /// 有序 parts 块（kind:'tool'，call 内含 output/success）。
  final List<Map<String, dynamic>> parts;

  /// 供 done/落库累积的执行记录。
  final List<Map<String, dynamic>> executed;

  /// 回灌上游的 tool 结果消息（role:'tool'）。
  final List<Map<String, dynamic>> followUp;

  const ParallelToolRound(
      this.events, this.parts, this.executed, this.followUp);
}

/// 纯函数：把并行收集的结果按原 call 顺序组装成有序事件与 parts 结构。
/// [calls] 每项含 {id, name, arguments, at}；[results] 与 [calls] 同序，
/// 每项含 {output, success, _event?}。
ParallelToolRound planParallelToolRound(
  List<Map<String, dynamic>> calls,
  List<Map<String, dynamic>> results,
) {
  final n = math.min(calls.length, results.length);
  final callEvents = <Map<String, dynamic>>[];
  final resultEvents = <Map<String, dynamic>>[];
  final parts = <Map<String, dynamic>>[];
  final executed = <Map<String, dynamic>>[];
  final followUp = <Map<String, dynamic>>[];

  Map<String, dynamic> meta(Map<String, dynamic> c) => <String, dynamic>{
        'id': c['id'],
        'name': (c['name'] ?? '') as String,
        'arguments': (c['arguments'] as Map?)?.cast<String, dynamic>() ??
            <String, dynamic>{},
        'at': (c['at'] as num?)?.toInt() ?? 0,
      };

  final ms = <Map<String, dynamic>>[
    for (var i = 0; i < n; i++) meta(calls[i]),
  ];

  // 先依序发射所有 tool_call 事件 + 添加有序 parts 块（不依赖结果）。
  for (final m in ms) {
    callEvents.add(<String, dynamic>{
      'type': 'tool_call',
      'name': m['name'],
      'arguments': m['arguments'],
      'id': m['id'],
      'at': m['at'],
    });
    parts.add(<String, dynamic>{
      'kind': 'tool',
      'call': <String, dynamic>{
        'id': m['id'],
        'name': m['name'],
        'arguments': m['arguments'],
        'at': m['at'],
      },
    });
  }
  // 再按原顺序回填结果、依序发射 tool_result。
  for (var i = 0; i < n; i++) {
    final m = ms[i];
    final r = results[i];
    final success = r['success'] == true;
    final output = r['output'];
    if (r['_event'] is Map) {
      resultEvents.add((r['_event'] as Map).cast<String, dynamic>());
    }
    final call = parts[i]['call'] as Map<String, dynamic>;
    call['output'] = output;
    call['success'] = success;
    resultEvents.add(<String, dynamic>{
      'type': 'tool_result',
      'id': m['id'],
      'name': m['name'],
      'success': success,
      'output': output,
      'at': m['at'],
    });
    executed.add(<String, dynamic>{
      'name': m['name'],
      'arguments': m['arguments'],
      'output': output,
      'success': success,
      'at': m['at'],
    });
    followUp.add(<String, dynamic>{
      'role': 'tool',
      'tool_call_id': m['id'],
      'content': output,
    });
  }
  return ParallelToolRound(
    <Map<String, dynamic>>[...callEvents, ...resultEvents],
    parts,
    executed,
    followUp,
  );
}

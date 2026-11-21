// v1.4.34 · 审计 D2：记忆自动巩固调度 + 实体/关系自动抽取建图（纯逻辑层）。
//
// 对标 Operit（AutoSave/Rebuild）+ RikkaHub（Consolidator+Scheduler）：
// AGN 图谱此前需手工 REST 写入、总结有但不定时建图。本文件补「自动」：
//   · consolidatorPrompt：抽取提示词（对话文本 → 实体/关系 JSON）；
//   · parseConsolidatorResult：LLM 输出容错解析（```json 围栏 / 裸 JSON
//     平衡提取 / 坏数据逐条跳过，绝不抛异常）；
//   · mergeIntoGraph：增量合并（节点同 id 合并、边全量追加、上限保护
//     防爆炸）；
//   · buildConsolidationTargets：会话 → 待巩固片段切分（从上次巩固点
//     到最新消息，超过 maxMessages 上限只取最新）；
//   · shouldRunConsolidation：调度判定（启用开关 + 到期时间 + 有新消息）。
//
// 真实 LLM 调用与定时器由 llm.dart 接线（复用 _callUpstreamOnce + 复用
// bootstrap 的 Timer 模式）。零 IO / 零网络，可离线完整验证。
library;
import 'dart:convert' show jsonDecode;

/// 一次巩固的默认目标消息数上限（防超长对话把上游撑爆）。
const int kConsolidatorMaxMessages = 40;

/// 图谱节点/边默认上限（防无限增长）。
const int kConsolidatorMaxNodes = 500;
const int kConsolidatorMaxEdges = 2000;

/// 巩固调度配置键：extras.v1428.memory_consolidation。
Map<String, dynamic> consolidationConfig(Map<String, dynamic> v1428Extras) {
  final c = v1428Extras['memory_consolidation'];
  return c is Map<String, dynamic> ? c : <String, dynamic>{};
}

/// 调度判定：是否应执行一轮自动巩固。
///
/// 条件（全部满足）：
///  ① enabled != false（默认关——用户显式开启才自动跑，不打扰）；
///  ② interval_minutes 到期（last_run + interval <= now，无 last_run 视为到期）；
///  ③ 有可巩固的新消息（会话消息数 > last_count，或无 last_count 且非空）。
bool shouldRunConsolidation({
  required Map<String, dynamic> config,
  required DateTime now,
  required int messageCount,
}) {
  if (config['enabled'] != true) return false;
  if (messageCount <= 0) return false;
  final lastCount = (config['last_count'] as num?)?.toInt();
  if (lastCount != null && messageCount <= lastCount) return false;
  final interval =
      (((config['interval_minutes'] ?? 60) as num?)?.toInt() ?? 60).clamp(1, 1440);
  final lastRun = config['last_run'] is String
      ? DateTime.tryParse(config['last_run'] as String)
      : null;
  if (lastRun == null) return true;
  return now.isAfter(lastRun.add(Duration(minutes: interval)));
}

/// 从会话消息切出「待巩固片段」：上次巩固点之后的消息（超上限取最新 N 条）。
List<Map<String, dynamic>> buildConsolidationTargets({
  required List<dynamic> messages,
  required Map<String, dynamic> config,
  int maxMessages = kConsolidatorMaxMessages,
}) {
  final lastCount = (config['last_count'] as num?)?.toInt() ?? 0;
  final start = lastCount.clamp(0, messages.length);
  final slice = messages.sublist(start);
  if (slice.length <= maxMessages) return slice.cast<Map<String, dynamic>>();
  return slice
      .sublist(slice.length - maxMessages)
      .cast<Map<String, dynamic>>();
}

/// 抽取提示词：对话 → {entities: [{id,label,kind}], relations: [{from,to,label,weight}]}。
String consolidatorPrompt(String conversationText) {
  return '你是记忆图谱构建器。从下面的对话内容中抽取实体与关系，'
      '输出严格的 JSON（不要输出任何其他文本）：\n'
      '{"entities": [{"id": "小写英文或数字id", "label": "实体名", "kind": "person|org|place|topic|thing|event"}], '
      '"relations": [{"from": "实体id", "to": "实体id", "label": "关系名", "weight": 0.0-1.0}]}\n'
      '\n'
      '规则：\n'
      '- 只抽取对话中明确出现的实体，不要虚构；\n'
      '- 关系必须是两个已出现实体之间的、对话中明确表达的关系；\n'
      '- weight 表示关系的紧密程度（0.0-1.0，不确定给 0.5）；\n'
      '- 没有实体时输出 {"entities": [], "relations": []}。\n'
      '\n'
      '对话内容：\n$conversationText';
}

/// LLM 输出 → {entities, relations}（容错解析，绝不抛异常）。
///
/// 容错：```json 围栏 / 裸 JSON 平衡块 / 字段缺失回落空表 / 单条坏数据
/// 跳过计数（skipped）。entities 的 id 空时用 label 兜底；relations 端点
/// 空整条跳过。
Map<String, dynamic> parseConsolidatorResult(String llmOutput) {
  final out = <String, dynamic>{
    'entities': <Map<String, dynamic>>[],
    'relations': <Map<String, dynamic>>[],
    'skipped': 0,
  };
  final j = _extractJsonObject(llmOutput);
  if (j == null) {
    out['parse_error'] = '未找到 JSON 对象';
    return out;
  }
  var skipped = 0;
  final ents = j['entities'];
  if (ents is List) {
    for (final e in ents) {
      if (e is! Map) {
        skipped++;
        continue;
      }
      var id = (e['id'] ?? '').toString().trim();
      final label = (e['label'] ?? e['name'] ?? '').toString().trim();
      if (id.isEmpty) id = label;
      if (id.isEmpty || label.isEmpty) {
        skipped++;
        continue;
      }
      (out['entities'] as List).add(<String, dynamic>{
        'id': id,
        'label': label,
        'kind': (e['kind'] ?? e['type'] ?? 'thing').toString().trim(),
      });
    }
  }
  final rels = j['relations'];
  if (rels is List) {
    for (final r in rels) {
      if (r is! Map) {
        skipped++;
        continue;
      }
      final from = (r['from'] ?? r['source'] ?? '').toString().trim();
      final to = (r['to'] ?? r['target'] ?? '').toString().trim();
      final label = (r['label'] ?? r['relation'] ?? '').toString().trim();
      if (from.isEmpty || to.isEmpty || label.isEmpty) {
        skipped++;
        continue;
      }
      final w = (r['weight'] as num?)?.toDouble();
      (out['relations'] as List).add(<String, dynamic>{
        'from': from,
        'to': to,
        'label': label,
        'weight': (w == null || w.isNaN) ? 0.5 : w.clamp(0.0, 1.0),
      });
    }
  }
  out['skipped'] = skipped;
  return out;
}

/// 增量合并进图谱 JSON（{nodes, edges} Map 形态，就地更新）。
///
/// 上限保护：节点超 [kConsolidatorMaxNodes] 停止追加新节点（已有节点
/// 更新照常）；边超 [kConsolidatorMaxEdges] 停止追加。返回统计。
Map<String, dynamic> mergeIntoGraph(
    Map<String, dynamic> graph, Map<String, dynamic> extraction) {
  var addedNodes = 0;
  var updatedNodes = 0;
  var addedEdges = 0;
  var capped = false;
  final nodes = (graph['nodes'] as List?) ?? <dynamic>[];
  final edges = (graph['edges'] as List?) ?? <dynamic>[];
  final byId = <String, Map>{};
  for (final n in nodes) {
    if (n is Map && n['id'] is String) byId[n['id'] as String] = n;
  }
  for (final e in (extraction['entities'] as List)) {
    final id = (e['id'] ?? '').toString();
    if (id.isEmpty) continue;
    final existing = byId[id];
    if (existing != null) {
      // 已有节点：更新 label/kind（保留原 props）
      existing['label'] = e['label'];
      existing['kind'] = e['kind'];
      updatedNodes++;
    } else if (nodes.length < kConsolidatorMaxNodes) {
      final n = <String, dynamic>{
        'id': id,
        'label': (e['label'] ?? id).toString(),
        'kind': (e['kind'] ?? 'thing').toString(),
      };
      nodes.add(n);
      byId[id] = n;
      addedNodes++;
    } else {
      capped = true;
    }
  }
  for (final r in (extraction['relations'] as List)) {
    if (edges.length >= kConsolidatorMaxEdges) {
      capped = true;
      break;
    }
    // 端点节点不存在 → 补占位（与 MemoryGraph.addEdge 同语义）
    for (final k in ['from', 'to']) {
      final id = (r[k] ?? '').toString();
      if (id.isEmpty) continue;
      if (!byId.containsKey(id) && nodes.length < kConsolidatorMaxNodes) {
        final n = <String, dynamic>{
          'id': id,
          'label': id,
          'kind': 'placeholder',
        };
        nodes.add(n);
        byId[id] = n;
        addedNodes++;
      }
    }
    edges.add(<String, dynamic>{
      'from': (r['from'] ?? '').toString(),
      'to': (r['to'] ?? '').toString(),
      'label': (r['label'] ?? '').toString(),
      'weight': r['weight'] ?? 0.5,
    });
    addedEdges++;
  }
  graph['nodes'] = nodes;
  graph['edges'] = edges;
  return <String, dynamic>{
    'added_nodes': addedNodes,
    'updated_nodes': updatedNodes,
    'added_edges': addedEdges,
    'capped': capped,
    'total_nodes': nodes.length,
    'total_edges': edges.length,
  };
}

/// 从文本提取首个平衡 JSON 对象（与 phone_agent 同款算法）。
Map<String, dynamic>? _extractJsonObject(String s) {
  var text = s;
  final fence =
      RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(text);
  if (fence != null) text = fence.group(1)!;
  final start = text.indexOf('{');
  if (start < 0) return null;
  var depth = 0;
  var inStr = false;
  var esc = false;
  for (var i = start; i < text.length; i++) {
    final ch = text[i];
    if (esc) {
      esc = false;
      continue;
    }
    if (ch == '\\' && inStr) {
      esc = true;
      continue;
    }
    if (ch == '"') inStr = !inStr;
    if (inStr) continue;
    if (ch == '{') depth++;
    if (ch == '}') {
      depth--;
      if (depth == 0) {
        final candidate = text.substring(start, i + 1);
        try {
          final j = jsonDecode(candidate);
          if (j is Map) return Map<String, dynamic>.from(j);
        } catch (_) {}
        return null;
      }
    }
  }
  return null;
}
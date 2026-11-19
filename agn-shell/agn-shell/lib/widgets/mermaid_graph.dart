// v1.4.28 新增：纯 Dart 解析 Mermaid flowchart/graph 子集 + 分层布局。
// 零 Flutter 依赖（仅 dart:core / dart:math），可在纯 dart 环境单测。
// 明确只支持 flowchart / graph TD|TB|LR|BT|RL 子集，时序图/甘特图等一律
// 回退（supported=false），绝不冒充全量 Mermaid。
library;

import 'dart:math' as math;

/// 纯二维点，替代 Flutter [Offset]，保证本文件不依赖 Flutter。
class Pt {
  const Pt(this.x, this.y);

  final double x;
  final double y;

  @override
  String toString() => 'Pt($x, $y)';
}

/// 解析后的节点；[shape] 取值：rect / round / diamond / circle。
class GraphNode {
  const GraphNode({
    required this.id,
    required this.label,
    required this.shape,
  });

  final String id;
  final String label;
  final String shape;
}

/// 解析后的连线；[label] 为边标签（可空）。
class GraphEdge {
  const GraphEdge({required this.from, required this.to, this.label});

  final String from;
  final String to;
  final String? label;
}

/// 解析结果。[supported] 为 false 表示该 Mermaid 类型/输入不支持图形渲染。
class MermaidGraph {
  const MermaidGraph({
    required this.nodes,
    required this.edges,
    this.direction = 'TD',
    this.supported = true,
    this.sequence,
  });

  final List<GraphNode> nodes;
  final List<GraphEdge> edges;
  final String direction;
  final bool supported;
  /// 审计 2026-11 §二.12：sequenceDiagram 解析结果（direction=='SEQ' 时非空）。
  final MermaidSequence? sequence;

  /// 空图 / 非法 / 不支持类型的统一静态标记。
  static const MermaidGraph unsupported = MermaidGraph(
    nodes: <GraphNode>[],
    edges: <GraphEdge>[],
    direction: 'TD',
    supported: false,
  );

  bool get isEmpty => nodes.isEmpty;

  int get nodeCount => nodes.length;
}

class _ParsedNode {
  const _ParsedNode(this.id, this.label, this.shape, this.explicit);

  final String id;
  final String label;
  final String shape;
  final bool explicit;
}

String _clean(String s) =>
    s.replaceAll('"', '').replaceAll("'", '').trim();

// ============ 审计 2026-11 §二.12：sequenceDiagram 子集 ============

/// 时序图参与者。
class SeqParticipant {
  const SeqParticipant(this.id, this.label);
  final String id;
  final String label;
}

/// 时序图消息（from → to，带文本）。
class SeqMessage {
  const SeqMessage(this.from, this.to, this.text, this.dashed);
  final String from;
  final String to;
  final String text;
  final bool dashed; // -\-\-> 虚线（异步/返回）；->\> 实线
}

/// 解析后的时序图。
class MermaidSequence {
  const MermaidSequence(this.participants, this.messages);
  final List<SeqParticipant> participants;
  final List<SeqMessage> messages;
}

/// 解析 sequenceDiagram 子集：participant/actor 声明 + ->>/-\-\-> 消息。
/// 非 sequenceDiagram 头部、或参与者数 <2 返回 null（交回上层降级）。
MermaidSequence? parseMermaidSequence(String code) {
  final lines = <String>[];
  for (final raw in code.split(RegExp(r'[\r\n]+'))) {
    final hash = raw.indexOf('%%');
    final line = (hash >= 0 ? raw.substring(0, hash) : raw).trim();
    if (line.isNotEmpty) lines.add(line);
  }
  if (lines.isEmpty) return null;
  if (!RegExp(r'^\s*sequenceDiagram\b', caseSensitive: false)
      .hasMatch(lines[0])) {
    return null;
  }
  final participants = <SeqParticipant>[];
  final labels = <String, String>{};
  void register(String id, String? label) {
    final l = label == null ? null : _clean(label);
    if (l != null && l.isNotEmpty) labels[id] = l;
    if (!participants.any((p) => p.id == id)) {
      participants.add(SeqParticipant(id, labels[id] ?? id));
    }
  }

  // 消息箭头用捕获组（-->> 虚线 / ->> 实线），参与者 id 睬独匹配含
  // \-：先匹配箭头再回退，避免箭头被 id 字符类吞掉。
  final msgRe = RegExp(
    r'^([A-Za-z0-9_.\-]*[A-Za-z0-9_])\s*(-->>|->>)\s*([A-Za-z0-9_.\-]*[A-Za-z0-9_])\s*:\s*(.*)$');
  final parRe = RegExp(
    r'^(?:participant|actor)\s+([A-Za-z0-9_.\-]+)(?:\s+(?:as)\s+(.+))?$',
    caseSensitive: false);
  for (var i = 1; i < lines.length; i++) {
    final line = lines[i];
    final pm = parRe.firstMatch(line);
    if (pm != null) {
      register(pm.group(1)!, pm.group(2));
      continue;
    }
    final mm = msgRe.firstMatch(line);
    if (mm != null) {
      register(mm.group(1)!, null);
      register(mm.group(3)!, null);
    }
  }
  if (participants.length < 2) return null;
  final messages = <SeqMessage>[];
  for (var i = 1; i < lines.length; i++) {
    final line = lines[i];
    if (parRe.hasMatch(line)) continue;
    final mm = msgRe.firstMatch(line);
    if (mm == null) continue; // Note/loop/alt 等高级语法如实跳过
    messages.add(SeqMessage(
      mm.group(1)!,
      mm.group(3)!,
      _clean(mm.group(4)!),
      mm.group(2) == '-->>',
    ));
  }
  return MermaidSequence(participants, messages);
}

String _labelOrId(String value, String id) {
  final c = _clean(value);
  return c.isEmpty ? id : c;
}

/// 把 `A[文字]` / `A(文字)` / `A{文字}` / `A((文字))` / 裸 `A` 解析成节点。
/// `explicit` 表示是否带形状定义（用于让显式定义覆盖先出现的裸引用）。
_ParsedNode _parseNodeToken(String raw) {
  final s = raw.trim();
  var m = RegExp(r'^([A-Za-z0-9_.\-]+)\(\((.*)\)\)$').firstMatch(s);
  if (m != null) {
    final id = m.group(1)!;
    return _ParsedNode(id, _labelOrId(m.group(2)!, id), 'circle', true);
  }
  m = RegExp(r'^([A-Za-z0-9_.\-]+)\[(.*)\]$').firstMatch(s);
  if (m != null) {
    final id = m.group(1)!;
    return _ParsedNode(id, _labelOrId(m.group(2)!, id), 'rect', true);
  }
  m = RegExp(r'^([A-Za-z0-9_.\-]+)\{(.*)\}$').firstMatch(s);
  if (m != null) {
    final id = m.group(1)!;
    return _ParsedNode(id, _labelOrId(m.group(2)!, id), 'diamond', true);
  }
  m = RegExp(r'^([A-Za-z0-9_.\-]+)\((.*)\)$').firstMatch(s);
  if (m != null) {
    final id = m.group(1)!;
    return _ParsedNode(id, _labelOrId(m.group(2)!, id), 'round', true);
  }
  m = RegExp(r'^([A-Za-z0-9_.\-]+)').firstMatch(s);
  final id = (m != null && m.group(1)!.isNotEmpty) ? m.group(1)! : s;
  return _ParsedNode(id, id, 'rect', false);
}

/// 纯函数：解析 flowchart/graph 子集；非法 / 空 / 不支持类型一律返回
/// [MermaidGraph.unsupported]（supported=false），全程不抛异常。
MermaidGraph parseMermaid(String code) {
  try {
    return _parseMermaid(code);
  } catch (_) {
    return MermaidGraph.unsupported;
  }
}

MermaidGraph _parseMermaid(String code) {
  if (code.trim().isEmpty) return MermaidGraph.unsupported;

  // 去 `%%` 注释并按换行 / 分号切分语句。
  final statements = <String>[];
  for (final raw in code.split(RegExp(r'[;\r\n]+'))) {
    final hash = raw.indexOf('%%');
    final line = (hash >= 0 ? raw.substring(0, hash) : raw).trim();
    if (line.isNotEmpty) statements.add(line);
  }
  if (statements.isEmpty) return MermaidGraph.unsupported;

  final header = RegExp(
    r'^(graph|flowchart)\s+(TD|TB|LR|BT|RL)\s*$',
    caseSensitive: false,
  ).firstMatch(statements[0]);
  if (header == null) {
    // 审计 2026-11 §二.12：sequenceDiagram 子集（参与者 + 消息）。
    final seq = parseMermaidSequence(code);
    if (seq != null) {
      return MermaidGraph(
        nodes: seq.participants
            .map((p) => GraphNode(id: p.id, label: p.label, shape: 'rect'))
            .toList(),
        edges: <GraphEdge>[],
        direction: 'SEQ',
        supported: true,
        sequence: seq,
      );
    }
    return MermaidGraph.unsupported;
  }
  final direction = header.group(2)!.toUpperCase();

  final nodeMap = <String, GraphNode>{};
  final defined = <String>{};
  final edges = <GraphEdge>[];

  GraphNode register(String token) {
    final p = _parseNodeToken(token);
    final existing = nodeMap[p.id];
    if (existing == null) {
      final n = GraphNode(id: p.id, label: p.label, shape: p.shape);
      nodeMap[p.id] = n;
      if (p.explicit) defined.add(p.id);
      return n;
    }
    if (p.explicit && !defined.contains(p.id)) {
      final n = GraphNode(id: p.id, label: p.label, shape: p.shape);
      nodeMap[p.id] = n;
      defined.add(p.id);
      return n;
    }
    return existing;
  }

  final opRe = RegExp(r'(==>|-\.->|-->|---)');
  for (var si = 1; si < statements.length; si++) {
    // 把 `-- text -->` 归一化为 `-->|text|`，统一边标签语法。
    final stmt = statements[si].replaceAllMapped(
      RegExp(r'--\s*([^>\-]+?)\s*-->'),
      (m) => '-->|${m.group(1)!.trim()}|',
    );
    final matches = opRe.allMatches(stmt).toList();
    if (matches.isEmpty) {
      register(stmt); // 孤立节点声明
      continue;
    }
    final segments = <String>[];
    var start = 0;
    for (final m in matches) {
      segments.add(stmt.substring(start, m.start));
      start = m.end;
    }
    segments.add(stmt.substring(start));

    final nodeIds = <String>[];
    for (var i = 0; i < segments.length; i++) {
      var seg = segments[i];
      String? label;
      if (i > 0) {
        final lm = RegExp(r'^\s*\|([^|]*)\|\s*(.*)$').firstMatch(seg);
        if (lm != null) {
          final t = lm.group(1)!.trim();
          label = t.isEmpty ? null : t;
          seg = lm.group(2)!;
        }
      }
      final node = register(seg);
      nodeIds.add(node.id);
      if (i > 0) {
        edges.add(GraphEdge(from: nodeIds[i - 1], to: node.id, label: label));
      }
    }
  }

  return MermaidGraph(
    nodes: nodeMap.values.toList(),
    edges: edges,
    direction: direction,
  );
}

/// 分层布局：按拓扑层级分配主轴坐标，同层按出现顺序分配交叉轴坐标。
/// TD/TB 纵向（层级→y），LR/RL 横向（层级→x，交换），BT/RL 反转层级方向。
/// 返回节点 id → 中心点 [Pt]；空图返回空 map。
Map<String, Pt> layoutGraph(
  MermaidGraph g, {
  double nodeW = 120,
  double nodeH = 48,
  double gapX = 60,
  double gapY = 40,
}) {
  final result = <String, Pt>{};
  if (g.isEmpty) return result;

  final level = <String, int>{for (final n in g.nodes) n.id: 0};
  for (var iter = 0; iter < g.nodes.length; iter++) {
    var changed = false;
    for (final e in g.edges) {
      final fl = level[e.from] ?? 0;
      final tl = level[e.to] ?? 0;
      if (tl < fl + 1) {
        level[e.to] = fl + 1;
        changed = true;
      }
    }
    if (!changed) break;
  }
  final maxLevel = level.values.fold<int>(0, (a, b) => math.max(a, b));

  final groups = <int, List<String>>{};
  for (final n in g.nodes) {
    groups.putIfAbsent(level[n.id] ?? 0, () => <String>[]).add(n.id);
  }

  final horizontal = g.direction == 'LR' || g.direction == 'RL';
  final reverse = g.direction == 'BT' || g.direction == 'RL';
  final mainStep = horizontal ? nodeW + gapX : nodeH + gapY;
  final crossStep = horizontal ? nodeH + gapY : nodeW + gapX;

  for (final entry in groups.entries) {
    final dl = reverse ? (maxLevel - entry.key) : entry.key;
    final ids = entry.value;
    for (var i = 0; i < ids.length; i++) {
      final main = dl * mainStep;
      final cross = i * crossStep;
      final x = horizontal ? main + nodeW / 2 : cross + nodeW / 2;
      final y = horizontal ? cross + nodeH / 2 : main + nodeH / 2;
      result[ids[i]] = Pt(x, y);
    }
  }
  return result;
}

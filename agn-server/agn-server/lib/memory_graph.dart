// v1.4.28 纯逻辑层：记忆图谱节点/关系编辑（路线清单 P2-13）。
// 本文件为纯逻辑层；REST 注册与主循环接线由主 agent 完成；ToolPkg 仅本地包，无任何在线分发。
// 仅依赖 dart:core（零 IO、零外部依赖、不引入任何新 pub 依赖），自成一体不 import 其它 lib。
// 图语义约定：
//   * 边按「无向关系」处理（neighbors / shortestPath 双向可达），relation / weight 仅作元数据；
//   * addEdge 在端点不存在时【自动补建占位节点】（kind=placeholder），保证图自洽、无悬空引用；
//   * 允许重复边与自环；removeNode 会一并删除全部关联边。
library;

// ---------------------------------------------------------------------------
// 容错小工具（与 research_kit.dart 同风格，但本文件自包含）
// ---------------------------------------------------------------------------

String _s(dynamic v) => v == null ? '' : (v is String ? v : v.toString());

double _toDouble(dynamic v, double fallback) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim()) ?? fallback;
  return fallback;
}

Map<String, dynamic> _asMap(dynamic v) {
  if (v is! Map) return <String, dynamic>{};
  final out = <String, dynamic>{};
  v.forEach((dynamic k, dynamic val) {
    out[_s(k)] = val;
  });
  return out;
}

/// 把任意值转成可被 jsonEncode 的结构，避免畸形输入抛异常。
dynamic _jsonSafe(dynamic v) {
  if (v == null || v is bool || v is num || v is String) return v;
  if (v is List) return v.map(_jsonSafe).toList();
  if (v is Map) {
    return v.map((dynamic k, dynamic val) =>
        MapEntry<String, dynamic>(_s(k), _jsonSafe(val)));
  }
  return _s(v);
}

/// 字符串数组容错：List / 逗号分号空格分隔串 / 其它一律空列表。
List<String> _stringList(dynamic v) {
  if (v is List) {
    return <String>[
      for (final dynamic e in v)
        if (_s(e).trim().isNotEmpty) _s(e).trim(),
    ];
  }
  if (v is String && v.trim().isNotEmpty) {
    return <String>[
      for (final p in v.split(RegExp(r'[\s,，;；]+')))
        if (p.trim().isNotEmpty) p.trim(),
    ];
  }
  return <String>[];
}

const String _kDefaultKind = 'memory';
const String _kDefaultRelation = 'related';
const double _kDefaultWeight = 1.0;

// ---------------------------------------------------------------------------
// 节点 / 边
// ---------------------------------------------------------------------------

/// 记忆图谱节点。props 携带任意附加属性（toJson 时做 jsonSafe 兜底）。
class GraphNode {
  final String id;
  final String label;
  final String kind;
  final Map<String, dynamic> props;

  const GraphNode({
    required this.id,
    this.label = '',
    this.kind = _kDefaultKind,
    this.props = const <String, dynamic>{},
  });

  /// 结构解析：非 Map / id 缺失或为空 → null，绝不抛异常。
  /// label 回落顺序 label → title → name → id；kind 回落 kind → type → 'memory'。
  static GraphNode? tryParse(dynamic v) {
    if (v is! Map) return null;
    final m = _asMap(v);
    final id = _s(m['id']).trim();
    if (id.isEmpty) return null;
    var label = _s(m['label']).trim();
    if (label.isEmpty) label = _s(m['title']).trim();
    if (label.isEmpty) label = _s(m['name']).trim();
    if (label.isEmpty) label = id;
    var kind = _s(m['kind']).trim();
    if (kind.isEmpty) kind = _s(m['type']).trim();
    if (kind.isEmpty) kind = _kDefaultKind;
    final props = m['props'] is Map
        ? _asMap(_jsonSafe(m['props']))
        : <String, dynamic>{};
    return GraphNode(id: id, label: label, kind: kind, props: props);
  }

  /// 与 [tryParse] 等价（非法输入同样返回 null），兼容常见的 fromJson 命名习惯。
  static GraphNode? fromJson(dynamic v) => tryParse(v);

  /// 空 label / kind 规范化回落，保证 toJson→tryParse→toJson 幂等。
  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'label': label.isEmpty ? id : label,
        'kind': kind.isEmpty ? _kDefaultKind : kind,
        'props': _jsonSafe(props),
      };
}

/// 记忆图谱关系边。weight 非有限值（NaN/Infinity）在 toJson / tryParse 中回落为 1.0，
/// 以保证 jsonEncode 永不抛异常。
class GraphEdge {
  final String from;
  final String to;
  final String relation;
  final double weight;

  const GraphEdge({
    required this.from,
    required this.to,
    this.relation = _kDefaultRelation,
    this.weight = _kDefaultWeight,
  });

  /// 结构解析：非 Map / from 或 to 缺失或为空 → null，绝不抛异常。
  /// 端点别名：source→from、target→to；relation 别名：rel → label。
  static GraphEdge? tryParse(dynamic v) {
    if (v is! Map) return null;
    final m = _asMap(v);
    var from = _s(m['from']).trim();
    if (from.isEmpty) from = _s(m['source']).trim();
    if (from.isEmpty) from = _s(m['src']).trim();
    var to = _s(m['to']).trim();
    if (to.isEmpty) to = _s(m['target']).trim();
    if (to.isEmpty) to = _s(m['dst']).trim();
    if (from.isEmpty || to.isEmpty) return null;
    var relation = _s(m['relation']).trim();
    if (relation.isEmpty) relation = _s(m['rel']).trim();
    if (relation.isEmpty) relation = _s(m['label']).trim();
    if (relation.isEmpty) relation = _kDefaultRelation;
    var weight = _toDouble(m['weight'], _kDefaultWeight);
    if (!weight.isFinite) weight = _kDefaultWeight;
    return GraphEdge(
        from: from, to: to, relation: relation, weight: weight);
  }

  /// 与 [tryParse] 等价（非法输入同样返回 null）。
  static GraphEdge? fromJson(dynamic v) => tryParse(v);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'from': from,
        'to': to,
        'relation': relation.isEmpty ? _kDefaultRelation : relation,
        'weight': weight.isFinite ? weight : _kDefaultWeight,
      };
}

// ---------------------------------------------------------------------------
// 图谱
// ---------------------------------------------------------------------------

/// 纯内存的记忆图谱：节点表 + 边表，零 IO。所有 dynamic 输入均容错不抛。
class MemoryGraph {
  final Map<String, GraphNode> _nodes = <String, GraphNode>{};
  final List<GraphEdge> _edges = <GraphEdge>[];

  /// 新增/覆盖节点：同 id 覆盖；id 为空则忽略。
  void addNode(GraphNode n) {
    if (n.id.isEmpty) return;
    _nodes[n.id] = n;
  }

  /// 删除节点及其全部关联边；返回该节点原本是否存在。
  bool removeNode(String id) {
    final existed = _nodes.remove(id) != null;
    if (existed) {
      _edges.removeWhere((e) => e.from == id || e.to == id);
    }
    return existed;
  }

  /// 新增关系：端点不存在时自动补建占位节点；端点为空则忽略整条边。
  /// 允许重复边与自环（自环不补建第二个节点）。
  void addEdge(GraphEdge e) {
    if (e.from.isEmpty || e.to.isEmpty) return;
    _ensure(e.from);
    if (e.to != e.from) _ensure(e.to);
    _edges.add(e);
  }

  void _ensure(String id) {
    if (!_nodes.containsKey(id)) {
      _nodes[id] = GraphNode(id: id, label: id, kind: 'placeholder');
    }
  }

  /// 与 [id] 直接相连的节点（无向、去重、按边插入顺序）；节点不存在返回空。
  List<GraphNode> neighbors(String id) {
    if (!_nodes.containsKey(id)) return <GraphNode>[];
    final seen = <String>{};
    final out = <GraphNode>[];
    for (final e in _edges) {
      final String other;
      if (e.from == id) {
        other = e.to;
      } else if (e.to == id) {
        other = e.from;
      } else {
        continue;
      }
      if (seen.contains(other)) continue;
      final n = _nodes[other];
      if (n == null) continue;
      seen.add(other);
      out.add(n);
    }
    return out;
  }

  /// 与 [id] 关联的全部边（含自环与重复边），返回副本以免影响内部状态。
  List<GraphEdge> edgesOf(String id) => List<GraphEdge>.from(
        _edges.where((e) => e.from == id || e.to == id),
      );

  /// 无向 BFS 最短路径（含起终点）。端点不存在 / 空串 / 不可达均返回空列表。
  List<String> shortestPath(String from, String to) {
    if (from.isEmpty || to.isEmpty) return <String>[];
    if (!_nodes.containsKey(from) || !_nodes.containsKey(to)) {
      return <String>[];
    }
    if (from == to) return <String>[from];
    final adj = _adjacency();
    final parent = <String, String>{};
    final visited = <String>{from};
    final queue = <String>[from];
    var head = 0; // 游标模拟队列，避免 dart:collection 依赖与 removeAt(0) 开销
    while (head < queue.length) {
      final cur = queue[head++];
      for (final next in adj[cur] ?? const <String>[]) {
        if (visited.contains(next)) continue;
        visited.add(next);
        parent[next] = cur;
        if (next == to) return _buildPath(parent, from, to);
        queue.add(next);
      }
    }
    return <String>[];
  }

  List<String> _buildPath(
      Map<String, String> parent, String from, String to) {
    final path = <String>[to];
    var p = to;
    while (p != from && parent.containsKey(p)) {
      p = parent[p]!;
      path.add(p);
    }
    if (path.last != from) return <String>[];
    return path.reversed.toList();
  }

  Map<String, List<String>> _adjacency() {
    final adj = <String, List<String>>{};
    void link(String a, String b) =>
        adj.putIfAbsent(a, () => <String>[]).add(b);
    for (final e in _edges) {
      if (!_nodes.containsKey(e.from) || !_nodes.containsKey(e.to)) {
        continue;
      }
      link(e.from, e.to);
      if (e.from != e.to) link(e.to, e.from);
    }
    return adj;
  }

  /// kind → 节点 id 列表（按节点插入顺序）。
  Map<String, List<String>> clustersByKind() {
    final out = <String, List<String>>{};
    for (final n in _nodes.values) {
      out.putIfAbsent(n.kind, () => <String>[]).add(n.id);
    }
    return out;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'nodes': <dynamic>[for (final n in _nodes.values) n.toJson()],
        'edges': <dynamic>[for (final e in _edges) e.toJson()],
      };

  /// 从图 JSON 恢复：非 Map/List 返回空图；nodes / edges 里的脏元素逐个跳过。
  /// 亦兼容「顶层直接是节点数组」的写法（此时无显式边）。
  static MemoryGraph fromJson(dynamic v) {
    final g = MemoryGraph();
    final dynamic nodes;
    final dynamic edges;
    if (v is Map) {
      final m = _asMap(v);
      nodes = m['nodes'];
      edges = m['edges'];
    } else if (v is List) {
      nodes = v;
      edges = null;
    } else {
      return g;
    }
    if (nodes is List) {
      for (final dynamic raw in nodes) {
        final n = GraphNode.tryParse(raw);
        if (n != null) g.addNode(n);
      }
    }
    if (edges is List) {
      for (final dynamic raw in edges) {
        final e = GraphEdge.tryParse(raw);
        if (e != null) g.addEdge(e);
      }
    }
    return g;
  }

  /// 从现有 memories 结构兼容导入：读 id / title / content / tags / space /
  /// kind|type / links|related|edges 字段，全部容错。
  ///   * 每条记忆 → 一个节点（缺 id 用 mem_<下标>；kind 回落 space → 'memory'）；
  ///   * 每个 tag → 一个 kind=tag 节点，记忆以 relation=tagged 连到它（共享 tag 即间接连通）；
  ///   * links / related / edges 中的显式关系在所有节点建好后统一补边（可复用真实节点）。
  static MemoryGraph fromMemories(List<Map<String, dynamic>> memories) {
    final g = MemoryGraph();
    final tagSeen = <String>{};
    final links = <GraphEdge>[];
    for (var i = 0; i < memories.length; i++) {
      final dynamic raw = memories[i];
      if (raw is! Map) continue;
      final m = _asMap(raw);
      var id = _s(m['id']).trim();
      if (id.isEmpty) id = 'mem_$i';
      var label = _s(m['title']).trim();
      if (label.isEmpty) label = _s(m['content']).trim();
      if (label.length > 40) label = label.substring(0, 40);
      if (label.isEmpty) label = id;
      var kind = _s(m['kind']).trim();
      if (kind.isEmpty) kind = _s(m['type']).trim();
      if (kind.isEmpty) kind = _s(m['space']).trim();
      if (kind.isEmpty) kind = _kDefaultKind;
      final tags = _stringList(m['tags']);
      g.addNode(GraphNode(
        id: id,
        label: label,
        kind: kind,
        props: <String, dynamic>{
          'content': _s(m['content']),
          'tags': tags,
          'space': _s(m['space']),
        },
      ));

      for (final t in tags) {
        final tagId = 'tag:$t';
        if (tagSeen.add(t)) {
          g.addNode(GraphNode(id: tagId, label: t, kind: 'tag'));
        }
        g.addEdge(GraphEdge(from: id, to: tagId, relation: 'tagged'));
      }

      for (final key in const <String>['links', 'related', 'edges']) {
        final dynamic lv = m[key];
        if (lv is List) {
          for (final dynamic item in lv) {
            if (item is Map) {
              final e = GraphEdge.tryParse(item);
              if (e != null) links.add(e);
            } else {
              final target = _s(item).trim();
              if (target.isNotEmpty) {
                links.add(
                    GraphEdge(from: id, to: target, relation: 'link'));
              }
            }
          }
        } else if (lv is String) {
          for (final target in _stringList(lv)) {
            links.add(GraphEdge(from: id, to: target, relation: 'link'));
          }
        }
      }
    }
    for (final e in links) {
      g.addEdge(e);
    }
    return g;
  }

  /// 统计：{nodes, edges, isolated(孤点数：无任何关联边), by_kind(Map<String,int>)}。
  Map<String, dynamic> stats() {
    final byKind = <String, int>{};
    for (final n in _nodes.values) {
      byKind[n.kind] = (byKind[n.kind] ?? 0) + 1;
    }
    final connected = <String>{};
    for (final e in _edges) {
      connected.add(e.from);
      connected.add(e.to);
    }
    var isolated = 0;
    for (final id in _nodes.keys) {
      if (!connected.contains(id)) isolated++;
    }
    return <String, dynamic>{
      'nodes': _nodes.length,
      'edges': _edges.length,
      'isolated': isolated,
      'by_kind': byKind,
    };
  }
}

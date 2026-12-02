/// v5 审计 P0-1 / P0-2 / P2-1（子代理子会话化）：纯函数数据层。
///
/// 背景（对照审计锚文本「delegateToSubAgent 不建会话不落库」）：此前子代理
/// 执行全程只返回结果 Map——不建 conversation、消息不落库，前端侧栏的
/// 「独立会话」是只读详情 sheet 空壳，运行记录内存级、重启即丢。
///
/// 本层提供：
/// - [createSubAgentConversation]：委派开始时建子会话（parent=主会话 id，
///   meta.sub_agent 带 agentId/task/depth，group='子代理'——侧栏按 group
///   隐藏，树由 parent 派生，对齐 dsh-go session 树语义）；
/// - [appendSubAgentTurn]：子代理每轮对话/工具执行落库（对话历史可回看）；
/// - [finishSubAgentConversation]：委派收尾（成功/失败摘要落库）；
/// - [subAgentChildIds] / [buildSubAgentTree]：侧栏树派生（主会话 → 子会话），
///   替换内存级 _subAgentRuns 生命周期。
///
/// 纯 Dart SDK，零业务依赖；落库经 [Store]（appendUserTurn/直写 messages）。
library;

import 'store.dart';

/// 子会话 meta.sub_agent 字段键（识别用，避免与既有 meta 键冲突）。
const String kSubAgentMetaKey = 'sub_agent';

/// 判定会话是否为子代理子会话（meta.sub_agent 存在即真）。
bool isSubAgentConversation(Map<String, dynamic> conv) =>
    (conv['meta'] is Map) && ((conv['meta'] as Map)[kSubAgentMetaKey] is Map);

/// 读子会话 meta.sub_agent（非子会话返回 null）。
Map<String, dynamic>? subAgentMetaOf(Map<String, dynamic> conv) {
  final meta = conv['meta'];
  if (meta is! Map) return null;
  final sa = meta[kSubAgentMetaKey];
  return sa is Map<String, dynamic>
      ? sa
      : (sa is Map ? Map<String, dynamic>.from(sa) : null);
}

/// 建子代理子会话。直接操作 [store.conversations]（不走
/// createConversation 的「新会话 N」标题逻辑，子会话标题即 agent 标识）。
///
/// [parentConvId] 为空（无 Zone 旧路径/REST 直调）时仍建——parent 留空串，
/// 树派生时挂到「无父会话」分区（不丢数据）。
Map<String, dynamic> createSubAgentConversation(
  Store store, {
  required String parentConvId,
  required String agentId,
  required String task,
  required int depth,
}) {
  final label = agentId.trim().isNotEmpty ? agentId.trim() : '自动匹配';
  final title = task.trim().length > 16
      ? '${task.trim().substring(0, 16)}…'
      : (task.trim().isEmpty ? '子代理 $label' : task.trim());
  final now = _now();
  final conv = <String, dynamic>{
    'id': 'sub-${DateTime.now().millisecondsSinceEpoch}-'
        '${(task.hashCode & 0xFFFF).toRadixString(16)}',
    'title': title,
    'createdAt': now,
    'updatedAt': now,
    // group='子代理'：默认侧栏列表按 group 过滤隐藏（对齐 dsh-go 抽屉策略：
    // 子会话从抽屉平铺列表隐藏，树在主会话下派生）。
    'group': '子代理',
    'parent': parentConvId,
    'messages': <Map<String, dynamic>>[],
    'meta': <String, dynamic>{
      kSubAgentMetaKey: <String, dynamic>{
        'agent_id': agentId,
        'depth': depth,
      },
    },
  };
  store.conversations.insert(0, conv);
  store.markDirty();
  return conv;
}

/// 子会话追加一条消息（role/content 直写，忠实搬运执行过程，
/// 不做标题推导等加工）。
void appendSubAgentTurn(
  Store store,
  String convId, {
  required String role,
  required String content,
  String? type,
}) {
  final conv = store.convById(convId);
  if (conv == null) return; // 会话被删：如实丢弃，不重建（不伪造）
  (conv['messages'] as List).add(<String, dynamic>{
    'id': 'm-${DateTime.now().millisecondsSinceEpoch}-'
        '${_seq++}',
    'role': role,
    'content': content,
    'timestamp': _now(),
    if (type != null && type.isNotEmpty) 'type': type,
  });
  conv['updatedAt'] = _now();
  store.markDirty();
}

int _seq = 0;

/// 委派收尾：落一条 system 摘要（ok/时长/轮数/执行工具），并把
/// meta.sub_agent.status 置 done/failed。幂等（重复收尾只追加一条摘要）。
void finishSubAgentConversation(
  Store store,
  String convId, {
  required bool ok,
  required int rounds,
  required int elapsedMs,
  String summary = '',
}) {
  final conv = store.convById(convId);
  if (conv == null) return;
  final meta = conv['meta'];
  if (meta is Map) {
    final sa = meta[kSubAgentMetaKey];
    if (sa is Map) {
      sa['status'] = ok ? 'done' : 'failed';
      sa['rounds'] = rounds;
      sa['elapsed_ms'] = elapsedMs;
      meta[kSubAgentMetaKey] = sa;
    }
  }
  (conv['messages'] as List).add(<String, dynamic>{
    'id': 'm-${DateTime.now().millisecondsSinceEpoch}-${_seq++}',
    'role': 'system',
    'type': 'delegation_result',
    'content': summary,
    'timestamp': _now(),
  });
  conv['updatedAt'] = _now();
  store.markDirty();
}

/// 主会话的子会话 id 列表（按创建时间正序——子代理执行顺序）。
List<String> subAgentChildIds(
  List<Map<String, dynamic>> conversations,
  String parentConvId,
) {
  final out = <_Child>[];
  for (final c in conversations) {
    if ((c['parent'] ?? '').toString() != parentConvId) continue;
    if (!isSubAgentConversation(c)) continue;
    out.add(_Child(
        (c['id'] ?? '').toString(),
        _timeKey((c['createdAt'] ?? '').toString()),
        conv: c));
  }
  out.sort((a, b) {
    final r = a.ts.compareTo(b.ts);
    return r != 0 ? r : a.id.compareTo(b.id);
  });
  return [for (final c in out) c.id];
}

class _Child {
  final String id;
  final int ts;
  final Map<String, dynamic> conv;
  const _Child(this.id, this.ts, {required this.conv});
}

/// 侧栏树节点视图（前端直接消费）：
/// {id, title, agent_id, status, rounds, elapsed_ms, depth}。
Map<String, dynamic> subAgentNodeOf(Map<String, dynamic> conv) {
  final sa = subAgentMetaOf(conv) ?? const <String, dynamic>{};
  return <String, dynamic>{
    'id': (conv['id'] ?? '').toString(),
    'title': (conv['title'] ?? '').toString(),
    'agent_id': (sa['agent_id'] ?? '').toString(),
    'status': (sa['status'] ?? 'running').toString(),
    'rounds': sa['rounds'] is int ? sa['rounds'] as int : null,
    'elapsed_ms': sa['elapsed_ms'] is int ? sa['elapsed_ms'] as int : null,
    'depth': sa['depth'] is int ? sa['depth'] as int : 0,
  };
}

int _timeKey(String s) {
  // 'yyyy-MM-dd HH:mm' 字典序 = 时间序；解析失败 0 兜底。
  final t = DateTime.tryParse(s.replaceAll(' ', 'T'));
  return t?.millisecondsSinceEpoch ?? 0;
}

String _now() {
  final t = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

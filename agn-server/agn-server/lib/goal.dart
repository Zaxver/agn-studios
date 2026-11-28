/// v1.4.34 审计 v4 需求清单（第 94 批）：目标系统（dsh /goal 移植，P1）。
///
/// 会话级目标跟踪，AI 围绕目标推进工作。存储方案：**meta 体系复用**——
/// 与 conversation_meta.dart 同款「meta 子 map + 顶层镜像」格式存 goal_state，
/// 复用既有 PATCH /meta 深合并、云同步、导出、前端 readConversationMeta
/// 全链路，独立文件反而要新造一套 REST/迁移/兼容逻辑，侵入更大。
///
/// 本文件纯函数（GoalState 纯数据 + 三态状态机），零业务依赖、零 IO。
library;

/// 目标状态：active（进行中）/ done（已完成）/ cleared（已清除）。
/// 三态语义与 REST 对齐：GET 返回的是状态快照，「未设定」= status: 'none'。
const List<String> kGoalStates = ['active', 'done', 'cleared'];

/// 目标数据（text + status + 时间戳）。`cleared` 态 text 置空。
Map<String, dynamic>? _readGoalRaw(Map<String, dynamic> conv) {
  final raw = conv['goal_state'];
  if (raw is Map) {
    final m = Map<String, dynamic>.from(raw);
    if (m.isNotEmpty) return m;
  }
  final meta = conv['meta'];
  if (meta is Map) {
    final g = meta['goal_state'];
    if (g is Map) return Map<String, dynamic>.from(g);
  }
  return null;
}

/// 读当前目标（纯快照）。未设定 → `null`；active/done 均返回
/// `{status, text, updated_at}`；非法状态按未设定处理。
Map<String, dynamic>? getGoal(Map<String, dynamic> conv) {
  final g = _readGoalRaw(conv);
  if (g == null) return null;
  final status = (g['status'] ?? '').toString();
  final text = (g['text'] ?? '').toString();
  if (status != 'active' && status != 'done') return null;
  if (text.isEmpty) return null;
  return {
    'status': status,
    'text': text,
    'updated_at': (g['updated_at'] ?? '').toString(),
  };
}

/// 纯函数：读取完整 goal_state（含 cleared 遗留，供 REST GET 直出）。
Map<String, dynamic> getGoalState(Map<String, dynamic> conv) {
  final g = _readGoalRaw(conv);
  if (g == null) return {'status': 'none', 'text': '', 'updated_at': ''};
  final status = (g['status'] ?? '').toString();
  final text = (g['text'] ?? '').toString();
  if (status != 'active' && status != 'done' && status != 'cleared') {
    return {'status': 'none', 'text': '', 'updated_at': ''};
  }
  if (status != 'cleared' && text.isEmpty) {
    return {'status': 'none', 'text': '', 'updated_at': ''};
  }
  return {
    'status': status,
    'text': text,
    'updated_at': (g['updated_at'] ?? '').toString(),
  };
}

/// 纯函数：setGoal——文本校验 + active 态写入；返回新 conv Map（不 mutate）。
Map<String, dynamic> setGoal(Map<String, dynamic> conv, String text) {
  final t = text.trim();
  if (t.isEmpty) {
    throw ArgumentError('text is required');
  }
  final g = {
    'status': 'active',
    'text': t,
    'updated_at': _nowIso(),
  };
  return _write(conv, g);
}

/// 纯函数：completeGoal——active → done；非法迁移抛 StateError。
Map<String, dynamic> completeGoal(Map<String, dynamic> conv) {
  final g = _readGoalRaw(conv);
  if (g == null) {
    throw StateError('goal not set');
  }
  final status = (g['status'] ?? '').toString();
  if (status != 'active') {
    throw StateError('cannot complete from $status');
  }
  return _write(conv, {
    'status': 'done',
    'text': (g['text'] ?? '').toString(),
    'updated_at': _nowIso(),
  });
}

/// 纯函数：clearGoal——active/done → cleared（text 清空）；未设定如实报错。
Map<String, dynamic> clearGoal(Map<String, dynamic> conv) {
  final g = _readGoalRaw(conv);
  if (g == null) {
    throw StateError('goal not set');
  }
  final status = (g['status'] ?? '').toString();
  if (status != 'active' && status != 'done') {
    throw StateError('cannot clear from $status');
  }
  return _write(conv, {
    'status': 'cleared',
    'text': '',
    'updated_at': _nowIso(),
  });
}

Map<String, dynamic> _write(Map<String, dynamic> conv, Map<String, dynamic> goal) {
  final result = Map<String, dynamic>.from(conv);
  result['goal_state'] = Map<String, dynamic>.from(goal);
  final meta = conv['meta'];
  if (meta is Map) {
    final m = Map<String, dynamic>.from(meta);
    m['goal_state'] = Map<String, dynamic>.from(goal);
    result['meta'] = m;
  }
  return result;
}

/// 纯函数：system prompt 注入文本构造（spec 定稿文案）。无 goal → 空串。
/// 仅 active 态注入（done/cleared/none 不注入——目标已结束不再约束模型）。
String goalPrompt(Map<String, dynamic> conv) {
  final g = getGoal(conv);
  if (g == null) return '';
  if (g['status'] != 'active') return '';
  final text = g['text'].toString();
  if (text.isEmpty) return '';
  return '【当前会话目标】$text（请围绕该目标推进工作，完成各步骤后向目标收敛）';
}

String _nowIso() => DateTime.now().toIso8601String();

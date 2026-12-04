/// v1.4.34 审计 v4 需求清单（第 94 批）：目标系统（dsh /goal 移植，P1）。
///
/// 会话级目标跟踪，AI 围绕目标推进工作。存储方案：**meta 体系复用**——
/// 与 conversation_meta.dart 同款「meta 子 map + 顶层镜像」格式存 goal_state，
/// 复用既有 PATCH /meta 深合并、云同步、导出、前端 readConversationMeta
/// 全链路，独立文件反而要新造一套 REST/迁移/兼容逻辑，侵入更大。
///
/// 本文件纯函数（GoalState 纯数据 + 三态状态机），零业务依赖、零 IO。
library;

/// 目标状态机（v5 P1-10：三态 → 五态）。
///
/// 语义（参照 dsh-go GoalPhase：active/paused/blocked/complete）：
/// - active：进行中，注入 system prompt，轮次引擎可续轮；
/// - paused：用户暂停（/goal pause），不注入、不续轮（可恢复 active）；
/// - blocked：被阻塞（等待外部输入/确认），不续轮（可恢复 active）；
/// - done：已完成；
/// - cleared：已清除（text 置空，REST GET 归一为 'none'）。
///
/// 兼容铁律：旧三态（active/done/cleared）语义逐字不变；paused/blocked
/// 是纯新增分支，存量数据无这两个值，零迁移成本。
const List<String> kGoalStates = [
  'active',
  'paused',
  'blocked',
  'done',
  'cleared'
];
/// v5 P1-10：paused/blocked 是否注入 system prompt（不注入——目标是
/// 「进行中」才约束模型，暂停/阻塞时模型行为回到无目标基线）。
const List<String> kGoalInjectableStates = ['active'];
/// v5 P1-10：goal 状态的可恢复映射（REST PATCH 用，非法迁移由调用方抛）。
/// paused/blocked → active 恢复；done/cleared → 只能走各自出口，不能复活。
const Map<String, List<String>> kGoalTransitions = {
  'active': ['paused', 'blocked', 'done', 'cleared'],
  'paused': ['active', 'blocked', 'cleared'],
  'blocked': ['active', 'paused', 'cleared'],
  'done': ['cleared'],
  'cleared': ['active'],
};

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

/// 读当前目标（纯快照）。未设定 → `null`；active/paused/blocked/done 均返回
/// `{status, text, updated_at}`；非法状态按未设定处理。
Map<String, dynamic>? getGoal(Map<String, dynamic> conv) {
  final g = _readGoalRaw(conv);
  if (g == null) return null;
  final status = (g['status'] ?? '').toString();
  final text = (g['text'] ?? '').toString();
  if (!kGoalStates.contains(status)) return null;
  if (status == 'cleared') return null;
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
  if (!kGoalStates.contains(status)) {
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
/// v5 P1-10：目标状态迁移（REST PATCH 通用入口）。
///
/// - 目标未设定 → StateError（先 setGoal）；
/// - 目标已处于 [to] 态 → 幂等返回原快照（不重写 updated_at）；
/// - 迁移非法（kGoalTransitions 白名单外）→ StateError；
/// - cleared 落盘时 text 清空（与 clearGoal 同口径）。
Map<String, dynamic> transitionGoal(
    Map<String, dynamic> conv, String to) {
  final g = _readGoalRaw(conv);
  if (g == null) {
    throw StateError('goal not set');
  }
  final from = (g['status'] ?? '').toString();
  final target = to.trim().toLowerCase();
  if (!kGoalStates.contains(target)) {
    throw ArgumentError('unsupported status: $target');
  }
  if (from == target) {
    return _write(conv, {
      'status': from,
      'text': (g['text'] ?? '').toString(),
      'updated_at': (g['updated_at'] ?? '').toString(),
    });
  }
  final allowed = kGoalTransitions[from] ?? const <String>[];
  if (!allowed.contains(target)) {
    throw StateError('cannot transition from $from to $target');
  }
  return _write(conv, {
    'status': target,
    'text': target == 'cleared' ? '' : (g['text'] ?? '').toString(),
    'updated_at': _nowIso(),
  });
}
/// v5 P1-10：目标轮次驱动——本轮结束后是否应自动续轮（发出下一轮
/// user 提示「围绕目标推进下一步」）。
///
/// 判据（参照 dsh-go round-driver，但保守起步）：
/// - goal 存在且状态为 active；
/// - 轮次计数 [rounds]（已完成轮数，从 goal_state.rounds 读，缺省 1——
///   setGoal 后第一轮已完成时）；
/// - 未达轮次上限 [maxRounds]（缺省 3；<=0 视为 1，至少跑一轮才停）；
/// - 会话最后一条消息是 assistant（有新产出才值得续轮，用户刚插话时
///   不抢方向盘——由用户主导）。
bool shouldDriveNextRound({
  required Map<String, dynamic>? goal,
  required int rounds,
  int maxRounds = 3,
  required List<Map<String, dynamic>> messages,
}) {
  if (goal == null) return false;
  if (goal['status'] != 'active') return false;
  if (goal['text'].toString().isEmpty) return false;
  final cap = maxRounds <= 0 ? 1 : maxRounds;
  if (rounds >= cap) return false;
  if (messages.isEmpty) return false;
  return messages.last['role'] == 'assistant';
}
/// v5 P1-10：续轮提示文本（用户轮注入，驱动模型围绕目标推进下一步）。
/// goal 非法 / 非 active → 空串（调用方据此跳过）。
String goalRoundPrompt(Map<String, dynamic>? goal, {int round = 2}) {
  if (goal == null) return '';
  if (goal['status'] != 'active') return '';
  final text = goal['text'].toString();
  if (text.isEmpty) return '';
  return '【目标轮次驱动】请围绕当前目标「$text」自主推进下一步工作'
      '（第 $round/$maxRoundDefault 轮）；若目标已达成，请明确说明并停止。';
}

/// 续轮上限默认值（与 shouldDriveNextRound 的缺省一致，供文案引用）。
const int maxRoundDefault = 3;
/// v5 P1-10：读已完成轮数（goal_state.rounds，缺省 0）。
/// 语义：rounds = 本目标下已成功完成的生成轮数（bumpGoalRounds 递增）。
int goalRoundCount(Map<String, dynamic> conv) {
  final g = _readGoalRaw(conv);
  if (g == null) return 0;
  final r = int.tryParse((g['rounds'] ?? 0).toString()) ?? 0;
  return r < 0 ? 0 : r;
}
/// v5 P1-10：轮次 +1（成功完成一轮时调用；纯函数，返回新 conv）。
/// 落 goal_state 与 meta.goal_state 双镜像（_write 同款口径）。
Map<String, dynamic> bumpGoalRounds(Map<String, dynamic> conv) {
  final g = _readGoalRaw(conv);
  if (g == null) return conv;
  final next = Map<String, dynamic>.from(g);
  next['rounds'] = goalRoundCount(conv) + 1;
  return _write(conv, next);
}
/// v5 P1-10：续轮上限（goal_state.max_rounds 覆盖，缺省 [maxRoundDefault]；
/// <=0 视为 1——至少跑一轮）。
int goalMaxRounds(Map<String, dynamic> conv) {
  final g = _readGoalRaw(conv);
  if (g == null) return maxRoundDefault;
  final m = int.tryParse((g['max_rounds'] ?? 0).toString()) ?? 0;
  return m > 0 ? m : maxRoundDefault;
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

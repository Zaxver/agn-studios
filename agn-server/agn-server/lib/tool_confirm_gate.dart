/// 审计 v3 报告 §7.5（第七十三批）：工具确认门协议。
///
/// 提问卡/授权卡（气泡级单选答复）的挂起-回传核心层：
/// - 模型调用命中 `config.extras.tool_confirm.tools` 名单的工具时，执行前
///   经 `onEvent({type:'confirm_request', id, tool, args})` 挂起等待；
/// - 前端气泡授权卡三态答复经 `POST /api/chat/confirm` 回传：
///   `allow`（允许本次）/ `allow_always`（允许本任务=本会话不再询问）/
///   `deny`（拒绝）；
/// - 超时（默认 30s，可注入短时限供测试）= 拒绝——工具结果如实写
///   「用户拒绝执行/确认超时」，绝不伪造成功；
/// - 会话级记忆：`allow_always` → 内存 Map<convId, Set<tool>>，
///   同会话该工具后续调用直接放行（不再发确认事件）。
///
/// 纯 Dart、零外部依赖；ID 生成与超时时长均可注入（测试不挂死）。
/// 与既有 v1.4.2 bridge 弹窗确认（`tool_confirm` WS 桥）并存：
/// 默认 `enabled:false` 全关，零回归。
library;

import 'dart:async';

/// 授权卡三态决定（REST 回传的归一化枚举）。
enum ConfirmDecision { allow, allowAlways, deny }

/// 解析回传 decision 字段：仅接受 'allow' / 'allow_always' / 'deny'，
/// 任何其他值（含 null/空/畸形）一律 null（端点侧按 400 拒绝，不静默放行）。
ConfirmDecision? parseConfirmDecision(dynamic v) {
  switch (v is String ? v.trim() : '') {
    case 'allow':
      return ConfirmDecision.allow;
    case 'allow_always':
      return ConfirmDecision.allowAlways;
    case 'deny':
      return ConfirmDecision.deny;
    default:
      return null;
  }
}

/// 单次挂起等待的对外可见形态（发事件用）。
class ConfirmPending {
  final String id;
  final String tool;
  final Map<String, dynamic> args;
  final String convId;
  const ConfirmPending(
      {required this.id, required this.tool, required this.args, required this.convId});
}

/// 挂起结果：用户决定 + 是否因超时（超时按拒绝处理，但如实标注）。
class ConfirmOutcome {
  final ConfirmDecision decision;
  final bool timedOut;
  const ConfirmOutcome(this.decision, {this.timedOut = false});
  factory ConfirmOutcome.timeout() => const ConfirmOutcome(ConfirmDecision.deny, timedOut: true);
}

/// 工具确认门（进程内注册表；由 LlmService 持有单例实例）。
class ToolConfirmGate {
  /// 等待时长（生产 30s；测试注入短时限）。
  final Duration timeout;
  /// ID 生成器（默认时间戳+序号；测试可注入定值）。
  final String Function() idGen;

  /// convId → 已 allow_always 的工具名集合（会话级记忆，内存态）。
  final Map<String, Set<String>> _sessionAllowed = {};

  /// id → 挂起的登记（await 侧与 REST 回传侧经此对接）。
  final Map<String, Completer<ConfirmOutcome>> _waiters = {};

  /// id → 挂起条目的会话归属（REST 回传的越权校验用）。
  final Map<String, ConfirmPending> _pendings = {};

  ToolConfirmGate({Duration? timeout, String Function()? idGen})
      : timeout = timeout ?? const Duration(seconds: 30),
        idGen = idGen ?? (() => 'cf${DateTime.now().microsecondsSinceEpoch}');

  /// 会话级放行判定：allow_always 过的工具不再确认（本会话内）。
  bool sessionAllows(String convId, String tool) =>
      _sessionAllowed[convId]?.contains(tool) ?? false;

  /// 记录 allow_always（同会话该工具后续直接放行）。
  void allowAlways(String convId, String tool) {
    _sessionAllowed.putIfAbsent(convId, () => <String>{});
    _sessionAllowed[convId]!.add(tool);
  }

  /// 会话放行表整体清空（仅测试用）。
  void resetSessions() => _sessionAllowed.clear();

  /// 当前挂起数（观测/测试用）。
  int get pendingCount => _waiters.length;

  /// 登记一次挂起：返回对外事件负载 + 结果 Future。
  /// 调用方负责发 `confirm_request` 事件；本方法只登记等待。
  PendingWait create(ConfirmPending p) {
    final c = Completer<ConfirmOutcome>();
    _waiters[p.id] = c;
    _pendings[p.id] = p;
    return PendingWait._(this, p, c.future);
  }

  /// 挂起存在性 + 会话归属校验（REST 回传越权防护）。
  /// convId 传空串 = 不校验会话（旧调用兼容）；非空时必须与登记一致。
  bool hasPending(String id, [String convId = '']) {
    final p = _pendings[id];
    if (p == null) return false;
    if (convId.isNotEmpty && p.convId != convId) return false;
    return true;
  }

  /// REST 回传入口：按 id 唤醒挂起方。返回 false = 无此挂起（迟到/伪造回传）。
  bool resolve(String id, ConfirmDecision decision) {
    final c = _waiters.remove(id);
    _pendings.remove(id);
    if (c == null || c.isCompleted) return false;
    c.complete(ConfirmOutcome(decision));
    return true;
  }

  /// 内部：超时清理（挂起侧超时后从注册表摘除，防迟到回传命中死条目）。
  void _drop(String id) {
    _waiters.remove(id);
    _pendings.remove(id);
  }
}

/// 一次挂起等待的句柄：`future` 挂到决定或超时为止。
class PendingWait {
  final ToolConfirmGate _gate;
  final ConfirmPending pending;
  final Future<ConfirmOutcome> future;
  PendingWait._(this._gate, this.pending, this.future);

  /// 等待结果（含超时=拒绝语义）。超时后自动从注册表摘除。
  Future<ConfirmOutcome> awaitDecision() async {
    try {
      return await future.timeout(_gate.timeout,
          onTimeout: () => ConfirmOutcome.timeout());
    } finally {
      _gate._drop(pending.id);
    }
  }

  /// 供前端事件的负载（与 create 入参一致）。
  Map<String, dynamic> eventPayload() => <String, dynamic>{
        'type': 'confirm_request',
        'id': pending.id,
        'tool': pending.tool,
        'args': pending.args,
        'conversation_id': pending.convId,
        'timeout_sec': _gate.timeout.inSeconds,
      };
}

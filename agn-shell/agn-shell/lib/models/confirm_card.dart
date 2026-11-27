// v3 审计报告 §7.5（第七十三批）：前端授权卡（气泡级单选答复）。
//
// 纯函数层（无 Widget、无 IO，测试友好）：
// - [ConfirmCardState]：授权卡状态机（等待 → 已决定/已超时）；
// - [decisionOf]：后端回传 decision 字符串 → 三态；
// - [remainingSeconds]：倒计时秒数（按 deadline 抖动取整，避免 29→28 跳变）；
// - [countdownText]：倒计时文案（tr 由调用方注入，保持本文件纯函数）；
// - [progressValue]：LinearProgressIndicator 的 0..1 进度。
//
// 真实 UI（_ConfirmCard Widget）在 main_screen.dart；回传经
// POST /api/chat/confirm {convId, id, decision}。
library;

/// 授权卡答复三态（与后端 decision 字符串一致）。
enum ConfirmChoice { allow, allowAlways, deny }

/// decision 字符串解析（前端发送侧）：任何非法值 → null（不发送、不改状态）。
ConfirmChoice? parseConfirmChoice(String? v) {
  switch (v) {
    case 'allow':
      return ConfirmChoice.allow;
    case 'allow_always':
      return ConfirmChoice.allowAlways;
    case 'deny':
      return ConfirmChoice.deny;
    default:
      return null;
  }
}

/// 答复 → REST 回传的 decision 字符串。
String confirmChoiceName(ConfirmChoice c) {
  switch (c) {
    case ConfirmChoice.allow:
      return 'allow';
    case ConfirmChoice.allowAlways:
      return 'allow_always';
    case ConfirmChoice.deny:
      return 'deny';
  }
}

/// 授权卡状态。
class ConfirmCardState {
  final String id;
  final String tool;
  final Map<String, dynamic> args;
  final String convId;
  /// 剩余等待毫秒数（由后端事件 timeout_sec 初始化，随时间递减）。
  final int remainingMs;
  /// 已作出的决定（null = 等待中）。
  final ConfirmChoice? choice;
  /// 超时（后端 30s 无答复按拒绝；前端本地倒计时到 0 同步显示已拒绝态）。
  final bool timedOut;
  const ConfirmCardState({
    required this.id,
    required this.tool,
    required this.args,
    required this.convId,
    required this.remainingMs,
    this.choice,
    this.timedOut = false,
  });

  ConfirmCardState copyWith({
    int? remainingMs,
    ConfirmChoice? choice,
    bool? timedOut,
  }) =>
      ConfirmCardState(
        id: id,
        tool: tool,
        args: args,
        convId: convId,
        remainingMs: remainingMs ?? this.remainingMs,
        choice: choice ?? this.choice,
        timedOut: timedOut ?? this.timedOut,
      );

  /// 交互锁：已决定或已超时后按钮不再响应。
  bool get settled => choice != null || timedOut;

  /// 从后端 confirm_request 事件构造。
  factory ConfirmCardState.fromEvent(Map<String, dynamic> ev) {
    final timeoutSec = ((ev['timeout_sec'] ?? 30) as num?)?.toInt() ?? 30;
    return ConfirmCardState(
      id: (ev['id'] ?? '').toString(),
      tool: (ev['tool'] ?? '').toString(),
      args: ev['args'] is Map
          ? Map<String, dynamic>.from(ev['args'] as Map)
          : <String, dynamic>{},
      convId: (ev['conversation_id'] ?? '').toString(),
      remainingMs: timeoutSec * 1000,
    );
  }
}

/// 倒计时剩余整秒（向上取整——剩余 200ms 显示 1s 而非 0s）。
int remainingSeconds(int remainingMs) =>
    (remainingMs / 1000).ceil().clamp(0, 1 << 30);

/// 倒计时进度（1.0 = 满额剩余；0.0 = 已到时）。
double progressValue(int remainingMs, int totalMs) {
  if (totalMs <= 0) return 0;
  final v = remainingMs / totalMs;
  if (v.isNaN) return 0;
  return v.clamp(0.0, 1.0);
}

/// 倒计时文案（tr 由调用方注入——本层保持纯函数，l10n 词条归属 UI 层）。
String countdownText(int remainingMs, String Function(String) tr) {
  final s = remainingSeconds(remainingMs);
  if (s <= 0) return tr('{p0} 秒后自动拒绝').replaceAll('{p0}', '0');
  return tr('{p0} 秒后自动拒绝').replaceAll('{p0}', '$s');
}

/// 已决定/超时后的状态描述键（调用方再 tr）。
String settledStateTextKey(ConfirmCardState s) {
  if (s.timedOut) return '确认超时，已自动拒绝';
  switch (s.choice) {
    case ConfirmChoice.allow:
      return '已允许';
    case ConfirmChoice.allowAlways:
      return '已允许（本任务不再询问）';
    case ConfirmChoice.deny:
      return '已拒绝';
    case null:
      return '';
  }
}
/// v4 审计 P0（第九十批）：防起火装置——内存 OOM 任务熔断（后端侧）。
///
/// 职责分工：
/// - 检测与终止在 Android 原生层（MemoryFireguard.kt：onTrimMemory →
///   killOrder 排序 → 逐个 kill 后台 shell → MethodChannel 通知 Flutter）；
/// - 本文件是后端的「事件落地 + 注入」：前端把 fireguard_kill 事件经
///   REST 转发到 LlmService 的 FireguardQueue，工具循环轮询消费，
///   向模型注入「内存耗尽，任务 X 已终止，请调整策略」提示。
///
/// 铁律（任务书口径）：绝不杀会话、不重启 App、不动前台服务、不动 UI——
/// 后端收到事件只做提示注入，会话与生成流照常继续。
library;

/// 前端转发来的 fireguard 事件（Kotlin 层 notifyFlutter 的镜像）。
class FireguardEvent {
  final String taskId;
  final String reason;
  final DateTime at;
  FireguardEvent({required this.taskId, required this.reason, DateTime? at})
      : at = at ?? DateTime.now();
}

/// fireguard 提示文案（纯函数，可测；含 taskId / 不含 taskId 两态）。
///
/// 文案口径（任务书原话）：「检测到内存耗尽，任务 <taskId> 已被终止，
/// 请调整策略（换小批次/换路径/放弃该步骤）」。taskId 为空时如实说
/// 「有后台任务已被终止」，不伪造任务号。
String fireguardNotice(FireguardEvent e) {
  final id = e.taskId.trim();
  if (id.isEmpty) {
    return '【系统提示】检测到内存耗尽，有后台任务已被系统终止，'
        '请调整策略（换小批次/换路径/放弃该步骤）。';
  }
  return '【系统提示】检测到内存耗尽，任务 $id 已被终止，'
      '请调整策略（换小批次/换路径/放弃该步骤）。';
}

/// 多条事件合并注入（同一次熔断杀了多个任务时合并为一段，避免刷屏）。
String renderFireguardNotices(List<FireguardEvent> events) {
  if (events.isEmpty) return '';
  final ids = events.map((e) => e.taskId.trim()).where((s) => s.isNotEmpty);
  final count = events.length;
  final one = events.length == 1;
  if (ids.isEmpty) {
    return '【系统提示】检测到内存耗尽，$count 个后台任务已被系统终止，'
        '请调整策略（换小批次/换路径/放弃该步骤）。';
  }
  if (one) return fireguardNotice(events.first);
  return '【系统提示】检测到内存耗尽，以下任务已被终止：${ids.join('、')}，'
      '请调整策略（换小批次/换路径/放弃该步骤）。';
}

/// Dart 侧 killOrder 镜像（Kotlin MemoryFireguard.killOrder 行为一致）：
/// 按 weight 从大到小排序，只保留 running 的任务。纯函数，可测。
List<Map<String, dynamic>> fireguardKillOrder(
    List<Map<String, dynamic>> tasks) {
  final alive = tasks.where((t) => t['running'] == true).toList();
  alive.sort((a, b) => ((b['weight'] as num?) ?? 0)
      .compareTo((a['weight'] as num?) ?? 0));
  return alive;
}

/// fireguard 事件队列（消费型——drain 后清空，与 BackgroundTaskBoard
/// .pendingNotifications 同语义，注入一次不重复）。
class FireguardQueue {
  final List<FireguardEvent> _events = [];

  /// 入队（REST /api/fireguard/report 落进来）。
  void report(String taskId, {String reason = 'memory'}) {
    _events.add(FireguardEvent(taskId: taskId, reason: reason));
  }

  /// 待注入事件数。
  int get length => _events.length;

  /// 取走全部待注入事件并清空（消费型）。
  List<FireguardEvent> drain() {
    if (_events.isEmpty) return const [];
    final out = List<FireguardEvent>.from(_events);
    _events.clear();
    return out;
  }

  /// 直接生成注入文案（空队列返回空串，严格 no-op）。
  String drainNotice() => renderFireguardNotices(drain());
}
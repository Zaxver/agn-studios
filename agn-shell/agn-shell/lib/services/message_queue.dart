// v1.4.34 · 审计 L6（第四十批）：消息队列离线排队（对标竞品）。
//
// 发送失败/后端离线时消息入队，后端恢复后自动重发（FIFO 保序）。
// 设计要点：
// - [enqueue]：入队（id 本地生成，conversationId 允许 null = 待建会话）；
// - [drain]：逐条重发，**FIFO 保序语义**——队首发送失败即停止，剩余
//   （含失败条目）原样保留，避免聊天上下文乱序；
// - [clear] / [size] / [isEmpty]：队列管理；
// - 可注入：[send] 发送回调（返回成败）、[persist] 持久化钩子（可选）、
//   [canSend] 发送前置检查（如后端就绪判断）。全部可 mock，测试友好。
// 持久化路线：pubspec 无 shared_preferences（不改依赖），生产接线用
// 内存队列 + 后端恢复时 drain；[persist] 钩子保留扩展位（后续如引入
// 持久化插件可无缝接入，接口已就绪）。
library;

class QueuedMessage {
  const QueuedMessage({
    required this.id,
    this.conversationId,
    required this.content,
    required this.queuedAt,
  });

  final String id;
  final String? conversationId; // null = 发送时待建会话
  final String content;
  final DateTime queuedAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'conversation_id': conversationId,
        'content': content,
        'queued_at': queuedAt.toIso8601String(),
      };

  factory QueuedMessage.fromJson(Map<String, dynamic> j) => QueuedMessage(
        id: (j['id'] ?? '').toString(),
        conversationId: j['conversation_id']?.toString(),
        content: (j['content'] ?? '').toString(),
        queuedAt:
            DateTime.tryParse((j['queued_at'] ?? '').toString()) ??
                DateTime.now(),
      );
}

class MessageQueueService {
  MessageQueueService({
    Future<bool> Function(String conversationId, String content)? send,
    Future<void> Function()? persist,
    bool Function()? canSend,
  })  : _send = send,
        _persist = persist,
        _canSend = canSend;

  final Future<bool> Function(String conversationId, String content)? _send;
  final Future<void> Function()? _persist;
  final bool Function()? _canSend;

  final List<QueuedMessage> _queue = [];

  /// 入队（不发送）。
  QueuedMessage enqueue(String? conversationId, String content) {
    final m = QueuedMessage(
      id: 'q${DateTime.now().microsecondsSinceEpoch}',
      conversationId: conversationId,
      content: content,
      queuedAt: DateTime.now(),
    );
    _queue.add(m);
    _persist?.call();
    return m;
  }

  /// 逐条重发（FIFO 保序）：队首失败即停，剩余原样保留。
  /// [canSend] 返回 false 时直接不尝试（如后端未就绪）。
  /// 返回本次成功发送条数。
  Future<int> drain() async {
    if (_canSend != null && !_canSend!()) return 0;
    var sent = 0;
    while (_queue.isNotEmpty) {
      final m = _queue.first;
      final ok = await (_send?.call(m.conversationId ?? '', m.content)
          ?? Future.value(false));
      if (!ok) break; // FIFO 保序：失败即停，剩余保留
      _queue.removeAt(0);
      sent++;
    }
    _persist?.call();
    return sent;
  }

  /// 清空。
  void clear() {
    _queue.clear();
    _persist?.call();
  }

  int get size => _queue.length;
  bool get isEmpty => _queue.isEmpty;
  List<QueuedMessage> snapshot() => List.unmodifiable(_queue);
}
// v1.4.30：并行对话的会话级生成任务表。
//
// 只做「并发上限 / 状态机 / 取消 / 超时清理 / 事件路由」的纯逻辑记账：
// 不碰 WS、不碰网络、零 pub 依赖，chat.dart / api_v1430.dart 负责接线。
library;
// 审计 2026-11 bug #8：版本字段收敛为全局常量（单一真源）。
import 'version.dart';

/// 生成任务状态机：
///   queued → running → (cancelling) → done / failed
/// queued/running/cancelling 视为 active（占用并发名额）。
enum ParallelTaskState { queued, running, cancelling, done, failed }

/// 单个会话的一次生成任务。
class ParallelChatTask {
  ParallelChatTask(this.convId, this.startedAt, {this.model = ''});

  final String convId;
  final DateTime startedAt;
  ParallelTaskState state = ParallelTaskState.queued;
  String model;

  /// 是否占用并发名额（尚未终结）。
  bool get active =>
      state == ParallelTaskState.queued ||
      state == ParallelTaskState.running ||
      state == ParallelTaskState.cancelling;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'conv_id': convId,
        'state': state.name,
        'model': model,
        'started_at': startedAt.toIso8601String(),
        'age_ms': DateTime.now().difference(startedAt).inMilliseconds,
      };
}

/// 会话级任务注册表。所有方法都是同步、幂等友好的纯记账操作。
class ParallelChatRegistry {
  ParallelChatRegistry({
    int maxConcurrent = 3,
    Duration staleAfter = const Duration(minutes: 10),
  })  : _maxConcurrent = maxConcurrent < 1 ? 1 : maxConcurrent,
        _staleAfter = staleAfter;

  int _maxConcurrent;
  final Duration _staleAfter;
  final Map<String, ParallelChatTask> _tasks = <String, ParallelChatTask>{};

  int get maxConcurrent => _maxConcurrent;

  int get _activeCount => _tasks.values.where((t) => t.active).length;

  /// 额外能力（对应契约 §5 /api/parallel/config「可调上限」）：把上限调整到
  /// 1..8，越界返回 false 且不修改。不影响已登记任务。
  bool setMaxConcurrent(int value) {
    if (value < 1 || value > 8) return false;
    _maxConcurrent = value;
    return true;
  }

  /// 登记一个生成任务。同 convId 已有 active 任务、或 active 数已达上限 → false
  ///（不抛异常）。同 convId 残留的是终态（done/failed）任务时覆盖重建。
  bool tryAcquire(String convId, {String model = ''}) {
    final existing = _tasks[convId];
    if (existing != null && existing.active) return false;
    if (_activeCount >= _maxConcurrent) return false;
    _tasks[convId] = ParallelChatTask(convId, DateTime.now(), model: model);
    return true;
  }

  /// queued → running；其它状态或不存在均返回 false（严格状态迁移）。
  bool markRunning(String convId) {
    final t = _tasks[convId];
    if (t == null || t.state != ParallelTaskState.queued) return false;
    t.state = ParallelTaskState.running;
    return true;
  }

  /// 置为 cancelling。不存在或已终结（done/failed）返回 false；重复 cancel
  /// 幂等（保持 cancelling 并返回 true）。
  bool cancel(String convId) {
    final t = _tasks[convId];
    if (t == null) return false;
    if (t.state == ParallelTaskState.done ||
        t.state == ParallelTaskState.failed) return false;
    t.state = ParallelTaskState.cancelling;
    return true;
  }

  bool isCancelled(String convId) =>
      _tasks[convId]?.state == ParallelTaskState.cancelling;

  /// 结束任务：默认 done，failed:true → failed。终态不可再变（幂等）；
  /// 不存在时静默返回（幂等）。
  void finish(String convId, {bool failed = false}) {
    final t = _tasks[convId];
    if (t == null) return;
    if (t.state == ParallelTaskState.done ||
        t.state == ParallelTaskState.failed) return;
    t.state = failed ? ParallelTaskState.failed : ParallelTaskState.done;
  }

  /// 从表中移除（幂等）。
  void release(String convId) {
    _tasks.remove(convId);
  }

  ParallelChatTask? byId(String convId) => _tasks[convId];

  /// 快照：新列表，按 startedAt 升序（元素仍是同一任务对象引用）。
  List<ParallelChatTask> get tasks {
    final snap = _tasks.values.toList();
    snap.sort((a, b) => a.startedAt.compareTo(b.startedAt));
    return snap;
  }

  Map<String, dynamic> summary() {
    int count(ParallelTaskState s) =>
        _tasks.values.where((t) => t.state == s).length;
    return <String, dynamic>{
      'ok': true,
      'total': _tasks.length,
      'active': _activeCount,
      'max_concurrent': _maxConcurrent,
      'running': count(ParallelTaskState.running),
      'cancelling': count(ParallelTaskState.cancelling),
      'done': count(ParallelTaskState.done),
      'failed': count(ParallelTaskState.failed),
      'version': agnSoftwareVersion,
      'tasks': tasks.map((t) => t.toJson()).toList(),
    };
  }

  /// 清理运行时长达到/超过 staleAfter 的任务（含卡在 active 的僵尸任务，
  /// 避免并发名额永久泄漏）。返回被清理的 convId 列表（按 startedAt 升序）。
  /// [now] 可注入以便确定性测试；省略时用 DateTime.now()。
  List<String> sweepStale([DateTime? now]) {
    final ref = now ?? DateTime.now();
    final stale = tasks
        .where((t) => ref.difference(t.startedAt) >= _staleAfter)
        .map((t) => t.convId)
        .toList();
    for (final id in stale) {
      _tasks.remove(id);
    }
    return stale;
  }

  /// 给 WS 事件补 conversation_id（与 chat.dart 现有 emit 语义一致）：
  /// 返回新的 Map、不修改入参；事件里已有 conversation_id 时绝不覆盖。
  static Map<String, dynamic> tagEvent(
      String convId, Map<String, dynamic> ev) {
    final out = Map<String, dynamic>.from(ev);
    if (!out.containsKey('conversation_id')) {
      out['conversation_id'] = convId;
    }
    return out;
  }
}

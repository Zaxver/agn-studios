/// v1.4.26 纯函数运行时层：单工具编排（超时/重试/取消）、执行前后 Hook、
/// 沙箱路径白名单、进度文案、统计、后台任务与结束通知。
/// 纯 Dart SDK（仅复用 tool_permissions.dart 的权限策略），零业务接线。
library;

import 'tool_permissions.dart';

int _asInt(dynamic v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

int _avgMs(int sum, int count) => count == 0 ? 0 : sum ~/ count;

/// hook 是否对 <tool> 生效：phase 匹配、未被禁用、tool 为 '*' 或同名。
/// enabled 缺省（null）视为启用，只有显式 false 才禁用；类型异常项跳过。
bool _hookApplies(String tool, Map<String, dynamic> hook, String phase) {
  if (hook['phase'] != phase) return false;
  if (hook['enabled'] == false) return false;
  final t = hook['tool'];
  if (t is! String) return false;
  return t == '*' || t == tool;
}

// ---------------------------------------------------------------------------
// 单工具运行计划
// ---------------------------------------------------------------------------

class ToolRuntimePlan {
  final String tool;
  final int timeoutSeconds;
  final int maxRetries;
  final int backoffMs;
  final bool cancellable;
  final String policy;

  const ToolRuntimePlan(
    this.tool,
    this.timeoutSeconds,
    this.maxRetries,
    this.backoffMs,
    this.cancellable,
    this.policy,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tool': tool,
        'timeoutSeconds': timeoutSeconds,
        'maxRetries': maxRetries,
        'backoffMs': backoffMs,
        'cancellable': cancellable,
        'policy': policy,
      };
}

/// cfg = {tool_timeouts:{name:sec}, tool_retries:{name:n},
///        tool_backoff_ms:300, tool_cancellable:[...], permissions:{...}}
ToolRuntimePlan runtimePlanFor(String tool, Map<String, dynamic> cfg) {
  var timeout = 20;
  final tm = cfg['tool_timeouts'];
  if (tm is Map && tm[tool] != null) timeout = _asInt(tm[tool], 20);
  timeout = timeout.clamp(1, 300).toInt();

  var retries = 0;
  final rm = cfg['tool_retries'];
  if (rm is Map && rm[tool] != null) retries = _asInt(rm[tool], 0);
  retries = retries.clamp(0, 5).toInt();

  var backoff = 300;
  if (cfg['tool_backoff_ms'] != null) {
    backoff = _asInt(cfg['tool_backoff_ms'], 300);
  }
  backoff = backoff.clamp(0, 5000).toInt();

  // 默认 true；列表存在时以「是否包含该工具」为准。
  var cancellable = true;
  final cc = cfg['tool_cancellable'];
  if (cc is List) {
    cancellable = cc.map((e) => e.toString()).contains(tool);
  }

  final policy =
      ToolPermissionSet.fromConfig(cfg['permissions']).policyOf(tool).name;

  return ToolRuntimePlan(
      tool, timeout, retries, backoff, cancellable, policy);
}

// ---------------------------------------------------------------------------
// 执行前 / 执行后 Hook
// ---------------------------------------------------------------------------

/// 按顺序对每个匹配 hook 应用 drop → rename → set（set 最后覆盖）。
/// 返回新 Map，不修改原 args。
Map<String, dynamic> applyPreHooks(String tool, Map<String, dynamic> args,
    List<Map<String, dynamic>> hooks) {
  final result = Map<String, dynamic>.from(args);
  for (final hook in hooks) {
    if (!_hookApplies(tool, hook, 'pre')) continue;

    final drop = hook['drop'];
    if (drop is List) {
      for (final k in drop) {
        result.remove(k.toString());
      }
    }

    final rename = hook['rename'];
    if (rename is Map) {
      rename.forEach((oldK, newK) {
        final o = oldK.toString();
        if (result.containsKey(o)) {
          result[newK.toString()] = result.remove(o);
        }
      });
    }

    final set = hook['set'];
    if (set is Map) {
      set.forEach((k, v) {
        result[k.toString()] = v;
      });
    }
  }
  return result;
}

/// 按顺序对每个匹配 hook 应用 replace → truncate → prefix/suffix。
String applyPostHooks(
    String tool, String output, List<Map<String, dynamic>> hooks) {
  var result = output;
  for (final hook in hooks) {
    if (!_hookApplies(tool, hook, 'post')) continue;

    final replace = hook['replace'];
    if (replace is Map) {
      replace.forEach((from, to) {
        result = result.replaceAll(from.toString(), to.toString());
      });
    }

    final n = _asInt(hook['truncate'], 0);
    if (n > 0 && result.length > n) {
      result = '${result.substring(0, n)}…（已截断）';
    }

    final prefix = hook['prefix'];
    if (prefix != null) result = '$prefix$result';
    final suffix = hook['suffix'];
    if (suffix != null) result = '$result$suffix';
  }
  return result;
}

// ---------------------------------------------------------------------------
// 沙箱路径白名单
// ---------------------------------------------------------------------------

/// 归一化为小写分段；遇到 '..' 且栈空（逃逸）返回 null。
List<String>? _pathSegments(String p) {
  final normalized = p.replaceAll('\\', '/').toLowerCase();
  final segments = <String>[];
  for (final part in normalized.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (segments.isEmpty) return null;
      segments.removeLast();
    } else {
      segments.add(part);
    }
  }
  return segments;
}

bool _segmentsUnder(List<String> pathSegs, List<String> baseSegs) {
  if (baseSegs.length > pathSegs.length) return false;
  for (var i = 0; i < baseSegs.length; i++) {
    if (pathSegs[i] != baseSegs[i]) return false;
  }
  return true;
}

/// 判断 path 归一化后是否落在 root 或 allowedRoots 任一项之下。
/// 含 '..' 逃逸一律 false；root 为空时只按 allowedRoots 判断；
/// 大小写不敏感，兼容 Windows 的 \ 与 /。
bool isPathAllowed(String root, String path, List<String> allowedRoots) {
  final pathSegs = _pathSegments(path);
  if (pathSegs == null) return false;

  final bases = <String>[];
  if (root.trim().isNotEmpty) bases.add(root);
  bases.addAll(allowedRoots);

  for (final b in bases) {
    final baseSegs = _pathSegments(b);
    if (baseSegs == null) continue;
    if (_segmentsUnder(pathSegs, baseSegs)) return true;
  }
  return false;
}

// ---------------------------------------------------------------------------
// 工具执行统计
// ---------------------------------------------------------------------------

class _Bucket {
  int total = 0;
  int success = 0;
  int failed = 0;
  int totalMs = 0;
}

class ToolStats {
  int _total = 0;
  int _success = 0;
  int _failed = 0;
  int _totalMs = 0;
  final Map<String, _Bucket> _byTool = <String, _Bucket>{};

  ToolStats();

  void record(String tool,
      {required bool success, required int durationMs}) {
    _total++;
    _totalMs += durationMs;
    if (success) {
      _success++;
    } else {
      _failed++;
    }
    final b = _byTool.putIfAbsent(tool, () => _Bucket());
    b.total++;
    b.totalMs += durationMs;
    if (success) {
      b.success++;
    } else {
      b.failed++;
    }
  }

  Map<String, dynamic> snapshot() => <String, dynamic>{
        'total': _total,
        'success': _success,
        'failed': _failed,
        'avg_ms': _avgMs(_totalMs, _total),
        'by_tool': <String, dynamic>{
          for (final e in _byTool.entries)
            e.key: <String, dynamic>{
              'total': e.value.total,
              'success': e.value.success,
              'failed': e.value.failed,
              'avg_ms': _avgMs(e.value.totalMs, e.value.total),
            },
        },
      };

  void reset() {
    _total = 0;
    _success = 0;
    _failed = 0;
    _totalMs = 0;
    _byTool.clear();
  }
}

// ---------------------------------------------------------------------------
// 后台任务与结束通知
// ---------------------------------------------------------------------------

class BackgroundTask {
  final String id;
  final String tool;
  final String state; // pending/running/done/failed/cancelled
  final String output;
  final int startedAtMs;
  final int? finishedAtMs;

  const BackgroundTask({
    required this.id,
    required this.tool,
    required this.state,
    this.output = '',
    required this.startedAtMs,
    this.finishedAtMs,
  });

  BackgroundTask withState(String state,
      {String? output, int? finishedAtMs}) =>
      BackgroundTask(
        id: id,
        tool: tool,
        state: state,
        output: output ?? this.output,
        startedAtMs: startedAtMs,
        finishedAtMs: finishedAtMs ?? this.finishedAtMs,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'tool': tool,
        'state': state,
        'output': output,
        'startedAtMs': startedAtMs,
        'finishedAtMs': finishedAtMs,
      };

  bool get isTerminal =>
      state == 'done' || state == 'failed' || state == 'cancelled';
}

class BackgroundTaskBoard {
  final Map<String, BackgroundTask> _tasks = <String, BackgroundTask>{};
  final Set<String> _notified = <String>{};
  int _seq = 0;

  BackgroundTaskBoard();

  BackgroundTask start(String tool, {int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    _seq++;
    final id = 'bg-$now-$_seq';
    final task = BackgroundTask(
      id: id,
      tool: tool,
      state: 'running',
      startedAtMs: now,
    );
    _tasks[id] = task;
    return task;
  }

  BackgroundTask? get(String id) => _tasks[id];

  bool finish(String id, String state, String output, {int? nowMs}) {
    final t = _tasks[id];
    if (t == null) return false;
    _tasks[id] = t.withState(
      state,
      output: output,
      finishedAtMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
    return true;
  }

  bool cancel(String id, {int? nowMs}) {
    final t = _tasks[id];
    if (t == null) return false;
    _tasks[id] = t.withState(
      'cancelled',
      finishedAtMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
    return true;
  }

  /// 返回所有 isTerminal 且未通知过的任务，并标记已通知（幂等）。
  List<Map<String, dynamic>> pendingNotifications() {
    final result = <Map<String, dynamic>>[];
    for (final t in _tasks.values) {
      if (!t.isTerminal || _notified.contains(t.id)) continue;
      result.add(<String, dynamic>{
        'id': t.id,
        'tool': t.tool,
        'state': t.state,
        'output': t.output,
        'title': '后台任务 ${t.tool} 已结束',
        'body': t.output.isEmpty
            ? '状态：${t.state}'
            : '状态：${t.state}，输出：${t.output}',
      });
      _notified.add(t.id);
    }
    return result;
  }

  int get size => _tasks.length;

  /// v1.4.26 主接线：列出全部任务（含运行中），按开始时间倒序。
  /// 供 /api/advanced/tasks 展示任务板；不改变既有通知语义。
  List<Map<String, dynamic>> list() {
    final all = _tasks.values.map((t) => t.toJson()).toList();
    all.sort((a, b) => (b['startedAtMs'] as int? ?? 0)
        .compareTo(a['startedAtMs'] as int? ?? 0));
    return all;
  }

  /// v1.4.26 主接线：删除任务记录，返回该 id 此前是否存在。
  bool remove(String id) {
    final existed = _tasks.containsKey(id);
    _tasks.remove(id);
    _notified.remove(id);
    return existed;
  }
}

// ---------------------------------------------------------------------------
// 进度文案
// ---------------------------------------------------------------------------

String toolProgressLine(String tool, String state, {int? elapsedMs}) {
  final base = '工具 $tool：$state';
  if (elapsedMs == null) return base;
  return '$base（用时 ${elapsedMs}ms）';
}

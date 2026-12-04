/// v4 需求清单 13-F（第 109 批）：Patch 高权限包管理 —— 前端纯函数与常量。
///
/// 拆出来是为了可测：[PatchCountdown] 状态机与动画常量都是纯数据/纯逻辑，
/// 不依赖 Widget 树，widget 测试里直接断言而不必 pump 动画。
///
/// 边界如实声明：本批为纯框架（无可用包、无公开渠道），此处不内置任何包
/// 样本，也不提供获取途径；列表空态即真实空态。
library;

import 'agn_api.dart';

// ================================================================
// 3 秒确认倒计时（启用前置，不可跳过）
// ================================================================

/// 倒计时总秒数（规格：3 秒确认，期间按钮禁用）。
const int kPatchConfirmCountdownSeconds = 3;

/// 倒计时状态机（纯函数式：每次 tick 返回新状态，不改自身）。
///
/// 规格：3 → 2 → 1 → 可点。因此 [remaining] > 0 时 [canConfirm] 恒 false，
/// 减到 0 才允许点；中途 tick 不会让状态回退（幂等保护）。
class PatchCountdown {
  /// 剩余秒数（3 起步，0 = 可确认）。
  final int remaining;

  const PatchCountdown(this.remaining);

  /// 初始状态：3 秒。
  const PatchCountdown.start() : this(kPatchConfirmCountdownSeconds);

  /// 是否可点确认（倒计时结束）。
  bool get canConfirm => remaining <= 0;

  /// 按钮文案：'3'/'2'/'1' → 可确认时由 UI 换成「确认启用」。
  String get label => remaining > 0 ? '$remaining' : '';

  /// 走一格（1 秒）。已到 0 保持不变（不回退、不变负）。
  PatchCountdown tick() =>
      remaining <= 0 ? const PatchCountdown(0) : PatchCountdown(remaining - 1);

  /// 生成完整序列便于测试/调试：3 秒配置 → [3,2,1,0]。
  /// （含起点与终点，共 seconds+1 个状态。）
  static List<int> sequence([int seconds = kPatchConfirmCountdownSeconds]) {
    final out = <int>[];
    var s = PatchCountdown(seconds);
    out.add(s.remaining);
    while (!s.canConfirm) {
      s = s.tick();
      out.add(s.remaining);
    }
    return out;
  }

  @override
  String toString() => 'PatchCountdown($remaining)';
}

// ================================================================
// 执行界面 / 完成动画常量（测试断言这些值不被随意改动）
// ================================================================

/// 完成动画：红底白字长方形从屏幕底部推入时长（ms）。
const int kPatchBannerDurationMs = 700;

/// 完成动画曲线：规格指定 Curves.easeOutCubic。
const String kPatchBannerCurveName = 'easeOutCubic';

/// 动画完成后停留时长（ms），3 秒后进入主界面。
const int kPatchBannerHoldMs = 3000;

/// 创可贴图标旋转角度（弧度，45° —— 两个 Icon 叠加交叉成十字）。
const double kPatchIconRotationRadians = 0.7853981633974483; // pi / 4

/// 双进度条高度（总进度条更粗，单步进度条细）。
const double kPatchTotalBarHeight = 6;
const double kPatchStepBarHeight = 3;

/// 单步进度条动画时长（ms）。
const int kPatchStepBarAnimMs = 220;

/// 执行界面背景（全屏黑，规格要求）。
const int kPatchBackgroundArgb = 0xFF000000;

/// 完成横幅颜色：红底白字。
const int kPatchBannerBgArgb = 0xFFE53935;
const int kPatchBannerFgArgb = 0xFFFFFFFF;

// ================================================================
// 断点续跑提示判定（纯函数）
// ================================================================

/// 从 /api/patches 返回的 state map 判定是否「上次未完成，继续中」。
///
/// - status = pending/running 且 current_step > 0 → 续跑中（上次未完成）
/// - status = pending 且 current_step == 0 → 首次激活等待执行（不是"续跑"）
/// - status = failed 且 current_step > 0 → v5 审计 P2-29：失败留断点，
///   重启后续跑从失败步续——也是「上次未完成，继续中」（此前只认 running，
///   failed 断点被误判为全新执行，进度条从 0 重放误导用户）
/// - 其他（done/aborted/null）→ 不显示续跑提示
bool isResumingPatch(Map<String, dynamic>? state) {
  if (state == null) return false;
  final status = (state['status'] ?? '').toString();
  final step = state['current_step'] is int ? state['current_step'] as int : 0;
  return const ['running', 'failed'].contains(status) && step > 0;
}

/// 是否有待执行的 patch（下次启动需要进入 patch 模式）。
bool hasPendingPatch(Map<String, dynamic>? state) {
  if (state == null) return false;
  final status = (state['status'] ?? '').toString();
  return status == 'pending' || status == 'running';
}

/// 总进度（0..1）从 state 计算：current_step / 包步骤总数。
/// [totalSteps] 由包 manifest 提供；<=0 时回落 0。
double patchProgressFromState(Map<String, dynamic>? state, int totalSteps) {
  if (state == null || totalSteps <= 0) return 0;
  final done =
      state['current_step'] is int ? state['current_step'] as int : 0;
  return (done / totalSteps).clamp(0.0, 1.0);
}

// ================================================================
// v5 审计 P1-15：执行事件 → 进度视图换算（纯函数，可单测）
// ================================================================

/// 执行事件（GET /api/patches/events 的 events[] 元素）。
/// phase：start / step / done / rollback。
class PatchRunEvent {
  final String phase;
  final int stepIndex;
  final int totalSteps;
  final String stepName;
  final double progress; // 单步进度（0..1）
  final double totalProgress; // 总进度（0..1）
  final bool resumed;
  const PatchRunEvent({
    required this.phase,
    this.stepIndex = 0,
    this.totalSteps = 0,
    this.stepName = '',
    this.progress = 0,
    this.totalProgress = 0,
    this.resumed = false,
  });

  factory PatchRunEvent.fromMap(Map<String, dynamic> m) => PatchRunEvent(
        phase: (m['phase'] ?? '').toString(),
        stepIndex: m['step_index'] is int ? m['step_index'] as int : 0,
        totalSteps: m['total_steps'] is int ? m['total_steps'] as int : 0,
        stepName: (m['step_name'] ?? '').toString(),
        progress: m['progress'] is num ? (m['progress'] as num).toDouble() : 0,
        totalProgress: m['total_progress'] is num
            ? (m['total_progress'] as num).toDouble()
            : 0,
        resumed: m['resumed'] == true,
      );
}

/// 事件驱动进度快照（PatchRunScreen 双进度条的模型态）。
class PatchProgressView {
  final int stepIndex;
  final String stepName;
  final double totalProgress;
  final double stepProgress;
  final bool resuming;
  final bool done;
  const PatchProgressView({
    this.stepIndex = 0,
    this.stepName = '',
    this.totalProgress = 0,
    this.stepProgress = 0,
    this.resuming = false,
    this.done = false,
  });
}

/// 应用单事件到进度视图（纯函数：返回新视图）。
/// rollback 等其他事件不驱动执行页进度（原样返回）。
PatchProgressView applyPatchEvent(PatchProgressView view, PatchRunEvent e) {
  switch (e.phase) {
    case 'start':
      return PatchProgressView(
        stepIndex: e.stepIndex,
        stepName: e.stepName,
        totalProgress: e.totalProgress,
        stepProgress: 0,
        resuming: e.resumed,
        done: false,
      );
    case 'step':
      return PatchProgressView(
        stepIndex: e.stepIndex,
        stepName: e.stepName,
        totalProgress: e.totalProgress,
        stepProgress: e.progress.clamp(0.0, 1.0),
        resuming: view.resuming,
        done: false,
      );
    case 'done':
      return PatchProgressView(
        stepIndex: e.totalSteps,
        stepName: e.stepName,
        totalProgress: 1,
        stepProgress: 1,
        resuming: view.resuming,
        done: true,
      );
    default:
      return view;
  }
}

// ================================================================
// REST 封装
// ================================================================

/// Patch 包列表项（前端视图模型）。
class PatchPkgView {
  final String id;
  final String name;
  final String version;
  final String description;
  final int stepCount;
  const PatchPkgView({
    required this.id,
    required this.name,
    required this.version,
    required this.description,
    required this.stepCount,
  });

  factory PatchPkgView.fromMap(Map<String, dynamic> m) => PatchPkgView(
        id: (m['id'] ?? '').toString(),
        name: (m['name'] ?? '').toString(),
        version: (m['version'] ?? '').toString(),
        description: (m['description'] ?? '').toString(),
        stepCount: m['steps'] is int ? m['steps'] as int : 0,
      );
}

/// Patch REST 客户端（薄封装；错误如实抛出，不伪造成功）。
class PatchApi {
  PatchApi(this.api);
  final AgnApi api;

  /// GET /api/patches → (patches, state)
  Future<({List<PatchPkgView> patches, Map<String, dynamic>? state})>
      list() async {
    final d = await api.httpRaw('GET', '/api/patches') as Map<String, dynamic>;
    final raw = (d['patches'] as List?) ?? const [];
    final state = d['state'];
    return (
      patches: raw
          .whereType<Map>()
          .map((m) => PatchPkgView.fromMap(Map<String, dynamic>.from(m)))
          .toList(),
      state: state is Map ? Map<String, dynamic>.from(state) : null,
    );
  }

  /// POST /api/patches/import（zip 文件 base64）。失败抛异常（带后端错误文本）。
  Future<PatchPkgView> import(String zipBase64) async {
    final d = await api.httpPost('/api/patches/import', body: {
      'zip_base64': zipBase64,
    });
    if (d['ok'] != true) {
      throw (d['error'] ?? '导入失败（后端未返回原因）').toString();
    }
    return PatchPkgView.fromMap(
        Map<String, dynamic>.from(d['patch'] as Map? ?? const {}));
  }

  /// POST /api/patches/<id>/activate。
  /// v5 审计 P1-17：3 秒倒计时由前端完成后才调用，并显式携带
  /// confirm=true（服务端确认闸——此前后端不校验，curl 可直接绕过）。
  Future<void> activate(String id) async {
    final d = await api.httpPost('/api/patches/$id/activate', body: {
      'confirm': true,
    });
    if (d['ok'] != true) {
      throw (d['error'] ?? '激活失败（后端未返回原因）').toString();
    }
  }

  /// DELETE /api/patches/<id>
  Future<void> delete(String id) async {
    final d = await api.httpRaw('DELETE', '/api/patches/$id');
    if (d is Map && d['ok'] != true) {
      throw (d['error'] ?? '删除失败（后端未返回原因）').toString();
    }
  }

  /// GET /api/patches/state
  Future<Map<String, dynamic>?> state() async {
    final d = await api.httpRaw('GET', '/api/patches/state');
    if (d is! Map) return null;
    final s = d['state'];
    return s is Map ? Map<String, dynamic>.from(s) : null;
  }

  /// POST /api/patches/run（断点续跑语义）。返回后端执行摘要。
  Future<Map<String, dynamic>> run(String id) async {
    return api.httpPost('/api/patches/run', body: {'id': id});
  }

  /// GET /api/patches/events?since=<seq>。
  /// v5 审计 P1-16：执行事件轮询——返回 {events:[…], next_seq}，前端
  /// PatchRunScreen 逐事件推进双进度条。异常时如实抛出（调用方容错）。
  Future<Map<String, dynamic>> events({int since = 0}) async {
    final d = await api
        .httpRaw('GET', '/api/patches/events?since=$since');
    if (d is! Map) return const <String, dynamic>{};
    return Map<String, dynamic>.from(d);
  }

  /// POST /api/patches/<id>/rollback。
  /// v5 审计 P2-30：按 undo 日志倒序恢复本包全部变更（done 后的回滚入口）。
  Future<void> rollback(String id) async {
    final d = await api.httpPost('/api/patches/$id/rollback');
    if (d['ok'] != true) {
      throw (d['error'] ?? '回滚失败（后端未返回原因）').toString();
    }
  }
}

/// v4 需求清单 13-F（第 109 批）：Patch 执行界面（patch 模式）。
///
/// 进入时机：App 启动时后端有 pending/running 的 patch 状态 → [main.dart]
/// 先挂本页，执行完 → 完成动画 → 进入主界面。
///
/// 视觉规格：
/// - 全屏黑底；
/// - 双进度条：总进度条（粗）+ 当前步骤名 + 单步进度条（细）；
/// - 断点续跑提示：「上次未完成，继续中」；
/// - 完成动画：红底白字长方形从屏幕底部推入（宽 = 屏幕宽，居中
///   🩹 创可贴交叉图标 + 'Patched' 字样），停留 3 秒后回调进入主界面。
///
/// 创可贴图标：Flutter 内置 Icons.healing 双层交叉实现——两个 Icon 叠加
/// 各旋转 45°（第二层反向 90° 再叠加），形成交叉十字观感；不引外部资源。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../services/patch_ui.dart';

/// 执行页回调：全部完成（含动画）→ 交给 main 进入主界面。
class PatchRunScreen extends StatefulWidget {
  const PatchRunScreen({
    super.key,
    required this.onFinished,
    required this.state,
    required this.patchName,
    required this.patchId,
    required this.totalSteps,
    required this.stepNames,
    this.autoStart = true,
    this.onRun,
  });

  /// patch 状态（来自 GET /api/patches/state）。
  final Map<String, dynamic> state;
  final String patchName;
  final String patchId;
  final int totalSteps;
  final List<String> stepNames;
  final Future<void> Function() onFinished;
  final bool autoStart;

  /// 真实执行钩子（POST /api/patches/run）。缺省时按状态静默推进（测试用）。
  final Future<void> Function()? onRun;

  @override
  State<PatchRunScreen> createState() => _PatchRunScreenState();
}

class _PatchRunScreenState extends State<PatchRunScreen>
    with TickerProviderStateMixin {
  /// 当前步骤下标（0-based）。
  late int _stepIndex;
  /// 总进度（0..1）。
  late double _totalProgress;
  /// 单步进度（0..1）。
  double _stepProgress = 0;
  /// 当前步骤名。
  String _stepName = '';
  /// 是否断点续跑。
  late bool _resuming;
  /// 是否已进入完成动画。
  bool _done = false;

  late final AnimationController _banner = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: kPatchBannerDurationMs),
  );
  late final Animation<double> _bannerAnim =
      CurvedAnimation(parent: _banner, curve: Curves.easeOutCubic);
  Timer? _finishTimer;

  @override
  void initState() {
    super.initState();
    final s = widget.state;
    final step = s['current_step'] is int ? s['current_step'] as int : 0;
    _stepIndex = step.clamp(0, math.max(0, widget.totalSteps - 1));
    _resuming = isResumingPatch(s);
    _totalProgress = patchProgressFromState(s, widget.totalSteps);
    _stepName = widget.stepNames.isNotEmpty
        ? widget.stepNames[_stepIndex.clamp(0, widget.stepNames.length - 1)]
        : '';
    if (widget.autoStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _startRun());
    }
  }

  @override
  void dispose() {
    _finishTimer?.cancel();
    _banner.dispose();
    super.dispose();
  }

  /// 驱动进度：有真实钩子走钩子，否则按步骤名静默推进。
  Future<void> _startRun() async {
    // 有 onRun：交给后端执行（后端按断点续跑推进状态文件），执行完再拉
    // 最新状态展示。为让用户看到双进度条，这里播一个「步进」视觉推进，
    // 与后端执行并行；后端返回即视为最终态（不伪造步骤数）。
    if (widget.onRun != null) {
      try {
        await widget.onRun!.call();
      } catch (_) {
        // 执行异常：保留当前进度，不谎报完成
        if (mounted) setState(() => _stepName = tr('执行出错'));
        return;
      }
      if (!mounted) return;
      // 后端执行完成 → 视觉推到 100%
      setState(() {
        _stepIndex = widget.totalSteps;
        _totalProgress = 1;
        _stepProgress = 1;
      });
      await _playFinish();
      return;
    }
    // 无钩子（测试/离线）：逐步推进动画，便于验证 UI 契约。
    for (var i = _stepIndex; i < widget.totalSteps; i++) {
      if (!mounted) return;
      setState(() {
        _stepIndex = i;
        _stepName = widget.stepNames.isNotEmpty
            ? widget.stepNames[i.clamp(0, widget.stepNames.length - 1)]
            : trParams('第 {p0} 步', {'p0': i + 1});
        _stepProgress = 0;
      });
      await Future<void>.delayed(
          const Duration(milliseconds: kPatchStepBarAnimMs));
      if (!mounted) return;
      setState(() {
        _stepProgress = 1;
        _totalProgress = ((i + 1) / widget.totalSteps).clamp(0.0, 1.0);
      });
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    await _playFinish();
  }

  /// 完成：推入红底白字横幅 → 停留 3 秒 → 回调进入主界面。
  Future<void> _playFinish() async {
    if (!mounted) return;
    setState(() => _done = true);
    await _banner.forward();
    if (!mounted) return;
    _finishTimer =
        Timer(const Duration(milliseconds: kPatchBannerHoldMs), () async {
      if (!mounted) return;
      await widget.onFinished();
    });
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    final h = MediaQuery.of(context).size.height;
    final bannerH = math.min(140.0, h * 0.18);
    return Scaffold(
      backgroundColor: const Color(kPatchBackgroundArgb),
      body: Stack(children: [
        // ─── 执行中 UI（双进度条 + 断点续跑提示）───
        Positioned.fill(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 40),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_resuming && !_done) ...[
                  Row(children: [
                    const Icon(Icons.restore,
                        size: 14, color: Color(0xFF9E9E9E)),
                    const SizedBox(width: 6),
                    Text(tr('上次未完成，继续中'),
                        style: const TextStyle(
                            fontSize: 11.5, color: Color(0xFF9E9E9E))),
                  ]),
                  const SizedBox(height: 10),
                ],
                // 当前步骤名
                Text(
                  _done ? tr('全部完成') : _stepName,
                  style: const TextStyle(
                      fontSize: 13,
                      color: Color(0xFFE0E0E0),
                      fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 8),
                // 总进度条（粗）+ 百分比
                Row(children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        value: _totalProgress,
                        minHeight: kPatchTotalBarHeight,
                        backgroundColor: const Color(0xFF2A2A2A),
                        valueColor: const AlwaysStoppedAnimation(
                            Color(kPatchBannerBgArgb)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text('${(_totalProgress * 100).round()}%',
                      style: const TextStyle(
                          fontSize: 11, color: Color(0xFF9E9E9E))),
                ]),
                const SizedBox(height: 10),
                // 单步进度条（细）
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: _stepProgress,
                    minHeight: kPatchStepBarHeight,
                    backgroundColor: const Color(0xFF1E1E1E),
                    valueColor: const AlwaysStoppedAnimation(
                        Color(0xFFBDBDBD)),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  widget.totalSteps > 0
                      ? trParams('步骤 {p0}/{p1}', {
                          'p0': _stepIndex.clamp(0, widget.totalSteps),
                          'p1': widget.totalSteps,
                        })
                      : '',
                  style: const TextStyle(
                      fontSize: 10.5, color: Color(0xFF757575)),
                ),
              ],
            ),
          ),
        ),
        // ─── 完成横幅：红底白字，宽 = 屏幕宽，从底部推出 ───
        if (_done)
          Positioned.fill(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: AnimatedBuilder(
                animation: _bannerAnim,
                builder: (_, __) {
                  // 辅助动画输出未用；用动画值换算偏移（自底部推入）
                  final t = _banner.value;
                  return Transform.translate(
                    offset: Offset(0, (1 - t) * bannerH),
                    child: SizedBox(
                      width: w,
                      height: bannerH,
                      child: CustomPaint(
                        painter: _PatchBannerPainter(),
                        child: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _PatchHealingIcon(
                                  curveT: Curves.easeOutCubic
                                      .transform(_banner.value)),
                              const SizedBox(height: 8),
                              const Text(
                                'Patched',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 1.2,
                                  color: Color(kPatchBannerFgArgb),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
      ]),
    );
  }
}

/// 横幅背景：红底（用 CustomPainter 确保宽 = 屏幕宽、无圆角白边）。
class _PatchBannerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = const Color(kPatchBannerBgArgb);
    canvas.drawRect(Offset.zero & size, p);
  }

  @override
  bool shouldRepaint(_PatchBannerPainter old) => false;
}

/// 🩹 创可贴交叉图标：两个 Icons.healing 叠加 + 各旋转 45°（内置图标实现，
/// 不引外部资源）。第二层旋转 45°+90° 形成交叉十字观感。
class _PatchHealingIcon extends StatelessWidget {
  const _PatchHealingIcon({required this.curveT});
  final double curveT;

  @override
  Widget build(BuildContext context) {
    final scale = 0.7 + 0.3 * curveT;
    return Transform.scale(
      scale: scale,
      child: SizedBox(
        width: 44,
        height: 44,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Transform.rotate(
              angle: kPatchIconRotationRadians,
              child: const Icon(Icons.healing,
                  size: 34, color: Color(kPatchBannerFgArgb)),
            ),
            Transform.rotate(
              angle: kPatchIconRotationRadians + math.pi / 2,
              child: Icon(Icons.healing,
                  size: 34,
                  color: const Color(kPatchBannerFgArgb).withValues(alpha: 0.85)),
            ),
          ],
        ),
      ),
    );
  }
}
/// 底部消息气泡 —— v1.4.5 定稿样式，v1.4.14 重写计时。
///
/// - 位置：屏幕**底部**（SafeArea 之上），深色圆角胶囊
/// - 时长：**2 秒**（验收定稿 v1.4.14）
/// - 底部**剩余时间进度条**：从右向左衰减，绿→黄→红渐变
/// - 关闭方式：**向右滑**（跟手拖拽）或 点 **×**（也可以直接点气泡本体）
/// - 错误消息（error: true）：红色 × + 红色边框强调
///
/// 历次修复：
/// - v1.4.7：关闭回调改挂 `addStatusListener`（TickerFuture 在气泡复用时
///   永不完成 → 气泡赖着不走）；横划改用 Dismissible 跟手。
/// - v1.4.12：didChangeDependencies 只启动一次计时。
/// - v1.4.13：**彻底放弃用动画控制器当计时器**——真机上
///   `MediaQuery.disableAnimations` / 键盘弹收 / Overlay 重建都会让
///   AnimationController 的状态与时长失真，实测只剩约 1 秒。
/// - v1.4.14：**进度条与关闭共用同一块 Stopwatch**（Timer.periodic 每
///   50ms 由真实流逝时间算剩余比例，归零即退出）——此前进度条走
///   AnimationController、关闭走 Timer，后台切换时 Ticker 暂停而 Timer
///   不停，两者显示不同步；现在只有一条时间线，时长 2 秒。
/// - v1.4.15：**进度条改 Ticker 每帧驱动**（验收：50ms Timer 离散跳变
///   生硬、没有渐动感）——每帧由同一块 Stopwatch 算剩余比例，60~120fps
///   连续变化；关闭判定仍在同一时间线上（elapsed ≥ 2s 即退出）。
library;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

class TopToast {
  TopToast._();

  static OverlayEntry? _entry;
  static _ToastCardState? _state;

  /// 显示底部气泡。若上一个气泡还在，复用它并更新文案/重新计时 5 秒。
  static void show(BuildContext context, String msg,
      {Duration? duration, bool error = false}) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    final cur = _state;
    if (cur != null && cur.mounted && _entry != null && !cur.isExiting) {
      cur.updateMessage(msg, error: error);
      return;
    }
    _state = null;
    final old = _entry;
    _entry = null;
    old?.remove();
    OverlayEntry? entry;
    entry = OverlayEntry(
      builder: (_) => _ToastCard(
        message: msg,
        error: error,
        onStateReady: (s) => _state = s,
        onDismissed: () {
          entry!.remove();
          if (identical(_entry, entry)) {
            _entry = null;
            _state = null;
          }
        },
      ),
    );
    _entry = entry;
    overlay.insert(entry);
  }

  /// 立即关闭（带退出动画）
  static void dismiss() {
    final s = _state;
    final e = _entry;
    if (s != null && s.mounted) {
      s.animateOut();
    } else {
      e?.remove();
      _entry = null;
      _state = null;
    }
  }
}

class _ToastCard extends StatefulWidget {
  final String message;
  final bool error;
  final ValueChanged<_ToastCardState> onStateReady;
  final VoidCallback onDismissed;

  const _ToastCard({
    required this.message,
    required this.error,
    required this.onStateReady,
    required this.onDismissed,
  });

  @override
  State<_ToastCard> createState() => _ToastCardState();
}

class _ToastCardState extends State<_ToastCard>
    with TickerProviderStateMixin {
  static const _showDuration = Duration(seconds: 2); // v1.4.14 验收定稿

  late final AnimationController _ctrl =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 260));
  late final Animation<double> _fade =
      CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic);
  // v1.4.14：进度条与关闭共用同一块 Stopwatch
  // v1.4.15：驱动器从 50ms Timer 换成 Ticker（每帧 vsync 回调，平滑渐动）
  final Stopwatch _sw = Stopwatch();
  late final Ticker _ticker = createTicker(_onTick);
  double _remain = 1.0; // 剩余比例（每帧由真实时间计算）
  late final UniqueKey _dismissKey = UniqueKey();

  bool _exiting = false;
  bool get isExiting => _exiting;
  bool _noAnim = false;
  bool _started = false;
  bool _ready = false;
  String _msg = '';
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _msg = widget.message;
    _error = widget.error;
  }

  /// Ticker 每帧回调：同一块 Stopwatch 计算剩余比例（与关闭判定同源）
  void _onTick(Duration elapsed) {
    if (!mounted || _exiting) {
      _ticker.stop();
      return;
    }
    final left = _showDuration - _sw.elapsed;
    final remain = left.isNegative
        ? 0.0
        : left.inMilliseconds / _showDuration.inMilliseconds;
    if ((remain - _remain).abs() > 0.0005 || remain <= 0) {
      setState(() => _remain = remain);
    }
    if (left <= Duration.zero) {
      _ticker.stop();
      animateOut();
    }
  }

  /// 启动一次：单一时钟驱动进度条 + 2 秒关闭
  void _startOnce() {
    if (_started) return;
    _started = true;
    _sw
      ..reset()
      ..start();
    if (!_ticker.isActive) _ticker.start();
  }

  void _armTimer() {
    // v1.4.14：复用气泡时重置同一时钟
    _sw
      ..reset()
      ..start();
    setState(() => _remain = 1.0);
  }

  /// 复用当前气泡：更新文案/样式并重置同一时钟
  void updateMessage(String msg, {bool error = false}) {
    if (!mounted || _exiting) return;
    setState(() {
      _msg = msg;
      _error = error;
    });
    _armTimer();
    if (!_noAnim) _ctrl.forward(from: 0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 键盘弹收 / MediaQuery 变化会反复调用，这里绝不能重新启动计时
    _noAnim = MediaQuery.maybeDisableAnimationsOf(context) == true;
    _startOnce();
    if (!_ready) {
      _ready = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_noAnim) {
          _ctrl.value = 1;
        } else {
          _ctrl.forward();
        }
        widget.onStateReady(this);
      });
    }
  }

  /// 播放退出动画后移除
  void animateOut() {
    if (_exiting) return;
    _exiting = true;
    _ticker.stop();
    if (_noAnim) {
      widget.onDismissed();
      return;
    }
    _ctrl.reverse().then((_) {
      if (mounted) widget.onDismissed();
    });
  }

  void _onSwipedOut(DismissDirection d) {
    if (_exiting) return;
    _exiting = true;
    _ticker.stop();
    widget.onDismissed();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  /// 剩余时间条颜色：绿(120°) → 黄(60°) → 红(0°)
  Color get _remainColor {
    final t = _remain.clamp(0.0, 1.0);
    return HSVColor.fromAHSV(1, t * 120, 0.85, 0.62).toColor();
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.of(context).padding;
    return Positioned(
      bottom: pad.bottom + 14,
      left: 16,
      right: 16,
      child: IgnorePointer(
        ignoring: false,
        child: FadeTransition(
          opacity: _fade,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 1.6),
              end: Offset.zero,
            ).animate(_fade),
            child: Dismissible(
              key: _dismissKey,
              direction: DismissDirection.startToEnd,
              onDismissed: _onSwipedOut,
              background: const SizedBox.expand(),
              child: GestureDetector(
                onTap: animateOut,
                child: Material(
                  color: Colors.transparent,
                  child: Builder(
                    builder: (ctx) {
                      final remain = _remain;
                      return Container(
                        decoration: BoxDecoration(
                          color: const Color(0xEE26262B),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: _error
                                ? Colors.redAccent.withOpacity(0.55)
                                : Colors.white.withOpacity(0.08),
                            width: 0.8,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.45),
                              blurRadius: 16,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 11, 6, 8),
                              child: Row(
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: _error
                                          ? Colors.redAccent
                                          : const Color(0xFFA5B4FC),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      _msg,
                                      style: const TextStyle(
                                          fontSize: 14,
                                          color: Color(0xFFEAEAEA),
                                          height: 1.35),
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: animateOut,
                                    child: Padding(
                                      padding: const EdgeInsets.all(6),
                                      child: Icon(Icons.close,
                                          size: 16,
                                          color: _error
                                              ? Colors.redAccent
                                              : Colors.white
                                                  .withOpacity(0.55)),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            ClipRRect(
                              borderRadius: const BorderRadius.vertical(
                                  bottom: Radius.circular(14)),
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: FractionallySizedBox(
                                  widthFactor: remain,
                                  child: Container(
                                    height: 3,
                                    color: _remainColor,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

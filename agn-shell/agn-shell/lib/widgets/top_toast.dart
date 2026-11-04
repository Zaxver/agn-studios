/// 底部消息气泡 —— v1.4.5 定稿样式，v1.4.7 修两个状态 bug。
///
/// - 位置：屏幕**底部**（SafeArea 之上），深色圆角胶囊
/// - 时长：统一 **3 秒**
/// - 底部**剩余时间进度条**：从右向左衰减，绿→黄→红渐变
/// - 关闭方式：**向右滑**（跟手拖拽）或 点 **×**（也可以直接点气泡本体）
/// - 错误消息（error: true）：红色 × + 红色边框强调
///
/// v1.4.7 修复（验收实测）：
/// 1. **进度条走完但气泡不消失**——旧实现把关闭回调挂在
///    `_hold.forward()` 返回的 TickerFuture 上；复用气泡时
///    `forward(from: 0)` 会取消旧 ticker，旧 Future 永不完成，
///    回调失联。改用 `addStatusListener`（挂在 controller 上，
///    每次 completed 都触发）。
/// 2. **横划不跟手/卡住**——旧实现手写单向跟手（向左拖完全无响应），
///    松手回弹也是瞬移。改用 Dismissible：跟手拖拽、超阈值滑出、
///    不足自动弹回，全部由框架处理。
library;

import 'package:flutter/material.dart';

class TopToast {
  TopToast._();

  static OverlayEntry? _entry;
  static _ToastCardState? _state;

  /// 显示底部气泡。
  /// v1.4.5：统一 3 秒（[duration] 参数仅为兼容旧调用保留，会被钳到 3s）。
  /// 若上一个气泡还在，复用它并更新文案/重新计时。
  static void show(BuildContext context, String msg,
      {Duration? duration, bool error = false}) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    final cur = _state;
    if (cur != null && cur.mounted && _entry != null && !cur.isExiting) {
      cur.updateMessage(msg, error: error);
      return;
    }
    // 旧 toast 若还挂着，直接移除（不做退出动画）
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
  static const _showDuration = Duration(milliseconds: 5000); // 验收定稿：5 秒

  late final AnimationController _ctrl =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 260));
  late final Animation<double> _fade =
      CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic);
  // 剩余时间驱动（帧级进度 = 进度条位置；到期由 statusListener 触发关闭，
  // 与进度条同一 controller —— 绝对同步，不存在"进度走完不消失"）
  late final AnimationController _hold;
  late final UniqueKey _dismissKey = UniqueKey();

  bool _exiting = false;
  bool get isExiting => _exiting;
  bool _noAnim = false;
  String _msg = '';

  @override
  void initState() {
    super.initState();
    _msg = widget.message;
    _hold = AnimationController(vsync: this, duration: _showDuration);
    _hold.addStatusListener(_onHoldStatus);
  }

  void _onHoldStatus(AnimationStatus s) {
    if (s == AnimationStatus.completed && mounted && !_exiting) {
      animateOut();
    }
  }

  /// 复用当前气泡：更新文案/样式并重新计时
  void updateMessage(String msg, {bool error = false}) {
    if (!mounted || _exiting) return;
    setState(() => _msg = msg);
    _hold.forward(from: 0); // statusListener 会在重新播完后触发关闭
    if (!_noAnim) _ctrl.forward(from: 0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // v1.4.12：计时只启动一次——旧实现在 hold 已完成（completed）状态下
    // 任何依赖变化（键盘弹收等 MediaQuery 变化）都会重新 forward 5 秒，
    // 表现为气泡永不消失或时长紊乱（验收反馈"toast 只有 1 秒"同类症状）
    if (_hold.isAnimating || _hold.status == AnimationStatus.completed) return;
    _noAnim = MediaQuery.maybeDisableAnimationsOf(context) == true;
    if (_noAnim) {
      _hold.duration = _showDuration + const Duration(seconds: 6);
    }
    _hold.forward(from: 0);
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

  /// 播放退出动画后移除
  void animateOut() {
    if (_exiting) return;
    _exiting = true;
    if (_noAnim) {
      widget.onDismissed();
      return;
    }
    _ctrl.reverse().then((_) {
      if (mounted) widget.onDismissed();
    });
  }

  /// Dismissible 滑出完成（跟手拖到阈值后由框架滑出并回调）：
  /// 滑出动画已由 Dismissible 播放，这里直接移除 overlay。
  void _onSwipedOut(DismissDirection d) {
    if (_exiting) return;
    _exiting = true;
    widget.onDismissed();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _hold.dispose();
    super.dispose();
  }

  /// 剩余时间条颜色：绿(120°) → 黄(60°) → 红(0°)
  Color get _remainColor {
    final t = _hold.value.clamp(0.0, 1.0);
    return HSVColor.fromAHSV(1, (1 - t) * 120, 0.85, 0.62).toColor();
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
              // 验收定稿：向右滑关闭（跟手拖拽，超阈值滑出，不足自动弹回）
              direction: DismissDirection.startToEnd,
              onDismissed: _onSwipedOut,
              background: const SizedBox.expand(),
              child: GestureDetector(
                onTap: animateOut,
                child: Material(
                  color: Colors.transparent,
                  child: AnimatedBuilder(
                    animation: _hold,
                    builder: (ctx, _) {
                      final remain = 1 - _hold.value.clamp(0.0, 1.0);
                      return Container(
                        decoration: BoxDecoration(
                          color: const Color(0xEE26262B),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: widget.error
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
                              padding: const EdgeInsets.fromLTRB(
                                  14, 11, 6, 8),
                              child: Row(
                                children: [
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: widget.error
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
                                  // 点 × 关闭
                                  GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: animateOut,
                                    child: Padding(
                                      padding: const EdgeInsets.all(6),
                                      child: Icon(Icons.close,
                                          size: 16,
                                          color: widget.error
                                              ? Colors.redAccent
                                              : Colors.white
                                                  .withOpacity(0.55)),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            // 剩余时间进度条：从右向左衰减，绿→红渐变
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

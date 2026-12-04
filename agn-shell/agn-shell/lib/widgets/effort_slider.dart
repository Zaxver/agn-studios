// v4 审计批（第 87 批）：effort-slider 视觉重做——对标 dsh-effort-slider
//（github.com/yuhub233/dsh-effort-slider）的完整视觉动画效果。
//
// 从 main_screen.dart 迁出旧 _EffortPanel/_EnergySlider/_EnergySliderPainter，
// 本文件独立承载：四皮肤体系（fluid/nebula/holo/chrome）+ 全套动画
//（入场 es-in / 流光 es-flow / 吸附脉冲环 es-ring / 弹性吸附 / 星点闪烁
// es-twinkle / 刻度发光 / 忙碌旋转 es-spin）+ Apple Liquid Glass 面板壳。
//
// 逻辑零回归：六档语义（off/low/medium/high/xhigh/max）、闪电开关、tps
// 读数、说明文案、onChanged 协议、modelSupportsEffort 判断全部保留。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../services/agn_theme.dart';
import '../services/brand.dart';

/// 皮肤四件套之一：色板 + 视觉参数（纯数据，可测）。
class EffortSkin {
  const EffortSkin({
    required this.id,
    required this.dotColor,
    required this.fillColors,
    required this.starfield,
    required this.glowColors,
    required this.skinAccent,
  });

  /// 皮肤 id（fluid / nebula / holo / chrome）
  final String id;

  /// 皮肤切换圆点颜色
  final Color dotColor;

  /// 激活段填充渐变端点（左 → 右）
  final List<Color> fillColors;

  /// 是否星点闪烁（nebula 星云风专属）
  final bool starfield;

  /// 双层辉光色（16px / 36px blur 等价的叠色）
  final List<Color> glowColors;

  /// 皮肤专属强调色（nebula 下星点 / 高亮流光渐变）
  final Color skinAccent;

  static const fluid = EffortSkin(
    id: 'fluid',
    dotColor: Color(0xFFA5B4FC),
    fillColors: [
      Color(0xFF60A5FA),
      Color(0xFF818CF8),
      Color(0xFFC084FC),
      Color(0xFFF472B6),
    ],
    starfield: false,
    glowColors: [
      Color(0x3360A5FA),
      Color(0x1A60A5FA),
    ],
    skinAccent: Color(0xFF60A5FA),
  );

  static const nebula = EffortSkin(
    id: 'nebula',
    dotColor: Color(0xFF7B8CFF),
    fillColors: [
      Color(0xFF7B8CFF),
      Color(0xFF4A5CF0),
      Color(0xFF7C3FE0),
      Color(0xFFC65AA8),
    ],
    starfield: true,
    glowColors: [
      Color(0x337B8CFF),
      Color(0x1A4A5CF0),
    ],
    skinAccent: Color(0xFF7B8CFF),
  );

  static const holo = EffortSkin(
    id: 'holo',
    dotColor: Color(0xFF34D399),
    fillColors: [
      Color(0xFF6EE7B7),
      Color(0xFF34D399),
      Color(0xFF22D3EE),
      Color(0xFF60A5FA),
    ],
    starfield: false,
    glowColors: [
      Color(0x336EE7B7),
      Color(0x1A22D3EE),
    ],
    skinAccent: Color(0xFF22D3EE),
  );

  static const chrome = EffortSkin(
    id: 'chrome',
    dotColor: Color(0xFFD4D4D8),
    fillColors: [
      Color(0xFFE4E4E7),
      Color(0xFFA1A1AA),
      Color(0xFF71717A),
      Color(0xFF52525B),
    ],
    starfield: false,
    glowColors: [
      Color(0x33A1A1AA),
      Color(0x1A71717A),
    ],
    skinAccent: Color(0xFFE4E4E7),
  );

  static const List<EffortSkin> all = [fluid, nebula, holo, chrome];

  static EffortSkin byId(String id) =>
      all.firstWhere((s) => s.id == id, orElse: () => fluid);
}

/// 六档语义表（与 main_screen.dart 的 _effortLevel 协议保持一致）。
const List<String> kEffortLevels = [
  'off',
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
];

/// 脉冲环基准直径（24px；峰值 24×1.05=25.2px，含描边在 30px 轨道高度内防裁切）。
const double kEffortRingBaseDiameter = 24.0;

/// 脉冲环峰值半径 = 24×1.05/2 + 描边宽 ≤ 15.75px（轨道约束，可测常量）。
const double kEffortRingPeakRadius = kEffortRingBaseDiameter * 1.05 / 2 + 0.75;

/// 吸附时长：2.0ms × |位移px|，clamp(120, 900)（dsh-effort-slider 弹性吸附节拍）。
int snapDurationMs(double deltaPx) {
  final d = deltaPx.isNaN ? 0.0 : deltaPx.abs();
  return (2.0 * d).round().clamp(120, 900);
}

/// 最近档位吸附（纯函数，可测）：低于首档 → 0，高于末档 → 末档。
int snapTargetIndex(double px, List<double> levelXs) {
  if (levelXs.isEmpty) return 0;
  var best = 0;
  var bestDist = double.infinity;
  for (var i = 0; i < levelXs.length; i++) {
    final d = (px - levelXs[i]).abs();
    if (d < bestDist) {
      bestDist = d;
      best = i;
    }
  }
  return best;
}

/// 面板入场曲线（cubic-bezier(.16,1.02,.28,1.02) 等价——轻微过冲）。
const Curve kEffortPanelInCurve = Cubic(0.16, 1.02, 0.28, 1.02);

/// 弹性吸附曲线（带过冲）。
const Curve kEffortSnapCurve = Cubic(0.2, 1.38, 0.4, 1);

/// 星点：nebula 皮肤约 7 个固定伪随机星点（可复现，不闪烁时也画底光）。
List<ui.Offset> nebulaStars(Size size) {
  final xs = <ui.Offset>[];
  const seedX = [0.12, 0.31, 0.44, 0.58, 0.70, 0.83, 0.93];
  const seedY = [0.22, 0.72, 0.38, 0.80, 0.26, 0.66, 0.42];
  for (var i = 0; i < seedX.length; i++) {
    xs.add(ui.Offset(seedX[i] * size.width, seedY[i] * size.height));
  }
  return xs;
}

/// 推理等级面板（新版）：Liquid Glass 壳 + 四皮肤 + 全套动画。
class EffortPanel extends StatefulWidget {
  const EffortPanel({
    super.key,
    required this.supported,
    required this.initial,
    required this.modelLabel,
    required this.tps,
    required this.onChanged,
    this.initialSkinId,
    this.onSkinChanged,
    this.initialLightning = false,
    this.onLightningChanged,
    this.onClose,
  });

  /// 当前模型是否支持推理等级
  final bool supported;

  /// off / low / medium / high / xhigh / max
  final String initial;

  final String modelLabel;

  /// 最近一次生成的真实 tok/s（0 = 暂无数据）
  final double tps;

  final ValueChanged<String> onChanged;

  /// 初始皮肤 id（缺省 fluid）
  final String? initialSkinId;
  /// 皮肤切换回调（v5 审计 P2-36：持久化接线——null = 纯本地态）
  final ValueChanged<String>? onSkinChanged;
  /// 闪电模式初始态（v5 审计 P1-2/P1-22：接线前为纯本地态，开关不生效）
  final bool initialLightning;
  /// 闪电模式开关回调（null = 调用方不关心，退化为纯展示）
  final ValueChanged<bool>? onLightningChanged;
  /// 面板外点击关闭回调（用于 OverlayEntry 移除 + 动画释放）
  final VoidCallback? onClose;

  @override
  State<EffortPanel> createState() => _EffortPanelState();
}

class _EffortPanelState extends State<EffortPanel>
    with TickerProviderStateMixin {
  late int _idx = () {
    final i = kEffortLevels.indexOf(widget.initial);
    return i < 0 ? 1 : i;
  }();

  // v5 审计 P2-36：皮肤初始值读 initialSkinId（byId 回退 fluid），
  // 此前形参存在但硬编码 fluid——调用方传参无效果（不持久）。
  late EffortSkin _skin =
      EffortSkin.byId(widget.initialSkinId ?? 'fluid');

  late bool _lightning = widget.initialLightning; // 闪电模式（默认关；v5 P1-2/P1-22 真接线）

  // —— 动画控制器 ——
  // 入场：340ms es-in（opacity + translateY 12→0 + scale(.72,.9)→1）
  late final AnimationController _inCtrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 340))
    ..forward();
  // 流光：2.4s linear 无限循环扫过激活填充段。
  // 无限动画尊重系统「移除动画」无障碍开关（MediaQuery.disableAnimations）：
  // 测试（pumpAndSettle 永不收敛）与减动效场景下停在静态帧——视觉降级但
  // 结构与语义不变（第 87 批验收修复）。
  late final AnimationController _flowCtrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 2400));
  // 吸附脉冲环：620ms easeOut，一次触发
  late final AnimationController _ringCtrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 620));
  // 弹性吸附：松手后珠子滑向最近档位（时长随位移自适应）
  late final AnimationController _snapCtrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 200));

  // 星点闪烁：3.8s ease-in-out 循环（nebula）——同样尊重 disableAnimations。
  late final AnimationController _twinkleCtrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 3800));

  // 拖动中的真实指尖位置（null = 未拖动 / 已吸附）
  double? _dragPx;

  // 弹性吸附起止
  double _snapFrom = 0;
  double _snapTo = 0;

  // 滑条几何（拖动/吸附计算用）
  final GlobalKey _sliderKey = GlobalKey();

  void _select(int i, {bool fromDrag = false}) {
    final clamped = i.clamp(0, kEffortLevels.length - 1);
    if (fromDrag) {
      setState(() => _idx = clamped);
      widget.onChanged(kEffortLevels[clamped]);
      return;
    }
    if (i == _idx) return;
    setState(() => _idx = clamped);
    widget.onChanged(kEffortLevels[clamped]);
  }

  /// 拖动松手：弹性吸附最近档位 + 触发脉冲环。
  void _beginSnap(double px) {
    final box = _sliderKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final xs = <double>[];
    final w = box.size.width;
    const pad = 14.0;
    final trackW = w - pad * 2;
    for (var i = 0; i < kEffortLevels.length; i++) {
      xs.add(pad + trackW * (i / (kEffortLevels.length - 1)));
    }
    final target = snapTargetIndex(px, xs);
    final delta = (xs[target] - px).abs();
    setState(() {
      _snapFrom = px;
      _snapTo = xs[target];
    });
    _snapCtrl.duration = Duration(milliseconds: snapDurationMs(delta));
    _snapCtrl.forward(from: 0);
    _ringCtrl.forward(from: 0);
    _select(target, fromDrag: true);
  }

  @override
  void dispose() {
    // OverlayEntry 移除时释放全部动画资源（防泄漏）。
    _inCtrl.dispose();
    _flowCtrl.dispose();
    _ringCtrl.dispose();
    _snapCtrl.dispose();
    _twinkleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 无限动画启动门禁：系统「移除动画」开关关闭时（真机正常态）才启动
    // 流光/星点闪烁循环；测试与减动效场景停静态帧，pumpAndSettle 可收敛。
    if (_flowCtrl.status != AnimationStatus.forward &&
        _flowCtrl.status != AnimationStatus.reverse &&
        !(MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      _flowCtrl.repeat();
      _twinkleCtrl.repeat(reverse: true);
    }
    return AnimatedBuilder(
      animation: _inCtrl,
      builder: (ctx, _) {
        final t = kEffortPanelInCurve.transform(_inCtrl.value);
        return Opacity(
          opacity: _inCtrl.value,
          child: Transform.translate(
            offset: Offset(0, 12 * (1 - t)),
            child: Transform.scale(
              scale: ui.lerpDouble(0.72, 1.0, t)!,
              alignment: Alignment.bottomCenter,
              child: _glassShell(
                child: AnimatedBuilder(
                  animation: _twinkleCtrl,
                  builder: (ctx2, _) => _body(_twinkleCtrl.value),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Apple Liquid Glass 壳：BackdropFilter blur 16 + 高透明底 + 1px 镜面亮边。
  Widget _glassShell({required Widget child}) {
    final isLight = AgnTheme.isLight;
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          decoration: BoxDecoration(
            // 高透明底（白 alpha 0.06-0.1）
            color: isLight
                ? Colors.white.withValues(alpha: 0.55)
                : Colors.white.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.transparent),
          ),
          child: CustomPaint(
            foregroundPainter: _GlassEdgePainter(light: isLight),
            child: child,
          ),
        ),
      ),
    );
  }

  Widget _body(double twinkleT) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // —— 头部：⚡ 推理等级 · 模型名 ——

              Row(
                children: [
                  Icon(Icons.bolt, size: 16, color: Brand.primary),
                  const SizedBox(width: 6),
                  Text(tr('推理等级'),
                      style: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.bold)),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(widget.modelLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 10, color: AppC.fg3)),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // —— 读数区：当前档位大字 + tps 读数 ——

              _readout(),
              const SizedBox(height: 10),

              // —— 能量滑条（拖动 + 弹性吸附 + 流光 + 脉冲环 + 星点）——
              _slider(),

              const SizedBox(height: 4),
              // —— 刻度标签（激活档发光）——
              _tickLabels(),

              const SizedBox(height: 10),
              // —— 说明 ——

              Text(
                _desc,
                style: TextStyle(
                    fontSize: 10.5,
                    height: 1.5,
                    color: widget.supported
                        ? AppC.fg3
                        : const Color(0xFFFBBF24)),
              ),
              const SizedBox(height: 10),
              // —— 皮肤切换圆点 ——

              _skinDots(),
            ],
          ),
          // 闪电模式开关：气泡最右上角
          Positioned(
            top: -2,
            right: -2,
            child: _lightningToggle(),
          ),
        ],
      ),
    );
  }

  /// 读数区 es-readout：档位名大字（22-24px w600-750 tabular）+ tps 读数。
  Widget _readout() {
    final label = kEffortLevels[_idx];
    final finalTps = widget.tps;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // 当前档位名大字（渐变文字 + tabular figures）
        ShaderMask(
          shaderCallback: (r) => LinearGradient(
            colors: _skin.fillColors,
          ).createShader(r),
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const Spacer(),
        // tps 读数（闪电开启才显示；无数据不显示）+ 忙碌旋转
        if (_lightning && finalTps > 0)
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: Row(
              children: [
                Icon(Icons.bolt, size: 12, color: AppC.warn),
                const SizedBox(width: 5),
                Text(
                    trParams('最近生成 {p0} tok/s',
                        {'p0': finalTps.toStringAsFixed(1)}),
                    style: TextStyle(fontSize: 11, color: AppC.warn)),
              ],
            ),
          ),
        // 忙碌旋转 es-spin：16px 双圈 spinner（生成中；此处绑闪电模式代跑）

        if (_lightning)
          const Padding(
            padding: EdgeInsets.only(left: 8),
            child: _Spinner(size: 16),
          ),
      ],
    );
  }

  Widget _lightningToggle() {
    return GestureDetector(
      // v5 审计 P1-2/P1-22：闪电开关真接线——切换后通知父层持有状态，
      // 由 main_screen 在发送请求时携带 lightning 标志注入子代理编排提示词。
      onTap: () {
        setState(() => _lightning = !_lightning);
        widget.onLightningChanged?.call(_lightning);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        decoration: BoxDecoration(
          color: _lightning
              ? AppC.warn.withValues(alpha: 0.12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: _lightning
                ? AppC.warn.withValues(alpha: 0.55)
                : Colors.white.withValues(alpha: 0.14),
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bolt,
                size: 12, color: _lightning ? AppC.warn : AppC.fg3),
            const SizedBox(width: 3),
            Text(tr('闪电'),
                style: TextStyle(
                    fontSize: 10,
                    color: _lightning ? AppC.warn : AppC.fg3)),
          ],
        ),
      ),
    );
  }

  /// 刻度标签（激活档 TextShadow glow）。
  Widget _tickLabels() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        for (var i = 0; i < kEffortLevels.length; i++)
          Text(
            kEffortLevels[i],
            style: TextStyle(
              fontSize: 11,
              fontWeight: i == _idx ? FontWeight.bold : null,
              color: i == _idx
                  ? (i == kEffortLevels.length - 1
                      ? Brand.secondary
                      : Brand.primary)
                  : AppC.fg3,
              shadows: i == _idx
                  ? [
                      Shadow(
                          color: (i == kEffortLevels.length - 1
                                  ? Brand.secondary
                                  : Brand.primary)
                              .withValues(alpha: 0.75),
                          blurRadius: 8),
                    ]
                  : null,
            ),
          ),
      ],
    );
  }

  /// 皮肤切换圆点（20px；选中带描边）。
  Widget _skinDots() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (final s in EffortSkin.all)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: GestureDetector(
              onTap: () {
                // v5 审计 P2-36：切换通知父层（持久化由调用方落 config）。
                setState(() => _skin = s);
                widget.onSkinChanged?.call(s.id);
              },
              child: Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: s.dotColor,
                  border: _skin.id == s.id
                      ? Border.all(
                          color: Colors.white.withValues(alpha: 0.85),
                          width: 1.5)
                      : Border.all(
                          color: Colors.white.withValues(alpha: 0.18),
                          width: 0.8),
                  boxShadow: _skin.id == s.id
                      ? [
                          BoxShadow(
                              color: s.dotColor.withValues(alpha: 0.55),
                              blurRadius: 8,
                              spreadRadius: 1)
                        ]
                      : null,
                ),
              ),
            ),
          ),
      ],
    );
  }

  String get _desc {
    final parts = <String>[];
    if (!widget.supported) {
      parts.add(tr('当前模型不支持推理等级，可调节但不会随请求发送。'));
    }
    if (kEffortLevels[_idx] == 'off') {
      parts.add(tr('关闭：不发送推理等级，模型按默认行为响应（思考按钮熄灭）。'));
    } else {
      switch (kEffortLevels[_idx]) {
        case 'max':
          parts.add(tr('max：最高档深推理，验收标准先行、证据先于断言。'));
        case 'xhigh':
          parts.add(tr('xhigh：接近上限的深推理，长链任务。'));
        case 'high':
          parts.add(tr('high：深度推理，适合复杂问题。'));
        case 'medium':
          parts.add(tr('medium：均衡模式（默认）。'));
        default:
          parts.add(tr('low：快速响应，轻量任务。'));
      }
    }
    if (_lightning) {
      parts.add(tr('闪电模式：父 agent 只做编排，活全部派给子代理（约 15× token）。'));
    }
    return parts.join(' ');
  }

  Widget _slider() {
    return LayoutBuilder(
      builder: (ctx, cons) {
        final w = cons.maxWidth;
        return GestureDetector(
          key: _sliderKey,
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) {
            _select((((d.localPosition.dx - 14) / (w - 28)) *
                    (kEffortLevels.length - 1))
                .round()
                .clamp(0, kEffortLevels.length - 1));
          },
          onHorizontalDragStart: (d) {
            setState(() => _dragPx = d.localPosition.dx.clamp(14.0, w - 14.0));
          },
          onHorizontalDragUpdate: (d) {
            setState(() => _dragPx = d.localPosition.dx.clamp(14.0, w - 14.0));
          },
          onHorizontalDragEnd: (_) {
            final px = _dragPx;
            setState(() => _dragPx = null);
            if (px != null) _beginSnap(px);
          },
          child: SizedBox(
            height: 30,
            width: w,
            child: AnimatedBuilder(
              animation: Listenable.merge([_flowCtrl, _ringCtrl, _snapCtrl, _twinkleCtrl]),
              builder: (ctx2, _) {
                final starT = _skin.starfield ? _twinkleCtrl.value : 0.0;
                return CustomPaint(
                  painter: _EnergySliderPainter(
                    idx: _idx,
                    skin: _skin,
                    flowT: _flowCtrl.value,
                    ringT: _ringCtrl.value,
                    snapT: _snapCtrl.value,
                    dragPx: _dragPx,
                    snapFrom: _snapFrom,
                    snapTo: _snapTo,
                    starT: starT,
                    size: Size(w, 30),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// 忙碌旋转 es-spin：16px 双圈 spinner（0.7s/圈）。
class _Spinner extends StatefulWidget {
  const _Spinner({required this.size});
  final double size;
  @override
  State<_Spinner> createState() => _SpinnerState();
}

class _SpinnerState extends State<_Spinner> with SingleTickerProviderStateMixin {
  // es-spin 忙碌旋转 0.7s/圈；尊重系统「移除动画」开关（测试环境停静态帧，
  // pumpAndSettle 可收敛——第 87 批验收修复，与 flow/twinkle 同口径）。
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 700));
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    if (_c.status == AnimationStatus.dismissed &&
        !(MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      _c.repeat();
    }
    return AnimatedBuilder(
      animation: _c,
      builder: (ctx, _) => CustomPaint(
        size: Size(widget.size, widget.size),
        painter: _SpinnerPainter(t: _c.value),
      ),
    );
  }
}

class _SpinnerPainter extends CustomPainter {
  final double t;
  _SpinnerPainter({required this.t});
  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2 - 1.5;
    // 外圈：270° 弧渐隐
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: r),
      t * 2 * math.pi,
      1.5 * math.pi,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Colors.white.withValues(alpha: 0.85),
    );
    // 内圈：反向 180° 弧
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: r * 0.55),
      -t * 2 * math.pi,
      math.pi,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Colors.white.withValues(alpha: 0.45),
    );
  }

  @override
  bool shouldRepaint(_SpinnerPainter old) => old.t != t;
}

/// 1px 镜面亮边：顶部左上最亮 → 右下渐隐（渐变描边等价）。
class _GlassEdgePainter extends CustomPainter {
  final bool light;
  _GlassEdgePainter({required this.light});
  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(18),
    );
    final base = light ? 0.5 : 0.35;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.white.withValues(alpha: base),
          Colors.white.withValues(alpha: base * 0.35),
          Colors.white.withValues(alpha: base * 0.08),
        ],
        stops: const [0.0, 0.5, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(_GlassEdgePainter old) => old.light != light;
}

/// 能量滑条 Painter（动画全谱）。
class _EnergySliderPainter extends CustomPainter {
  final int idx;
  final EffortSkin skin;
  final double flowT; // 流光相位 0-1
  final double ringT; // 脉冲环 0-1（0 = 未开始）
  final double snapT; // 弹性吸附进度
  final double? dragPx; // 拖动位置
  final double snapFrom;
  final double snapTo;
  final double starT; // 星点闪烁相位
  final Size size;

  _EnergySliderPainter({
    required this.idx,
    required this.skin,
    required this.flowT,
    required this.ringT,
    required this.snapT,
    required this.dragPx,
    required this.snapFrom,
    required this.snapTo,
    required this.starT,
    required this.size,
  });

  double get _trackW => size.width - 14 * 2;

  double _levelX(int i) =>
      14.0 + _trackW * (i / (kEffortLevels.length - 1));

  @override
  void paint(Canvas canvas, Size size) {
    final midY = size.height / 2;
    final trackW = size.width - 14 * 2;

    // —— 星点闪烁（nebula）——
    if (skin.starfield) {
      final stars = nebulaStars(size);
      final op = 0.42 + 0.58 * (0.5 + 0.5 * math.sin(starT * 2 * math.pi));
      for (var i = 0; i < stars.length; i++) {
        final phase = (starT * 2 * math.pi + i * 0.9) % (2 * math.pi);
        final o = 0.42 + 0.58 * (0.5 + 0.5 * math.sin(phase));
        canvas.drawCircle(
          stars[i],
          1.2,
          Paint()
            ..color = skin.skinAccent.withValues(
                alpha: (0.42 + (op - 0.42) * 0.5 + (o - 0.42) * 0.5)
                    .clamp(0.0, 1.0)),
        );
      }
    }

    // —— 轨道 ——
    canvas.drawLine(
      Offset(14, midY),
      Offset(14 + trackW, midY),
      Paint()
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = AppC.border,
    );

    // —— 激活段（皮肤渐变填充）——
    final headPx = _headPx();
    if (headPx > 14) {
      canvas.drawLine(
        Offset(14, midY),
        Offset(headPx, midY),
        Paint()
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..shader = LinearGradient(
            colors: skin.fillColors,
          ).createShader(Rect.fromLTWH(14, 0, trackW, 1)),
      );
    }

    // —— 流光扫过（es-flow：两端 20px 渐隐防圆头白残）——
    _paintFlow(canvas, midY, headPx);

    // —— 刻度 ——
    for (var i = 0; i < kEffortLevels.length; i++) {
      final x = _levelX(i);
      canvas.drawLine(
        Offset(x, midY - 7),
        Offset(x, midY + 7),
        Paint()
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round
          ..color = i <= idx ? skin.skinAccent.withValues(alpha: 0.9) : AppC.border.withValues(alpha: 0.7),
      );
    }

    // —— 珠子（radial 高光偏移圆心 (36%, 28%)）——
    final c = Offset(headPx, midY);
    // 双层辉光（16px/36px blur 等价）
    for (var g = 0; g < skin.glowColors.length; g++) {
      canvas.drawCircle(
        c,
        g == 0 ? 16.0 : 36.0,
        Paint()..color = skin.glowColors[g],
      );
    }
    // 珠子本体：radial 高光 (36%, 28%) → Alignment(-0.28, -0.44)
    canvas.drawCircle(
      c,
      7.5,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-0.28, -0.44),
          colors: [
            Colors.white,
            Color(0xFFF2F6FF),
            Color(0xFFC3D0FF),
            Color(0xFF7D8BEE),
          ],
          stops: [0.0, 0.35, 0.7, 1.0],
        ).createShader(Rect.fromCircle(center: c, radius: 7.5)),
    );
    // 白炽核心
    canvas.drawCircle(
      c,
      3.5,
      Paint()..color = Colors.white,
    );

    // —— 吸附脉冲环（es-ring：620ms easeOut scale .6→1.05 opacity .85→0）——
    if (ringT > 0 && ringT < 1) {
      final ease = Curves.easeOut.transform(ringT);
      final scale = ui.lerpDouble(0.6, 1.05, ease)!;
      final op = ui.lerpDouble(0.85, 0.0, ringT)!;
      final radius = (kEffortRingBaseDiameter / 2) * scale;
      canvas.drawCircle(
        Offset(snapTo, midY),
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = skin.skinAccent.withValues(alpha: op.clamp(0.0, 1.0)),
      );
    }
  }

  /// 当前珠子 x（拖动 → 指尖；吸附动画中 → 曲线插值；静止 → 档位）。
  double _headPx() {
    if (dragPx != null) return dragPx!.clamp(14.0, size.width - 14.0);
    if (snapT > 0 && snapT < 1) {
      final t = kEffortSnapCurve.transform(snapT);
      return ui.lerpDouble(snapFrom, snapTo, t)!;
    }
    return _levelX(idx);
  }

  /// 流光：一道高亮扫过激活段（两端各 20px 渐隐）。
  void _paintFlow(Canvas canvas, double midY, double headPx) {
    if (headPx <= 14.5) return; // 激活段太短不画流光

    final travelHead = headPx - 20; // 头部可扫过区（尾 20px 渐隐）
    if (travelHead <= 14) return;
    final travel = travelHead - 14;
    if (travel <= 8) return;

    // 流光中心：14 + travel × 相位
    final cx = 14 + travel * flowT;
    final width = math.min(46.0, travel * 0.6 + 14);

    // 中心高亮（白亮）+ 两端渐隐（20px）
    final rect = Rect.fromLTWH(
      cx - width / 2,
      midY - 1.5,
      width,
      3,
    );
    if (rect.left < 14) return;
    canvas.saveLayer(
        Offset.zero & size,
        Paint()..color = Colors.white);
    // 先画渐变高亮条
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [
            Colors.white.withValues(alpha: 0.0),
            Colors.white.withValues(alpha: 0.95),
            Colors.white.withValues(alpha: 0.0),
          ],
        ).createShader(rect),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_EnergySliderPainter old) =>
      old.idx != idx ||
      old.skin != skin ||
      old.flowT != flowT ||
      old.ringT != ringT ||
      old.snapT != snapT ||
      old.dragPx != dragPx ||
      old.snapFrom != snapFrom ||
      old.snapTo != snapTo ||
      old.starT != starT;
}

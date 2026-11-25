// v1.4.28：把「源码视图」升级为纯 Dart 解析 + Flutter CustomPainter 真渲染。
// 不引入 WebView / mermaid.js（重量级、易卡顿）；只支持 flowchart/graph
// TD|TB|LR|BT|RL 子集，时序图 / 甘特图等如实回退源码视图，绝不冒充全量 Mermaid。
// 保留 mermaidFallbackText 纯函数（签名 / 行为不变，已有测试依赖）与源码切换。
library;
import 'package:flutter/material.dart';
import '../l10n/app_strings.dart' show AgnStrings;
import '../l10n/app_strings_extra.dart' show toolsTr;
import 'mermaid_graph.dart';
import 'mermaid_web_view.dart';

/// 把 mermaid 源码转成可读行：识别 flowchart/graph 声明、节点声明与连线。
/// 这是纯文本降级，不是渲染；未知语法原样保留，绝不编造图形。
/// 空源码返回空串；注释行（%% 开头）跳过。
String mermaidFallbackText(String code) {
  if (code.trim().isEmpty) return '';
  final headerRe = RegExp(
    r'^(graph|flowchart|sequenceDiagram|classDiagram|stateDiagram-v2|'
    r'stateDiagram|erDiagram|pie|gantt|mindmap|timeline|journey)\b',
    caseSensitive: false,
  );
  // 第一遍：收集 `A[文字]` / `B(文字)` / `C{文字}` 的节点 id → 可读标签，
  // 让后续只写裸 id 的连线（B --> C）也能显示成可读文字。
  final declRe = RegExp(
      r'([\w.\-]+)\s*[\[\(\{]+\s*([^\]\)\}]+?)\s*[\]\)\}]+');
  final labels = <String, String>{};
  for (final raw in code.split(RegExp(r'\r\n|\n|\r'))) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('%%')) continue;
    for (final m in declRe.allMatches(line)) {
      final id = m.group(1)!;
      final label =
          m.group(2)!.replaceAll('"', '').replaceAll("'", '').trim();
      if (label.isNotEmpty && !labels.containsKey(id)) {
        labels[id] = label;
      }
    }
  }

  // 从长到短匹配，避免 '-.->' 被 '-->' 抢先截断。
  const edges = <String>['-.->', '==>', '-->', '---', '-.-', '->', '=='];
  final out = <String>[];
  for (final raw in code.split(RegExp(r'\r\n|\n|\r'))) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('%%')) continue;
    if (headerRe.hasMatch(line)) {
      out.add('图类型：$line');
      continue;
    }
    var idx = -1;
    String? token;
    for (final e in edges) {
      final i = line.indexOf(e);
      if (i >= 0 && (idx < 0 || i < idx)) {
        idx = i;
        token = e;
      }
    }
    if (token == null) {
      out.add('节点：${_nodeText(line, labels)}');
      continue;
    }
    final left = line.substring(0, idx).trim();
    var right = line.substring(idx + token.length).trim();
    var label = '';
    final labelMatch = RegExp(r'^\|([^|]*)\|').firstMatch(right);
    if (labelMatch != null) {
      label = labelMatch.group(1)!.trim();
      right = right.substring(labelMatch.end).trim();
    }
    final a = _nodeText(left, labels);
    final b = _nodeText(right, labels);
    out.add(label.isEmpty ? '$a → $b' : '$a → $b（$label）');
  }
  return out.join('\n');
}

/// 从 `A[文字]` / `A(文字)` / `A{文字}` 等形状里取出可读文字；裸 id 则查
/// labels 映射（如 B → 判断）；都取不到时退回原文，空节点如实标注「(未命名)」。
String _nodeText(String raw, Map<String, String> labels) {
  var s = raw.trim().replaceAll(RegExp(r'^[;:,]+|[;:,]+$'), '').trim();
  if (s.isEmpty) return '(未命名)';
  final shape = RegExp(r'^[\w.\-]+\s*[\[\(\{]+\s*(.+?)\s*[\]\)\}]+\s*$')
      .firstMatch(s);
  if (shape != null) {
    final t = shape.group(1)!.replaceAll('"', '').replaceAll("'", '').trim();
    if (t.isNotEmpty) return t;
  }
  final plain = s.replaceAll('"', '').replaceAll("'", '').trim();
  if (plain.isEmpty) return '(未命名)';
  return labels[plain] ?? plain;
}

// v1.4.28 新增的诚实标注（不引入 / 不改动 l10n 字典）。
const String _kUnsupportedNote =
    '当前 Mermaid 类型暂不支持图形渲染，显示源码';
const String _kScopeNote =
    '支持 flowchart / graph TD|LR 与 sequenceDiagram 子集，'
    '不支持甘特图等；其余回退源码视图';
const String _kSourceChosenNote =
    '当前显示 Mermaid 源码视图（可切回「图形」）';
const String _kWebviewNote =
    '全量 Mermaid 渲染（WebView + mermaid.min.js，支持 gantt/class/pie/state 等全部图型）';

/// 真渲染视图：支持的子集用 [MermaidPainter] 画节点图，其余如实回退源码视图，
/// 并提供「图形 / 源码」切换。绝不显示伪造的图形 / 图片。
class MermaidView extends StatefulWidget {
  const MermaidView({
    super.key,
    required this.code,
    this.height = 320,
  });

  final String code;
  final double height;

  String tr(String key) => toolsTr(key, AgnStrings.locale);

  @override
  State<MermaidView> createState() => _MermaidViewState();
}

class _MermaidViewState extends State<MermaidView> {
  bool _showGraph = true;
  // v3 报告 B6（第五十七批）：超出自绘子集的图型（gantt/class/pie/state/
  // er/mindmap/timeline 等）在 WebView 可用时走 mermaid.min.js 全量渲染。
  // 注意：unsupported 图的 nodes 恒空（isEmpty 恒 true），故此处用源码判空
  // 而非 graph.isEmpty——只要源码非空且超出自绘子集就走 WebView。
  bool get _webviewRender =>
      mermaidWebViewAvailable() &&
      widget.code.trim().isNotEmpty &&
      !graph.supported;
  MermaidGraph get graph => parseMermaid(widget.code);
  @override
  Widget build(BuildContext context) {
    final g = graph;
    final canRender = g.supported && !g.isEmpty;
    final webview = _webviewRender;
    final renderGraph = (canRender || webview) && _showGraph;
    final source = widget.code;
    final readable = mermaidFallbackText(widget.code);
    final empty = widget.tr('tools_mermaid_empty');
    final note = webview
        ? _kWebviewNote
        : (renderGraph
            ? _kScopeNote
            : (canRender ? _kSourceChosenNote : _kUnsupportedNote));
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: SizedBox(
          height: widget.height,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(widget.tr('tools_mermaid_title'),
                        style: const TextStyle(
                            fontSize: 15, fontWeight: FontWeight.bold)),
                  ),
                  TextButton(
                    onPressed: canRender || webview
                        ? () => setState(() => _showGraph = true)
                        : null,
                    child: const Text('图形'),
                  ),
                  TextButton(
                    onPressed: () => setState(() => _showGraph = false),
                    child: const Text('源码'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(note,
                  style: TextStyle(fontSize: 12, color: Colors.orange[800])),
              const Divider(height: 12),
              Expanded(
                child: renderGraph
                    ? (webview && !canRender
                        ? MermaidWebView(
                            code: widget.code, height: widget.height)
                        : _graphArea(g))
                    : _sourceArea(source, readable, empty),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _graphArea(MermaidGraph graph) {
    return CustomPaint(
      painter: MermaidPainter(graph),
      child: const SizedBox.expand(),
    );
  }

  Widget _sourceArea(String source, String readable, String empty) {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(widget.tr('tools_mermaid_source'),
              style: const TextStyle(
                  fontSize: 12, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          SelectableText(
            source.trim().isEmpty ? empty : source,
            style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
          ),
          const SizedBox(height: 12),
          Text(widget.tr('tools_mermaid_readable'),
              style: const TextStyle(
                  fontSize: 12, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          SelectableText(readable.isEmpty ? empty : readable,
              style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }
}

/// 按 [layoutGraph] 分层坐标绘制节点框、箭头、边标签与方向。
/// 纯 CustomPainter：不依赖 Theme / 网络 / 字体引擎；文字绘制失败时静默跳过，
/// 空图安全，可在测试环境直接调用 [paint] 而不崩。
class MermaidPainter extends CustomPainter {
  MermaidPainter(this.graph, {
    this.nodeW = 120,
    this.nodeH = 48,
    this.gapX = 60,
    this.gapY = 40,
  });

  final MermaidGraph graph;
  final double nodeW;
  final double nodeH;
  final double gapX;
  final double gapY;

  static const Color _stroke = Color(0xFF3949AB);
  static const Color _fill = Color(0xFFE8EAF6);
  static const Color _dark = Color(0xFF212121);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
        Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
    if (graph.isEmpty) return;
    // 审计 2026-11 §二.12：sequenceDiagram 真渲染（参与者头部 + 生命线 +
    // 消息箭头，虚线用 dashed）。
    final seq = graph.sequence;
    if (graph.direction == 'SEQ' && seq != null) {
      _paintSequence(canvas, size, seq);
      return;
    }
    final pos = layoutGraph(graph,
        nodeW: nodeW, nodeH: nodeH, gapX: gapX, gapY: gapY);
    final stroke = Paint()
      ..color = _stroke
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final fill = Paint()
      ..color = _fill
      ..style = PaintingStyle.fill;

    _paintText(canvas, '方向：${graph.direction}', const Offset(8, 6),
        size.width - 16);

    // 先画边，避免压住节点。
    for (final e in graph.edges) {
      final a = pos[e.from];
      final b = pos[e.to];
      if (a == null || b == null) continue;
      final from = Offset(a.x, a.y);
      final to = Offset(b.x, b.y);
      canvas.drawLine(from, to, stroke);
      _arrowHead(canvas, from, to, stroke);
      if (e.label != null && e.label!.isNotEmpty) {
        _paintText(canvas, e.label!,
            Offset((from.dx + to.dx) / 2, (from.dy + to.dy) / 2 - 8), 80);
      }
    }

    for (final n in graph.nodes) {
      final p = pos[n.id];
      if (p == null) continue;
      final center = Offset(p.x, p.y);
      final rect =
          Rect.fromCenter(center: center, width: nodeW, height: nodeH);
      if (n.shape == 'round') {
        final rrect =
            RRect.fromRectAndRadius(rect, const Radius.circular(12));
        canvas.drawRRect(rrect, fill);
        canvas.drawRRect(rrect, stroke);
      } else if (n.shape == 'diamond') {
        final path = Path()
          ..moveTo(center.dx, rect.top)
          ..lineTo(rect.right, center.dy)
          ..lineTo(center.dx, rect.bottom)
          ..lineTo(rect.left, center.dy)
          ..close();
        canvas.drawPath(path, fill);
        canvas.drawPath(path, stroke);
      } else if (n.shape == 'circle') {
        canvas.drawOval(rect, fill);
        canvas.drawOval(rect, stroke);
      } else {
        canvas.drawRect(rect, fill);
        canvas.drawRect(rect, stroke);
      }
      _paintText(canvas, n.label, center, nodeW - 10);
    }
  }

  /// 审计 2026-11 §二.12：sequenceDiagram 布局与绘制——
  /// 参与者头部横排 + 生命线 + 逐消息箭头（虚线 dashed 用 4px 段）。
  void _paintSequence(Canvas canvas, Size size, MermaidSequence seq) {
    final stroke = Paint()
      ..color = _stroke
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final fill = Paint()
      ..color = _fill
      ..style = PaintingStyle.fill;
    final lifeline = Paint()
      ..color = const Color(0xFF9E9E9E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final ps = seq.participants;
    final n = ps.length;
    if (n < 2) return;
    // 布局：参与者等距横排，头部在 y=40，消息从 y=80 起每条 34px。
    const headY = 40.0;
    final topY = headY + nodeH / 2 + 8;
    final step = (size.width - nodeW) / (n - 1);
    final xs = <double>[
      for (var i = 0; i < n; i++) nodeW / 2 + step * i,
    ];
    // 头部 + 生命线
    for (var i = 0; i < n; i++) {
      final rect = Rect.fromCenter(
          center: Offset(xs[i], headY), width: nodeW, height: nodeH);
      canvas.drawRect(rect, fill);
      canvas.drawRect(rect, stroke);
      _paintText(canvas, ps[i].label, Offset(xs[i], headY), nodeW - 10);
      // 生命线画到底部
      canvas.drawLine(
          Offset(xs[i], topY), Offset(xs[i], size.height - 8), lifeline);
    }
    // 消息
    final idxOf = <String, double>{
      for (var i = 0; i < n; i++) ps[i].id: xs[i],
    };
    var y = topY + 24;
    for (final m in seq.messages) {
      final x1 = idxOf[m.from];
      final x2 = idxOf[m.to];
      if (x1 == null || x2 == null) {
        y += 34;
        continue;
      }
      final from = Offset(x1, y);
      final to = Offset(x2, y);
      if (m.dashed) {
        // 虚线：4px 段
        final dx = (x2 - x1).abs();
        final dir = x2 >= x1 ? 1.0 : -1.0;
        var x = x1;
        while ((dir > 0 && x < x2) || (dir < 0 && x > x2)) {
          final next = x + dir * 4;
          final end = (dir > 0 && next > x2) || (dir < 0 && next < x2)
              ? x2
              : next;
          canvas.drawLine(Offset(x, y), Offset(end, y), stroke);
          x = end + dir * 3;
          if (dx < 0) break;
        }
      } else {
        canvas.drawLine(from, to, stroke);
      }
      _arrowHead(canvas, from, to, stroke);
      if (m.text.isNotEmpty) {
        _paintText(canvas, m.text,
            Offset((x1 + x2) / 2, y - 12), ((x2 - x1).abs()).clamp(60, 160));
      }
      y += 34;
    }
  }

  void _arrowHead(Canvas canvas, Offset from, Offset to, Paint paint) {
    final d = to - from;
    final len = d.distance;
    if (len < 1) return;
    final u = d / len;
    final perp = Offset(-u.dy, u.dx);
    final base = to - u * 9;
    canvas.drawLine(to, base + perp * 4, paint);
    canvas.drawLine(to, base - perp * 4, paint);
  }

  void _paintText(
      Canvas canvas, String text, Offset center, double maxWidth) {
    if (text.isEmpty) return;
    try {
      final tp = TextPainter(
        text: TextSpan(
            text: text,
            style: const TextStyle(fontSize: 11, color: _dark)),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
      )..layout(maxWidth: maxWidth);
      tp.paint(canvas, center - Offset(tp.width / 2, tp.height / 2));
      tp.dispose();
    } catch (_) {
      return; // 字体引擎不可用时只跳过文字，节点与箭头仍可绘制。
    }
  }

  @override
  bool shouldRepaint(covariant MermaidPainter oldDelegate) =>
      oldDelegate.graph.nodes.length != graph.nodes.length ||
      oldDelegate.graph.edges.length != graph.edges.length ||
      oldDelegate.graph.direction != graph.direction ||
      oldDelegate.graph.supported != graph.supported;
}

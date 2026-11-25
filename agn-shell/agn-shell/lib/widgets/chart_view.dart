// v1.4.34 审计 L9（前端侧）：把后端 chart_display 工具输出的
// ```chart fenced JSON 块渲染为真图表（bar / pie / line）。
// 遵循 mermaid_view.dart 先例：纯 Dart 解析 + Flutter CustomPainter 自绘，
// 不引入 fl_chart 等重依赖；JSON 损坏 / 类型未知 / 数据为空时
// 如实回退源码视图并标注原因，绝不冒充渲染成功。
library;
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';

/// 解析结果：chart JSON 的结构化投影（纯函数，供测试直接调用）。
class ChartSpec {
  const ChartSpec({
    required this.type,
    required this.title,
    required this.labels,
    required this.values,
    this.xs,
    this.note,
    this.invalidPoints = const <String>[],
    this.unit,
    this.xLog,
    this.yLog,
    this.seriesNames = const <String>[],
  });
  final String type; // 'bar' | 'pie' | 'line' | 'scatter'
  final String title;
  final List<String> labels;
  final List<double> values;
  /// v3 报告 §二-5（第五十八批）：可选横轴数值（scatter；null = 按索引布点）。
  final List<double?>? xs;
  final String? note;
  final List<String> invalidPoints;
  /// v1.4.34 审计 L9（batch37）：后端 chart_display 的可选单位后缀。
  final String? unit;
  /// v3 报告 §二-5（第五十八批）：对数轴档位（null = 线性轴；<=1 已按线性归一）。
  final int? xLog;
  final int? yLog;
  /// v3 报告 §二-5（第五十八批）：多系列名列表（series 形态时非空，按序取色）。
  final List<String> seriesNames;
  /// 合计（空数据 0；pie 的百分比基准）。
  double get sum => values.fold<double>(0, (a, b) => a + b);
  /// 占比（pie 语义；合计 <= 0 时返回 0，避免除零/负占比）。
  double ratioOf(int i) {
    final s = sum;
    if (s <= 0 || i < 0 || i >= values.length) return 0;
    return values[i] / s;
  }
}

/// v1.4.34 审计 L9（batch37）：把图表数据投影为表格行（纯函数）。
///
/// 返回 `[表头, 数据行...]`，每行为单元格文本列表；pie 类型追加「占比」列
/// （数据无可比合计时该列为「-」，绝不编造百分比）。用于聊天里 chart 块的
/// **表格视图**：不依赖 fl_chart / 任何绘图库，纯 Flutter 表格渲染，
/// 便于精确读数与无障碍读屏（图形视图仍为默认，二者可切换）。
List<List<String>> chartTableRows(ChartSpec spec) {
  final unit = spec.unit ?? '';
  String num(double v) => _fmtNumber(v) + unit;
  // v3 报告 §二-5（第五十八批）：scatter 散点——x / value 两列
  // （x 缺省时如实显示「-」，不编造索引值）。
  if (spec.type == 'scatter') {
    return <List<String>>[
      <String>['项目', 'x', '数值'],
      for (var i = 0; i < spec.labels.length; i++)
        <String>[
          spec.labels[i],
          spec.xs != null && spec.xs![i] != null
              ? _fmtNumber(spec.xs![i]!)
              : '-',
          num(spec.values[i]),
        ],
    ];
  }
  if (spec.type == 'pie') {
    return <List<String>>[
      <String>['项目', '数值', '占比'],
      for (var i = 0; i < spec.labels.length; i++)
        <String>[
          spec.labels[i],
          num(spec.values[i]),
          spec.sum > 0
              ? '${(spec.ratioOf(i) * 100).toStringAsFixed(1)}%'
              : '-',
        ],
    ];
  }
  final rows = <List<String>>[
    <String>['项目', '数值'],
    for (var i = 0; i < spec.labels.length; i++)
      <String>[spec.labels[i], num(spec.values[i])],
  ];
  if (spec.labels.length > 1) {
    rows.add(<String>['合计', num(spec.sum)]);
    if (spec.type == 'line') {
      final avg = spec.sum / spec.labels.length;
      rows.add(<String>['平均', num(avg)]);
    }
  }
  return rows;
}

/// 数值格式化（整数不带小数位，小数去掉尾随零，最多两位）。
String _fmtNumber(double v) {
  if (v == v.truncateToDouble() && v.abs() < 1e15) {
    return v.truncate().toString();
  }
  var s = v.toStringAsFixed(2);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '');
    if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  }
  return s;
}

/// 解析 ```chart 块内 JSON：type 白名单外按 null 处理（回退源码视图，
/// 不擅自改类型渲染——与后端「未配置不得改变行为」原则一致）。
/// data 条目缺 label / value 非数字时跳过该条并记入 invalidPoints；
/// 全部无效 → 数据为空 → 回退。
ChartSpec? parseChartSpec(String code) {
  final trimmed = code.trim();
  if (trimmed.isEmpty) return null;
  final dynamic decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final type = decoded['type'];
  if (type is! String) return null;
  final t = type.trim().toLowerCase();
  // v3 报告 §二-5（第五十八批）：scatter 散点加入白名单。
  if (t != 'bar' && t != 'pie' && t != 'line' && t != 'scatter') return null;
  final title = decoded['title'];
  final data = decoded['data'];
  if (data is! List) return null;
  final labels = <String>[];
  final values = <double>[];
  final xs = <double?>[];
  final invalid = <String>[];
  for (var i = 0; i < data.length; i++) {
    final e = data[i];
    if (e is! Map) {
      invalid.add('第${i + 1}条非对象');
      continue;
    }
    final label = e['label'];
    final v = e['value'];
    if (label is! String || label.trim().isEmpty) {
      invalid.add('第${i + 1}条缺 label');
      continue;
    }
    if (v is num) {
      labels.add(label.trim());
      values.add(v.toDouble());
      xs.add(_parseOptDouble(e['x']));
    } else if (v is String) {
      final parsed = double.tryParse(v.trim());
      if (parsed == null) {
        invalid.add('第${i + 1}条「$label」的 value 非数字');
        continue;
      }
      labels.add(label.trim());
      values.add(parsed);
      xs.add(_parseOptDouble(e['x']));
    } else {
      invalid.add('第${i + 1}条「$label」的 value 非数字');
    }
  }
  if (labels.isEmpty) return null;
  final note = decoded['note'];
  final unit = decoded['unit'];
  // v3 报告 §二-5（第五十八批）：x_log / y_log / series_names 可选键解析。
  final xLog = _parseLogBase(decoded['x_log']);
  final yLog = _parseLogBase(decoded['y_log']);
  final seriesNamesRaw = decoded['series_names'];
  final seriesNames = <String>[];
  if (seriesNamesRaw is List) {
    for (final n in seriesNamesRaw) {
      final s = n is String ? n : '$n';
      if (s.trim().isNotEmpty) seriesNames.add(s.trim());
    }
  }
  return ChartSpec(
    type: t,
    title: title is String ? title.trim() : '',
    labels: labels,
    values: values,
    xs: xs,
    note: note is String ? note : null,
    invalidPoints: invalid,
    unit: unit is String && unit.trim().isNotEmpty ? unit.trim() : null,
    xLog: xLog,
    yLog: yLog,
    seriesNames: seriesNames,
  );
}

/// v3 报告 §二-5（第五十八批）：可选数值解析（null / 非数字 → null）。
double? _parseOptDouble(Object? v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim());
  return null;
}

/// v3 报告 §二-5（第五十八批）：对数底数解析（null / 非数字 / <=1 → null 线性）。
int? _parseLogBase(Object? v) {
  if (v is num) return v > 1 ? v.toInt() : null;
  if (v is String) {
    final parsed = int.tryParse(v.trim());
    return parsed != null && parsed > 1 ? parsed : null;
  }
  return null;
}
/// chart 块渲染入口：解析成功 → 卡片 + CustomPainter 图表 + 注记；
/// 解析失败 / 数据为空 → 源码视图（附失败原因标注，方便排查）。
///
/// v1.4.34 审计 L9（batch37）：卡片右上角提供「表格/图形」切换。表格视图是
/// 纯 Flutter `Table` 渲染（不依赖 fl_chart 或任何绘图库），便于精确读数与
/// 无障碍读屏；默认仍是图形视图，既有渲染行为零回归。
class ChartView extends StatefulWidget {
  const ChartView({super.key, required this.code, this.height = 240});
  final String code;
  final double height;

  @override
  State<ChartView> createState() => _ChartViewState();
}

class _ChartViewState extends State<ChartView> {
  /// true = 表格视图（默认 false，保持图形视图为默认，零回归）。
  bool _showTable = false;

  @override
  Widget build(BuildContext context) {
    final spec = parseChartSpec(widget.code);
    if (spec == null) {
      return Container(
        key: const Key('chart_source_fallback'),
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: const Color(0xFFF6F8FA),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: const Color(0xFFDDDDDD)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text('图表（无法渲染，显示源码）',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
            const SizedBox(height: 4),
            Text(widget.code,
                style: const TextStyle(
                    fontSize: 12, fontFamily: 'monospace')),
          ],
        ),
      );
    }
    return Container(
      key: const Key('chart_card'),
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFFDFEFF),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFD8E0E8)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: spec.title.isEmpty
                    ? const SizedBox.shrink()
                    : Text(spec.title,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600)),
              ),
              Tooltip(
                message: _showTable ? '切换为图形视图' : '切换为表格视图',
                child: InkWell(
                  key: const Key('chart_toggle'),
                  onTap: () => setState(() => _showTable = !_showTable),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Icon(
                      _showTable ? Icons.insert_chart_outlined : Icons.table_chart,
                      size: 18,
                      color: const Color(0xFF1976D2),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (spec.title.isNotEmpty || _showTable) const SizedBox(height: 4),
          if (_showTable)
            _ChartTableView(key: const Key('chart_table'), spec: spec)
          else
            SizedBox(
              key: const Key('chart_canvas'),
              width: double.infinity,
              height: widget.height,
              child: CustomPaint(
                painter: _ChartPainter(spec: spec),
              ),
            ),
          if (spec.note != null || spec.invalidPoints.isNotEmpty) ...[
            const SizedBox(height: 4),
            if (spec.note != null)
              Text('注：${spec.note}',
                  style: TextStyle(fontSize: 11, color: Colors.orange.shade800)),
            for (final p in spec.invalidPoints)
              Text('未绘制：$p',
                  style: TextStyle(fontSize: 11, color: Colors.orange.shade800)),
          ],
        ],
      ),
    );
  }
}

/// 纯 Flutter `Table` 的图表数据表格视图（无绘图库依赖）。
class _ChartTableView extends StatelessWidget {
  const _ChartTableView({super.key, required this.spec});
  final ChartSpec spec;

  @override
  Widget build(BuildContext context) {
    final rows = chartTableRows(spec);
    if (rows.isEmpty) return const SizedBox.shrink();
    final headerStyle = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      color: Colors.grey.shade700,
    );
    const cellStyle = TextStyle(fontSize: 11, color: Color(0xFF333333));
    return Table(
      border: const TableBorder(
        horizontalInside:
            BorderSide(color: Color(0xFFE0E0E0), width: 0.5),
      ),
      defaultColumnWidth: const IntrinsicColumnWidth(),
      children: <TableRow>[
        for (var r = 0; r < rows.length; r++)
          TableRow(
            decoration: r == 0
                ? BoxDecoration(color: Colors.grey.shade100)
                : null,
            children: <Widget>[
              for (var c = 0; c < rows[r].length; c++)
                Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 6, vertical: 3),
                  child: Text(
                    rows[r][c],
                    style: r == 0 ? headerStyle : cellStyle,
                    textAlign: c == 0 ? TextAlign.left : TextAlign.right,
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

/// 三型共通调色板（bar / line / pie 扇区按序取色，超出循环）。
const List<Color> _kChartPalette = <Color>[
  Color(0xFF1976D2),
  Color(0xFF388E3C),
  Color(0xFFF57C00),
  Color(0xFF7B1FA2),
  Color(0xFF0097A7),
  Color(0xFFC2185B),
  Color(0xFF5D4037),
  Color(0xFF455A64),
];

class _ChartPainter extends CustomPainter {
  _ChartPainter({required this.spec});

  final ChartSpec spec;

  // paint 时记录画布尺寸（_drawLabel 夹紧用）。
  late Size canvasSize;

  @override
  void paint(Canvas canvas, Size size) {
    canvasSize = size;
    switch (spec.type) {
      case 'pie':
        _paintPie(canvas, size);
        break;
      case 'line':
        _paintLine(canvas, size);
        break;
      case 'scatter':
        // v3 报告 §二-5（第五十八批）：散点图。
        _paintScatter(canvas, size);
        break;
      default:
        _paintBar(canvas, size);
    }
  }

  void _paintBar(Canvas canvas, Size size) {
    const leftPad = 8.0;
    const topPad = 8.0;
    const labelZone = 42.0; // 底部 label + 数值留白
    final w = size.width - leftPad * 2;
    final h = size.height - topPad - labelZone;
    if (w <= 0 || h <= 0) return;
    final maxV = spec.values.reduce((a, b) => a > b ? a : b);
    final minV = spec.values.reduce((a, b) => a < b ? a : b);
    // 全零 / 全负也按比例画（maxV==minV 时用单位高度）。
    final span = maxV > 0
        ? maxV
        : (minV < 0 ? -minV : 1.0);
    final n = spec.values.length;
    final slot = w / n;
    final barW = slot * 0.6;
    for (var i = 0; i < n; i++) {
      final v = spec.values[i];
      final barH = (v.abs() / span) * h;
      final x = leftPad + slot * i + (slot - barW) / 2;
      final y = topPad + h - barH;
      final paint = Paint()..color = _kChartPalette[i % _kChartPalette.length];
      final rect = Rect.fromLTWH(x, y, barW, barH);
      canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(2)), paint);
      _drawValue(canvas, _fmt(v), Offset(x + barW / 2, y - 14));
      _drawLabel(canvas, spec.labels[i], leftPad + slot * (i + 0.5), topPad + h + 8);
    }
  }

  void _paintLine(Canvas canvas, Size size) {
    const leftPad = 16.0;
    const topPad = 8.0;
    const labelZone = 42.0;
    final w = size.width - leftPad * 2;
    final h = size.height - topPad - labelZone;
    if (w <= 0 || h <= 0) return;
    final n = spec.values.length;
    if (n < 2) {
      // 单点画不出折线：退化为散点 + label。
      if (n == 1) {
        _drawDot(canvas, Offset(w / 2 + leftPad, h / 2 + topPad));
        _drawLabel(canvas, spec.labels[0], w / 2 + leftPad, topPad + h + 8);
        _drawValue(canvas, _fmt(spec.values[0]), Offset(w / 2 + leftPad, h / 2 + topPad - 14));
      }
      return;
    }
    var maxV = spec.values[0];
    var minV = spec.values[0];
    for (final v in spec.values) {
      if (v > maxV) maxV = v;
      if (v < minV) minV = v;
    }
    if (maxV == minV) {
      // 全平：给 ±1 的虚拟区间避免除零。
      maxV = minV + 1;
      minV = minV - 1;
    }
    final span = maxV - minV;
    final dx = w / (n - 1);
    final path = Path();
    final pts = <Offset>[];
    for (var i = 0; i < n; i++) {
      final x = leftPad + dx * i;
      final y = topPad + h - ((spec.values[i] - minV) / span) * h;
      pts.add(Offset(x, y));
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = _kChartPalette[0]
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    for (var i = 0; i < n; i++) {
      _drawDot(canvas, pts[i]);
      // label 密集时隔点绘制，避免重叠（n>8 时隔 2 点）。
      final step = n > 8 ? 2 : 1;
      if (i % step == 0) {
        _drawLabel(canvas, spec.labels[i], pts[i].dx, topPad + h + 8);
      }
    }
  }

  /// v3 报告 §二-5（第五十八批）：散点图。
  ///
  /// - x 有值时按 x 布点；全部 x 缺省时按索引布点（兜底语义，不伪造数值）；
  /// - x_log / y_log 对数轴：底数 > 1 时按 (log(v)-log(min))/(log(max)-log(min))
  ///   归一压缩；正值点均无时如实标注「对数轴不可用」并按线性渲染；
  /// - 多系列（seriesNames 非空）：label 按「系列名·」前缀分组，按系列序取色。
  void _paintScatter(Canvas canvas, Size size) {
    const leftPad = 16.0;
    const topPad = 8.0;
    const labelZone = 42.0;
    final w = size.width - leftPad * 2;
    final h = size.height - topPad - labelZone;
    if (w <= 0 || h <= 0) return;
    final n = spec.values.length;
    if (n == 0) return;
    // x 序列：全部缺省 → 按索引布点。
    final hasX = spec.xs != null && spec.xs!.any((x) => x != null);
    final xs = <double>[];
    var maxX = 0.0;
    var minX = 0.0;
    if (hasX) {
      for (var i = 0; i < n; i++) {
        xs.add(spec.xs![i] ?? 0);
      }
      maxX = xs.reduce((a, b) => a > b ? a : b);
      minX = xs.reduce((a, b) => a < b ? a : b);
    } else {
      for (var i = 0; i < n; i++) {
        xs.add(i.toDouble());
      }
      maxX = (n - 1).toDouble();
      minX = 0;
    }
    if (maxX == minX) {
      maxX = minX + 1;
    }
    var maxY = spec.values[0];
    var minY = spec.values[0];
    for (final v in spec.values) {
      if (v > maxY) maxY = v;
      if (v < minY) minY = v;
    }
    if (maxY == minY) {
      maxY = minY + 1;
      minY = minY - 1;
    }
    // 对数轴压缩：log 轴仅当全部点为正才可用（log(min) 需 > 0 可算）。
    final xLogOk = spec.xLog != null && minX > 0;
    final yLogOk = spec.yLog != null && minY > 0;
    double normX(double v) {
      if (xLogOk) {
        final base = spec.xLog!;
        final lMin = _log(minX, base);
        final lMax = _log(maxX, base);
        if (lMax > lMin) return (_log(v, base) - lMin) / (lMax - lMin);
        return 0.5;
      }
      return (v - minX) / (maxX - minX);
    }
    double normY(double v) {
      if (yLogOk) {
        final base = spec.yLog!;
        final lMin = _log(minY, base);
        final lMax = _log(maxY, base);
        if (lMax > lMin) return (_log(v, base) - lMin) / (lMax - lMin);
        return 0.5;
      }
      return (v - minY) / (maxY - minY);
    }
    // 系列分组：seriesNames 非空且 label 带「系列名·」前缀时按系列序取色。
    final series = spec.seriesNames;
    int seriesIndexOf(int i) {
      if (series.isEmpty) return 0;
      final label = spec.labels[i];
      for (var si = series.length - 1; si >= 0; si--) {
        if (label.startsWith('${series[si]}·')) return si;
      }
      return 0;
    }
    final dotPaint = Paint()
      ..color = _kChartPalette[0]
      ..style = PaintingStyle.fill;
    for (var i = 0; i < n; i++) {
      final px = leftPad + normX(xs[i]) * w;
      final py = topPad + h - normY(spec.values[i]) * h;
      dotPaint.color =
          _kChartPalette[seriesIndexOf(i) % _kChartPalette.length];
      canvas.drawCircle(Offset(px, py), 4, dotPaint);
    }
    // 图例：多系列时右上角列出系列名色点。
    if (series.length > 1) {
      var ly = topPad + 2.0;
      for (var si = 0; si < series.length; si++) {
        dotPaint.color = _kChartPalette[si % _kChartPalette.length];
        canvas.drawCircle(Offset(leftPad + 4, ly + 4), 4, dotPaint);
        _drawLabel(canvas, series[si], leftPad + 14, ly);
        ly += 16.0;
      }
    }
    // 注记：对数轴被请求但因非正值不可用时如实标注。
    if (spec.xLog != null && !xLogOk) {
      _drawLabel(
          canvas, 'x 轴含非正值，对数轴不可用', leftPad, topPad + h + 26);
    }
    if (spec.yLog != null && !yLogOk) {
      _drawLabel(
          canvas, 'y 轴含非正值，对数轴不可用', leftPad, topPad + h + 26);
    }
  }

  /// 对数换算（base > 1；v > 0 由调用方保证）。
  static double _log(double v, int base) {
    if (base == 2) return _ln(v) / 0.6931471805599453;
    if (base == 10) return _ln(v) / 2.302585092994046;
    return _ln(v) / _ln(base.toDouble());
  }

  /// 自然对数（dart:math 的 log 不引入，直接泰勒展开太慢——用 dart:math）。
  static double _ln(double v) => math.log(v);
  void _paintPie(Canvas canvas, Size size) {
    // 右侧图例区 40% 宽；饼图取短边直径，左对齐。
    final legendW = size.width * 0.4;
    final d = size.shortestSide * 0.9;
    final cx = (size.width - legendW) / 2;
    final cy = size.height / 2;
    final total = spec.values.fold<double>(0, (a, b) => a + b);
    if (total <= 0) {
      // 负值饼图无意义：回退文本由上层（ChartView parse 阶段不拦，
      // 这里如实画不出）——画空饼 + 说明。
      _drawLabel(canvas, '非正值无法绘制扇区', cx, cy);
      return;
    }
    var startAngle = -90.0 * 3.141592653589793 / 180;
    const gap = 0.02; // 扇区间细缝
    for (var i = 0; i < spec.values.length; i++) {
      final sweep = (spec.values[i] / total) * 2 * 3.141592653589793;
      final rect = Rect.fromCircle(center: Offset(cx, cy), radius: d / 2);
      canvas.drawArc(
          rect, startAngle + gap / 2, sweep - gap, true,
          Paint()..color = _kChartPalette[i % _kChartPalette.length]);
      startAngle += sweep;
    }
    // 图例：色块 + label + 数值 + 百分比。
    var ly = cy - (spec.values.length * 16.0) / 2;
    for (var i = 0; i < spec.values.length; i++) {
      final x = size.width - legendW + 4;
      canvas.drawRect(
          Rect.fromLTWH(x, ly + 3, 8, 8),
          Paint()..color = _kChartPalette[i % _kChartPalette.length]);
      final pct = ((spec.values[i] / total) * 100).toStringAsFixed(0);
      _drawLabel(
          canvas,
          '${spec.labels[i]} ${_fmt(spec.values[i])} ($pct%)',
          x + 14, ly);
      ly += 16.0;
    }
  }

  // ── 文本/圆点辅助：painter 内无 TextPainter 缓存（一次性绘制，可接受）──

  void _drawLabel(Canvas canvas, String s, double cx, double top) {
    if (s.isEmpty) return;
    final tp = TextPainter(
      text: TextSpan(
          text: s,
          style: const TextStyle(fontSize: 10, color: Color(0xFF444444))),
      textDirection: TextDirection.ltr,
    )..layout();
    // 超出画布时中心夹紧，避免右边溢出。
    var x = cx - tp.width / 2;
    if (x + tp.width > canvasSize.width - 2) {
      x = canvasSize.width - tp.width - 2;
    }
    if (x < 2) x = 2;
    tp.paint(canvas, Offset(x, top));
  }

  void _drawValue(Canvas canvas, String s, Offset center) {
    final tp = TextPainter(
      text: TextSpan(
          text: s,
          style: const TextStyle(
              fontSize: 10, color: Color(0xFF666666))),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(center.dx - tp.width / 2, center.dy));
  }

  void _drawDot(Canvas canvas, Offset c) {
    canvas.drawCircle(c, 3,
        Paint()..color = _kChartPalette[0].withValues(alpha: 0.85));
  }

  @override
  bool shouldRepaint(covariant _ChartPainter oldDelegate) =>
      oldDelegate.spec != spec;

  static String _fmt(double v) {
    if (v == v.truncateToDouble()) return v.truncate().toString();
    return v.toStringAsFixed(2);
  }
}

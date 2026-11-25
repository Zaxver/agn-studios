// v1.4.34 审计 L9（batch37）：图表显示工具 chart_display 的独立纯函数层。
//
// 对标 上游同款图表工具：AI 一次工具调用产出「图表卡片数据」，前端
// Markdown 管线识别 ```chart fenced JSON 块后渲染为真图表（bar/pie/line）。
//
// 设计约束（与 agent_tools.dart / research_kit.dart 同风格）：
//   * 纯 Dart、零网络、零 Flutter 依赖 —— 渲染完全交给前端（不引入 fl_chart）；
//   * 数据校验从严但绝不伪造：非法数据点逐条列入 invalid_points 如实回灌，
//     空数据返回空 data（不生成假点），未知类型归一到 bar 并带 note 标注；
//   * 输出契约（前端 chart_view.dart 依赖，改动即破坏渲染）：
//       ```chart
//       {"type":"bar","title":"t","data":[{"label":"a","value":1}],"total":1}
//       ```
//     其中 total / note / invalid_points / unit 均为「按需出现」的可选键。
//
// 本文件不接线（不 import llm.dart / store.dart / api.dart），主 agent 负责：
//   1) agent_tools.dart 的 chart_display schema 与执行分派调用本模块；
//   2) research_kit.chartDisplay 委托本模块（保留旧入口零回归）。
library;

import 'dart:convert';

/// 图表类型白名单：bar（条形对比）/ pie（占比）/ line（折线趋势）/
/// scatter（散点，v3 报告 §二-5）。
const List<String> kChartTypes = <String>['bar', 'pie', 'line', 'scatter'];

/// 默认数据点上限：超出的点截断并如实标注（避免超长 fenced 块撑爆上下文）。
const int kMaxChartPoints = 200;

/// 单个数据点：label 为展示名，value 为非 NaN 的有限数值。
/// v3 报告 §二-5：可选 x（scatter 的横轴数值，null = 类目轴点）。
class ChartPoint {
  const ChartPoint({required this.label, required this.value, this.x});
  final String label;
  final double value;
  final double? x;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'label': label,
        'value': value,
        if (x != null) 'x': x,
      };
  @override
  String toString() => '$label=$value${x == null ? '' : '@$x'}';
}

/// 校验后的图表卡片数据（前端渲染的唯一定义源）。
class ChartSpec {
  ChartSpec({
    required this.type,
    required this.title,
    required this.points,
    this.note,
    List<String>? invalidPoints,
    this.unit,
    this.xLog,
    this.yLog,
    List<String>? seriesNames,
    this.truncated = 0,
  })  : invalidPoints = invalidPoints ?? const <String>[],
        seriesNames = seriesNames ?? const <String>[];

  /// 归一化后的类型，必为 [kChartTypes] 之一。
  final String type;

  /// 卡片标题（可为空字符串，前端此时不画标题行）。
  final String title;

  /// 有效数据点（按输入顺序，已剔除非法项）。
  final List<ChartPoint> points;

  /// 需要向用户/模型如实标注的说明（类型归一、数据为空、截断等）。
  final String? note;

  /// 被拒绝的数据点说明（第 N 条缺 label / value 非数字 / 非对象…）。
  final List<String> invalidPoints;

  /// 可选单位后缀（如 "次" / "%"），前端可显示在数值后。
  final String? unit;
  /// v3 报告 §二-5：可选对数轴档位（x 轴 / y 轴）。null = 线性轴。
  /// 取值 2/10 等（常用 10）；前端按 log 底数压缩坐标。值 <= 1 视为线性。
  final int? xLog;
  final int? yLog;
  /// v3 报告 §二-5：多系列名列表（series 数据形态时非空）。
  final List<String> seriesNames;
  /// 因超过 [kMaxChartPoints] 被截断的点数（0 表示未截断）。
  final int truncated;

  bool get isEmpty => points.isEmpty;

  int get total => points.length;

  /// 合计值（空数据为 0）。
  double get sum => points.fold<double>(0, (a, p) => a + p.value);

  /// 平均值（空数据为 0，避免 NaN 泄漏到展示层）。
  double get average => points.isEmpty ? 0 : sum / points.length;

  /// 最大值（空数据为 null）。
  ChartPoint? get maxPoint {
    ChartPoint? best;
    for (final p in points) {
      if (best == null || p.value > best.value) best = p;
    }
    return best;
  }

  /// 最小值（空数据为 null）。
  ChartPoint? get minPoint {
    ChartPoint? best;
    for (final p in points) {
      if (best == null || p.value < best.value) best = p;
    }
    return best;
  }

  /// 各点占比（pie 语义；合计 <= 0 时返回全 0，避免除零/负数占比）。
  List<double> get ratios {
    final s = sum;
    if (s <= 0) return List<double>.filled(points.length, 0);
    return points.map((p) => p.value / s).toList();
  }
}

/// 归一化图表类型：大小写/空白无关；未知类型回落到 bar 并给出 note。
({String type, String? note}) normalizeChartType(Object? raw) {
  final t = (raw is String ? raw : (raw == null ? '' : raw.toString()))
      .trim()
      .toLowerCase();
  if (kChartTypes.contains(t)) return (type: t, note: null);
  if (t.isEmpty) {
    return (type: 'bar', note: '未指定图表类型，按 bar 渲染');
  }
  return (type: 'bar', note: '未知图表类型「$t」，按 bar 渲染');
}

/// 把单个数据点解析为 double；返回 null 表示「非数字」（含 NaN / 无穷）。
double? parseChartValue(Object? v) {
  double? out;
  if (v is num) {
    out = v.toDouble();
  } else if (v is String) {
    out = double.tryParse(v.trim());
  }
  if (out == null) return null;
  if (out.isNaN || out.isInfinite) return null;
  return out;
}

/// 校验并构造图表卡片数据（唯一构造入口，不抛异常）。
///
/// - [data] 中非 Map 项、缺 label 项、value 非数字项 → 记入 invalidPoints；
/// - [data] 非空但一条 Map 都没有 → 视为结构性参数错误，抛 [ChartSpecError]
///   （由 [chartDisplayFromArgs] 转成给模型的错误文本，让模型重试而非空图）；
/// - 空 [data] → 返回空 points（不伪造任何数据点）。
ChartSpec buildChartSpec({
  Object? type,
  Object? title,
  required Object? data,
  Object? unit,
  Object? xLog,
  Object? yLog,
  Object? series,
  int maxPoints = kMaxChartPoints,
}) {
  final norm = normalizeChartType(type);
  final notes = <String>[if (norm.note != null) norm.note!];
  final invalid = <String>[];
  // v3 报告 §二-5：对数轴档位（<= 1 视为线性，如实忽略）。
  int? parseLog(Object? raw, String axis) {
    final v = raw is num ? raw.toInt() : int.tryParse('${raw ?? ''}');
    if (v == null) return null;
    if (v <= 1) {
      notes.add('$axis 轴对数底数 $v <= 1，按线性轴渲染');
      return null;
    }
    return v;
  }
  final parsedXLog = parseLog(xLog, 'x');
  final parsedYLog = parseLog(yLog, 'y');
  // v3 报告 §二-5：series 数据形态——{name, data:[{label, value, x?}]} 数组。
  // 提供时替代顶层 data：每系列归入独立色系，全部点合入 points（label 冲突
  // 时按「系列名·label」拼接保持可读），seriesNames 记录系列序。
  // 两阶段解析：先逐系列收集（系列数未定不能拼前缀），再统一合入。
  final seriesNames = <String>[];
  final mergedPoints = <ChartPoint>[];
  if (series is List && series.isNotEmpty) {
    final collected = <({String name, List<ChartPoint> pts})>[];
    for (var si = 0; si < series.length; si++) {
      final s = series[si];
      if (s is! Map) {
        invalid.add('系列第${si + 1}条不是对象');
        continue;
      }
      final name = (s['name'] ?? '系列${si + 1}').toString().trim();
      final sd = s['data'];
      if (sd is! List) {
        invalid.add('系列「$name」缺 data 数组');
        continue;
      }
      final pts = <ChartPoint>[];
      for (var i = 0; i < sd.length; i++) {
        final e = sd[i];
        if (e is! Map) {
          invalid.add('系列「$name」第${i + 1}条不是对象');
          continue;
        }
        final rawLabel = e['label'];
        final label = (rawLabel is String ? rawLabel : '$rawLabel').trim();
        if (label.isEmpty) {
          invalid.add('系列「$name」第${i + 1}条缺 label');
          continue;
        }
        final v = parseChartValue(e['value']);
        if (v == null) {
          invalid.add('系列「$name」第${i + 1}条「$label」的 value 非数字');
          continue;
        }
        final rawX = e['x'];
        final double? px;
        if (rawX == null) {
          px = null;
        } else {
          final parsedX = parseChartValue(rawX);
          if (parsedX == null) {
            invalid.add('系列「$name」第${i + 1}条「$label」的 x 非数字');
            continue;
          }
          px = parsedX;
        }
        pts.add(ChartPoint(label: label, value: v, x: px));
      }
      collected.add((name: name, pts: pts));
    }
    // 有效系列数确定后再拼前缀（单系列保持原 label 可读）。
    for (final c in collected) {
      if (c.pts.isEmpty) continue;
      seriesNames.add(c.name);
    }
    final multi = seriesNames.length > 1;
    for (final c in collected) {
      if (c.pts.isEmpty) continue;
      for (final p in c.pts) {
        mergedPoints.add(multi
            ? ChartPoint(label: '${c.name}·${p.label}', value: p.value, x: p.x)
            : p);
      }
    }
  }
  // v3 报告 §二-5：series 形态（提供且非空）时替代顶层 data——mergedPoints
  // 已是逐点校验后的 ChartPoint 列表（非法点已如实记 invalid），直接合入，
  // 共用后续截断 / notes 逻辑；否则按顶层 data 对象数组解析（零回归路径）。
  final points = <ChartPoint>[];
  if (series is List && series.isNotEmpty) {
    points.addAll(mergedPoints);
  } else {
    final dataList = data;
    if (dataList is! List) {
      throw ChartSpecError('参数「data」必须是对象数组 [{label, value}]，'
          '实际为 ${data == null ? 'null' : data.runtimeType}');
    }
    // 结构性误用：整列都不是对象（例如 [1,2,3] 或 ["a","b"]）→ 直接拒绝。
    if (dataList.isNotEmpty && !dataList.any((e) => e is Map)) {
      throw ChartSpecError('参数「data」必须是对象数组 [{label, value}]，'
          '当前 ${dataList.length} 条元素均不是对象');
    }
    for (var i = 0; i < dataList.length; i++) {
      final e = dataList[i];
      if (e is! Map) {
        invalid.add('第${i + 1}条不是对象');
        continue;
      }
      final rawLabel = e['label'];
      final label = (rawLabel is String ? rawLabel : '$rawLabel').trim();
      if (label.isEmpty) {
        invalid.add('第${i + 1}条缺 label');
        continue;
      }
      final v = parseChartValue(e['value']);
      if (v == null) {
        invalid.add('第${i + 1}条「$label」的 value 非数字');
        continue;
      }
      // v3 报告 §二-5：可选 x（scatter 横轴；bar/line/pie 忽略该键零影响）。
      final rawX = e['x'];
      final double? px;
      if (rawX == null) {
        px = null;
      } else {
        final parsedX = parseChartValue(rawX);
        if (parsedX == null) {
          invalid.add('第${i + 1}条「$label」的 x 非数字');
          continue;
        }
        px = parsedX;
      }
      points.add(ChartPoint(label: label, value: v, x: px));
    }
  }

  var kept = points;
  var truncated = 0;
  final cap = maxPoints <= 0 ? kMaxChartPoints : maxPoints;
  if (points.length > cap) {
    truncated = points.length - cap;
    kept = points.sublist(0, cap);
    notes.add('数据点共 ${points.length} 条，超过上限 $cap 条，已截断前 $cap 条');
  }
  if (invalid.isNotEmpty) {
    notes.add('${invalid.length} 条数据点非法，已剔除');
  }
  if (kept.isEmpty) {
    notes.add('没有可绘制的数据点（不生成空图表数据）');
  }

  return ChartSpec(
    type: norm.type,
    title: (title is String ? title : (title == null ? '' : '$title')).trim(),
    points: kept,
    note: notes.isEmpty ? null : notes.join('；'),
    invalidPoints: invalid,
    unit: unit is String && unit.trim().isNotEmpty ? unit.trim() : null,
    xLog: parsedXLog,
    yLog: parsedYLog,
    seriesNames: seriesNames,
    truncated: truncated,
  );
}

/// 结构化参数错误（参数形态误用，无法产出任何图表数据）。
class ChartSpecError implements Exception {
  ChartSpecError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 工具参数入口：缺参/形态错误返回错误文本（以「错误：」开头，供分派层判失败），
/// 其余一律返回图表卡片（含非法点如实标注）。
///
/// 返回 record：`error` 非空表示拒绝，`spec` 非空表示成功。
({ChartSpec? spec, String? error}) chartDisplayFromArgs(
    Map<String, dynamic> args) {
  final rawType = args['type'];
  final typeText = rawType is String ? rawType.trim() : '';
  if (typeText.isEmpty) {
    return (
      spec: null,
      error: '错误：缺少参数「type」（${kChartTypes.join(' / ')}）',
    );
  }
  final data = args['data'];
  final series = args['series'];
  if (data == null && !(series is List && series.isNotEmpty)) {
    return (
      spec: null,
      error: '错误：缺少参数「data」（数据点对象数组 [{label, value}]，'
          '或提供 series 多系列数组）',
    );
  }
  final title = args['title'];
  if (title != null && title is! String) {
    return (
      spec: null,
      error: '错误：参数「title」必须是字符串，实际为 ${title.runtimeType}',
    );
  }
  try {
    return (
      spec: buildChartSpec(
        type: typeText,
        title: title,
        data: data,
        unit: args['unit'],
        xLog: args['x_log'],
        yLog: args['y_log'],
        series: args['series'],
      ),
      error: null,
    );
  } on ChartSpecError catch (e) {
    return (spec: null, error: '错误：${e.message}');
  }
}

/// 卡片 JSON 载荷（键顺序稳定，便于对比与测试）。
Map<String, dynamic> chartSpecToJson(ChartSpec spec) => <String, dynamic>{
      'type': spec.type,
      'title': spec.title,
      'data': spec.points.map((p) => p.toJson()).toList(),
      if (spec.points.isNotEmpty) 'total': spec.points.length,
      if (spec.unit != null) 'unit': spec.unit,
      if (spec.xLog != null) 'x_log': spec.xLog,
      if (spec.yLog != null) 'y_log': spec.yLog,
      if (spec.seriesNames.isNotEmpty)
        'series_names': List<String>.from(spec.seriesNames),
      if (spec.note != null) 'note': spec.note,
      if (spec.invalidPoints.isNotEmpty)
        'invalid_points': List<String>.from(spec.invalidPoints),
    };

/// 渲染为前端可识别的 ```chart fenced 块（前端 chart_view.dart 的唯一输入）。
String chartFence(ChartSpec spec) =>
    '```chart\n${jsonEncode(chartSpecToJson(spec))}\n```';

/// 给模型看的单行摘要（人类可读，与 fenced 卡片并存时便于模型自查）。
String chartSummary(ChartSpec spec) {
  final kind = switch (spec.type) {
    'pie' => '饼图',
    'line' => '折线图',
    'scatter' => '散点图',
    _ => '柱状图',
  };
  final title = spec.title.isEmpty ? '（无标题）' : spec.title;
  if (spec.points.isEmpty) {
    return '$kind「$title」：无数据点（未绘制）。';
  }
  final maxP = spec.maxPoint!;
  final minP = spec.minPoint!;
  final unit = spec.unit ?? '';
  final num = _fmt(spec.sum);
  return '$kind「$title」：${spec.points.length} 个数据点，'
      '合计 $num$unit，最大 ${maxP.label}(${_fmt(maxP.value)}$unit)，'
      '最小 ${minP.label}(${_fmt(minP.value)}$unit)。';
}

/// 数值格式化：整数不带小数位，小数去掉尾随零（最多两位），与前端 chart_view
/// 的 `_fmtNumber` 保持同一展示规则。
String _fmt(double v) {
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

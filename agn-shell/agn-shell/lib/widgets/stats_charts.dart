// v3 报告 §二-6（第五十九批）：统计页增强——时间筛选 / 趋势图 /
// 日用量热力图 / 分模型对比。
//
// 设计（与 chart_view.dart 同风格）：
//   * 纯 Dart 解析 + CustomPainter 自绘，不引入 fl_chart；
//   * 数据源 getStats() 的 usage_log：{t: 'YYYY-MM-DD HH:mm', p, c, m?}；
//   * 全部组件零网络零平台依赖，纯静态构造（widget 测试可直挂）；
//   * 不伪造：无记录的日子热力图留白、无模型的流水不进分模型对比。
library;

import 'dart:convert';

import 'package:flutter/material.dart';

/// usage_log 单条的解析投影。
class UsageEntry {
  const UsageEntry({required this.day, required this.prompt, required this.completion, this.model, this.provider});
  /// 天字符串 YYYY-MM-DD（截断解析，容错 T/空格分隔符）。
  final String day;
  final int prompt;
  final int completion;
  /// 模型名（null / 空串 = 未知，不进分模型对比）。
  final String? model;
  /// 提供商名（v3 不完整#13 第六十九批：usage_log 新增 v 键；
  /// null / 空串 = 旧数据或未识别，不进分 provider 对比）。
  final String? provider;
  int get tokens => prompt + completion;
}
/// 解析 usage_log（getStats()['usage_log']）为条目列表。
///
/// 非对象 / 缺时间 / tokens 缺失的条目如实跳过（不伪造）。
List<UsageEntry> parseUsageLog(List<dynamic> log) {
  final out = <UsageEntry>[];
  for (final e in log) {
    if (e is! Map) continue;
    final rawT = (e['t'] ?? '').toString().replaceAll('T', ' ');
    if (rawT.length < 10) continue;
    final day = rawT.substring(0, 10);
    if (DateTime.tryParse(day) == null) continue;
    final p = (e['p'] as num?)?.toInt() ?? 0;
    final c = (e['c'] as num?)?.toInt() ?? 0;
    final m = e['m'];
    final v = e['v'];
    out.add(UsageEntry(
      day: day,
      prompt: p,
      completion: c,
      model: m is String && m.trim().isNotEmpty ? m.trim() : null,
      provider: v is String && v.trim().isNotEmpty ? v.trim() : null,
    ));
  }
  return out;
}
/// v3 报告不完整#13（第六十九批）：分 provider 合计（对比视图数据源）。
///
/// 与 perModelTotals 同模式：无 provider 的条目如实排除（旧数据不伪造）。
Map<String, int> perProviderTotals(List<UsageEntry> entries) {
  final out = <String, int>{};
  for (final e in entries) {
    final p = e.provider;
    if (p == null) continue;
    out[p] = (out[p] ?? 0) + e.tokens;
  }
  return out;
}

/// 时间筛选档位（v3 报告：今天 / 本周 / 本月；all = 累计）。
enum UsageWindow { all, today, weekly, monthly }

/// 今天 / 本周（近 7 天）/ 本月（自然月）窗口判定。
///
/// 本周按「近 7 天滚动窗」（与既有 daily/weekly 粒度语义一致，不引入
/// 周一起点争议）；本月按自然月（1 号起）。
bool inWindow(String day, UsageWindow w) {
  if (w == UsageWindow.all) return true;
  final d = DateTime.tryParse(day);
  if (d == null) return false;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  switch (w) {
    case UsageWindow.today:
      return d == today;
    case UsageWindow.weekly:
      final weekAgo = today.subtract(const Duration(days: 6));
      return !d.isBefore(weekAgo) && !d.isAfter(today);
    case UsageWindow.monthly:
      final monthStart = DateTime(now.year, now.month, 1);
      return !d.isBefore(monthStart) && !d.isAfter(today);
    case UsageWindow.all:
      return true;
  }
}

/// 构造 ```chart JSON：窗口内按日合计 tokens 的趋势图（bar）。
///
/// 窗口内无记录 → 返回 null（调用方如实不渲染）。
String? buildTrendChartJson(List<UsageEntry> entries, UsageWindow w) {
  final byDay = <String, int>{};
  for (final e in entries) {
    if (!inWindow(e.day, w)) continue;
    byDay[e.day] = (byDay[e.day] ?? 0) + e.tokens;
  }
  if (byDay.isEmpty) return null;
  final days = byDay.keys.toList()..sort();
  // 最多 31 天（本月上限），超出（异常长窗）截首保留近期。
  final kept = days.length > 31 ? days.sublist(days.length - 31) : days;
  return jsonEncode(<String, dynamic>{
    'type': 'bar',
    'title': '',
    'data': <Map<String, dynamic>>[
      for (final d in kept)
        <String, dynamic>{'label': d.substring(5), 'value': byDay[d]},
    ],
  });
}

/// 构造 ```chart JSON：窗口内分模型 tokens 对比（bar，Top 8）。
///
/// 无模型名的流水归「未知」如实展示（不丢弃）；窗口内无记录 → null。
String? buildModelChartJson(List<UsageEntry> entries, UsageWindow w) {
  final byModel = <String, int>{};
  for (final e in entries) {
    if (!inWindow(e.day, w)) continue;
    final name = e.model ?? '(未知)';
    byModel[name] = (byModel[name] ?? 0) + e.tokens;
  }
  if (byModel.isEmpty) return null;
  final sorted = byModel.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final top = sorted.length > 8 ? sorted.sublist(0, 8) : sorted;
  return jsonEncode(<String, dynamic>{
    'type': 'bar',
    'title': '',
    'data': <Map<String, dynamic>>[
      for (final m in top)
        <String, dynamic>{'label': m.key, 'value': m.value},
    ],
  });
}

/// v3 报告不完整#13（第六十九批）：构造 ```chart JSON：窗口内分 provider
/// tokens 对比（bar，Top 8）。
///
/// 与分模型对比同模式（RikkaHub 分 provider 消费对比视图对齐）；
/// 无 provider 的流水（旧数据）归「未知」如实展示（不丢弃）；
/// 窗口内无记录 → null。
String? buildProviderChartJson(List<UsageEntry> entries, UsageWindow w) {
  final byProv = <String, int>{};
  for (final e in entries) {
    if (!inWindow(e.day, w)) continue;
    final name = e.provider ?? '(未知)';
    byProv[name] = (byProv[name] ?? 0) + e.tokens;
  }
  if (byProv.isEmpty) return null;
  final sorted = byProv.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final top = sorted.length > 8 ? sorted.sublist(0, 8) : sorted;
  return jsonEncode(<String, dynamic>{
    'type': 'bar',
    'title': '',
    'data': <Map<String, dynamic>>[
      for (final p in top)
        <String, dynamic>{'label': p.key, 'value': p.value},
    ],
  });
}

/// 近 N 天日用量序列（热力图数据源；默认 14 天）。
///
/// 返回 [(日期, tokens, 有记录)]，按日期升序；今天排最后。
List<(DateTime, int, bool)> heatmapDays(List<UsageEntry> entries, {int days = 14}) {
  final byDay = <String, int>{};
  var seen = <String>{};
  for (final e in entries) {
    byDay[e.day] = (byDay[e.day] ?? 0) + e.tokens;
    seen.add(e.day);
  }
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final out = <(DateTime, int, bool)>[];
  for (var i = days - 1; i >= 0; i--) {
    final d = today.subtract(Duration(days: i));
    final key =
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    out.add((d, byDay[key] ?? 0, seen.contains(key)));
  }
  return out;
}

/// 近 N 天日用量热力图（CustomPainter 自绘）。
///
/// - 有记录的日子：色深按 tokens / 最大值 归一（5 档色阶，GitHub 风格）；
/// - 无记录的日子：留白（不画格子，如实呈现「没用」）；
/// - 网格下方按需绘制日期（首/中/尾），字号 9。
class UsageHeatmap extends StatelessWidget {
  const UsageHeatmap({super.key, required this.entries, this.days = 14, this.height = 120});
  final List<UsageEntry> entries;
  final int days;
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: height,
      child: CustomPaint(
        painter: _UsageHeatmapPainter(entries: entries, days: days),
      ),
    );
  }
}

class _UsageHeatmapPainter extends CustomPainter {
  _UsageHeatmapPainter({required this.entries, required this.days});
  final List<UsageEntry> entries;
  final int days;

  static const List<Color> _levels = <Color>[
    Color(0xFF161B22),
    Color(0xFF0E4429),
    Color(0xFF006D32),
    Color(0xFF26A641),
    Color(0xFF39D353),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final hs = heatmapDays(entries, days: days);
    if (hs.isEmpty) return;
    const labelZone = 14.0;
    final w = size.width;
    final h = size.height - labelZone;
    if (w <= 0 || h <= 0) return;
    final cell = w / days;
    var maxT = 0;
    for (final e in hs) {
      if (e.$2 > maxT) maxT = e.$2;
    }
    for (var i = 0; i < hs.length; i++) {
      final (d, tokens, has) = hs[i];
      final left = i * cell;
      const top = 0.0;
      if (!has) continue; // 无记录留白
      // 色阶：0 → level 0；>0 按 log 归一（大值不挤死低值）。
      var level = 0;
      if (maxT > 0 && tokens > 0) {
        final ratio = tokens / maxT;
        level = ratio > 0.75
            ? 4
            : ratio > 0.5
                ? 3
                : ratio > 0.25
                    ? 2
                    : 1;
      }
      final rect = Rect.fromLTWH(left + 1, top + 2, cell - 2, h - 4);
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(3));
      canvas.drawRRect(rrect, Paint()..color = _levels[level]);
    }
    // 日期标注：首/中/尾（天数多时中间抽稀）。
    void drawDate(int idx, DateTime d) {
      final s = '${d.month}/${d.day}';
      final tp = TextPainter(
        text: TextSpan(
            text: s, style: const TextStyle(fontSize: 9, color: Color(0xFF6B7280))),
        textDirection: TextDirection.ltr,
      )..layout();
      var x = idx * cell + cell / 2 - tp.width / 2;
      if (x < 0) x = 0;
      if (x + tp.width > w) x = w - tp.width;
      tp.paint(canvas, Offset(x, h + 2));
    }

    drawDate(0, hs.first.$1);
    drawDate(hs.length - 1, hs.last.$1);
    if (days >= 10) {
      drawDate(days ~/ 2, hs[days ~/ 2].$1);
    }
  }

  @override
  bool shouldRepaint(covariant _UsageHeatmapPainter old) =>
      old.entries != entries || old.days != days;
}

/// 窗口内汇总（数值卡片用）。
({int prompt, int completion, int requests}) windowedTotals(
    List<UsageEntry> entries, UsageWindow w) {
  var p = 0, c = 0, n = 0;
  for (final e in entries) {
    if (!inWindow(e.day, w)) continue;
    p += e.prompt;
    c += e.completion;
    n++;
  }
  return (prompt: p, completion: c, requests: n);
}

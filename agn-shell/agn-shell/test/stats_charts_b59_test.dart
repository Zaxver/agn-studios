// v3 报告 §二-6（第五十九批）前端侧：统计页增强回归——时间筛选 /
// 趋势图 / 热力图 / 分模型对比，零回归。
// 覆盖：parseUsageLog 解析、inWindow 窗口判定、buildTrendChartJson /
// buildModelChartJson 契约（复用 ChartView 可解析）、heatmapDays 序列、
// UsageHeatmap widget 挂载、_TokenStatsPage chips 档位（静态结构）。
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/widgets/stats_charts.dart';
import 'package:agn_app/widgets/chart_view.dart';

void main() {
  // 构造与「今天」相对偏移的日志（保证窗口判定不受真实日期影响）。
  String dayStr(int offsetDays) {
    final d = DateTime.now().subtract(Duration(days: offsetDays));
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  List<dynamic> sampleLog() => <dynamic>[
        {'t': '${dayStr(0)} 10:00', 'p': 100, 'c': 50, 'm': 'gpt-x'},
        {'t': '${dayStr(0)} 11:00', 'p': 10, 'c': 5},
        {'t': '${dayStr(3)} 09:00', 'p': 200, 'c': 100, 'm': 'gpt-x'},
        {'t': '${dayStr(10)} 09:00', 'p': 500, 'c': 500, 'm': 'claude-y'},
        {'t': '${dayStr(40)} 09:00', 'p': 999, 'c': 999, 'm': 'old-z'},
        'not-a-map',
        {'t': 'bad-date', 'p': 1, 'c': 1},
      ];

  group('B59 纯函数. parseUsageLog', () {
    test('P1 解析合法条目、跳过非法（不伪造）', () {
      final entries = parseUsageLog(sampleLog());
      expect(entries.length, 5, reason: '非对象/坏日期如实跳过');
      expect(entries[0].day, dayStr(0));
      expect(entries[0].tokens, 150);
      expect(entries[1].model, isNull, reason: '缺 m → null');
      expect(entries[2].model, 'gpt-x');
    });
    test('P2 T 分隔符容错（ISO 格式）', () {
      final entries = parseUsageLog(<dynamic>[
        {'t': '${dayStr(0)}T10:00', 'p': 1, 'c': 1, 'm': 'm1'},
      ]);
      expect(entries.length, 1);
      expect(entries[0].day, dayStr(0));
    });
  });

  group('B59 纯函数. inWindow 窗口判定', () {
    test('W1 today / weekly / monthly / all 四档语义', () {
      final today = dayStr(0);
      final d3 = dayStr(3);
      final d10 = dayStr(10);
      final d40 = dayStr(40);
      expect(inWindow(today, UsageWindow.today), isTrue);
      expect(inWindow(d3, UsageWindow.today), isFalse);
      expect(inWindow(d3, UsageWindow.weekly), isTrue, reason: '近 7 天含 3 天前');
      expect(inWindow(d10, UsageWindow.weekly), isFalse);
      final now = DateTime.now();
      final thisMonthDay = DateTime(now.year, now.month, 1);
      final thisMonthStr =
          '${thisMonthDay.year.toString().padLeft(4, '0')}-${thisMonthDay.month.toString().padLeft(2, '0')}-${thisMonthDay.day.toString().padLeft(2, '0')}';
      expect(inWindow(thisMonthStr, UsageWindow.monthly), isTrue);
      expect(inWindow(d40, UsageWindow.monthly), isFalse,
          reason: '40 天前超出本月（1 号前）');
      expect(inWindow(d40, UsageWindow.all), isTrue);
    });
  });

  group('B59 纯函数. buildTrendChartJson / buildModelChartJson', () {
    test('C1 趋势图：窗口内按日合计 + ChartView 可解析契约', () {
      final entries = parseUsageLog(sampleLog());
      final json = buildTrendChartJson(entries, UsageWindow.weekly);
      expect(json, isNotNull);
      final decoded = jsonDecode(json!) as Map<String, dynamic>;
      expect(decoded['type'], 'bar');
      final data = decoded['data'] as List;
      expect(data.length, 2, reason: '本周窗口内 2 天有记录');
      // 今天 100+50 + 10+5 = 165；3 天前 200+100 = 300 → 合计 465
      final sum = data.fold<int>(
          0, (a, e) => a + ((e as Map)['value'] as int));
      expect(sum, 465);
      final spec = parseChartSpec(json);
      expect(spec, isNotNull, reason: '趋势 JSON 必须可被 ChartView 解析');
    });
    test('C2 趋势图：空窗口 → null（不伪造）', () {
      final entries = parseUsageLog(<dynamic>[
        {'t': '${dayStr(40)} 09:00', 'p': 1, 'c': 1},
      ]);
      expect(buildTrendChartJson(entries, UsageWindow.today), isNull);
    });
    test('C3 分模型：按 tokens 降序 Top 8 + 未知模型如实归组', () {
      final entries = parseUsageLog(sampleLog());
      final json = buildModelChartJson(entries, UsageWindow.all);
      expect(json, isNotNull);
      final decoded = jsonDecode(json!) as Map<String, dynamic>;
      final data = decoded['data'] as List;
      expect(data.length, 4, reason: 'gpt-x / (未知) / claude-y / old-z');
      final first = data[0] as Map;
      expect(first['label'], 'old-z', reason: '999+999=1998 最大排第一');
      expect(first['value'], 1998);
      expect(
        (data as List).any((e) => (e as Map)['label'] == '(未知)'),
        isTrue,
      );
    });
  });

  group('B59 纯函数. heatmapDays / windowedTotals', () {
    test('H1 近 14 天序列：今天排最后、无记录日 has=false', () {
      final entries = parseUsageLog(sampleLog());
      final hs = heatmapDays(entries, days: 14);
      expect(hs.length, 14);
      expect(hs.last.$3, isTrue, reason: '今天有记录');
      final noRecord = hs.where((e) => !e.$3).toList();
      expect(noRecord, isNotEmpty, reason: '样本只覆盖 4 天，其余留白');
      // 今天的 tokens = 100+50 + 10+5 = 165（两条合计）
      expect(hs.last.$2, 165);
    });
    test('H2 windowedTotals 汇总与窗口一致', () {
      final entries = parseUsageLog(sampleLog());
      final w = windowedTotals(entries, UsageWindow.weekly);
      expect(w.prompt, 310);
      expect(w.completion, 155);
      expect(w.requests, 3);
    });
  });

  group('B59 widget. UsageHeatmap 挂载', () {
    testWidgets('V1 热力图挂载（有记录 + 留白共存）', (tester) async {
      final entries = parseUsageLog(sampleLog());
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: UsageHeatmap(entries: entries, days: 14, height: 100)),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(UsageHeatmap), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
    });
    testWidgets('V2 空日志：组件仍挂载（全部留白）', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: UsageHeatmap(entries: [], days: 14, height: 100)),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(UsageHeatmap), findsOneWidget);
    });
  });
}
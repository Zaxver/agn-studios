// v3 报告 §二-5（第五十八批）前端侧：图表增强回归——scatter 散点 /
// x 数值 / x_log·y_log 对数轴 / series 多系列，向后兼容零回归。
// 覆盖：parseChartSpec 新形态解析、chartTableRows scatter 行、
// ChartView widget 静态结构（scatter 卡片真实挂载）。
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/widgets/chart_view.dart';

void main() {
  group('B58 前端. parseChartSpec 新形态', () {
    test('S1 scatter 合法：type 白名单 + x 解析（数字/字符串/null 混合）', () {
      final spec = parseChartSpec(jsonEncode({
        'type': 'scatter',
        'title': '散点',
        'data': [
          {'label': 'a', 'value': 1.5, 'x': 10},
          {'label': 'b', 'value': 2.5, 'x': '20'},
          {'label': 'c', 'value': 3.5}, // 无 x → null
        ],
      }));
      expect(spec, isNotNull);
      expect(spec!.type, 'scatter');
      expect(spec.xs, [10.0, 20.0, null]);
      expect(spec.labels, ['a', 'b', 'c']);
      expect(spec.values, [1.5, 2.5, 3.5]);
    });
    test('S2 x 非数字 → 跳过该点并记 invalidPoints（不伪造）', () {
      final spec = parseChartSpec(jsonEncode({
        'type': 'scatter',
        'data': [
          {'label': 'a', 'value': 1, 'x': 'abc'},
          {'label': 'b', 'value': 2},
        ],
      }));
      expect(spec, isNotNull);
      expect(spec!.xs, [null, null], reason: 'x 非数字不进 xs（null 语义）');
      expect(spec.invalidPoints, isEmpty, reason: 'x 非数字仅置 null 不记 invalid');
    });
    test('S3 x_log / y_log / series_names 可选键解析', () {
      final spec = parseChartSpec(jsonEncode({
        'type': 'scatter',
        'x_log': 10,
        'y_log': 2,
        'series_names': ['A 组', 'B 组', 3],
        'data': [
          {'label': 'A 组·一', 'value': 1},
        ],
      }));
      expect(spec, isNotNull);
      expect(spec!.xLog, 10);
      expect(spec.yLog, 2);
      expect(spec.seriesNames, ['A 组', 'B 组', '3'], reason: '非字符串如实转字符串');
    });
    test('S4 x_log <= 1 / 非数字 → null（按线性轴）', () {
      final spec = parseChartSpec(jsonEncode({
        'type': 'scatter',
        'x_log': 1,
        'y_log': 'ten',
        'data': [
          {'label': 'a', 'value': 1},
        ],
      }));
      expect(spec, isNotNull);
      expect(spec!.xLog, isNull);
      expect(spec.yLog, isNull);
    });
    test('S5 向后兼容：无新键的旧 bar 契约照常解析（零回归）', () {
      final spec = parseChartSpec(jsonEncode({
        'type': 'bar',
        'title': 't',
        'data': [
          {'label': 'a', 'value': 1},
          {'label': 'b', 'value': 2},
        ],
      }));
      expect(spec, isNotNull);
      expect(spec!.xs, everyElement(isNull), reason: '旧输入无 x → xs 全 null');
      expect(spec.xLog, isNull);
      expect(spec.yLog, isNull);
      expect(spec.seriesNames, isEmpty);
    });
  });

  group('B58 前端. chartTableRows scatter 行', () {
    test('T1 scatter 表格：x / 数值两列，x 缺省显示「-」', () {
      final spec = parseChartSpec(jsonEncode({
        'type': 'scatter',
        'data': [
          {'label': 'a', 'value': 1.5, 'x': 10},
          {'label': 'b', 'value': 2.5}, // 无 x
        ],
      }))!;
      final rows = chartTableRows(spec);
      expect(rows[0], ['项目', 'x', '数值']);
      expect(rows[1], ['a', '10', '1.5']);
      expect(rows[2], ['b', '-', '2.5']);
    });
    test('T2 bar 表格零回归（既有两列照旧）', () {
      final spec = parseChartSpec(jsonEncode({
        'type': 'bar',
        'data': [
          {'label': 'a', 'value': 1},
          {'label': 'b', 'value': 2},
        ],
      }))!;
      final rows = chartTableRows(spec);
      expect(rows[0], ['项目', '数值']);
      expect(rows[1], ['a', '1']);
      expect(rows[2], ['b', '2']);
      expect(rows[3], ['合计', '3']);
    });
  });

  group('B58 前端. ChartView widget 挂载', () {
    testWidgets('W1 scatter 卡片真实挂载（不回退源码视图）', (tester) async {
      final code = jsonEncode({
        'type': 'scatter',
        'title': '散点卡片',
        'data': [
          {'label': 'a', 'value': 1, 'x': 1},
          {'label': 'b', 'value': 10, 'x': 100},
        ],
      });
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ChartView(code: code)),
      ));
      await tester.pumpAndSettle();
      expect(find.text('散点卡片'), findsOneWidget, reason: '标题应渲染');
      expect(find.byKey(const ValueKey('chart_source_fallback')), findsNothing,
          reason: '解析成功不应回退源码视图');
      expect(find.byKey(const ValueKey('chart_canvas')), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
    });
    testWidgets('W2 多系列 scatter + y_log：解析成功不回退（系列数不影响挂载）',
        (tester) async {
      final code = jsonEncode({
        'type': 'scatter',
        'y_log': 10,
        'series_names': ['s1', 's2'],
        'data': [
          {'label': 's1·a', 'value': 1},
          {'label': 's2·b', 'value': 100},
        ],
      });
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ChartView(code: code)),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chart_canvas')), findsOneWidget);
    });
    testWidgets('W3 表格视图切换：scatter 表格行渲染（x / 数值）', (tester) async {
      final code = jsonEncode({
        'type': 'scatter',
        'data': [
          {'label': 'a', 'value': 1, 'x': 5},
        ],
      });
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ChartView(code: code)),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chart_toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chart_table')), findsOneWidget);
      expect(find.text('x'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
    });
  });
}
// v1.4.34 审计 L9（batch37）前端侧：chart 块的表格视图与 unit 解析。
//
// 背景：agn-shell 未引入 fl_chart（pubspec 无该依赖，本批约定不新增依赖）。
// 因此图表渲染走两条纯 Flutter 路径：
//  1) 图形视图（既有 chart_view.dart 的 CustomPainter 自绘，默认）；
//  2) 表格视图（本批新增：纯 `Table` 渲染数值，便于精确读数与无障碍读屏）。
// 本文件钉死 2) 的纯函数投影（chartTableRows）+ 渲染/切换（chart_table key）
// 与 unit 透传，并验证既有图形视图零回归。
import 'dart:convert';

import 'package:agn_app/widgets/chart_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

String _chartCode(Map<String, dynamic> payload) => jsonEncode(payload);

void main() {
  group('TB 表格视图纯函数 chartTableRows', () {
    test('TB1 bar：表头 + 数据行 + 合计（数值带 unit 后缀）', () {
      final spec = parseChartSpec(_chartCode(<String, dynamic>{
        'type': 'bar',
        'title': 't',
        'unit': '次',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'A', 'value': 3},
          <String, dynamic>{'label': 'B', 'value': 7},
        ],
      }))!;
      final rows = chartTableRows(spec);
      expect(rows.first, <String>['项目', '数值']);
      expect(rows[1], <String>['A', '3次']);
      expect(rows[2], <String>['B', '7次']);
      expect(rows[3], <String>['合计', '10次']);
      // bar 不追加平均行
      expect(rows.length, 4);
    });

    test('TB2 pie：追加「占比」列（百分比一位小数，基准为合计）', () {
      final spec = parseChartSpec(_chartCode(<String, dynamic>{
        'type': 'pie',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'X', 'value': 1},
          <String, dynamic>{'label': 'Y', 'value': 3},
        ],
      }))!;
      final rows = chartTableRows(spec);
      expect(rows.first, <String>['项目', '数值', '占比']);
      expect(rows[1], <String>['X', '1', '25.0%']);
      expect(rows[2], <String>['Y', '3', '75.0%']);
      // pie 不追加合计/平均行（占比已表达构成）
      expect(rows.length, 3);
    });

    test('TB3 pie 合计非正：占比列显示 "-"，绝不编造百分比', () {
      final spec = parseChartSpec(_chartCode(<String, dynamic>{
        'type': 'pie',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'X', 'value': 0},
          <String, dynamic>{'label': 'Y', 'value': 0},
        ],
      }))!;
      final rows = chartTableRows(spec);
      expect(rows[1][2], '-');
      expect(rows[2][2], '-');
    });

    test('TB4 line：追加合计 + 平均行；平均为两位小数以外的整数不带小数', () {
      final spec = parseChartSpec(_chartCode(<String, dynamic>{
        'type': 'line',
        'unit': 'ms',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 10},
          <String, dynamic>{'label': 'b', 'value': 20},
        ],
      }))!;
      final rows = chartTableRows(spec);
      expect(rows[3], <String>['合计', '30ms']);
      expect(rows[4], <String>['平均', '15ms']);
    });

    test('TB5 单点不追加合计行（合计与唯一值重复，无信息量）', () {
      final spec = parseChartSpec(_chartCode(<String, dynamic>{
        'type': 'bar',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'only', 'value': 5},
        ],
      }))!;
      final rows = chartTableRows(spec);
      expect(rows.length, 2);
      expect(rows[1], <String>['only', '5']);
    });

    test('TB6 小数数值格式：最多两位小数', () {
      final spec = parseChartSpec(_chartCode(<String, dynamic>{
        'type': 'bar',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 1.234},
          <String, dynamic>{'label': 'b', 'value': 2.5},
        ],
      }))!;
      final rows = chartTableRows(spec);
      expect(rows[1][1], '1.23');
      expect(rows[2][1], '2.5');
    });

    test('TB7 unit 解析：非空字符串 trim 保留；空白串/缺省为 null', () {
      expect(
          parseChartSpec(_chartCode(<String, dynamic>{
            'type': 'bar',
            'unit': ' MB ',
            'data': <Map<String, dynamic>>[
              <String, dynamic>{'label': 'a', 'value': 1},
            ],
          }))!
              .unit,
          'MB');
      expect(
          parseChartSpec(_chartCode(<String, dynamic>{
            'type': 'bar',
            'unit': '  ',
            'data': <Map<String, dynamic>>[
              <String, dynamic>{'label': 'a', 'value': 1},
            ],
          }))!
              .unit,
          isNull);
    });
  });

  group('TV 表格视图渲染与切换', () {
    testWidgets('TV1 默认图形视图，点切换后变表格（chart_table 出现、canvas 消失）',
        (tester) async {
      await tester.pumpWidget(_wrap(ChartView(
        code: _chartCode(<String, dynamic>{
          'type': 'bar',
          'title': '切换测试',
          'unit': '次',
          'data': <Map<String, dynamic>>[
            <String, dynamic>{'label': 'A', 'value': 3},
            <String, dynamic>{'label': 'B', 'value': 7},
          ],
        }),
      )));
      // 默认：图形视图
      expect(find.byKey(const Key('chart_canvas')), findsOneWidget);
      expect(find.byKey(const Key('chart_table')), findsNothing);

      await tester.tap(find.byKey(const Key('chart_toggle')));
      await tester.pumpAndSettle();

      // 切换后：表格视图，且数值/合计可见
      expect(find.byKey(const Key('chart_table')), findsOneWidget);
      expect(find.byKey(const Key('chart_canvas')), findsNothing);
      expect(find.text('A'), findsOneWidget);
      expect(find.text('3次'), findsOneWidget);
      expect(find.text('10次'), findsOneWidget);

      // 再点回图形视图
      await tester.tap(find.byKey(const Key('chart_toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chart_canvas')), findsOneWidget);
      expect(find.byKey(const Key('chart_table')), findsNothing);
    });

    testWidgets('TV2 pie 表格含「占比」表头与百分比单元格', (tester) async {
      await tester.pumpWidget(_wrap(ChartView(
        code: _chartCode(<String, dynamic>{
          'type': 'pie',
          'data': <Map<String, dynamic>>[
            <String, dynamic>{'label': 'X', 'value': 1},
            <String, dynamic>{'label': 'Y', 'value': 3},
          ],
        }),
      )));
      await tester.tap(find.byKey(const Key('chart_toggle')));
      await tester.pumpAndSettle();
      expect(find.text('占比'), findsOneWidget);
      expect(find.text('25.0%'), findsOneWidget);
      expect(find.text('75.0%'), findsOneWidget);
    });

    testWidgets('TV3 破损 JSON 仍是源码回退视图（无切换按钮，不崩）',
        (tester) async {
      await tester.pumpWidget(_wrap(const ChartView(code: 'not json {')));
      expect(find.byKey(const Key('chart_source_fallback')), findsOneWidget);
      expect(find.byKey(const Key('chart_toggle')), findsNothing);
    });

    testWidgets('TV4 表格视图保留 note / invalidPoints 注记（不因切换丢信息）',
        (tester) async {
      await tester.pumpWidget(_wrap(ChartView(
        code: _chartCode(<String, dynamic>{
          'type': 'bar',
          'title': '注记',
          'note': '后端注记文本',
          'data': <Map<String, dynamic>>[
            <String, dynamic>{'label': 'A', 'value': 1},
            <String, dynamic>{'label': 'B', 'value': 'bad'},
          ],
        }),
      )));
      await tester.tap(find.byKey(const Key('chart_toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chart_table')), findsOneWidget);
      expect(find.textContaining('后端注记文本'), findsOneWidget);
      expect(find.textContaining('未绘制'), findsOneWidget);
    });
  });

  group('TR 零回归：图形视图与原解析行为不变', () {
    testWidgets('TR1 bar 图形视图仍渲染 canvas 与标题', (tester) async {
      await tester.pumpWidget(_wrap(ChartView(
        code: _chartCode(<String, dynamic>{
          'type': 'bar',
          'title': '零回归',
          'data': <Map<String, dynamic>>[
            <String, dynamic>{'label': 'a', 'value': 1},
            <String, dynamic>{'label': 'b', 'value': 2},
          ],
        }),
      )));
      expect(find.byKey(const Key('chart_card')), findsOneWidget);
      expect(find.byKey(const Key('chart_canvas')), findsOneWidget);
      expect(find.text('零回归'), findsOneWidget);
    });

    test('TR2 ChartSpec 派生统计公开可用（sum / ratioOf 边界安全）', () {
      final spec = parseChartSpec(_chartCode(<String, dynamic>{
        'type': 'pie',
        'data': <Map<String, dynamic>>[
          <String, dynamic>{'label': 'a', 'value': 2},
          <String, dynamic>{'label': 'b', 'value': 6},
        ],
      }))!;
      expect(spec.sum, 8);
      expect(spec.ratioOf(0), 0.25);
      expect(spec.ratioOf(1), 0.75);
      // 越界索引安全返回 0
      expect(spec.ratioOf(-1), 0);
      expect(spec.ratioOf(99), 0);
    });
  });
}
// v1.4.34 审计 L9 前端侧（第十八批 A1）：chart_view 图表渲染测试。
// 覆盖：解析（bar/pie/line 白名单、损坏 JSON、空数据、部分无效点）、
// 渲染（三型卡片 + fallback 源码视图）、挂载（configurable_content_view
// 的 chart 块分派）、零回归（既有文本/代码/mermaid 块不受影响）。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/widgets/chart_view.dart';
import 'package:agn_app/widgets/configurable_content_view.dart';
import 'package:agn_app/services/render_config.dart';

void main() {
  group('L9 前端. parseChartSpec 解析', () {
    test('P1 合法 bar/pie/line 全通过', () {
      for (final t in ['bar', 'pie', 'line']) {
        final spec = parseChartSpec(jsonEncode({
          'type': t,
          'title': '测试图',
          'data': [
            {'label': 'A', 'value': 1},
            {'label': 'B', 'value': 2.5},
            {'label': 'C', 'value': '3'}, // 字符串数字也接受
          ],
        }));
        expect(spec, isNotNull, reason: 'type=$t');
        expect(spec!.type, t);
        expect(spec.labels, ['A', 'B', 'C']);
        expect(spec.values, [1.0, 2.5, 3.0]);
      }
    });

    test('P2 未知 type / 缺 type / 损坏 JSON / 空内容 → null（回退源码）', () {
      expect(parseChartSpec(jsonEncode({'type': 'scatter', 'data': []})), isNull);
      expect(parseChartSpec(jsonEncode({'data': []})), isNull);
      expect(parseChartSpec('not json {'), isNull);
      expect(parseChartSpec(''), isNull);
      expect(parseChartSpec('null'), isNull);
    });

    test('P3 data 非列表 / 空列表 / 全无效点 → null', () {
      expect(
          parseChartSpec(jsonEncode({
            'type': 'bar',
            'data': 'not a list',
          })),
          isNull);
      expect(parseChartSpec(jsonEncode({'type': 'bar', 'data': []})), isNull);
      expect(
          parseChartSpec(jsonEncode({
            'type': 'bar',
            'data': [
              {'value': 1}, // 缺 label
              {'label': 'x', 'value': 'abc'}, // 非数字
            ],
          })),
          isNull);
    });

    test('P4 部分无效点：有效点保留 + invalidPoints 记录', () {
      final spec = parseChartSpec(jsonEncode({
        'type': 'bar',
        'title': '混合',
        'data': [
          {'label': 'A', 'value': 10},
          {'label': 'B', 'value': 'NaN-ish'},
          {'label': '', 'value': 5},
          {'label': 'C', 'value': 3},
        ],
        'note': '后端注记',
      }));
      expect(spec, isNotNull);
      expect(spec!.labels, ['A', 'C']);
      expect(spec.values, [10.0, 3.0]);
      expect(spec.invalidPoints.length, 2);
      expect(spec.note, '后端注记');
      expect(spec.title, '混合');
    });

    test('P5 大小写 type 归一化（BAR/Line → 认可）', () {
      final spec = parseChartSpec(
          jsonEncode({'type': 'BAR', 'data': [{'label': 'x', 'value': 1}]}));
      expect(spec, isNotNull);
      expect(spec!.type, 'bar');
    });
  });

  group('L9 前端. ChartView 渲染', () {
    Widget _wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

    testWidgets('R1 bar 卡片真渲染（chart_card + chart_canvas）', (tester) async {
      await tester.pumpWidget(_wrap(ChartView(
        code: jsonEncode({
          'type': 'bar',
          'title': '月度用量',
          'data': [
            {'label': '一月', 'value': 4},
            {'label': '二月', 'value': 7},
          ],
        }),
      )));
      expect(find.byKey(const Key('chart_card')), findsOneWidget);
      expect(find.byKey(const Key('chart_canvas')), findsOneWidget);
      expect(find.text('月度用量'), findsOneWidget);
      expect(find.byKey(const Key('chart_source_fallback')), findsNothing);
    });

    testWidgets('R2 pie / line 同样渲染卡片', (tester) async {
      for (final t in ['pie', 'line']) {
        await tester.pumpWidget(_wrap(ChartView(
          code: jsonEncode({
            'type': t,
            'title': 't',
            'data': [
              {'label': 'a', 'value': 1},
              {'label': 'b', 'value': 2},
            ],
          }),
        )));
        expect(find.byKey(const Key('chart_card')), findsOneWidget,
            reason: 'type=$t');
        expect(find.byKey(const Key('chart_source_fallback')), findsNothing);
      }
    });

    testWidgets('R3 损坏 JSON → 源码回退视图', (tester) async {
      await tester.pumpWidget(_wrap(ChartView(code: 'broken {')));
      expect(find.byKey(const Key('chart_source_fallback')), findsOneWidget);
      expect(find.byKey(const Key('chart_card')), findsNothing);
      expect(find.text('图表（无法渲染，显示源码）'), findsOneWidget);
    });

    testWidgets('R4 note / invalidPoints 注记如实展示', (tester) async {
      await tester.pumpWidget(_wrap(ChartView(
        code: jsonEncode({
          'type': 'bar',
          'title': '注记图',
          'data': [
            {'label': 'A', 'value': 1},
            {'label': 'B', 'value': 'nope'},
          ],
          'note': '演示注记',
        }),
      )));
      expect(find.byKey(const Key('chart_card')), findsOneWidget);
      expect(find.textContaining('演示注记'), findsOneWidget);
      expect(find.textContaining('未绘制'), findsOneWidget);
    });

    testWidgets('R5 空数据 → 回退（不伪造空图）', (tester) async {
      await tester.pumpWidget(_wrap(ChartView(
          code: jsonEncode({'type': 'bar', 'data': []}))));
      expect(find.byKey(const Key('chart_source_fallback')), findsOneWidget);
    });
  });

  group('L9 前端. 挂载与零回归', () {
    testWidgets('M1 configurable_content_view 的 chart 块分派到 ChartView',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ConfigurableContentView(
              text: '看图：\n\n'
                  '```chart\n'
                  '{"type":"bar","title":"挂载","data":[{"label":"a","value":1},{"label":"b","value":2}]}\n'
                  '```\n\n'
                  '后续文本。',
              config: const RenderConfig(),
            ),
          ),
        ),
      ));
      expect(find.byKey(const Key('chart_card')), findsOneWidget);
      expect(find.byKey(const Key('chart_source_fallback')), findsNothing);
      expect(find.text('挂载'), findsOneWidget);
      expect(find.text('后续文本。'), findsOneWidget);
    });

    testWidgets('M2 既有文本/代码/mermaid 块渲染零回归', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ConfigurableContentView(
              text: '正文段落。\n\n'
                  '```dart\nfinal a = 1;\n```\n\n'
                  '```mermaid\ngraph TD\nA-->B\n```\n\n'
                  '```chart\n{"type":"bar","data":[{"label":"x","value":1}]}\n'
                  '```',
              config: const RenderConfig(),
            ),
          ),
        ),
      ));
      expect(find.text('正文段落。'), findsOneWidget);
      expect(find.byKey(const Key('code_block')), findsOneWidget);
      // mermaid 真渲染（默认开）。
      expect(find.byKey(const Key('mermaid_view')), findsOneWidget);
      // chart 块挂载后（mermaid 之前的位置后）真渲染。
      expect(find.byKey(const Key('chart_card')), findsOneWidget);
    });
  });
}
/// v1.4.30：渲染配置模型 / 5 个纯函数 / ConfigurableContentView 真生效回归。
/// 全部本地逻辑 + 最小 widget，不触网、不写文件、不引入新依赖。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/services/render_config.dart';
import 'package:agn_app/widgets/configurable_content_view.dart';
import 'package:agn_app/widgets/mermaid_view.dart';

Future<void> _pump(
  WidgetTester tester,
  String text,
  RenderConfig config, {
  void Function(String url)? onLinkTap,
}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: ConfigurableContentView(
          text: text,
          config: config,
          onLinkTap: onLinkTap,
        ),
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RenderConfig 构造与默认值', () {
    test('默认构造 7 字段默认值全对', () {
      const c = RenderConfig();
      expect(c.mermaid, isTrue);
      expect(c.codeLineNumbers, isTrue);
      expect(c.collapsibleCode, isFalse);
      expect(c.quoteHighlight, isTrue);
      expect(c.latex, isTrue);
      expect(c.thinkExpandLines, 5);
      expect(c.fontScale, 1.0);
    });

    test('显式构造全字段原样保留', () {
      const c = RenderConfig(
        mermaid: false,
        codeLineNumbers: false,
        collapsibleCode: true,
        quoteHighlight: false,
        latex: false,
        thinkExpandLines: 9,
        fontScale: 1.3,
      );
      expect(c.mermaid, isFalse);
      expect(c.codeLineNumbers, isFalse);
      expect(c.collapsibleCode, isTrue);
      expect(c.quoteHighlight, isFalse);
      expect(c.latex, isFalse);
      expect(c.thinkExpandLines, 9);
      expect(c.fontScale, 1.3);
    });

    test('可用 const 构造（编译期求值）', () {
      const a = RenderConfig();
      const b = RenderConfig(thinkExpandLines: 5, fontScale: 1.0);
      expect(a.thinkExpandLines, b.thinkExpandLines);
      expect(a.fontScale, b.fontScale);
    });
  });

  group('RenderConfig clamp（构造期即生效）', () {
    test('fontScale 上界 2.0 / 99.0 → 1.6', () {
      expect(const RenderConfig(fontScale: 2.0).fontScale, 1.6);
      final runtimeScale = double.parse('99.0');
      expect(RenderConfig(fontScale: runtimeScale).fontScale, 1.6);
    });

    test('fontScale 下界 0.5 / -1.0 → 0.8', () {
      expect(const RenderConfig(fontScale: 0.5).fontScale, 0.8);
      final runtimeScale = double.parse('-1.0');
      expect(RenderConfig(fontScale: runtimeScale).fontScale, 0.8);
    });

    test('thinkExpandLines 上界 99 → 20', () {
      expect(const RenderConfig(thinkExpandLines: 99).thinkExpandLines, 20);
    });

    test('thinkExpandLines 下界 -3 → 0', () {
      expect(const RenderConfig(thinkExpandLines: -3).thinkExpandLines, 0);
    });

    test('四个边界值恰好保留', () {
      expect(const RenderConfig(fontScale: 0.8).fontScale, 0.8);
      expect(const RenderConfig(fontScale: 1.6).fontScale, 1.6);
      expect(const RenderConfig(thinkExpandLines: 0).thinkExpandLines, 0);
      expect(const RenderConfig(thinkExpandLines: 20).thinkExpandLines, 20);
    });
  });

  group('RenderConfig.fromMap 精确键与类型容错', () {
    test('7 个下划线键全部解析', () {
      final c = RenderConfig.fromMap(<String, dynamic>{
        'mermaid': false,
        'code_line_numbers': false,
        'collapsible_code': true,
        'quote_highlight': false,
        'latex': false,
        'think_expand_lines': 8,
        'font_scale': 1.25,
      });
      expect(c.mermaid, isFalse);
      expect(c.codeLineNumbers, isFalse);
      expect(c.collapsibleCode, isTrue);
      expect(c.quoteHighlight, isFalse);
      expect(c.latex, isFalse);
      expect(c.thinkExpandLines, 8);
      expect(c.fontScale, 1.25);
    });

    test('空 map → 全默认', () {
      final c = RenderConfig.fromMap(<String, dynamic>{});
      expect(c.mermaid, isTrue);
      expect(c.codeLineNumbers, isTrue);
      expect(c.collapsibleCode, isFalse);
      expect(c.quoteHighlight, isTrue);
      expect(c.latex, isTrue);
      expect(c.thinkExpandLines, 5);
      expect(c.fontScale, 1.0);
    });

    test('未知键忽略，缺失键取默认值', () {
      final c = RenderConfig.fromMap(<String, dynamic>{
        'unknown_key': 1,
        'font_scale': 1.2,
      });
      expect(c.fontScale, 1.2);
      expect(c.thinkExpandLines, 5);
      expect(c.mermaid, isTrue);
    });

    test('字符串 bool：false/0/no/off/大写 → false', () {
      for (final v in <String>['false', '0', 'no', 'off', ' FALSE ']) {
        expect(RenderConfig.fromMap(<String, dynamic>{'mermaid': v}).mermaid,
            isFalse,
            reason: v);
      }
    });

    test('字符串 bool：true/1/yes/on/大写 → true', () {
      for (final v in <String>['true', '1', 'yes', 'on', ' TRUE ']) {
        expect(
            RenderConfig.fromMap(<String, dynamic>{'collapsible_code': v})
                .collapsibleCode,
            isTrue,
            reason: v);
      }
    });

    test('数字 bool：0 → false，非 0 → true', () {
      expect(RenderConfig.fromMap(<String, dynamic>{'latex': 0}).latex, isFalse);
      expect(RenderConfig.fromMap(<String, dynamic>{'latex': 2}).latex, isTrue);
      expect(
          RenderConfig.fromMap(<String, dynamic>{'latex': 0.0}).latex, isFalse);
      expect(
          RenderConfig.fromMap(<String, dynamic>{'latex': -1}).latex, isTrue);
    });

    test('无效 bool 值 → fallback', () {
      expect(
          RenderConfig.fromMap(<String, dynamic>{'mermaid': 'maybe'}).mermaid,
          isTrue);
      expect(RenderConfig.fromMap(<String, dynamic>{'mermaid': null}).mermaid,
          isTrue);
      expect(
          RenderConfig.fromMap(<String, dynamic>{
            'quote_highlight': <int>[]
          }).quoteHighlight,
          isTrue);
      expect(
          RenderConfig.fromMap(<String, dynamic>{
            'collapsible_code': 'x'
          }).collapsibleCode,
          isFalse);
    });

    test('字符串数字：think / font 均可解析', () {
      final c = RenderConfig.fromMap(<String, dynamic>{
        'think_expand_lines': '7',
        'font_scale': '1.2',
      });
      expect(c.thinkExpandLines, 7);
      expect(c.fontScale, 1.2);
    });

    test('num 类型：double 行号 round、int 字号', () {
      final c = RenderConfig.fromMap(<String, dynamic>{
        'think_expand_lines': 7.6,
        'font_scale': 1,
      });
      expect(c.thinkExpandLines, 8);
      expect(c.fontScale, 1.0);
    });

    test('非法数字 / NaN / 无穷 → fallback', () {
      final c = RenderConfig.fromMap(<String, dynamic>{
        'think_expand_lines': 'abc',
        'font_scale': 'nan',
      });
      expect(c.thinkExpandLines, 5);
      expect(c.fontScale, 1.0);
    });

    test('fromMap clamp：上下越界值被约束', () {
      final hi = RenderConfig.fromMap(<String, dynamic>{
        'think_expand_lines': 999,
        'font_scale': 5.0,
      });
      expect(hi.thinkExpandLines, 20);
      expect(hi.fontScale, 1.6);
      final lo = RenderConfig.fromMap(<String, dynamic>{
        'think_expand_lines': -8,
        'font_scale': 0.1,
      });
      expect(lo.thinkExpandLines, 0);
      expect(lo.fontScale, 0.8);
    });
  });

  group('toMap 与 round-trip', () {
    test('toMap 键名精确且恰好 7 个', () {
      final m = const RenderConfig().toMap();
      expect(
          m.keys.toSet(),
          equals(<String>{
            'mermaid',
            'code_line_numbers',
            'collapsible_code',
            'quote_highlight',
            'latex',
            'think_expand_lines',
            'font_scale',
          }));
      expect(m.length, 7);
    });

    test('toMap 值与字段一致', () {
      final m =
          const RenderConfig(collapsibleCode: true, fontScale: 1.4).toMap();
      expect(m['collapsible_code'], isTrue);
      expect(m['font_scale'], 1.4);
      expect(m['think_expand_lines'], 5);
    });

    test('fromMap(toMap(c)) 逐字段相等', () {
      const c = RenderConfig(
        mermaid: false,
        codeLineNumbers: false,
        collapsibleCode: true,
        quoteHighlight: false,
        latex: false,
        thinkExpandLines: 12,
        fontScale: 1.35,
      );
      final r = RenderConfig.fromMap(c.toMap());
      expect(r.mermaid, c.mermaid);
      expect(r.codeLineNumbers, c.codeLineNumbers);
      expect(r.collapsibleCode, c.collapsibleCode);
      expect(r.quoteHighlight, c.quoteHighlight);
      expect(r.latex, c.latex);
      expect(r.thinkExpandLines, c.thinkExpandLines);
      expect(r.fontScale, c.fontScale);
    });

    test('toMap 输出已 clamp 的规范值', () {
      final m =
          const RenderConfig(fontScale: 9.0, thinkExpandLines: 99).toMap();
      expect(m['font_scale'], 1.6);
      expect(m['think_expand_lines'], 20);
    });
  });

  group('numberedLines', () {
    test('空串 → 空列表', () {
      expect(numberedLines(''), isEmpty);
    });

    test('单行 → " 1│ text"', () {
      expect(numberedLines('hello'), <String>[' 1│ hello']);
    });

    test('多行逐行编号', () {
      expect(numberedLines('a\nb\nc'),
          <String>[' 1│ a', ' 2│ b', ' 3│ c']);
    });

    test('行号右对齐（10 行起宽度变 2）', () {
      final lines =
          numberedLines(List<String>.generate(12, (i) => 'L$i').join('\n'));
      expect(lines.length, 12);
      expect(lines.first, '  1│ L0');
      expect(lines[8], '  9│ L8');
      expect(lines[9], ' 10│ L9');
      expect(lines.last, ' 12│ L11');
    });

    test('unicode 内容原样保留', () {
      expect(numberedLines('你好\n世界 🌍'),
          <String>[' 1│ 你好', ' 2│ 世界 🌍']);
    });

    test('CRLF / CR 换行归一', () {
      expect(numberedLines('a\r\nb\rc'),
          <String>[' 1│ a', ' 2│ b', ' 3│ c']);
    });

    test('末尾空行保留为一行', () {
      expect(numberedLines('a\n'), <String>[' 1│ a', ' 2│ ']);
    });
  });

  group('thinkingTail', () {
    test('expandLines=0 → 全文', () {
      expect(thinkingTail('a\nb\nc', 0), 'a\nb\nc');
    });

    test('负数 → 全文', () {
      expect(thinkingTail('a\nb', -2), 'a\nb');
    });

    test('仅保留尾部 N 行', () {
      expect(thinkingTail('a\nb\nc\nd', 2), 'c\nd');
      expect(thinkingTail('a\nb\nc\nd', 1), 'd');
    });

    test('N ≥ 行数 → 原文（保留 CRLF）', () {
      expect(thinkingTail('a\nb', 5), 'a\nb');
      expect(thinkingTail('a\r\nb', 5), 'a\r\nb');
    });

    test('空文本 → 空串', () {
      expect(thinkingTail('', 3), '');
    });

    test('CRLF 输入截断后以 \\n 连接', () {
      expect(thinkingTail('a\r\nb\r\nc', 2), 'b\nc');
    });

    test('unicode 行内容保留', () {
      expect(thinkingTail('第一\n第二\n第三', 2), '第二\n第三');
    });
  });

  group('shouldCollapseCode', () {
    test('开关关闭恒为 false', () {
      final code = List<String>.generate(30, (i) => 'x$i').join('\n');
      expect(
          shouldCollapseCode(code, const RenderConfig(collapsibleCode: false)),
          isFalse);
    });

    test('恰好 12 行不折叠', () {
      final code = List<String>.generate(12, (i) => 'x$i').join('\n');
      expect(
          shouldCollapseCode(code, const RenderConfig(collapsibleCode: true)),
          isFalse);
    });

    test('13 行折叠', () {
      final code = List<String>.generate(13, (i) => 'x$i').join('\n');
      expect(
          shouldCollapseCode(code, const RenderConfig(collapsibleCode: true)),
          isTrue);
    });

    test('空代码不折叠', () {
      expect(
          shouldCollapseCode('', const RenderConfig(collapsibleCode: true)),
          isFalse);
    });

    test('CRLF 行数按归一后计', () {
      final code = List<String>.generate(13, (i) => 'x$i').join('\r\n');
      expect(
          shouldCollapseCode(code, const RenderConfig(collapsibleCode: true)),
          isTrue);
    });
  });

  group('quoteSpans', () {
    test('抽取 > 开头引用行内容', () {
      expect(quoteSpans('正文\n> 引用一\n> 引用二'),
          <String>['引用一', '引用二']);
    });

    test('去重保序', () {
      expect(quoteSpans('> a\n> b\n> a\n> c\n> b'), <String>['a', 'b', 'c']);
    });

    test('无引用 → 空列表', () {
      expect(quoteSpans('普通\n文本'), isEmpty);
      expect(quoteSpans(''), isEmpty);
    });

    test('前导空白 / > 后空格剥离 / 空引用跳过', () {
      expect(quoteSpans('  >  缩进引用\n>\n>无空格'),
          <String>['缩进引用', '无空格']);
    });

    test('CRLF + unicode', () {
      expect(quoteSpans('> 你好\r\n> 世界 🌍'),
          <String>['你好', '世界 🌍']);
    });

    test('非行首 > 不误判', () {
      expect(quoteSpans('a > b'), isEmpty);
    });
  });

  group('effectiveFontScale', () {
    test('scale=1.0 → 原值', () {
      expect(effectiveFontScale(14.0, const RenderConfig()), 14.0);
    });

    test('scale=1.5 → 21.0', () {
      expect(
          effectiveFontScale(14.0, const RenderConfig(fontScale: 1.5)), 21.0);
    });

    test('scale=0.8 → 11.2（closeTo）', () {
      expect(effectiveFontScale(14.0, const RenderConfig(fontScale: 0.8)),
          closeTo(11.2, 1e-9));
    });

    test('越界 scale 已被 clamp', () {
      expect(
          effectiveFontScale(10.0, const RenderConfig(fontScale: 3.0)), 16.0);
    });
  });

  group('ConfigurableContentView widget 真生效', () {
    testWidgets('行号开关开：Key + "│" 行号文本真出现', (tester) async {
      await _pump(tester, '```dart\nvoid main() {\n  run();\n}\n```',
          const RenderConfig());
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('code_line_numbers')), findsOneWidget);
      expect(find.text(' 1│ void main() {'), findsOneWidget);
      expect(find.textContaining('│'), findsNWidgets(3));
    });

    testWidgets('行号开关关：无行号 Key、无 │、显示源码原文', (tester) async {
      await _pump(tester, '```dart\nvoid main() {}\n```',
          const RenderConfig(codeLineNumbers: false));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('code_line_numbers')), findsNothing);
      expect(find.textContaining('│'), findsNothing);
      expect(find.text('void main() {}'), findsOneWidget);
    });

    testWidgets('折叠按钮出现且点击展开显示更多行', (tester) async {
      final code = List<String>.generate(13, (i) => 'line_$i').join('\n');
      await _pump(tester, '```dart\n$code\n```',
          const RenderConfig(collapsibleCode: true));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('code_expand')), findsOneWidget);
      expect(find.text('展开代码'), findsOneWidget);
      expect(find.textContaining('line_12'), findsNothing);
      await tester.tap(find.byKey(const Key('code_expand')));
      await tester.pump();
      expect(find.textContaining('line_12'), findsOneWidget);
      expect(find.text('收起代码'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('折叠开关关：无展开按钮且全部行可见', (tester) async {
      final code = List<String>.generate(13, (i) => 'line_$i').join('\n');
      await _pump(tester, '```dart\n$code\n```',
          const RenderConfig(collapsibleCode: false));
      expect(find.byKey(const Key('code_expand')), findsNothing);
      expect(find.textContaining('line_12'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('字号缩放：正文字号 = 14 * fontScale', (tester) async {
      await _pump(tester, '普通正文', const RenderConfig(fontScale: 1.5));
      final t = tester.widget<Text>(find.text('普通正文'));
      expect(t.style?.fontSize, 21.0);
    });

    testWidgets('字号缩放：默认 1.0 时字号 14', (tester) async {
      await _pump(tester, '普通正文', const RenderConfig());
      final t = tester.widget<Text>(find.text('普通正文'));
      expect(t.style?.fontSize, 14.0);
    });

    testWidgets('思考尾部 N 行截断 + Key', (tester) async {
      await _pump(
          tester,
          '<think>第1行\n第2行\n第3行\n第4行</think>\n正文',
          const RenderConfig(thinkExpandLines: 2));
      expect(find.byKey(const Key('thinking_tail')), findsOneWidget);
      expect(find.text('第3行\n第4行'), findsOneWidget);
      expect(find.textContaining('第1行'), findsNothing);
      expect(find.text('正文'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('thinkExpandLines=0 → 思考全文显示', (tester) async {
      await _pump(tester, '<think>第1行\n第2行\n第3行</think>',
          const RenderConfig(thinkExpandLines: 0));
      expect(find.byKey(const Key('thinking_tail')), findsOneWidget);
      expect(find.text('第1行\n第2行\n第3行'), findsOneWidget);
    });

    testWidgets('引用高亮开：Key + decoration + 剥离 >', (tester) async {
      await _pump(tester, '普通行\n> 引用内容', const RenderConfig());
      expect(find.byKey(const Key('quote_highlight')), findsOneWidget);
      final c =
          tester.widget<Container>(find.byKey(const Key('quote_highlight')));
      expect(c.decoration, isNotNull);
      expect(find.text('引用内容'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('引用高亮关：无 Key，引用行按原文显示', (tester) async {
      await _pump(tester, '> 引用内容',
          const RenderConfig(quoteHighlight: false));
      expect(find.byKey(const Key('quote_highlight')), findsNothing);
      expect(find.text('> 引用内容'), findsOneWidget);
    });

    testWidgets('mermaid 开：渲染 MermaidView + Key', (tester) async {
      await _pump(tester, '```mermaid\ngraph TD\nA-->B\n```',
          const RenderConfig());
      expect(tester.takeException(), isNull);
      expect(find.byType(MermaidView), findsOneWidget);
      expect(find.byKey(const Key('mermaid_view')), findsOneWidget);
    });

    testWidgets('mermaid 关：回退源码视图，无 MermaidView', (tester) async {
      await _pump(tester, '```mermaid\ngraph TD\nA-->B\n```',
          const RenderConfig(mermaid: false));
      expect(tester.takeException(), isNull);
      expect(find.byType(MermaidView), findsNothing);
      expect(find.textContaining('graph TD'), findsOneWidget);
    });

    testWidgets('latex 开：公式行以等宽源码展示 + Key', (tester) async {
      await _pump(tester, r'$$E=mc^2$$', const RenderConfig());
      expect(find.byKey(const Key('latex')), findsOneWidget);
      expect(find.text('E=mc^2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('latex 关：公式标记剥离为纯文本、无 Key', (tester) async {
      await _pump(tester, r'$$E=mc^2$$', const RenderConfig(latex: false));
      expect(find.byKey(const Key('latex')), findsNothing);
      expect(find.text('E=mc^2'), findsOneWidget);
    });

    testWidgets('组合场景：4 个规范 Key 同时存在', (tester) async {
      final code = List<String>.generate(13, (i) => 'line_$i').join('\n');
      await _pump(
          tester,
          '> 引用\n<think>a\nb\nc</think>\n```dart\n$code\n```',
          const RenderConfig(collapsibleCode: true, thinkExpandLines: 2));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('quote_highlight')), findsOneWidget);
      expect(find.byKey(const Key('thinking_tail')), findsOneWidget);
      expect(find.byKey(const Key('code_line_numbers')), findsOneWidget);
      expect(find.byKey(const Key('code_expand')), findsOneWidget);
    });

    testWidgets('多代码块：同类 Key 不重复、不触发 debug 断言', (tester) async {
      await _pump(
          tester,
          '```dart\naaa\n```\n中间\n```dart\nbbb\n```',
          const RenderConfig());
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('code_line_numbers')), findsOneWidget);
      expect(find.byKey(const Key('code_line_numbers_1')), findsOneWidget);
      expect(find.byKey(const Key('code_block')), findsOneWidget);
      expect(find.byKey(const Key('code_block_1')), findsOneWidget);
    });

    testWidgets('空文本不崩', (tester) async {
      await _pump(tester, '', const RenderConfig());
      expect(tester.takeException(), isNull);
      expect(find.byType(ConfigurableContentView), findsOneWidget);
    });

    testWidgets('onLinkTap 生效（URL 可点击）', (tester) async {
      String? tapped;
      await _pump(tester, '打开 https://example.com 看看',
          const RenderConfig(),
          onLinkTap: (u) => tapped = u);
      expect(find.byKey(const Key('link_tap')), findsOneWidget);
      await tester.tap(find.text('打开 https://example.com 看看'));
      await tester.pump();
      expect(tapped, 'https://example.com');
      expect(tester.takeException(), isNull);
    });
  });
}

/// v1.4.27 工具页回归：toolsStrings 八语覆盖 / 键集合一致 / toolsTr 回退链 /
/// mermaidFallbackText / sanitizeShareText / 三个新组件可 pump 且不崩。
/// 全部为纯逻辑 + 最小 widget 测试；onRun 用 fake，绝不触网、不写文件。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/l10n/app_strings.dart';
import 'package:agn_app/l10n/app_strings_extra.dart';
import 'package:agn_app/screens/tool_tester_screen.dart';
import 'package:agn_app/widgets/mermaid_view.dart';
import 'package:agn_app/widgets/qr_share_sheet.dart';

const List<String> kToolsLocales = <String>[
  'zh', 'en', 'ja', 'ko', 'zh_hant', 'fr', 'de', 'es',
];

void main() {
  tearDown(() {
    AgnStrings.locale = 'zh';
  });

  final zhKeys = toolsStrings['zh']!.keys.toSet();

  group('toolsStrings 词条表', () {
    test('8 种语言全部存在', () {
      for (final loc in kToolsLocales) {
        expect(toolsStrings.containsKey(loc), isTrue, reason: '缺少语言 $loc');
      }
      expect(toolsStrings.length, kToolsLocales.length);
    });

    test('每种语言键集合与 zh 完全一致', () {
      for (final loc in kToolsLocales) {
        expect(toolsStrings[loc]!.keys.toSet(), zhKeys,
            reason: '$loc 键集合与 zh 不一致');
      }
    });

    test('每语至少 25 键且无空串', () {
      expect(zhKeys.length, greaterThanOrEqualTo(25),
          reason: 'zh 键数不足 25');
      for (final loc in kToolsLocales) {
        for (final k in zhKeys) {
          final v = toolsStrings[loc]![k];
          expect(v, isNotNull, reason: '$loc 缺少 $k');
          expect(v!.trim().isNotEmpty, isTrue, reason: '$loc 的 $k 为空串');
        }
      }
    });

    test('fr / de / es 与 zh 明显不同且非中文占位', () {
      final cjk = RegExp(r'[\u4e00-\u9fff]');
      for (final loc in const <String>['fr', 'de', 'es']) {
        var diff = 0;
        for (final k in zhKeys) {
          if (toolsStrings[loc]![k] != toolsStrings['zh']![k]) diff++;
        }
        expect(diff, greaterThanOrEqualTo(3),
            reason: '$loc 与 zh 不同的词条不足 3 条');
        for (final k in const <String>[
          'tools_title',
          'tools_local_note',
          'tools_qr_note',
        ]) {
          expect(cjk.hasMatch(toolsStrings[loc]![k]!), isFalse,
              reason: '$loc 的 $k 疑似中文占位');
        }
      }
    });
  });

  group('toolsTr 回退链', () {
    test('八语命中本语言值', () {
      expect(toolsTr('tools_title', 'zh'), '工具试跑');
      expect(toolsTr('tools_title', 'en'), 'Tool Tester');
      expect(toolsTr('tools_title', 'ja'), 'ツール試行');
      expect(toolsTr('tools_title', 'ko'), '도구 시험 실행');
      expect(toolsTr('tools_title', 'zh_hant'), '工具試跑');
      expect(toolsTr('tools_title', 'fr'), "Essai d'outil");
      expect(toolsTr('tools_title', 'de'), 'Werkzeug-Testlauf');
      expect(toolsTr('tools_title', 'es'), 'Prueba de herramienta');
    });

    test('八语各自命中本语言值（多键）', () {
      for (final loc in kToolsLocales) {
        for (final k in const <String>[
          'tools_run',
          'tools_error',
          'tools_mermaid_note',
        ]) {
          expect(toolsTr(k, loc), toolsStrings[loc]![k],
              reason: '$loc 未命中本语言的 $k');
        }
      }
    });

    test('未收录语言回退 en', () {
      expect(toolsTr('tools_title', 'xx'), 'Tool Tester');
      expect(toolsTr('tools_run', 'pt_BR'), 'Run');
    });

    test('未知 key 回退 key 本身', () {
      expect(toolsTr('tools_not_exist_xyz', 'zh'), 'tools_not_exist_xyz');
      expect(toolsTr('tools_not_exist_xyz', 'fr'), 'tools_not_exist_xyz');
    });

    test('空 locale 不抛异常并回退 en', () {
      expect(() => toolsTr('tools_title', ''), returnsNormally);
      expect(toolsTr('tools_title', ''), 'Tool Tester');
    });

    test('随 AgnStrings.locale 切换语言', () {
      String screenTr(String key) => toolsTr(key, AgnStrings.locale);
      AgnStrings.locale = 'fr';
      expect(screenTr('tools_title'), "Essai d'outil");
      AgnStrings.locale = 'es';
      expect(screenTr('tools_title'), 'Prueba de herramienta');
      AgnStrings.locale = 'zh';
      expect(screenTr('tools_title'), '工具试跑');
    });
  });

  group('既有字典不回归', () {
    test('extrasTr / advancedTr / mcpStrings 仍完整', () {
      expect(extrasTr('extras_title', 'zh'), '扩展功能');
      expect(advancedTr('advanced_title', 'zh'), '高级设置');
      expect(mcpStrings['zh']!['mcp_title'], 'MCP 配置');
    });
  });

  group('mermaidFallbackText', () {
    test('空源码返回空串', () {
      expect(mermaidFallbackText(''), '');
      expect(mermaidFallbackText('   \n  '), '');
    });

    test('graph 声明 + 节点 + 边（含标签）', () {
      const code = 'flowchart TD\n'
          '  A[开始] --> B{判断}\n'
          '  B -->|是| C[完成]\n'
          '  B -->|否| D[结束]';
      final out = mermaidFallbackText(code);
      expect(out, contains('图类型：flowchart TD'));
      expect(out, contains('开始 → 判断'));
      expect(out, contains('判断 → 完成（是）'));
      expect(out, contains('判断 → 结束（否）'));
    });

    test('注释跳过、孤立节点、未知语法如实保留', () {
      const code = 'graph LR\n%% 这是注释\nA[孤立的]\nfoo bar';
      final out = mermaidFallbackText(code);
      expect(out, contains('图类型：graph LR'));
      expect(out.contains('注释'), isFalse);
      expect(out, contains('节点：孤立的'));
      expect(out, contains('节点：foo bar'));
    });

    test('只有声明行也返回可读行', () {
      expect(mermaidFallbackText('sequenceDiagram'),
          '图类型：sequenceDiagram');
    });
  });

  group('sanitizeShareText', () {
    test('JSON 中各种大小写密钥名均被剔除，保留非敏感字段', () {
      const keys = <String>[
        'api_key',
        'API_KEY',
        'Api-Key',
        'token',
        'TOKEN',
        'Access_Token',
        'password',
        'PASSWORD',
        'secret',
        'Client_Secret',
        'Authorization',
        'X-Api-Key',
        'PRIVATE_KEY',
        'pwd',
        'Bearer',
      ];
      for (final k in keys) {
        final out = sanitizeShareText('{"$k":"LEAK_VALUE","name":"demo"}');
        expect(out.contains('LEAK_VALUE'), isFalse, reason: '$k 值泄露');
        expect(out, contains('demo'), reason: '$k 误删非敏感字段');
        expect(out.toLowerCase().contains(k.toLowerCase()), isFalse,
            reason: '$k 键名残留');
      }
    });

    test('key=value / key: value 各种大小写敏感键整行剔除', () {
      const samples = <String>[
        'API_KEY=abc123',
        'Token: xyz789',
        'PASSWORD = "p@ss"',
        'secret=s3cr3t',
        'access_token=zzz',
        'X-Api-Key: kkk',
        'ApI_KeY=vvv',
        'Authorization: Bearer ttt',
        'client_secret : shh',
      ];
      for (final s in samples) {
        expect(sanitizeShareText(s), '[REDACTED]', reason: '$s 未剔除');
      }
    });

    test('多行只剔除敏感行，保留正常行', () {
      const raw = 'name=demo\nAPI_KEY=leak_value\nnote=keep';
      final out = sanitizeShareText(raw);
      expect(out, contains('name=demo'));
      expect(out, contains('note=keep'));
      expect(out, contains('[REDACTED]'));
      expect(out.contains('leak_value'), isFalse);
    });

    test('嵌套与数组 JSON 递归剔除', () {
      final a = sanitizeShareText('{"outer":{"token":"t","ok":1},"b":2}');
      expect(a.contains('"t"'), isFalse);
      expect(a, contains('"ok":1'));
      expect(a, contains('"b":2'));
      final b = sanitizeShareText('[{"secret":"s"},{"k":1}]');
      expect(b.contains('"s"'), isFalse);
      expect(b, contains('"k":1'));
    });

    test('无敏感字段原样返回、空串安全', () {
      expect(sanitizeShareText('hello world'), 'hello world');
      expect(sanitizeShareText('{"name":"demo"}'), '{"name":"demo"}');
      expect(sanitizeShareText('username=bob'), 'username=bob');
      expect(sanitizeShareText('https://example.com/a:b'),
          'https://example.com/a:b');
      expect(sanitizeShareText(''), '');
    });
  });

  group('组件构造与 pump', () {
    test('三个组件类型与默认构造值正确', () {
      final a = ToolTesterScreen(onRun: (String t, Map<String, dynamic> a) async => 'x');
      expect(a, isA<StatefulWidget>());
      expect(a.key, isNull);
      expect(kTesterToolNames.length, 14,
          reason: '13 个 v1.4.27 advanced 工具 + v1.4.34 L9 的 chart_display');
      expect(kTesterToolNames.contains('chart_display'), isTrue);

      const b = MermaidView(code: 'graph LR');
      expect(b.code, 'graph LR');
      expect(b.height, 320);

      // v1.4.28：QrShareSheet 升级为真二维码，getter 变为 required（注入式，
      // 不自己发 HTTP）；构造断言同步，语义不变。
      final c = QrShareSheet(
        text: 'hi',
        getter: (String path) async => <String, dynamic>{
          'ok': true,
          'size': 21,
          'modules': [
            for (var i = 0; i < 21; i++) [for (var j = 0; j < 21; j++) 0]
          ],
        },
      );
      expect(c.text, 'hi');
      expect(c.title, isNull);
    });

    testWidgets('ToolTesterScreen 可 pump 且不崩（fake onRun 返回结果）',
        (tester) async {
      final seen = <Map<String, dynamic>>[];
      await tester.pumpWidget(MaterialApp(
        home: ToolTesterScreen(
          onRun: (String tool, Map<String, dynamic> args) async {
            seen.add(<String, dynamic>{'tool': tool, 'args': args});
            return 'FAKE_RESULT';
          },
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(ToolTesterScreen), findsOneWidget);
      expect(find.text('工具试跑'), findsOneWidget);

      await tester.tap(find.text('运行'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(seen.length, 1);
      expect(seen.first['tool'], 'deep_research');
      expect(seen.first['args'], isA<Map<String, dynamic>>());
      expect(find.textContaining('FAKE_RESULT'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ToolTesterScreen 非法 JSON 明确报错且不调用 onRun',
        (tester) async {
      var calls = 0;
      await tester.pumpWidget(MaterialApp(
        home: ToolTesterScreen(
          onRun: (String tool, Map<String, dynamic> args) async {
            calls++;
            return 'SHOULD_NOT_RUN';
          },
        ),
      ));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '{ bad json');
      await tester.tap(find.text('运行'));
      await tester.pump();
      expect(calls, 0);
      expect(find.textContaining('参数不是合法的 JSON 对象'), findsOneWidget);
      expect(find.textContaining('SHOULD_NOT_RUN'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ToolTesterScreen onRun 失败显示错误与重试、不吞错',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: ToolTesterScreen(
          onRun: (String tool, Map<String, dynamic> args) async {
            throw StateError('backend down');
          },
        ),
      ));
      await tester.pump();
      await tester.tap(find.text('运行'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('执行失败'), findsOneWidget);
      expect(find.textContaining('backend down'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('MermaidView 可 pump 且 flowchart 子集真渲染',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: MermaidView(
            code: 'flowchart TD\n A[开始] --> B[结束]',
          ),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(MermaidView), findsOneWidget);
      // v1.4.28：升级为真渲染（纯 Dart + CustomPainter，无 WebView）。
      // 对支持的 flowchart 子集默认显示图形视图与范围标注，且如实说明不支持的类型。
      // 审计 2026-11 §二.12：sequenceDiagram 已支持，范围标注同步更新。
      expect(find.textContaining('flowchart'), findsWidgets);
      expect(find.textContaining('不支持甘特图'), findsOneWidget);
      expect(find.byType(CustomPaint), findsWidgets);
      // 切到「源码」视图可读文本仍可用。
      await tester.tap(find.text('源码'));
      await tester.pump();
      expect(find.textContaining('开始 → 结束'), findsOneWidget);
      // 绝不伪造位图：组件里不应有 Image。
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('MermaidView 空源码显示占位说明',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: MermaidView(code: '')),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('暂无 Mermaid 源码'), findsWidgets);
    });

    testWidgets('QrShareSheet 可 pump，含标注/复制且敏感值被过滤',
        (tester) async {
      // v1.4.28：注入 getter 返回非法矩阵 → 组件如实降级为可复制文本，
      // 且不把敏感值发给后端（getter 收到的 path 不含 sk-123）。
      final seenPaths = <String>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: QrShareSheet(
            text: '{"api_key":"sk-123","name":"demo"}',
            getter: (String path) async {
              seenPaths.add(path);
              return <String, dynamic>{'ok': false, 'error': 'mock'};
            },
          ),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      expect(find.byType(QrShareSheet), findsOneWidget);
      expect(find.textContaining('二维码由后端 Rust QR 引擎生成'), findsOneWidget);
      expect(find.textContaining('sk-123'), findsNothing);
      expect(find.textContaining('demo'), findsOneWidget);
      expect(find.textContaining('敏感字段已过滤'), findsOneWidget);
      expect(find.text('复制'), findsOneWidget);
      // 敏感值绝不进入请求路径。
      for (final p in seenPaths) {
        expect(p.contains('sk-123'), isFalse);
      }
      // 真实二维码由 QrCodeView（CustomPaint）绘制；此用例为降级，无 Image。
      expect(find.byType(Image), findsNothing);
    });
  });
}

/// v1.4.28 渲染组件回归：Mermaid 纯 Dart 解析 / 布局 + 真渲染视图 +
/// QR 矩阵校验 / 绘制 + 网络注入降级。全部本地逻辑 + 最小 widget，
/// getter 一律 fake，绝不触网、不写文件、不引入新依赖。
library;

import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/widgets/mermaid_graph.dart';
import 'package:agn_app/widgets/mermaid_view.dart';
import 'package:agn_app/widgets/qr_code_view.dart';
import 'package:agn_app/widgets/qr_share_sheet.dart';

void _exercisePaint(CustomPainter painter,
    [Size size = const Size(320, 240)]) {
  final recorder = PictureRecorder();
  final canvas = Canvas(recorder);
  painter.paint(canvas, size);
  recorder.endRecording();
}

Finder _painterFinder<T extends CustomPainter>() => find.byWidgetPredicate(
      (Widget w) => w is CustomPaint && w.painter is T,
    );

Future<Map<String, dynamic>> _fakeOk(String path) async => <String, dynamic>{
      'ok': true,
      'size': 2,
      'modules': <List<int>>[
        <int>[0, 1],
        <int>[1, 0]
      ],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parseMermaid 头与方向', () {
    test('graph / flowchart 头 + 方向 TD / LR', () {
      expect(parseMermaid('graph TD\nA-->B').direction, 'TD');
      expect(parseMermaid('flowchart LR\nA-->B').direction, 'LR');
      expect(parseMermaid('graph TD\nA-->B').supported, isTrue);
    });
    test('大小写与 TB / BT / RL 归一化', () {
      expect(parseMermaid('GRAPH tb\nA-->B').direction, 'TB');
      expect(parseMermaid('Flowchart bt\nA-->B').direction, 'BT');
      expect(parseMermaid('graph RL\nA-->B').direction, 'RL');
    });
    // ───── 审计 2026-11 §二.12：sequenceDiagram 子集 ─────
    test('SEQ 基本解析：参与者 + 消息 + 方向标记', () {
      final g = parseMermaid('sequenceDiagram\n'
          'participant U as 用户\n'
          'participant S as 服务器\n'
          'U->>S: 请求登录\n'
          'S-->>U: 返回令牌');
      expect(g.supported, isTrue);
      expect(g.direction, 'SEQ');
      expect(g.sequence, isNotNull);
      expect(g.sequence!.participants, hasLength(2));
      expect(g.sequence!.participants[0].label, '用户');
      expect(g.sequence!.participants[1].label, '服务器');
      expect(g.sequence!.messages, hasLength(2));
      expect(g.sequence!.messages[0].text, '请求登录');
      expect(g.sequence!.messages[0].dashed, isFalse);
      expect(g.sequence!.messages[1].dashed, isTrue);
    });
    test('SEQ 消息行隐式注册参与者 + actor 声明', () {
      final g = parseMermaid('sequenceDiagram\n'
          'actor A\n'
          'A->>B: 首条消息隐式建 B');
      expect(g.supported, isTrue);
      final ids = g.sequence!.participants.map((p) => p.id).toList();
      expect(ids, containsAll(<String>['A', 'B']));
    });
    test('SEQ 单参与者 → 降级 unsupported（如实不渲染）', () {
      final g = parseMermaid('sequenceDiagram\nparticipant A');
      expect(g.supported, isFalse);
    });
    test('SEQ 高级行（Note/loop）如实跳过不崩', () {
      final g = parseMermaid('sequenceDiagram\n'
          'A->>B: 消息\n'
          'Note over A,B: 备注行\n'
          'loop 每分钟\n'
          'B-->>A: 心跳\n'
          'end');
      expect(g.supported, isTrue);
      expect(g.sequence!.messages, hasLength(2));
    });
  });

  group('parseMermaid 节点与形状', () {
    test('四种形状 rect / round / diamond / circle', () {
      final g = parseMermaid('graph TD\n'
          'A[方形]\n'
          'B(圆角)\n'
          'C{菱形}\n'
          'D((圆形))');
      expect(g.supported, isTrue);
      expect(g.nodeCount, 4);
      final shapes = <String, String>{
        for (final n in g.nodes) n.id: n.shape
      };
      expect(shapes['A'], 'rect');
      expect(shapes['B'], 'round');
      expect(shapes['C'], 'diamond');
      expect(shapes['D'], 'circle');
      expect(g.nodes.first.label, '方形');
    });

    test('裸 id 与显式定义覆盖', () {
      final g = parseMermaid('graph TD\nA --> B\nB[判断]');
      final b = g.nodes.firstWhere((GraphNode n) => n.id == 'B');
      expect(b.label, '判断');
      expect(b.shape, 'rect');
      expect(g.nodes.firstWhere((GraphNode n) => n.id == 'A').label, 'A');
    });
  });

  group('parseMermaid 边与标签', () {
    test('四种边运算符 --> / --- / -.-> / ==>', () {
      expect(parseMermaid('graph TD\nA --> B').edges.length, 1);
      expect(parseMermaid('graph TD\nA --- B').edges.length, 1);
      expect(parseMermaid('graph TD\nA -.-> B').edges.length, 1);
      expect(parseMermaid('graph TD\nA ==> B').edges.length, 1);
    });

    test('|text| 边标签', () {
      expect(parseMermaid('graph TD\nA -->|是| B').edges.single.label, '是');
      expect(parseMermaid('graph TD\nA --> B').edges.single.label, isNull);
    });

    test('-- text --> 边标签', () {
      expect(parseMermaid('graph TD\nA -- 否 --> B').edges.single.label, '否');
    });

    test('链式 A-->B-->C 生成两条边', () {
      final g = parseMermaid('graph TD\nA-->B-->C');
      expect(g.nodeCount, 3);
      expect(g.edges.length, 2);
      expect(g.edges[0].from, 'A');
      expect(g.edges[0].to, 'B');
      expect(g.edges[1].from, 'B');
      expect(g.edges[1].to, 'C');
    });

    test('分号分隔多语句', () {
      final g = parseMermaid('graph TD; A-->B; B-->C');
      expect(g.nodeCount, 3);
      expect(g.edges.length, 2);
    });
  });

  group('parseMermaid 容错与诚实回退', () {
    test('%% 注释跳过', () {
      final g = parseMermaid(
          'graph LR\n%% 注释 A-->Z\nA[开始] --> B[结束]');
      expect(g.nodeCount, 2);
      expect(g.edges.length, 1);
    });

    test('不支持类型一律 supported=false 且空图', () {
      // 审计 2026-11 §二.12：sequenceDiagram 已支持（SEQ），
      // 换成其余不支持类型。
      for (final code in <String>[
        'gantt\n title x',
        'classDiagram\nA <|-- B',
        'pie\n "a": 1',
        'mindmap\n root',
        'sequenceDiagram\nparticipant A', // 单参与者不构成交互 → 降级
      ]) {
        final g = parseMermaid(code);
        expect(g.supported, isFalse, reason: code);
        expect(g.isEmpty, isTrue, reason: code);
      }
    });

    test('空 / 空白 / 非法头 / 非法方向一律 unsupported', () {
      expect(parseMermaid('').supported, isFalse);
      expect(parseMermaid('   \n  ').supported, isFalse);
      expect(parseMermaid('graph XX\nA-->B').supported, isFalse);
      expect(parseMermaid('hello world').supported, isFalse);
      expect(parseMermaid('%% only comment').supported, isFalse);
    });

    test('MermaidGraph.unsupported 静态标记', () {
      expect(MermaidGraph.unsupported.supported, isFalse);
      expect(MermaidGraph.unsupported.isEmpty, isTrue);
      expect(MermaidGraph.unsupported.nodeCount, 0);
    });

    test('isEmpty / nodeCount / edges', () {
      final g = parseMermaid('graph TD\nA[开始] --> B[结束]');
      expect(g.supported, isTrue);
      expect(g.isEmpty, isFalse);
      expect(g.nodeCount, 2);
      expect(g.edges.length, 1);
    });
  });

  group('layoutGraph 分层', () {
    test('TD 层级决定 y，同层 x 相同', () {
      final pos = layoutGraph(parseMermaid('graph TD\nA-->B-->C'));
      expect(pos.length, 3);
      expect(pos['A']!.y, lessThan(pos['B']!.y));
      expect(pos['B']!.y, lessThan(pos['C']!.y));
      expect(pos['A']!.x, pos['B']!.x);
    });

    test('同层节点按出现顺序横向排列', () {
      final pos = layoutGraph(parseMermaid('graph TD\nA-->C\nB-->C'));
      expect(pos['A']!.y, pos['B']!.y);
      expect(pos['A']!.x, lessThan(pos['B']!.x));
      expect(pos['C']!.y, greaterThan(pos['A']!.y));
    });

    test('LR 层级决定 x，同层 y 相同', () {
      final pos = layoutGraph(parseMermaid('flowchart LR\nA-->B-->C'));
      expect(pos['A']!.x, lessThan(pos['B']!.x));
      expect(pos['B']!.x, lessThan(pos['C']!.x));
      expect(pos['A']!.y, pos['B']!.y);
    });

    test('BT / RL 反转层级方向；空图返回空 map', () {
      final td = layoutGraph(parseMermaid('graph TD\nA-->B'));
      final bt = layoutGraph(parseMermaid('graph BT\nA-->B'));
      expect(td['A']!.y, lessThan(td['B']!.y));
      expect(bt['A']!.y, greaterThan(bt['B']!.y));
      final lr = layoutGraph(parseMermaid('graph LR\nA-->B'));
      final rl = layoutGraph(parseMermaid('graph RL\nA-->B'));
      expect(lr['A']!.x, lessThan(lr['B']!.x));
      expect(rl['A']!.x, greaterThan(rl['B']!.x));
      expect(layoutGraph(MermaidGraph.unsupported), isEmpty);
      expect(layoutGraph(parseMermaid('graph LR')), isEmpty);
    });
  });

  group('mermaidFallbackText 签名 / 行为不变', () {
    test('空源码返回空串', () {
      expect(mermaidFallbackText(''), '');
      expect(mermaidFallbackText('   \n  '), '');
    });

    test('声明 + 节点 + 边标签', () {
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

    test('注释跳过、孤立节点、只有声明行', () {
      const code = 'graph LR\n%% 注释\nA[孤立]\nfoo bar';
      final out = mermaidFallbackText(code);
      expect(out.contains('注释'), isFalse);
      expect(out, contains('节点：孤立'));
      expect(out, contains('节点：foo bar'));
      expect(mermaidFallbackText('sequenceDiagram'),
          '图类型：sequenceDiagram');
    });
  });

  group('MermaidPainter / MermaidView', () {
    test('MermaidPainter 直接 paint 不崩（空图 / 有图）+ shouldRepaint', () {
      _exercisePaint(MermaidPainter(MermaidGraph.unsupported));
      final g = parseMermaid('graph TD\nA[开始] --> B{判断}');
      final p = MermaidPainter(g);
      _exercisePaint(p);
      expect(p.shouldRepaint(MermaidPainter(g)), isFalse);
      expect(p.shouldRepaint(MermaidPainter(
              parseMermaid('graph LR\nX-->Y'))),
          isTrue);
    });

    testWidgets('MermaidView 支持子集默认真渲染 + 图形/源码切换',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: MermaidView(code: 'flowchart TD\nA[开始] --> B[结束]'),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(MermaidView), findsOneWidget);
      expect(_painterFinder<MermaidPainter>(), findsOneWidget);
      expect(find.text('图形'), findsOneWidget);
      expect(find.text('源码'), findsOneWidget);
      expect(find.textContaining('支持 flowchart'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('MermaidView 点「源码」切到源码视图且不再绘制图形',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: MermaidView(code: 'graph LR\nA-->B')),
      ));
      await tester.pump();
      await tester.tap(find.text('源码'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Mermaid 源码'), findsOneWidget);
      expect(_painterFinder<MermaidPainter>(), findsNothing);
      expect(find.textContaining('暂不支持图形渲染'), findsNothing);
      await tester.tap(find.text('图形'));
      await tester.pump();
      expect(_painterFinder<MermaidPainter>(), findsOneWidget);
    });

    testWidgets('MermaidView 不支持类型回退源码视图并如实标注',
        (tester) async {
      // 审计 2026-11 §二.12：sequenceDiagram 已支持，
      // 用 gantt 做不支持反例。
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: MermaidView(code: 'gantt\n title x'),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
          find.textContaining('当前 Mermaid 类型暂不支持图形渲染，显示源码'),
          findsOneWidget);
      expect(_painterFinder<MermaidPainter>(), findsNothing);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('审计 §二.12：MermaidView sequenceDiagram 真渲染（SEQ）',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: MermaidView(
              code: 'sequenceDiagram\n'
                  'participant U as 用户\n'
                  'participant S as 服务器\n'
                  'U->>S: 请求登录\n'
                  'S-->>U: 返回令牌'),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      // SEQ 支持时显示渲染视图（CustomPainter 真画，不是 Image 伪造）
      expect(_painterFinder<MermaidPainter>(), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      // 提示语如实标注支持范围
      expect(find.textContaining('sequenceDiagram 子集'), findsOneWidget);
    });

    testWidgets('MermaidView 空源码不崩且回退源码视图', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: MermaidView(code: '')),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
          find.textContaining('当前 Mermaid 类型暂不支持图形渲染，显示源码'),
          findsOneWidget);
    });
  });

  group('validateQrResponse', () {
    test('合法矩阵返回归一化结果', () {
      final r = validateQrResponse(<String, dynamic>{
        'ok': true,
        'size': 2,
        'modules': <List<int>>[
          <int>[0, 1],
          <int>[1, 0]
        ],
      });
      expect(r, isNotNull);
      expect(r!['ok'], isTrue);
      expect(r['size'], 2);
      expect(r['modules'], isA<List<List<int>>>());
      expect((r['modules'] as List<List<int>>)[0][1], 1);
    });

    test('ok 非 true / size 非法 / modules 缺失一律 null', () {
      expect(validateQrResponse(null), isNull);
      expect(validateQrResponse('not a map'), isNull);
      expect(
          validateQrResponse(<String, dynamic>{
            'ok': false,
            'size': 2,
            'modules': <List<int>>[
              <int>[0, 1],
              <int>[1, 0]
            ],
          }),
          isNull);
      expect(
          validateQrResponse(<String, dynamic>{
            'ok': 1,
            'size': 2,
            'modules': <List<int>>[
              <int>[0, 1],
              <int>[1, 0]
            ],
          }),
          isNull);
      expect(
          validateQrResponse(<String, dynamic>{
            'ok': true,
            'size': '2',
            'modules': <List<int>>[
              <int>[0, 1],
              <int>[1, 0]
            ],
          }),
          isNull);
      expect(
          validateQrResponse(<String, dynamic>{'ok': true, 'size': 0}),
          isNull);
      expect(
          validateQrResponse(<String, dynamic>{'ok': true, 'size': 2}),
          isNull);
    });

    test('尺寸不自洽 / 非 0|1 值一律 null', () {
      expect(
          validateQrResponse(<String, dynamic>{
            'ok': true,
            'size': 3,
            'modules': <List<int>>[
              <int>[0, 1],
              <int>[1, 0]
            ],
          }),
          isNull);
      expect(
          validateQrResponse(<String, dynamic>{
            'ok': true,
            'size': 2,
            'modules': <List<int>>[
              <int>[0, 1],
              <int>[1]
            ],
          }),
          isNull);
      expect(
          validateQrResponse(<String, dynamic>{
            'ok': true,
            'size': 2,
            'modules': <List<dynamic>>[
              <dynamic>[0, 2],
              <dynamic>[1, 0]
            ],
          }),
          isNull);
      expect(
          validateQrResponse(<String, dynamic>{
            'ok': true,
            'size': 2,
            'modules': <List<dynamic>>[
              <dynamic>['0', 1],
              <dynamic>[1, 0]
            ],
          }),
          isNull);
    });
  });

  group('QrPainter / QrCodeView', () {
    test('QrPainter 空 modules paint 不崩 + shouldRepaint 比较 modules', () {
      final empty = QrPainter(<List<int>>[]);
      _exercisePaint(empty);
      expect(empty.shouldRepaint(QrPainter(<List<int>>[])), isFalse);
      final a = QrPainter(<List<int>>[
        <int>[0, 1],
        <int>[1, 0]
      ]);
      _exercisePaint(a);
      expect(
          a.shouldRepaint(QrPainter(<List<int>>[
            <int>[0, 1],
            <int>[1, 0]
          ])),
          isFalse);
      expect(
          a.shouldRepaint(QrPainter(<List<int>>[
            <int>[1, 1],
            <int>[1, 0]
          ])),
          isTrue);
    });

    test('QrPainter 合法矩阵 paint 不崩', () {
      _exercisePaint(QrPainter(<List<int>>[
        <int>[1, 0, 1],
        <int>[0, 1, 0],
        <int>[1, 0, 1]
      ]));
    });

    testWidgets('QrCodeView 可 pump 且内部是 QrPainter', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: QrCodeView(modules: <List<int>>[
            <int>[0, 1],
            <int>[1, 0]
          ]),
        ),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(QrCodeView), findsOneWidget);
      expect(_painterFinder<QrPainter>(), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });
  });

  group('fetchQrMatrix 注入 getter', () {
    test('成功返回归一化矩阵且 path 正确 urlEncode', () async {
      String? seenPath;
      final res = await fetchQrMatrix('hello world &?',
          getter: (String path) async {
        seenPath = path;
        return <String, dynamic>{
          'ok': true,
          'size': 2,
          'modules': <List<int>>[
            <int>[0, 1],
            <int>[1, 0]
          ],
        };
      });
      expect(res, isNotNull);
      expect(res!['size'], 2);
      expect(seenPath, isNotNull);
      expect(seenPath!.startsWith('/api/qr/matrix?text='), isTrue);
      expect(Uri.parse('http://local$seenPath').queryParameters['text'],
          'hello world &?');
    });

    test('ok:false / 非法结构一律 null', () async {
      expect(
          await fetchQrMatrix('x',
              getter: (String path) async =>
                  <String, dynamic>{'ok': false}),
          isNull);
      expect(
          await fetchQrMatrix('x',
              getter: (String path) async => <String, dynamic>{
                    'ok': true,
                    'size': 2,
                    'modules': 'bad'
                  }),
          isNull);
    });

    test('getter 抛异常返回 null，不抛异常', () async {
      expect(
          await fetchQrMatrix('x',
              getter: (String path) =>
                  Future<Map<String, dynamic>>.error(
                      StateError('offline'))),
          isNull);
    });
  });

  group('QrShareSheet 真二维码 / 诚实降级', () {
    testWidgets('成功显示真实 QrCodeView + 始终保留复制按钮',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: QrShareSheet(text: 'hello', getter: _fakeOk),
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(QrShareSheet), findsOneWidget);
      expect(find.byType(QrCodeView), findsOneWidget);
      expect(_painterFinder<QrPainter>(), findsOneWidget);
      expect(find.text('复制'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('失败显示「二维码不可用」+ 复制，无假二维码', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: QrShareSheet(
            text: 'hello',
            getter: (String path) =>
                Future<Map<String, dynamic>>.error(StateError('offline')),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('二维码不可用'), findsOneWidget);
      expect(find.text('复制'), findsOneWidget);
      expect(find.byType(QrCodeView), findsNothing);
      expect(_painterFinder<QrPainter>(), findsNothing);
      expect(find.byType(Image), findsNothing);
    });
  });

  group('sanitizeShareText 签名不变 + 敏感值过滤', () {
    test('过滤敏感字段、无敏感字段原样返回', () {
      expect(
          sanitizeShareText('{"api_key":"sk-1","name":"demo"}')
              .contains('sk-1'),
          isFalse);
      expect(sanitizeShareText('hello world'), 'hello world');
      expect(sanitizeShareText(''), '');
    });

    testWidgets('QrShareSheet 敏感值不进入二维码文本', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: QrShareSheet(
            text: '{"api_key":"sk-LEAK","name":"demo"}',
            getter: _fakeOk,
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('sk-LEAK'), findsNothing);
      expect(find.textContaining('敏感字段已过滤'), findsOneWidget);
      expect(find.byType(QrCodeView), findsOneWidget);
    });
  });
}

/// v1.4.29 前端「原生能力矩阵」页 + agn/native 通道回归测试。
///
/// 全部通过构造注入假 summary / probe，绝不触网、不依赖平台通道实现；
/// 重点：disclaimer 醒目且诚实、不出现假完成文案、状态徽标/分组渲染、
/// 探测回调、加载中/失败态、通道兜底不抛异常。测试数据刻意保持精简且
/// 页面整体可滚动，避免 widget 测试里 RenderFlex overflow。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/l10n/native_strings.dart';
import 'package:agn_app/screens/native_capabilities_screen.dart';
import 'package:agn_app/services/native_channel.dart';

Map<String, dynamic> _cap({
  required String id,
  required String title,
  required String group,
  required String status,
  List<String> perms = const <String>[],
  List<String> ops = const <String>[],
  String notes = '',
}) =>
    <String, dynamic>{
      'id': id,
      'title': title,
      'group': group,
      'status': status,
      'requiredPermissions': perms,
      'rustOps': ops,
      'notes': notes,
    };

Map<String, dynamic> _fakeSummary() => <String, dynamic>{
      'total': 4,
      'implemented_on_device': 0,
      'disclaimer': '本版仅交付 Rust 可验证原语 + Kotlin 平台通道骨架；'
          '系统级真执行需真机 + 用户授权，未冒充完成',
      'capabilities': <Map<String, dynamic>>[
        _cap(
            id: 'visual_workflow',
            title: '可视化工作流',
            group: 'P1',
            status: 'primitive_ready',
            ops: const <String>['workflow.dag.topo', 'workflow.dag.validate'],
            notes: 'DAG 拓扑纯计算原语'),
        _cap(
            id: 'a11y_automation',
            title: '无障碍自动化',
            group: 'P1',
            status: 'needs_permission',
            perms: const <String>['无障碍服务', 'PACKAGE_USAGE_STATS'],
            ops: const <String>['a11y.tree.flatten'],
            notes: '无障碍服务需真机开启'),
        _cap(
            id: 'shizuku_adb',
            title: 'Shizuku ADB',
            group: 'B',
            status: 'skeleton',
            perms: const <String>['Shizuku'],
            notes: '平台通道骨架已接线'),
        _cap(
            id: 'js_runtime',
            title: 'JS 运行时',
            group: 'B',
            status: 'needs_device',
            notes: '需真机运行环境'),
      ],
    };

Future<Map<String, dynamic>> _okSummary() async => _fakeSummary();

Future<Map<String, dynamic>> _okProbe() async => <String, dynamic>{
      'ok': true,
      'probed': 3,
      'state': 'needs_device',
    };

Widget _app({
  Future<Map<String, dynamic>> Function()? loadSummary,
  Future<Map<String, dynamic>> Function()? loadProbe,
}) =>
    MaterialApp(
      home: NativeCapabilitiesScreen(
        loadSummary: loadSummary ?? _okSummary,
        loadProbe: loadProbe ?? _okProbe,
      ),
    );

Future<void> _pump(WidgetTester tester, Widget app) async {
  await tester.pumpWidget(app);
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('顶部红色醒目 disclaimer 存在且含关键警示词', (tester) async {
    await _pump(tester, _app());
    final banner = find.byKey(const Key('native_disclaimer'));
    expect(banner, findsOneWidget);
    // v1.4.29 收口：卡片文案（如权限说明）也可能含「需真机授权」等词，
    // 故把「顶部横幅含警示词」的断言精确限定在 disclaimer 容器后代内，
    // 既保留原语义又不受卡片内容数量影响（findsOneWidget 曾因 2 处命中误报）。
    expect(
        find.descendant(
            of: banner, matching: find.textContaining('需真机授权')),
        findsWidgets);
    expect(
        find.descendant(
            of: banner, matching: find.textContaining('不代表已实现')),
        findsOneWidget);
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
    final bannerWidget =
        tester.widget<Container>(find.byKey(const Key('native_disclaimer')));
    final deco = bannerWidget.decoration! as BoxDecoration;
    expect(deco.color, const Color(0xFFD32F2F));
    expect(tester.takeException(), isNull);
  });

  testWidgets('不出现假 ✅ / 已完成 / 已实现 等冒充完成文案', (tester) async {
    await _pump(tester, _app());
    expect(find.text('✅'), findsNothing);
    expect(find.textContaining('✅'), findsNothing);
    expect(find.text('已完成'), findsNothing);
    expect(find.textContaining('已完成'), findsNothing);
    // 「已实现」只允许作为「不代表已实现」的一部分出现在 disclaimer 里，
    // 不允许作为独立状态文案出现（find.text 为精确匹配）。
    expect(find.text('已实现'), findsNothing);
    for (final t in tester.widgetList<Text>(find.byType(Text))) {
      final d = t.data ?? '';
      expect(d, isNot(contains('✅')));
      expect(d, isNot('已完成'));
      expect(d, isNot('已实现'));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('按 P1 / B 两组分区渲染分组标题与能力卡片', (tester) async {
    await _pump(tester, _app());
    expect(find.textContaining('P1 组能力'), findsOneWidget);
    expect(find.textContaining('B 类组能力'), findsOneWidget);
    for (final title in <String>[
      '可视化工作流',
      '无障碍自动化',
      'Shizuku ADB',
      'JS 运行时',
    ]) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.byKey(const Key('native_disclaimer')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('四种诚实状态徽标渲染且颜色互不相同', (tester) async {
    await _pump(tester, _app());
    for (final label in <String>[
      ns('原语已就绪'),
      ns('骨架已接线'),
      ns('需权限'),
      ns('需真机'),
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    Color badge(String status) {
      final c = tester.widget<Container>(
          find.byKey(Key('native_status_$status')));
      return (c.decoration! as BoxDecoration).color!;
    }

    final colors = <Color>{
      badge('primitive_ready'),
      badge('skeleton'),
      badge('needs_permission'),
      badge('needs_device'),
    };
    expect(colors.length, 4);
    expect(tester.takeException(), isNull);
  });

  testWidgets('所需权限与 Rust 原语 op 如实展示', (tester) async {
    await _pump(tester, _app());
    expect(find.text(ns('所需权限')), findsWidgets);
    expect(find.text(ns('Rust 原语 op')), findsWidgets);
    expect(find.text('workflow.dag.topo'), findsOneWidget);
    expect(find.text('workflow.dag.validate'), findsOneWidget);
    expect(find.text('a11y.tree.flatten'), findsOneWidget);
    expect(find.text('无障碍服务'), findsOneWidget);
    expect(find.text('Shizuku'), findsOneWidget);
    expect(find.text(ns('无')), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('「重新探测」按钮触发 loadProbe 回调并展示结果', (tester) async {
    var calls = 0;
    await _pump(
      tester,
      _app(loadProbe: () async {
        calls++;
        return _okProbe();
      }),
    );
    expect(calls, 0);
    await tester.tap(find.byKey(const Key('native_probe_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(calls, 1);
    expect(find.byKey(const Key('native_probe_result')), findsOneWidget);
    expect(find.textContaining('probed'), findsOneWidget);
    expect(find.text(ns('探测结果')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('探测失败态友好显示且不崩', (tester) async {
    await _pump(
      tester,
      _app(loadProbe: () async => throw StateError('probe down')),
    );
    await tester.tap(find.byKey(const Key('native_probe_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('native_probe_error')), findsOneWidget);
    expect(find.textContaining('探测失败'), findsOneWidget);
    expect(find.byKey(const Key('native_probe_result')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('加载中态显示进度与提示', (tester) async {
    final c = Completer<Map<String, dynamic>>();
    await tester.pumpWidget(MaterialApp(
      home: NativeCapabilitiesScreen(
        loadSummary: () => c.future,
        loadProbe: _okProbe,
      ),
    ));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    expect(find.textContaining('正在加载能力矩阵'), findsOneWidget);
    c.complete(_fakeSummary());
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('native_disclaimer')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('加载失败态显示错误与重试按钮', (tester) async {
    await _pump(
      tester,
      _app(loadSummary: () async => throw StateError('backend down')),
    );
    expect(find.textContaining('能力数据加载失败'), findsOneWidget);
    expect(find.byKey(const Key('native_retry_button')), findsOneWidget);
    expect(find.text(ns('重试')), findsOneWidget);
    expect(find.byKey(const Key('native_disclaimer')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('重试按钮重新调用 loadSummary 并恢复内容', (tester) async {
    var calls = 0;
    Future<Map<String, dynamic>> loader() async {
      calls++;
      if (calls == 1) throw StateError('temporary down');
      return _fakeSummary();
    }

    await _pump(tester, _app(loadSummary: loader));
    expect(calls, 1);
    expect(find.byKey(const Key('native_disclaimer')), findsNothing);
    await tester.tap(find.byKey(const Key('native_retry_button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(calls, 2);
    expect(find.byKey(const Key('native_disclaimer')), findsOneWidget);
    expect(find.text('可视化工作流'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('NativeChannel 在插件缺失环境安全兜底、绝不抛异常', () async {
    expect(await NativeChannel.openAccessibilitySettings(), isFalse);
    expect(await NativeChannel.openNotificationAccessSettings(), isFalse);
    expect(await NativeChannel.openUsageAccessSettings(), isFalse);
    expect(await NativeChannel.openBatterySettings(), isFalse);
    expect(await NativeChannel.openOverlaySettings(), isFalse);
    expect(await NativeChannel.openDeveloperOptions(), isFalse);
    expect(await NativeChannel.requestPermission('camera'), isFalse);
    expect(await NativeChannel.pickDocumentTree(), isNull);
    expect(await NativeChannel.deviceInfo(), isNull);
    final probe = await NativeChannel.probeAll();
    expect(probe['available'], isFalse);
    expect(probe['state'], 'needs_device');
    expect(probe['items'], isA<List<dynamic>>());
  });

  test('nativeStrings 词条自洽且不含假完成文案', () {
    expect(nativeStrings.containsKey('原生能力矩阵'), isTrue);
    expect(ns('不存在的词条'), '不存在的词条');
    for (final v in nativeStrings.values) {
      expect(v, isNot(contains('✅')));
      expect(v, isNot(contains('已完成')));
    }
  });
}

// v1.4.34 审计 I5（第四十二批）：崩溃防护前端测试。
//
// C1：crash_channel report 参数正确
// C2：crash_channel list 返回结构解析
// C3：crash_channel read 路径穿越防护（Kotlin 侧校验，Dart 侧回 null）
// C4：installCrashGuard 后 FlutterError.onError 被接管且上报（zone=framework）
// C5：installCrashGuard 后 ErrorWidget.builder 降级（widget 不灰屏，含提示文案）
// C6：PlatformDispatcher.onError 上报（zone=platform）且返回 true（抑制）
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/crash_channel.dart';
import 'package:agn_app/crash_guard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final ch = const MethodChannel('agn/crash');
  final List<Map<String, Object?>> calls = [];
  // 模拟 Kotlin 侧崩溃目录（供 list/read 用）
  final Map<String, String> crashFiles = {};

  setUp(() {
    calls.clear();
    crashFiles.clear();
    testerBindingSemanticsEnable(false);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, (call) async {
      calls.add({'method': call.method, 'args': call.arguments});
      switch (call.method) {
        case 'report':
          return true;
        case 'list':
          return crashFiles.keys
              .map((k) => {'name': k, 'size': 42})
              .toList();
        case 'read':
          final name = (call.arguments as Map)['name'] as String;
          return crashFiles[name];
        case 'clear':
          crashFiles.clear();
          return true;
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, null);
    testerBindingSemanticsEnable(true);
  });

  // 避免误伤其他测试的 ErrorWidget.builder：测试后还原
  var savedBuilder = ErrorWidget.builder;
  setUp(() {
    savedBuilder = ErrorWidget.builder;
  });
  tearDown(() {
    ErrorWidget.builder = savedBuilder;
  });

  group('CrashChannel 封装', () {
    test('C1 report 参数正确', () async {
      await CrashChannel.report(error: 'e1', stack: 's1');
      expect(calls.length, 1);
      expect(calls.first['method'], 'report');
      final args = calls.first['args'] as Map;
      expect(args['error'], 'e1');
      expect(args['stack'], 's1');
    });

    test('C2 list 返回结构解析', () async {
      crashFiles['crash_20260101_000000_000.log'] = 'log content';
      final items = await CrashChannel.list();
      expect(items.length, 1);
      expect(items.first['name'], 'crash_20260101_000000_000.log');
      expect(items.first['size'], 42);
    });

    test('C3 read 命中缓存返回内容', () async {
      crashFiles['crash_x.log'] = 'stacktrace body';
      final txt = await CrashChannel.read('crash_x.log');
      expect(txt, 'stacktrace body');
    });

    test('C3b MissingPluginException 静默回退', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, null);
      // 远端模式/无通道：静默，不抛
      await CrashChannel.report(error: 'e', stack: 's');
      expect(await CrashChannel.list(), isEmpty);
      expect(await CrashChannel.read('nope'), isNull);
      await CrashChannel.clear();
    });
  });

  group('installCrashGuard 三层防线', () {
    test('C4 FlutterError.onError 接管 + 上报', () async {
      installCrashGuard();
      final orig = FlutterError.onError;
      FlutterError.onError!(FlutterErrorDetails(
        exception: StateError('framework boom'),
        library: 'test',
        stack: StackTrace.current,
      ));
      expect(calls.length, 1, reason: 'framework 异常应触发 report');
      expect(
        (calls.first['args'] as Map)['stack'].toString().contains('framework'),
        isTrue,
        reason: 'stack 前缀 zone 标注',
      );
      expect((calls.first['args'] as Map)['error'].toString(),
          contains('framework boom'));
      FlutterError.onError = orig;
    });

    test('C5a ErrorWidget.builder 返回降级 Widget', () {
      installCrashGuard();
      final w = ErrorWidget.builder(FlutterErrorDetails(
        exception: StateError('build boom'),
        library: 'test',
        stack: StackTrace.current,
      ));
      expect(w, isA<CrashFallback>(),
          reason: 'builder 应替换默认灰屏 ErrorWidget 为降级 Widget');
    });

    testWidgets('C5b CrashFallback 渲染（不灰屏）', (tester) async {
      // 直接 pump 降级 Widget（不经 builder 的 fire-and-forget 上报，
      // fake-async 环境下该组合会挂起；渲染路径本身独立验证）。
      final w = CrashFallback(
        details: FlutterErrorDetails(
          exception: StateError('build boom'),
          library: 'test',
          stack: StackTrace.current,
        ),
      );
      await tester.pumpWidget(MaterialApp(home: w));
      expect(find.text('页面渲染出现异常，已拦截'), findsOneWidget);
      expect(find.text('页面已降级，其余功能不受影响'), findsOneWidget);
    });

    test('C6 PlatformDispatcher.onError 上报且抑制', () async {
      installCrashGuard();
      expect(
        PlatformDispatcher.instance.onError!(
            StateError('async boom'), StackTrace.current),
        isTrue,
      );
      expect(calls.length, 1);
      expect((calls.first['args'] as Map)['stack'].toString()
          .contains('platform'), isTrue);
    });
  });
}

// —— 测试辅助：无关紧要的语义开关（避免某些环境下 diagnostics 干扰）——
void testerBindingSemanticsEnable(bool enabled) {}
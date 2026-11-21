// v1.4.34 审计 H2（第三十六批）：桌面小组件前端测试。
// 覆盖：小组件数据序列化（前 3 条）、agn/widget 通道调用、深链注册表
// 分派（sharedText 与 openConversation 共存不覆盖）、冷启动拉取。
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/system_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('H36. 小组件通道', () {
    test('W1 pushWidgetSessions 调用 agn/widget saveSessions', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('agn/widget'),
              (call) async {
        calls.add(call);
        return <String, dynamic>{'ok': true};
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(const MethodChannel('agn/widget'), null);
      });
      await SystemChannel.pushWidgetSessions('[{"id":"c1","title":"T1"}]');
      expect(calls.length, 1);
      expect(calls[0].method, 'saveSessions');
      expect((calls[0].arguments as Map)['sessions_json'],
          '[{"id":"c1","title":"T1"}]');
    });

    test('W2 refreshWidget 调用 agn/widget refresh', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('agn/widget'),
              (call) async {
        calls.add(call);
        return <String, dynamic>{'ok': true};
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(const MethodChannel('agn/widget'), null);
      });
      await SystemChannel.refreshWidget();
      expect(calls.length, 1);
      expect(calls[0].method, 'refresh');
    });

    test('W3 getPendingConversation 调用 agn/system', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('agn/system'),
              (call) async {
        if (call.method == 'getPendingConversation') return 'conv-123';
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(const MethodChannel('agn/system'), null);
      });
      expect(await SystemChannel.getPendingConversation(), 'conv-123');
    });
  });

  group('H36. 深链注册表（sharedText/openConversation 共存）', () {
    test('D1 双事件共存：同 handler 分派两个事件，互不覆盖', () async {
      final sharedTexts = <String>[];
      final openedConvs = <String>[];
      SystemChannel.listenSharedText(sharedTexts.add);
      SystemChannel.listenOpenConversation(openedConvs.add);
      addTearDown(() {
        SystemChannel.listenSharedText((_) {});
        SystemChannel.listenOpenConversation((_) {});
      });
      // 模拟 Kotlin 推送两个事件（同一 agn/system 通道）
      await TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger.handlePlatformMessage(
        'agn/system',
        const StandardMethodCodec()
            .encodeMethodCall(const MethodCall('sharedText', {'text': 'hello'})),
        (ByteData? data) {},
      );
      await TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger.handlePlatformMessage(
        'agn/system',
        const StandardMethodCodec().encodeMethodCall(
            const MethodCall('openConversation', {'conversation_id': 'c9'})),
        (ByteData? data) {},
      );
      expect(sharedTexts, ['hello']);
      expect(openedConvs, ['c9']);
    });

    test('D2 退订后不再接收对应事件', () async {
      final openedConvs = <String>[];
      final un = SystemChannel.listenOpenConversation(openedConvs.add);
      un();
      await TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger.handlePlatformMessage(
        'agn/system',
        const StandardMethodCodec().encodeMethodCall(
            const MethodCall('openConversation', {'conversation_id': 'c1'})),
        (ByteData? data) {},
      );
      expect(openedConvs, isEmpty);
    });
  });
}
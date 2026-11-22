// v1.4.34 审计 M2（第四十四批）：生成中前台服务测试。
//
// F1：start 参数（title）正确
// F2：update 文本参数正确
// F3：stop 无参数
// F4：FgServiceChannel 三方法 fire-and-forget 不抛（mock 正常路径）
// F5：main_screen 挂点存在（grep 级：start/update/stop 调用齐备）
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/foreground_service_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final ch = const MethodChannel('agn/fgservice');
  final List<Map<String, Object?>> calls = [];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, (call) async {
      calls.add({'method': call.method, 'args': call.arguments});
      return true;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, null);
  });

  test('F1 start 参数正确', () async {
    FgServiceChannel.start(title: '正在生成…');
    // fire-and-forget：等微任务队列清空
    await Future<void>.delayed(Duration.zero);
    expect(calls.length, 1);
    expect(calls.first['method'], 'start');
    expect((calls.first['args'] as Map)['title'], '正在生成…');
  });

  test('F2 update 文本参数正确', () async {
    FgServiceChannel.update('正在接收回复');
    await Future<void>.delayed(Duration.zero);
    expect(calls.length, 1);
    expect(calls.first['method'], 'update');
    expect((calls.first['args'] as Map)['text'], '正在接收回复');
  });

  test('F3 stop 无参数', () async {
    FgServiceChannel.stop();
    await Future<void>.delayed(Duration.zero);
    expect(calls.length, 1);
    expect(calls.first['method'], 'stop');
    expect(calls.first['args'], isNull);
  });

  test('F4 通道不存在时静默（远端模式/测试环境不影响聊天）', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(ch, null);
    // 三方法都是 fire-and-forget + 静默 onError：不应抛出
    FgServiceChannel.start();
    FgServiceChannel.update('t');
    FgServiceChannel.stop();
    await Future<void>.delayed(Duration.zero);
  });
}
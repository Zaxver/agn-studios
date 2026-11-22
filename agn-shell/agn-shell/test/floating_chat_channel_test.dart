// v1.4.34 · 审计 H3（第四十一批）：悬浮聊天通道前端测试。
//
// 覆盖：
// F1) showChat 参数序列化（x/y/w/h/sessions 透传）；
// F2) updateMessages 消息结构（conversationId + role/content 列表）；
// F3) Kotlin→Dart 回调：onChatMessage 分发到注册处理器；
// F4) onConversationSelected 分发；
// F5) 回调幂等安装 + uninstall 后不分发（静默）；
// F6) MissingPluginException 静默回退（isChatShowing → false）。
library;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/floating_chat_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // mock 通道：记录 invoke 调用，可编程返回值。
  final invoked = <Map<String, dynamic>>[];
  Object? Function(MethodCall call)? replyWith;

  setUp(() {
    invoked.clear();
    replyWith = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('agn/floating_chat'),
            (call) async {
      invoked.add({
        'method': call.method,
        'args': call.arguments,
      });
      return replyWith?.call(call);
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('agn/floating_chat'),
            null);
    FloatingChatChannel.uninstall();
  });

  Future<void> pushFromKotlin(String method, Map<String, dynamic> args) async {
    final data = const StandardMethodCodec()
        .encodeMethodCall(MethodCall(method, args));
    await TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .handlePlatformMessage(
      'agn/floating_chat',
      data,
      (ByteData? _) {},
    );
  }

  test('F1 showChat 参数序列化', () async {
    replyWith = (call) => {'ok': true, 'conversationId': 'c1'};
    final r = await FloatingChatChannel.showChat(
      x: 10, y: 20, w: 300, h: 400,
      sessions: const [
        {'id': 'c1', 'title': '会话一'},
        {'id': 'c2', 'title': '会话二'},
      ],
    );
    expect(r?['ok'], isTrue);
    expect(r?['conversationId'], 'c1');
    expect(invoked.single['method'], 'showChat');
    final args = invoked.single['args'] as Map;
    expect(args['x'], 10.0);
    expect(args['y'], 20.0);
    expect(args['w'], 300.0);
    expect(args['h'], 400.0);
    expect((args['sessions'] as List).length, 2);
  });

  test('F2 updateMessages 消息结构', () async {
    replyWith = (call) => {'ok': true};
    final r = await FloatingChatChannel.updateMessages('c1', const [
      FloatingChatMessage(role: 'user', content: 'hi'),
      FloatingChatMessage(role: 'assistant', content: 'hello!'),
    ]);
    expect(r?['ok'], isTrue);
    expect(invoked.single['method'], 'updateMessages');
    final args = invoked.single['args'] as Map;
    expect(args['conversationId'], 'c1');
    final msgs = args['messages'] as List;
    expect((msgs[0] as Map)['role'], 'user');
    expect((msgs[1] as Map)['content'], 'hello!');
  });

  test('F3 onChatMessage 回调分发', () async {
    final received = <String>[];
    FloatingChatChannel.install(
      onMessage: (text, convId) => received.add('$convId:$text'),
    );
    await pushFromKotlin('onChatMessage',
        {'text': '悬浮层输入', 'conversationId': 'c9'});
    expect(received, ['c9:悬浮层输入']);
  });

  test('F4 onConversationSelected 回调分发', () async {
    final selected = <String>[];
    FloatingChatChannel.install(
      onConversationSelected: selected.add,
    );
    await pushFromKotlin('onConversationSelected', {'id': 'c3'});
    expect(selected, ['c3']);
  });

  test('F5 幂等安装 + uninstall 静默', () async {
    var calls = 0;
    FloatingChatChannel.install(onMessage: (_, __) => calls++);
    FloatingChatChannel.install(onMessage: (_, __) => calls++);
    await pushFromKotlin('onChatMessage',
        {'text': 'one', 'conversationId': 'c1'});
    expect(calls, 1); // 后注册覆盖先注册，只调一次
    FloatingChatChannel.uninstall();
    await pushFromKotlin('onChatMessage',
        {'text': 'two', 'conversationId': 'c1'});
    expect(calls, 1); // uninstall 后静默
  });

  test('F6 MissingPluginException 静默回退', () async {
    // 无 mock handler（返回 null 视为未实现）→ isChatShowing false。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('agn/floating_chat'), null);
    expect(await FloatingChatChannel.isChatShowing(), isFalse);
    expect(await FloatingChatChannel.canDrawOverlays(), isFalse);
    expect(await FloatingChatChannel.showChat(), isNull);
  });
}
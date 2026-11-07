/// AGN Shell — 端到端 smoke 测试（v1.2.0：真实后端链路）：
/// OOBE → 主界面 → 真实 agn-server → 假 OpenAI 上游 → 流式回复
///
/// 运行: flutter test
///
/// 测试环境说明：
/// - mock path_provider 的 MethodChannel（指向临时目录），其余插件不参与流程
/// - 权限页通过「稍后再说 / 跳过」按钮绕过（permission_handler 在测试环境无实现）
/// - 聊天走真实 agn-server（test/helpers/test_backend.dart），无本地模拟
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:agn_app/main.dart';
import 'package:agn_app/services/agn_api.dart';
import 'package:agn_app/models/agn_models.dart';
import 'package:agn_app/screens/api_keys_screen.dart';

import 'helpers/test_backend.dart';


/// 等真实 IO（本地回环 HTTP/WS）完成：runAsync 跳出 FakeAsync 消耗真实时间，
/// 再 settle 帧队列。测试真实网络链路必须用这个——纯 pumpAndSettle 等不到 socket。
Future<void> settleReal(WidgetTester t, [int ms = 400]) async {
  await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
  await t.pumpAndSettle();
  // 竞态兜底：真实 IO 的 continuation 可能恰好在 pumpAndSettle 检查
  // "无帧被调度"之后才 setState，再给三轮真实时间 + 泵帧确保收敛
  for (var i = 0; i < 3; i++) {
    await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)));
    await t.pumpAndSettle();
  }
}


/// 等真实链路条件成立。生成中 UI 的转圈是永动帧源，pumpAndSettle 永不收敛，
/// 必须用"runAsync 真实等待 + 单帧泵"轮询，条件满足后才能 settle 收尾。
Future<void> waitUntil(WidgetTester t, bool Function() cond,
    {int timeoutMs = 10000}) async {
  final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
  while (!cond() && DateTime.now().isBefore(deadline)) {
    await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)));
    await t.pump();
  }
  expect(cond(), true, reason: 'waitUntil 超时');
  // 不用 pumpAndSettle 收尾：页面可能仍有永动帧（转圈/WS 重连setState），
  // 有限帧泵足够让当前 UI 状态稳定渲染
  for (var i = 0; i < 3; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  // v1.2.0：全部测试打真实 agn-server —— 必须用 live binding（真实时间/
  // 真实帧/真实 IO）。默认的 automated binding 用 FakeAsync，其假微任务
  // 队列永不 flush，UI 内的真实网络回调永远无法执行。
  LiveTestWidgetsFlutterBinding();
  TestWidgetsFlutterBinding.ensureInitialized();
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TestBackend.start();
    TestBackend.connect(AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}'));
  });

  setUp(() {
    // Mock path_provider — 返回临时目录
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getApplicationDocumentsPath' ||
          call.method == 'getApplicationDocumentsDirectory') {
        return '/tmp/agn-shell-test';
      }
      return null;
    });
  });

  // v1.4.20：Key 状态自动刷新判定回归（纯逻辑，不依赖真实时钟/网络）。
  // 旧实现 `hadCooling && every(coolLeft<=0)` 在多个 Key 到期时间错开时
  // 两个半条件互斥、几乎永不触发，表现为「倒计时完状态不变，必须重进页面」。
  group('v1.4.20 Key 状态自动刷新判定', () {
    ApiKeyInfo mk(String status, {int coolUntil = 0}) => ApiKeyInfo(
          kid: 'k',
          dname: 'k',
          realKey: 'sk-test',
          prov: 'p',
          status: status,
          coolUntil: coolUntil,
        );

    test('全部可用且无限流 → 停止轮询（无常驻空请求）', () {
      expect(needsKeyStatusPoll([mk('available'), mk('available')], 0), isFalse);
    });

    test('单个 Key 冷却中 → 继续轮询', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      expect(
          needsKeyStatusPoll(
              [mk('available'), mk('cooling', coolUntil: now + 3000)], 0),
          isTrue);
    });

    test('多个 Key 到期时间错开 → 仍继续轮询（旧实现此场景永不重取）', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      expect(
          needsKeyStatusPoll([
            mk('cooling', coolUntil: now + 2000), // 先到期
            mk('cooling', coolUntil: now + 90000), // 后到期
            mk('available'),
          ], 0),
          isTrue);
    });

    test('invalid 隔离态 → 继续轮询（旧实现完全不覆盖）', () {
      expect(needsKeyStatusPoll([mk('invalid')], 0), isTrue);
    });

    test('仅 IP 限流 → 继续轮询', () {
      expect(needsKeyStatusPoll([mk('available')], 8), isTrue);
    });

    test('全部恢复为 available → 立即停止轮询', () {
      expect(needsKeyStatusPoll([mk('available'), mk('available')], 0), isFalse);
    });
  });

  testWidgets('shell boot: OOBE -> main screen -> 真实后端流式聊天',
      (WidgetTester tester) async {
    // v1.4.0：后端就绪后才挂载主界面（SplashGate）——测试不走 main() 的
    // _bootBackend，手动置就绪等价于 boot 完成
    AgnApi().backendReady.value = true;
    await tester.pumpWidget(const AgnApp());
    await tester.pump(const Duration(seconds: 1));

    // 1. 首次启动应显示 OOBE 欢迎页（v1.4.0 七步流程）
    expect(find.text('欢迎使用 AGN Studios'), findsOneWidget);

    // 2. 走完 OOBE：v1.4.4 起「下一步」在步骤未完成时置灰（权限/模式/
    //    终端/电池/APIKey 依赖真实授权），测试环境一律点「跳过此步 →」
    for (var i = 0; i < 6; i++) {
      final skip = find.text('跳过此步 →');
      await tester.tap(skip.evaluate().isNotEmpty ? skip : find.text('下一步'));
      await settleReal(tester);
    }
    expect(find.text('全部完成'), findsOneWidget);
    await tester.tap(find.text('开始使用'));
    await settleReal(tester);

    // 3. 进入主界面：顶栏含设置按钮（DEBUG 徽标已移除）
    expect(find.byTooltip('设置'), findsOneWidget);

    // 4. 发送一条消息 → 真实后端 → 假上游 SSE 流式回复
    await tester.enterText(find.byType(TextField).first, '你好');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sendButton')));

    // 等待真实流式输出完成（转圈为永动帧，必须轮询等待而非 settle）。
    // 注意：真实链路极快（回环 RTT + 假上游毫秒级），不应假设能捕捉到
    // 「正在生成」的中间态 —— 只断言最终回复上屏。
    await waitUntil(tester,
        () => find.textContaining(TestBackend.upstreamReply).evaluate().isNotEmpty);

    // 5. done 后对话刷新，假上游的固定回复真实上屏
    expect(find.textContaining(TestBackend.upstreamReply), findsWidgets);
  });
}

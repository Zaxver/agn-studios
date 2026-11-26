// v3 报告 B8（第六十批）前端侧：消息收藏 UI 回归。
// 全链路打真实 agn-server（TestBackend）：API 方法契约 + 收藏页挂载。
// 测试模式与 agn_shell_test.dart 一致：LiveTestWidgetsFlutterBinding
// （真实时间/真实帧/真实 IO）——默认 automated binding 的 FakeAsync 假微任务
// 队列永不 flush，UI 内的真实网络回调永远无法执行。
@Timeout(Duration(seconds: 240))
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/models/agn_models.dart' show ChatMessage;
import 'package:agn_app/services/agn_api.dart';
import 'package:agn_app/screens/message_favorites_screen.dart';
import 'helpers/test_backend.dart';

/// 等真实 IO（本地回环 HTTP）完成：runAsync 跳出 FakeAsync 消耗真实时间，
/// 再 settle 帧队列（照搬 agn_shell_test.dart 的 settleReal）。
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

void main() {
  LiveTestWidgetsFlutterBinding();
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await TestBackend.start();
    TestBackend.connect(AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}'));
  });

  group('B60 API 方法契约（真实后端）', () {
    test('A1 收藏链路：建会话→发消息→收藏→列表→删除', () async {
      final api = AgnApi();
      // 1. 新建会话。
      final conv = await api.createConversation('B60 收藏链路');
      // 2. 追加一条消息。
      await api.appendMessage(
          conv.id,
          ChatMessage(
              id: 'b60-msg-1', role: 'user', content: '值得收藏的内容 b60'));
      // 3. 拉会话拿消息 id。
      final fetched = await api.getConversation(conv.id);
      final msgId = (fetched.messages.first).id;
      // 4. 收藏。
      final add = await api.addMessageFavorite(conv.id, msgId, note: 'b60注');
      expect(add.ok, isTrue, reason: '真实后端收藏应成功');
      expect(add.already, isFalse);
      // 5. 幂等：再收藏同一条 → already=true。
      final again = await api.addMessageFavorite(conv.id, msgId);
      expect(again.ok, isTrue);
      expect(again.already, isTrue);
      // 6. 列表可见（按会话过滤）。
      final list = await api.listMessageFavorites(convId: conv.id);
      expect(list.length, 1);
      expect(list.first['msgId'], msgId);
      expect(list.first['note'], 'b60注');
      // 7. 删除。
      final del = await api.deleteMessageFavorite(
          (list.first['id'] ?? '').toString());
      expect(del, isTrue);
      final after = await api.listMessageFavorites(convId: conv.id);
      expect(after, isEmpty);
    });

    test('A2 如实失败：收藏不存在的消息 → ok=false', () async {
      final api = AgnApi();
      final conv = await api.createConversation('B60 失败链路');
      final r = await api.addMessageFavorite(conv.id, 'no-such-msg');
      expect(r.ok, isFalse, reason: '消息不存在必须如实失败（不伪造成功）');
    });

    test('A3 如实失败：删除不存在的收藏 → false', () async {
      final api = AgnApi();
      expect(await api.deleteMessageFavorite('no-such-fav'), isFalse);
    });
  });

  group('B60 收藏页挂载（真实后端）', () {
    testWidgets('W1 空列表态：页面挂载 + 空态文案', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: MessageFavoritesScreen(api: AgnApi()),
      ));
      await settleReal(tester, 800);
      expect(find.text('收藏夹'), findsOneWidget);
      expect(find.text('暂无收藏（长按消息即可收藏）'), findsOneWidget);
    });

    testWidgets('W2 有收藏时：卡片渲染 + 过滤切换', (tester) async {
      final api = AgnApi();
      final conv = await api.createConversation('B60 页面链路');
      await api.appendMessage(
          conv.id,
          ChatMessage(
              id: 'b60-msg-2',
              role: 'assistant',
              content: 'B60 收藏页测试内容'));
      final fetched = await api.getConversation(conv.id);
      final msgId = (fetched.messages.first).id;
      await api.addMessageFavorite(conv.id, msgId, note: '卡片注');
      await tester.pumpWidget(MaterialApp(
        home: MessageFavoritesScreen(api: api),
      ));
      await settleReal(tester, 800);
      expect(find.text('B60 收藏页测试内容'), findsOneWidget);
      expect(find.text('卡片注'), findsOneWidget);
      // 切到 user 过滤 → 该条是 assistant，应消失（空态）。
      await tester.tap(find.text('用户消息'));
      await settleReal(tester, 400);
      expect(find.text('B60 收藏页测试内容'), findsNothing);
      // 清理。
      final favs = await api.listMessageFavorites(convId: conv.id);
      for (final f in favs) {
        await api.deleteMessageFavorite((f['id'] ?? '').toString());
      }
    });
  });
}
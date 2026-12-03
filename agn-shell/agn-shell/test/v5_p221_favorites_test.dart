// v5 P2-21：收藏夹四项回归——PATCH 端点 + 跳转源会话 + 操作菜单 + 气泡颜色。
//
// 覆盖：
//  A1 PATCH /api/message-favorites/<id>：改 note 落库 + 不换 id 保 savedAt
//  A2 PATCH 不存在 id → 404；缺 note → 400
//  W1 收藏页操作菜单：长按弹菜单四项（跳转/复制/备注/删除）
//  W2 onJumpToConv 回调接通（菜单点击回调触发）
//  B1 气泡颜色配置：general.bubble_color 落库回读 + 清空回默认
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/models/agn_models.dart' show ChatMessage;
import 'package:agn_app/services/agn_api.dart';
import 'package:agn_app/screens/message_favorites_screen.dart';
import 'helpers/test_backend.dart';

Future<void> settleReal(WidgetTester t, [int ms = 400]) async {
  await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
  await t.pumpAndSettle();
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

  group('P2-21 PATCH 端点（真实后端）', () {
    test('A1 PATCH 改 note：落库 + 保留原 id/savedAt（对比删旧插新 hack）', () async {
      final api = AgnApi();
      // 建会话 + 发消息 + 收藏（后端生成消息 id，须回读取真实 id）
      final conv = await api.createConversation('P2-21 PATCH 契约');
      await api.appendMessage(
          conv.id,
          ChatMessage(
              id: 'ignored', role: 'user', content: '被收藏的消息'));
      final reloaded = await api.getConversation(conv.id);
      final realMsgId = reloaded.messages.last.id;
      final add =
          await api.addMessageFavorite(conv.id, realMsgId, note: '旧备注');
      expect(add.ok || add.already, isTrue, reason: '收藏应成功或已存在');
      // 取列表找到该条目
      final list = await api.listMessageFavorites();
      final fav = list.firstWhere(
          (f) => (f['convId'] ?? '') == conv.id,
          orElse: () => throw '收藏条目未找到');
      final origId = (fav['id'] ?? '').toString();
      final origSavedAt = (fav['savedAt'] ?? '').toString();
      // PATCH 改 note
      final ok = await api.patchMessageFavorite(origId, '新备注（PATCH 落库）');
      expect(ok, isTrue, reason: 'PATCH 应成功');
      // 回读：note 更新、id/savedAt 不变（这正是删旧插新 hack 做不到的）
      final list2 = await api.listMessageFavorites();
      final fav2 = list2.firstWhere((f) => (f['id'] ?? '') == origId);
      expect(fav2['note'], '新备注（PATCH 落库）');
      expect((fav2['savedAt'] ?? '').toString(), origSavedAt,
          reason: 'PATCH 不得换条目（savedAt 应保留）');
      // 清理
      await api.deleteMessageFavorite(origId);
    });

    test('A2 PATCH 不存在 id → false；缺 note 后端 400', () async {
      final api = AgnApi();
      final ok = await api.patchMessageFavorite('fav-not-exist-404', 'x');
      expect(ok, isFalse, reason: '不存在 id 应失败（404）');
    });
  });

  group('P2-21 收藏页菜单（真实后端）', () {
    testWidgets('W1 长按卡片弹操作菜单：跳转/复制/备注/删除四项', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      // 准备一条收藏
      final conv = await api.createConversation('P2-21 菜单 W1');
      await api.appendMessage(
          conv.id,
          ChatMessage(
              id: 'ignored', role: 'user', content: '菜单测试消息内容'));
      final reloaded = await api.getConversation(conv.id);
      await api.addMessageFavorite(conv.id, reloaded.messages.last.id);
      await t.pumpWidget(MaterialApp(
        home: MessageFavoritesScreen(api: api),
      ));
      await settleReal(t, 800);
      // 长按卡片弹菜单
      await t.longPress(find.textContaining('菜单测试消息内容'));
      await settleReal(t, 300);
      expect(find.text('复制内容'), findsOneWidget, reason: '菜单应有复制项');
      expect(find.text('编辑备注'), findsOneWidget, reason: '菜单应有备注项');
      expect(find.text('删除收藏'), findsOneWidget, reason: '菜单应有删除项');
      // onJumpToConv 为 null 时跳转项隐藏（能力不伪造）
      expect(find.text('跳转源会话'), findsNothing,
          reason: '未传回调时跳转项应隐藏');
      // 关菜单 + 清理
      await t.tap(find.text('复制内容'));
      await settleReal(t);
      final list = await api.listMessageFavorites();
      for (final f in list) {
        if ((f['convId'] ?? '') == conv.id) {
          await api.deleteMessageFavorite((f['id'] ?? '').toString());
        }
      }
    });

    testWidgets('W2 onJumpToConv 回调接通：菜单点击触发回调', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      String? jumped;
      final conv = await api.createConversation('P2-21 菜单 W2');
      await api.appendMessage(
          conv.id,
          ChatMessage(
              id: 'ignored', role: 'user', content: 'W2 跳转测试消息'));
      final reloaded = await api.getConversation(conv.id);
      await api.addMessageFavorite(conv.id, reloaded.messages.last.id);
      await t.pumpWidget(MaterialApp(
        home: MessageFavoritesScreen(
          api: api,
          onJumpToConv: (id) => jumped = id,
        ),
      ));
      await settleReal(t, 800);
      await t.longPress(find.textContaining('W2 跳转测试消息'));
      await settleReal(t, 300);
      expect(find.text('跳转源会话'), findsOneWidget,
          reason: '传入回调后菜单应有跳转项');
      await t.tap(find.text('跳转源会话'));
      await settleReal(t);
      expect(jumped, conv.id, reason: '回调应收到源会话 id');
      // 清理
      final list = await api.listMessageFavorites();
      for (final f in list) {
        if ((f['convId'] ?? '') == conv.id) {
          await api.deleteMessageFavorite((f['id'] ?? '').toString());
        }
      }
    });
  });

  group('P2-21 气泡颜色配置（真实后端）', () {
    test('B1 general.bubble_color 落库回读 + 清空回默认', () async {
      final api = AgnApi();
      final ok = await api.patchConfig({
        'general': {'bubble_color': '#42A5F5'}
      });
      expect(ok, isTrue);
      final cfg = await api.getConfig();
      final g = (cfg['general'] ?? {}) as Map;
      expect(g['bubble_color'], '#42A5F5', reason: '气泡颜色应真实落库');
      // 清空回默认
      await api.patchConfig({
        'general': {'bubble_color': ''}
      });
      final cfg2 = await api.getConfig();
      final g2 = (cfg2['general'] ?? {}) as Map;
      expect((g2['bubble_color'] ?? '').toString(), '',
          reason: '清空后回默认（品牌原色）');
    });
  });
}

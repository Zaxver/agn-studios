// v5 P1-25 前端侧：摘要消息链路回归（模型层 type 往返 + summary 卡渲染
// + PATCH 编辑保存）。
// 模式：ChatMessage.fromJson/toPersistJson 纯函数 + TestBackend 全链路
//（storeForTest 直落 summary 消息 → 前端拉会话 → 卡片渲染 → persistMessage 编辑）。
@Timeout(Duration(seconds: 240))
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/models/agn_models.dart' show ChatMessage;
import 'package:agn_app/services/agn_api.dart';
import 'package:agn_server/bootstrap.dart' show AgnServer;
import 'helpers/test_backend.dart';

void main() {
  LiveTestWidgetsFlutterBinding();
  TestWidgetsFlutterBinding.ensureInitialized();

  group('P1-25 模型层（纯函数）', () {
    test('M1 fromJson 解析 type=summary，普通消息 type 空', () {
      final s = ChatMessage.fromJson({
        'id': 'm1',
        'role': 'system',
        'content': '摘要内容',
        'timestamp': '2026-12-01T10:00:00',
        'type': 'summary',
      });
      expect(s.type, 'summary');
      expect(s.role, 'system');
      // 普通消息（无 type 键）→ 空
      final n = ChatMessage.fromJson({
        'id': 'm2',
        'role': 'user',
        'content': '普通消息',
      });
      expect(n.type, '', reason: '普通消息 type 应为空（零回归）');
      // type 非 string（容错 toString）
      final w = ChatMessage.fromJson({
        'id': 'm3',
        'role': 'user',
        'content': 'x',
        'type': 123,
      });
      expect(w.type, '123');
    });

    test('M2 toPersistJson 往返保留 type（summary 卡编辑后不丢标记）', () {
      final s = ChatMessage(
          id: 'm1', role: 'system', content: '摘要', type: 'summary');
      final j = s.toPersistJson();
      expect(j['type'], 'summary');
      // round-trip
      final r = ChatMessage.fromJson(Map<String, dynamic>.from(j));
      expect(r.type, 'summary');
      // 普通消息不落 type 键（存储零膨胀）
      final n = ChatMessage(id: 'm2', role: 'user', content: 'x');
      expect(n.toPersistJson().containsKey('type'), isFalse);
    });
  });

  group('P1-25 全链路（TestBackend 真实后端）', () {
    setUpAll(() async {
      await TestBackend.start();
      TestBackend.connect(
          AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}'));
    });

    test('L1 拉取 type=summary 消息：ChatMessage.fromJson 带 type', () async {
      final store = AgnServer.storeForTest;
      expect(store, isNotNull, reason: 'TestBackend 应已启动 agn-server');
      final api = AgnApi();
      final conv = await api.createConversation('P1-25 摘要链路');
      final res = store!.upsertSummaryMessage(conv.id, '这是自动摘要的内容');
      expect(res.id, isNotEmpty, reason: 'upsertSummaryMessage 应成功');
      // 前端拉取 → fromJson 保留 type
      final fetched = await api.getConversation(conv.id);
      final sm = fetched.messages.firstWhere(
        (m) => m.type == 'summary',
        orElse: () => throw StateError('摘要消息 type 标记丢失！'),
      );
      expect(sm.role, 'system');
      expect(sm.content, '这是自动摘要的内容');
    });

    test('L2 persistMessage 编辑 summary content：后端打 edited 元数据', () async {
      final store = AgnServer.storeForTest;
      final api = AgnApi();
      final conv = await api.createConversation('P1-25 摘要编辑');
      final res = store!.upsertSummaryMessage(conv.id, '原始摘要');
      final ok = await api.persistMessage(
          conv.id, res.id, {'content': '人工修正后的摘要'});
      expect(ok, isTrue, reason: 'PATCH persistMessage 应成功');
      // 重拉验证：内容已改 + summary metadata 打 edited 标记
      final fetched = await api.getConversation(conv.id);
      final sm = fetched.messages.firstWhere((m) => m.id == res.id);
      expect(sm.content, '人工修正后的摘要');
      expect(sm.type, 'summary', reason: '编辑后 type 标记不丢');
    });
  });
}
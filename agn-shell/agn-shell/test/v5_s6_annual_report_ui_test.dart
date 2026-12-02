// v5 S-6 前端侧：年度报告 API 契约 + 页面挂载回归。
// 全链路打真实 agn-server（TestBackend）：fetchAnnualReport 契约
// + AnnualReportScreen 挂载（分段卡片渲染）。
// 测试模式与 message_favorites_b60_test.dart 一致：LiveTestWidgetsFlutterBinding。
@Timeout(Duration(seconds: 240))
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/models/agn_models.dart' show ChatMessage;
import 'package:agn_app/services/agn_api.dart';
import 'package:agn_app/screens/annual_report_screen.dart';
import 'helpers/test_backend.dart';

/// 等真实 IO（本地回环 HTTP）完成：runAsync 跳出 FakeAsync 消耗真实时间。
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

  group('S-6 API 契约（真实后端）', () {
    test('A1 fetchAnnualReport 默认当年：13 段契约 + 消息计入', () async {
      final api = AgnApi();
      final conv = await api.createConversation('S-6 年报契约');
      await api.appendMessage(
          conv.id,
          ChatMessage(
              id: 's6-msg-1', role: 'user', content: 'S-6 年报契约消息'));
      final r = await api.fetchAnnualReport();
      expect(r, isNotNull, reason: '当年年报必须有数据');
      final year = DateTime.now().year;
      expect(r!['year'], year);
      expect(r['schemaVersion'], 1);
      for (final k in [
        'window', 'install', 'tokens', 'messages', 'activity', 'hours',
        'firstMessage', 'longestChat', 'topCharacter', 'aiWork', 'tools',
        'creations',
      ]) {
        expect(r.containsKey(k), isTrue, reason: '契约段 $k 缺失');
      }
      final messages = r['messages'] as Map;
      expect((messages['user'] as num) >= 1, isTrue,
          reason: '刚发的消息应计入当年年报');
      // 指定年份同窗口
      final r2 = await api.fetchAnnualReport(year: year);
      expect(r2!['year'], year);
    });

    test('A2 fetchAnnualReport 过去年份：无 per_tool 数据 → tools.total=0', () async {
      final api = AgnApi();
      final r = await api.fetchAnnualReport(year: 2020);
      expect(r, isNotNull, reason: '已开始的历史年份应返回报告（各段 0）');
      final tools = r!['tools'] as Map;
      expect(tools['total'], 0, reason: '2020 无 per_tool 数据');
    });
  });

  group('S-6 页面挂载（真实后端）', () {
    testWidgets('W1 AnnualReportScreen 挂载：分段卡片渲染', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      await t.pumpWidget(MaterialApp(
        home: AnnualReportScreen(api: api),
      ));
      await settleReal(t);
      // 分段卡片标题应渲染（真实数据：刚发的消息计入当年）
      expect(find.textContaining('Token'), findsWidgets,
          reason: 'Token 用量卡片应渲染');
      expect(find.textContaining('消息'), findsWidgets,
          reason: '消息卡片应渲染');
      expect(find.textContaining('活跃'), findsWidgets,
          reason: '活跃卡片应渲染');
    });
  });
}
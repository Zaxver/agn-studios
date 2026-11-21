// v1.4.34 · 审计 2026-11-20 v2 报告（AGN-Studios-三方功能对比与缺漏审计报告-v2.md）
// 第十五批（P1 一项）：M4 三方迁移导入器（Chatbox/CherryStudio/DeepSeek）。
//
// 验证（自包含，纯本地操作）：
//   M4) 三格式导入映射 + role 归一化 + 逐条容错（skipped 计数）+
//       REST 端点（dry_run 预览 / 入库 / 400 未知格式 / 422 空导入不伪造成功）。
library;
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/importer.dart'
    show importFrom, importFromChatbox, importFromCherryStudio, importFromDeepSeek;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v1434-batch15-');
    store = Store(tmp.path)..seed();
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('Chatbox 导入：sessions[].messages[] 映射 + role 归一化', () {
    final r = importFromChatbox({
      'sessions': [
        {
          'name': '会话一',
          'messages': [
            {'role': 'user', 'content': '你好', 'createTime': 1700000000000},
            {'role': 'ai', 'content': '回复一'},
            {'role': 'weird_role', 'content': '未知角色归 system'},
            {'content': ''}, // 空内容 → skipped
            'not-a-map', // 非对象 → skipped
          ],
        },
        {
          'name': '空会话',
          'messages': [],
        },
      ],
    });
    expect(r.imported, 1, reason: '空会话不导入');
    expect(r.skipped, 3, reason: '空消息 + 非对象 + 空会话');
    final conv = r.conversations.first;
    expect(conv['title'], '会话一');
    final msgs = (conv['messages'] as List).cast<Map<String, dynamic>>();
    expect(msgs.length, 3);
    expect(msgs[0]['role'], 'user');
    expect(msgs[1]['role'], 'assistant', reason: 'ai → assistant');
    expect(msgs[2]['role'], 'system', reason: '未知 role 归 system');
    expect(msgs[0]['timestamp'], 1700000000000);
  });

  test('CherryStudio 导入：topics[].messages[] + sessions 兼容键', () {
    final r = importFromCherryStudio({
      'topics': [
        {
          'topicName': '话题A',
          'messages': [
            {'role': 'human', 'content': 'hi'},
            {'role': 'assistant', 'content': 'hello'},
          ],
        },
      ],
    });
    expect(r.imported, 1);
    final msgs = (r.conversations.first['messages'] as List)
        .cast<Map<String, dynamic>>();
    expect(msgs[0]['role'], 'user', reason: 'human → user');
    // sessions 兼容
    final r2 = importFromCherryStudio({
      'sessions': [
        {
          'name': 'S',
          'messages': [
            {'role': 'user', 'content': 'x'},
          ],
        },
      ],
    });
    expect(r2.imported, 1);
  });

  test('DeepSeek 导入：chat_sessions + system_prompt 首条注入', () {
    final r = importFromDeepSeek({
      'chat_sessions': [
        {
          'title': 'DS会话',
          'system_prompt': '你是助手',
          'create_time': '2026-01-01T00:00:00Z',
          'messages': [
            {'role': 'user', 'content': 'q1', 'create_time': '2026-01-01T00:00:01Z'},
            {'role': 'assistant', 'content': 'a1', 'create_time': '2026-01-01T00:00:02Z'},
          ],
        },
      ],
    });
    expect(r.imported, 1);
    final conv = r.conversations.first;
    final msgs = (conv['messages'] as List).cast<Map<String, dynamic>>();
    expect(msgs.length, 3, reason: 'system_prompt + 2 条消息');
    expect(msgs.first['role'], 'system');
    expect(msgs.first['content'], '你是助手');
    expect(conv['title'], 'DS会话');
  });

  test('importFrom 统一分发：未知格式 → 0 导入', () {
    final r = importFrom('unknown', {'sessions': []});
    expect(r.imported, 0);
    expect(r.conversations, isEmpty);
  });

  group('REST /api/import', () {
    late shelf_router.Router router;
    setUp(() {
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });
    Future<Map<String, dynamic>> call(Map<String, dynamic> body) async {
      final req = shelf.Request(
        'POST',
        Uri.parse('http://localhost:11828/api/import'),
        body: jsonEncode(body),
        headers: {'content-type': 'application/json'},
      );
      final res = await router(req);
      return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
    }

    test('正常入库 + dry_run 预览', () async {
      final data = {
        'sessions': [
          {
            'name': 'REST导入',
            'messages': [
              {'role': 'user', 'content': 'm1'},
            ],
          },
        ],
      };
      // dry_run
      final r1 = await call({'format': 'chatbox', 'data': data, 'dry_run': true});
      expect(r1['ok'], isTrue);
      expect(r1['dry_run'], isTrue);
      expect(r1['imported'], 1);
      expect(r1['preview'], isNotEmpty);
      expect(store.conversations.where((c) => (c['title'] ?? '') == 'REST导入'),
          isEmpty, reason: 'dry_run 不入库');
      // 真实入库
      final r2 = await call({'format': 'chatbox', 'data': data});
      expect(r2['ok'], isTrue);
      expect(r2['imported'], 1);
      final imported = store.conversations
          .where((c) => (c['title'] ?? '') == 'REST导入')
          .toList();
      expect(imported, isNotEmpty);
      expect((imported.first['messages'] as List).length, 1);
    });
    test('400 未知格式 / 422 空导入', () async {
      final r1 = await call({'format': 'notepad', 'data': {}});
      expect(r1.containsKey('error'), isTrue);
      final r2 = await call({'format': 'chatbox', 'data': {'sessions': []}});
      expect(r2['ok'], isFalse);
      expect(r2['imported'], 0, reason: '空导入不伪造成功');
    });
  });
}
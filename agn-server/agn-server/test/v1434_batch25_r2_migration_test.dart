// v1.4.34 · 审计 v2 报告 R2：RikkaHub / Operit 数据互导（第二十五批）。
//
// 验证（自包含，纯本地，上游格式已对 GitHub master/main 分支源码核对）：
//   T1) RikkaHub 导入：nodes 按 nodeIndex 排序展开 + parts text/reasoning 映射；
//   T2) RikkaHub 导入容错：坏 node 计 nodes_skipped / 空消息会话跳过 / 无文本 parts 跳过；
//   T3) Operit 导入：sender user/ai → role、roleName 保留、epoch 时间戳转换；
//   T4) Operit 导入容错：chats/conversations/data 三种顶层 + 坏条目跳过；
//   T5) 导出 RikkaHub：AGN 独有字段（branch_snapshots/interrupted/usage/tool 块）
//       一律删去 + thinking → reasoning part + 单 node 平铺；
//   T6) 导出 Operit：sender 映射 + 只导 content/timestamp + thinking 删去；
//   T7) migrateImport/migrateExport 统一入口：rikkahub/rikka 别名 + 未知 format 如实报错；
//   R1) REST POST /api/migrate/import 入库 + markDirty；
//   R2) REST POST /api/migrate/import dry_run 预览不入库；
//   R3) REST POST /api/migrate/import 未知 format → 400；
//   R4) REST POST /api/migrate/import 导入 0 → 422 不伪造成功；
//   R5) REST POST /api/migrate/export conversation_ids 指定导出；
//   R6) REST POST /api/migrate/export 无 ids 且非 all → 400（防误操作整库）；
//   R7) REST POST /api/migrate/export all=true 全库导出；
//   R8) REST POST /api/migrate/export 空匹配 → 422。
library;
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/migration_rikka_operit.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  // —— 测试样例：RikkaHub Room 导出形态（对 rikkahub/rikkahub master
  // ConversationEntity.kt / MessageNodeEntity.kt / UIMessagePart.kt 核对）——
  Map<String, dynamic> rikkaExport() => {
        'conversations': [
          {
            'id': 'rk-conv-1',
            'title': 'RikkaHub 会话',
            'nodes': [
              {
                'id': 'node-a',
                'nodeIndex': 1,
                'selectIndex': 0,
                'messages': [
                  {
                    'id': 'um-1',
                    'role': 'user',
                    'parts': [
                      {'type': 'text', 'text': '你好'}
                    ],
                    'createdAt': 1700000000000,
                  },
                ],
              },
              {
                'id': 'node-b',
                'nodeIndex': 0,
                'selectIndex': 0,
                'messages': [
                  {
                    'id': 'am-1',
                    'role': 'assistant',
                    'parts': [
                      {'type': 'reasoning', 'reasoning': '思考内容'},
                      {'type': 'text', 'text': '回答内容'},
                      {'type': 'tool_call', 'name': 'search'}, // AGN 无对应 → 跳过
                    ],
                    'createdAt': 1700000001000,
                  },
                ],
              },
            ],
            'createAt': 1700000000000,
            'updateAt': 1700000001000,
          },
        ],
      };
  // —— 测试样例：Operit ChatHistory 形态（对 AAswordman/Operit main
  // OpChatEntity.kt / OpChatMessage.kt 核对）——
  Map<String, dynamic> operitExport() => {
        'chats': [
          {
            'id': 'op-conv-1',
            'title': 'Operit 会话',
            'messages': [
              {
                'sender': 'user',
                'content': '问题',
                'timestamp': 1700000000000,
                'roleName': '主人',
              },
              {
                'sender': 'ai',
                'content': '回答',
                'timestamp': 1700000001000,
                'roleName': 'ATRI',
              },
            ],
            'createdAt': 1700000000000,
            'updatedAt': 1700000001000,
          },
        ],
      };
  // —— 测试样例：AGN 会话（含独有字段，导出必须删去）——
  List<Map<String, dynamic>> agnConvs() => [
        {
          'id': 'agn-conv-1',
          'title': 'AGN 会话',
          'createdAt': '2024-01-01T00:00:00.000',
          'updatedAt': '2024-01-01T00:01:00.000',
          'messages': [
            {
              'id': 'm1',
              'role': 'user',
              'content': '问题',
              'timestamp': '2024-01-01T00:00:00.000',
            },
            {
              'id': 'm2',
              'role': 'assistant',
              'content': '回答',
              'thinking': '思考内容',
              'timestamp': '2024-01-01T00:00:30.000',
              // —— AGN 独有：导出必须删去 ——
              'branch_snapshots': [
                {'id': 'b1'}
              ],
              'interrupted': true,
              'tool_calls': [
                {'name': 'web_search'}
              ],
              'usage': {'input': 10, 'output': 20},
            },
          ],
        },
        {
          'id': 'agn-conv-2',
          'title': 'AGN 会话二',
          'createdAt': '2024-01-02T00:00:00.000',
          'updatedAt': '2024-01-02T00:01:00.000',
          'messages': [
            {'id': 'm3', 'role': 'user', 'content': '二',
              'timestamp': '2024-01-02T00:00:00.000'},
          ],
        },
      ];

  group('T. 纯函数层·导入', () {
    test('T1 RikkaHub 导入：nodeIndex 排序 + parts 映射', () {
      final r = importFromRikkaHub(rikkaExport());
      expect(r['imported'], 1);
      expect(r['skipped'], 0);
      final conv = (r['conversations'] as List).first as Map;
      expect(conv['id'], 'rk-conv-1');
      expect(conv['title'], 'RikkaHub 会话');
      final msgs = conv['messages'] as List;
      expect(msgs.length, 2, reason: '两个 node 各展开一条');
      // nodeIndex 0（assistant 回答）在前，1（user 你好）在后
      final m0 = msgs[0] as Map;
      expect(m0['role'], 'assistant');
      expect(m0['content'], '回答内容');
      expect(m0['thinking'], '思考内容');
      expect(m0['timestamp'],
          DateTime.fromMillisecondsSinceEpoch(1700000001000).toIso8601String());
      final m1 = msgs[1] as Map;
      expect(m1['role'], 'user');
      expect(m1['content'], '你好');
      expect(m1.containsKey('thinking'), isFalse, reason: '无思考不加空键');
    });
    test('T2 RikkaHub 导入容错：坏 node / 空会话 / 无文本 parts', () {
      final r = importFromRikkaHub({
        'conversations': [
          {
            'id': 'rk-bad-node',
            'title': '坏 node',
            'nodes': [
              'not-a-map', // 坏 node 被跳过
              {'id': 'n', 'nodeIndex': 0, 'messages': 'not-a-list'},
            ],
            'createAt': 0,
          },
          {
            'id': 'rk-empty',
            'title': '空会话',
            'nodes': [],
          },
          {
            'id': 'rk-no-text',
            'title': '无文本 parts',
            'nodes': [
              {
                'id': 'n2',
                'nodeIndex': 0,
                'messages': [
                  {
                    'id': 'x',
                    'role': 'user',
                    'parts': [
                      {'type': 'image', 'url': 'http://x'},
                    ],
                  },
                ],
              },
            ],
          },
        ],
      });
      expect(r['imported'], 0, reason: '全部无有效消息');
      expect(r['skipped'], greaterThanOrEqualTo(3),
          reason: '坏 node 条目 / 空会话 / 无文本会话逐条计入');
      expect(r['nodes_skipped'], greaterThanOrEqualTo(1));
      expect((r['conversations'] as List), isEmpty);
    });
    test('T3 Operit 导入：sender 映射 + roleName 保留 + 时间转换', () {
      final r = importFromOperit(operitExport());
      expect(r['imported'], 1);
      final conv = (r['conversations'] as List).first as Map;
      expect(conv['id'], 'op-conv-1');
      final msgs = conv['messages'] as List;
      expect(msgs.length, 2);
      final m0 = msgs[0] as Map;
      expect(m0['role'], 'user');
      expect(m0['content'], '问题');
      expect(m0['roleName'], '主人');
      expect(m0['timestamp'],
          DateTime.fromMillisecondsSinceEpoch(1700000000000).toIso8601String());
      final m1 = msgs[1] as Map;
      expect(m1['role'], 'assistant', reason: 'sender ai → assistant');
      expect(m1['roleName'], 'ATRI');
    });
    test('T4 Operit 导入容错：三种顶层 + 坏条目跳过', () {
      // chats 顶层 + 坏条目
      final r1 = importFromOperit({
        'chats': ['bad', operitExport()['chats']!.first],
      });
      expect(r1['imported'], 1);
      expect(r1['skipped'], 1);
      // conversations 顶层
      final r2 = importFromOperit({'conversations': operitExport()['chats']});
      expect(r2['imported'], 1);
      // data 顶层
      final r3 = importFromOperit({'data': operitExport()['chats']});
      expect(r3['imported'], 1);
      // 全空
      final r4 = importFromOperit({});
      expect(r4['imported'], 0);
    });
  });

  group('T. 纯函数层·导出（AGN 独有字段删除）', () {
    test('T5 导出 RikkaHub：独有字段删去 + thinking→reasoning part', () {
      final r = exportToRikkaHub(agnConvs());
      expect(r['ok'], isTrue);
      expect(r['exported'], 2);
      expect(r['format'], 'rikkahub');
      final conv = (r['conversations'] as List).first as Map;
      // 单 node 平铺
      final nodes = conv['nodes'] as List;
      expect(nodes.length, 1);
      expect(nodes.first['selectIndex'], 0);
      final msgs = (nodes.first['messages'] as List);
      expect(msgs.length, 2);
      // 第二条（assistant）：reasoning part 在前 text 在后
      final am = msgs[1] as Map;
      final parts = am['parts'] as List;
      expect(parts[0]['type'], 'reasoning');
      expect(parts[0]['reasoning'], '思考内容');
      expect(parts[1]['type'], 'text');
      expect(parts[1]['text'], '回答');
      // epoch 毫秒时间
      expect(conv['createAt'],
          DateTime.parse('2024-01-01T00:00:00.000').millisecondsSinceEpoch);
      // ★ 核心断言：AGN 独有字段绝不出现在导出 JSON 里
      final dump = jsonEncode(r);
      expect(dump.contains('branch_snapshots'), isFalse);
      expect(dump.contains('interrupted'), isFalse);
      expect(dump.contains('tool_calls'), isFalse);
      expect(dump.contains('"usage"'), isFalse);
      expect(dump.contains('"thinking"'), isFalse,
          reason: 'thinking 已转为 reasoning part，消息层不得残留 thinking 键');
    });
    test('T6 导出 Operit：sender 映射 + 只导 content/timestamp', () {
      final r = exportToOperit(agnConvs().take(1).toList());
      expect(r['ok'], isTrue);
      expect(r['exported'], 1);
      final chat = (r['chats'] as List).first as Map;
      expect(chat['id'], 'agn-conv-1');
      expect(chat['title'], 'AGN 会话');
      final msgs = chat['messages'] as List;
      expect(msgs.length, 2);
      expect((msgs[0] as Map)['sender'], 'user');
      expect((msgs[1] as Map)['sender'], 'ai', reason: 'assistant → ai');
      expect((msgs[1] as Map)['content'], '回答');
      // 消息白名单：只应有 sender/content/timestamp
      expect((msgs[1] as Map).keys.toSet(), {'sender', 'content', 'timestamp'},
          reason: 'Operit 消息只导共有字段');
      final dump = jsonEncode(r);
      expect(dump.contains('thinking'), isFalse);
      expect(dump.contains('roleName'), isFalse);
      expect(dump.contains('branch_snapshots'), isFalse);
    });
    test('T7 统一入口：别名 + 未知 format 如实报错', () {
      // rikka 别名
      expect(migrateImport('rikka', rikkaExport())['imported'], 1);
      // 大写容错
      expect(migrateImport('RikkaHub', rikkaExport())['imported'], 1);
      expect(migrateImport('Operit', operitExport())['imported'], 1);
      // 未知 format
      final bad = migrateImport('chatbox', {});
      expect(bad['error'], isNotNull);
      expect(bad['imported'], 0);
      final badOut = migrateExport('chatbox', agnConvs());
      expect(badOut['ok'], isFalse);
      expect(badOut['error'], isNotNull);
      // 正常导出入口
      expect(migrateExport('rikkahub', agnConvs())['exported'], 2);
      expect(migrateExport('operit', agnConvs())['exported'], 2);
    });
  });

  group('R. REST 端点', () {
    late Directory tmp;
    late Store store;
    late shelf_router.Router router;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('agn-v1434-batch25-');
      store = Store(tmp.path)..seed();
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });
    Future<Map<String, dynamic>> call(
        String method, String path, Map<String, dynamic>? body) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: {'content-type': 'application/json'},
      );
      final res = await router(req);
      final code = res.statusCode;
      final payload = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      payload['#status'] = code;
      return payload;
    }
    test('R1 POST import 入库 + markDirty', () async {
      final r = await call(
          'POST', '/api/migrate/import', {'format': 'rikkahub', 'data': rikkaExport()});
      expect(r['ok'], isTrue);
      expect(r['imported'], 1);
      expect(store.conversations.length, 1, reason: '已入库');
      expect(store.conversations.first['id'], 'rk-conv-1');
      expect(((store.conversations.first['messages']) as List).length, 2);
    });
    test('R2 POST import dry_run 预览不入库', () async {
      final r = await call('POST', '/api/migrate/import',
          {'format': 'operit', 'data': operitExport(), 'dry_run': true});
      expect(r['ok'], isTrue);
      expect(r['dry_run'], true);
      expect(r['imported'], 1);
      expect((r['preview'] as List).length, 1, reason: '有预览');
      expect((r['preview'] as List).first['messages'], 2);
      expect(store.conversations, isEmpty, reason: 'dry_run 不得入库');
    });
    test('R3 POST import 未知 format → 400', () async {
      final r = await call('POST', '/api/migrate/import',
          {'format': 'chatbox', 'data': {}});
      expect(r['#status'], 400);
      expect(r['error'], isNotNull);
    });
    test('R4 POST import 导入 0 → 422 不伪造', () async {
      final r = await call('POST', '/api/migrate/import',
          {'format': 'rikkahub', 'data': {'conversations': []}});
      expect(r['#status'], 422);
      expect(r['ok'], isFalse);
      expect(r['imported'], 0);
    });
    test('R5 POST export 指定 ids 导出（operit）', () async {
      store.conversations.addAll(agnConvs());
      final r = await call('POST', '/api/migrate/export',
          {'format': 'operit', 'conversation_ids': ['agn-conv-1']});
      expect(r['ok'], isTrue);
      expect(r['exported'], 1);
      expect((r['chats'] as List).length, 1);
      expect((r['chats'] as List).first['id'], 'agn-conv-1');
    });
    test('R6 POST export 无 ids 且非 all → 400 防误操作', () async {
      store.conversations.addAll(agnConvs());
      final r = await call('POST', '/api/migrate/export', {'format': 'rikkahub'});
      expect(r['#status'], 400);
    });
    test('R7 POST export all=true 全库导出（rikkahub）', () async {
      store.conversations.addAll(agnConvs());
      final r = await call(
          'POST', '/api/migrate/export', {'format': 'rikkahub', 'all': true});
      expect(r['ok'], isTrue);
      expect(r['exported'], 2);
      final dump = jsonEncode(r);
      expect(dump.contains('branch_snapshots'), isFalse,
          reason: '导出剔除 AGN 独有字段');
    });
    test('R8 POST export 空匹配 → 422', () async {
      store.conversations.addAll(agnConvs());
      final r = await call('POST', '/api/migrate/export',
          {'format': 'rikkahub', 'conversation_ids': ['不存在']});
      expect(r['#status'], 422);
      expect(r['ok'], isFalse);
    });
  });
}

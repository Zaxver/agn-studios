// v4 需求清单八章（第 104 批）：数据导出与导入。
//
// 纯 Dart（package:test）。覆盖：
//  T1) AGN 自有格式导出→导入往返（会话/记忆/配置全量；敏感过滤断言）；
//  T2) 导出敏感过滤：extras.sync/password/secretKey、gateway.auth_token
//      全部不出现在导出产物；keys/vault 根本不存在；
//  T3) 导入去重：同 id 二次导入跳过（skipped 计数）；
//  T4) 事务回滚：导入中途格式错（第 2 条会话坏）→ 无部分写入；
//  T5) DeepSeek 网页端导入：合法（parent_id 链 + fragments 映射 + thinking）
//      / 非法（缺 messages → FormatException 中文报错）；
//  T6) 三家格式导出转换器：dshgo（信封+code 双层可解回、字段映射、
//      空会话边界）、operit/rikkahub 转发既有实现零漂移；
//  R1-R5) REST：GET /api/export、POST /api/import（含回滚）、
//      /api/export/target（dshgo + 未知格式 400 + 防误操作 400）、
//      /api/import/deepseek（合法入库 + 非法 400 + 重复 422）。
library;
@Timeout(Duration(seconds: 240))

import 'dart:convert';
import 'dart:io';
import 'package:agn_server/agn_export.dart';
import 'package:agn_server/deepseek_web_importer.dart';
import 'package:agn_server/export_targets.dart';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/store.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  // —— 构造一个带全字段的 Store 数据集（会话带 meta/goal_state/消息 thinking）——
  Store seedStore() {
    final store = Store(Directory.systemTemp.createTempSync('agn-b104-').path)
      ..seed();
    final conv = store.createConversation('测试会话 α');
    (conv['messages'] as List).addAll(<Map<String, dynamic>>[
      {
        'id': 'm1',
        'role': 'user',
        'content': '你好',
        'timestamp': '2026-01-01T00:00:00.000',
      },
      {
        'id': 'm2',
        'role': 'assistant',
        'content': '回答内容',
        'thinking': '思考过程',
        'timestamp': '2026-01-01T00:00:30.000',
      },
    ]);
    conv['meta'] = {'favorite': true, 'folder': '工作'};
    conv['goal_state'] = {'status': 'active', 'text': '目标 X', 'updated_at': 't'};
    store.memories.add({
      'id': 'mem-1',
      'content': '用户偏好简洁回答',
      'title': '',
      'time': '2026-01-01 00:00',
      'source': '手动添加',
    });
    // 敏感配置（导出必须剔除）
    store.config['extras'] = {
      'sync': {
        'kind': 'webdav',
        'url': 'https://dav.example.com',
        'username': 'u',
        'password': 'SECRET-PASSWORD',
        'secretKey': 'SECRET-KEY',
      },
      'backup': {'enabled': true},
      'quick_phrases': ['在吗'],
    };
    (store.config['gateway'] as Map)['auth_token'] = 'SECRET-TOKEN';
    store.config['general']['theme_mode'] = 'light';
    return store;
  }

  group('T1. AGN 自有格式往返（导出→导入）', () {
    test('导出→导入全量往返：会话/记忆/配置一致，敏感字段被过滤', () {
      final store = seedStore();
      final export = buildAgnExport(
        conversations: store.conversations,
        memories: store.memories,
        config: store.config,
        nowIso: '2026-01-02T00:00:00.000',
      );
      expect(export['format'], 'agn-export');
      expect(export['version'], 1);
      expect((export['conversations'] as List).length, 1);
      expect((export['memories'] as List).length, 1);
      // 敏感过滤断言
      expect(findSensitiveLeaks(export), isEmpty,
          reason: '导出产物不得含敏感字段');
      final cfg = export['config'] as Map;
      final extras = cfg['extras'] as Map?;
      expect(extras, isNotNull, reason: 'quick_phrases 保留 → extras 段在');
      expect(extras!.containsKey('sync'), isFalse);
      expect(extras.containsKey('backup'), isFalse);
      expect(extras['quick_phrases'], ['在吗']);
      expect((cfg['gateway'] as Map).containsKey('auth_token'), isFalse);
      // 导入到空 Store（模拟另一台设备恢复）
      final store2 =
          Store(Directory.systemTemp.createTempSync('agn-b104-restore-').path)
            ..seed();
      var committed = false;
      final r = importAgnExport(export,
          existingConversationIds:
              store2.conversations.map((c) => c['id'].toString()),
          commit: ({required conversations, required memories, required config, personas = const []}) {
        store2.conversations.addAll(conversations);
        store2.memories.addAll(memories);
        mergeConfigInto(store2.config, config);
        committed = true;
      });
      expect(r.ok, isTrue);
      expect(committed, isTrue);
      expect(r.conversationsImported, 1);
      expect(r.memoriesImported, 1);
      expect(r.configMerged, isTrue);
      // 会话字段逐项核对（meta/goal_state/thinking 全保留）
      final restored = store2.conversations.firstWhere(
          (c) => (c['title'] ?? '') == '测试会话 α');
      expect((restored['meta'] as Map)['favorite'], true);
      expect((restored['goal_state'] as Map)['text'], '目标 X');
      final msgs = restored['messages'] as List;
      expect((msgs[1] as Map)['thinking'], '思考过程');
      // 配置合并：theme_mode 覆盖为 light；既有键保留
      expect((store2.config['general'] as Map)['theme_mode'], 'light');
      expect((store2.config['server'] as Map)['remote_port'], 11828);
    });
  });

  group('T2. 敏感过滤专项', () {
    test('config 深层凭据全剔除 + 导出不去触碰 keys/vault', () {
      final store = seedStore();
      final export = buildAgnExport(
          conversations: store.conversations,
          memories: store.memories,
          config: store.config);
      final flat = jsonEncode(export);
      expect(flat.contains('SECRET-PASSWORD'), isFalse);
      expect(flat.contains('SECRET-KEY'), isFalse);
      expect(flat.contains('SECRET-TOKEN'), isFalse);
      expect(export.containsKey('keys'), isFalse);
      expect(export.containsKey('vault'), isFalse);
    });
  });

  group('T3. 导入去重（跳过已存在）', () {
    test('同 id 二次导入跳过 + 文件内重复 id 去重', () {
      final data = {
        'format': 'agn-export',
        'version': 1,
        'conversations': [
          {'id': 'c-1', 'title': 'A', 'messages': []},
          {'id': 'c-2', 'title': 'B', 'messages': []},
        ],
        'memories': [],
        'config': {},
      };
      final importedIds = <String>[];
      final r1 = importAgnExport(data,
          existingConversationIds: const [],
          commit: ({required conversations, required memories, required config, personas = const []}) {
        importedIds.addAll(conversations.map((c) => c['id'].toString()));
      });
      expect(r1.conversationsImported, 2);
      // 第二次导入（c-1 已存在）→ 只导入 c-2
      final r2 = importAgnExport(data,
          existingConversationIds: ['c-1'],
          commit: ({required conversations, required memories, required config, personas = const []}) {
        importedIds.addAll(conversations.map((c) => c['id'].toString()));
      });
      expect(r2.conversationsImported, 1);
      expect(r2.conversationsSkipped, 1);
      // 文件内重复 id：两条同 id 只入一次
      final dup = {
        'format': 'agn-export',
        'version': 1,
        'conversations': [
          {'id': 'x', 'title': 'X1', 'messages': []},
          {'id': 'x', 'title': 'X2', 'messages': []},
        ],
        'memories': [],
        'config': {},
      };
      var n = 0;
      final r3 = importAgnExport(dup,
          commit: ({required conversations, required memories, required config, personas = const []}) {
        n = conversations.length;
      });
      expect(r3.conversationsImported, 1);
      expect(n, 1);
    });
  });

  group('T4. 事务回滚（中途失败无部分写入）', () {
    test('第 2 条会话坏 → commit 不被调用，零写入', () {
      final bad = {
        'format': 'agn-export',
        'version': 1,
        'conversations': [
          {'id': 'ok-1', 'title': '好会话', 'messages': []},
          {'id': '', 'title': '坏会话（缺 id）', 'messages': []},
        ],
        'memories': [],
        'config': {},
      };
      var committed = false;
      final r = importAgnExport(bad,
          commit: ({required conversations, required memories, required config, personas = const []}) {
        committed = true;
      });
      expect(r.ok, isFalse);
      expect(r.error, contains('conversations[1]'));
      expect(committed, isFalse, reason: '校验失败绝不部分写入');
    });
    test('format/version 非法 → 直接拒绝', () {
      var committed = false;
      final r1 = importAgnExport({'format': 'other', 'version': 1},
          commit: ({required conversations, required memories, required config, personas = const []}) {
        committed = true;
      });
      expect(r1.ok, isFalse);
      expect(r1.error, contains("format != 'agn-export'"));
      final r2 = importAgnExport({
        'format': 'agn-export',
        'version': 99,
        'conversations': [],
        'memories': [],
      },
          commit: ({required conversations, required memories, required config, personas = const []}) {
        committed = true;
      });
      expect(r2.ok, isFalse);
      expect(r2.error, contains('高于当前支持'));
      expect(committed, isFalse);
    });
  });

  group('T5. DeepSeek 网页端导入', () {
    // 样例结构对真实导出（export_format_version 3）逐字段核对
    Map<String, dynamic> dsSession() => {
          'id': '66787dec-eeb3-4f78-9a8f-13fe09b00152',
          'title': null,
          'pinned': false,
          'current_message_id': 2,
          'inserted_at': '2025-03-25T14:13:37.434Z',
          'updated_at': '2025-03-25T14:14:14.500Z',
          'messages': [
            {
              'id': 1,
              'parent_id': null,
              'role': 'USER',
              'status': 'FINISHED',
              'thinking_enabled': true,
              'accumulated_token_usage': 191,
              'inserted_at': '2025-03-25T14:13:37.698Z',
              'fragments': [
                {'type': 'REQUEST', 'content': '图1巴士底狱…阅读材料回答'},
              ],
            },
            {
              'id': 2,
              'parent_id': 1,
              'role': 'ASSISTANT',
              'status': 'CONTENT_FILTER',
              'thinking_enabled': true,
              'accumulated_token_usage': 276,
              'inserted_at': '2025-03-25T14:13:37.698Z',
              'fragments': [
                {'type': 'THINK', 'content': '思考链内容', 'elapsed_secs': 1.85},
                {'type': 'RESPONSE', 'content': '正式回答'},
                {'type': 'CONTENT_RISK', 'content': 'AI 生成提示', 'style': 'WARNING'},
                {'type': 'TIP', 'content': '仅前 20 页', 'style': 'INFO'},
              ],
            },
          ],
        };
    test('合法：parent_id 链还原 + fragments 映射 + thinking 保留 + 跳过计数', () {
      final conv = parseDeepSeekWeb(dsSession());
      expect(conv['id'], 'dsweb-66787dec-eeb3-4f78-9a8f-13fe09b00152');
      expect(conv['title'], 'DeepSeek 导入会话', reason: 'title=null 回落默认');
      final msgs = conv['messages'] as List;
      expect(msgs.length, 2);
      final m0 = msgs[0] as Map;
      expect(m0['role'], 'user');
      expect(m0['content'], '图1巴士底狱…阅读材料回答');
      expect(m0['timestamp'], '2025-03-25T14:13:37.698Z');
      final m1 = msgs[1] as Map;
      expect(m1['role'], 'assistant');
      expect(m1['content'], '正式回答');
      expect(m1['thinking'], '思考链内容');
      expect(m1.containsKey('timestamp'), isTrue);
      // CONTENT_RISK/TIP 跳过计数如实上报
      final skipped = conv['ds_skipped_fragments'] as Map?;
      expect(skipped, isNotNull);
      expect(skipped!['CONTENT_RISK'], 1);
      expect(skipped['TIP'], 1);
    });
    test('非法：缺 messages → FormatException 中文报错不伪造', () {
      // 索引条目形态（无 messages）
      expect(
          () => parseDeepSeekWeb({
                'id': 'x',
                'title': '索引条目',
                'message_count': 5,
              }),
          throwsA(isA<FormatException>()
              .having((e) => e.message, 'message', contains('无法识别的 DeepSeek 导出格式'))));
    });
    test('分支树：current_message_id 只沿当前链路（父链回溯）', () {
      final s = dsSession();
      // 构造分支：id=2（当前链）+ id=3（从 1 分叉的废弃分支）
      (s['messages'] as List).add({
        'id': 3,
        'parent_id': 1,
        'role': 'ASSISTANT',
        'inserted_at': '2025-03-25T14:13:40.000Z',
        'fragments': [
          {'type': 'RESPONSE', 'content': '被废弃的分支回答'},
        ],
      });
      final conv = parseDeepSeekWeb(s);
      final msgs = conv['messages'] as List;
      expect(msgs.length, 2, reason: '只保留 current_message_id 链路');
      expect((msgs[1] as Map)['content'], '正式回答');
    });
  });

  group('T6. 三家格式导出转换器', () {
    List<Map<String, dynamic>> agnConvs() => [
          {
            'id': 'agn-c1',
            'title': 'AGN 会话',
            'createdAt': '2026-01-01T00:00:00.000',
            'updatedAt': '2026-01-01T00:01:00.000',
            'messages': [
              {'id': 'm1', 'role': 'user', 'content': '问题',
               'timestamp': '2026-01-01T00:00:00.000'},
              {'id': 'm2', 'role': 'assistant', 'content': '回答', 'thinking': '思考',
               'timestamp': '2026-01-01T00:00:30.000', 'interrupted': true},
              {'id': 'm3', 'role': 'system', 'content': '系统提示不导'},
            ],
          },
          {'id': 'agn-empty', 'title': '空会话', 'messages': []},
        ];
    test('dshgo：信封 + code 双层，可解回且字段映射正确', () {
      final r = exportToTarget('dshgo', agnConvs());
      expect(r['ok'], isTrue);
      expect(r['exported'], 1);
      expect(r['skipped'], 1, reason: '空会话如实跳过');
      final fileText = (r['files'] as List).first as String;
      // 信封层
      final envelope = jsonDecode(fileText.trim()) as Map<String, dynamic>;
      expect(envelope['dshgo'], 2);
      expect(envelope['kind'], 'conversation');
      expect(envelope['name'], 'AGN 会话');
      expect((envelope['code'] as String).contains('.'), isTrue,
          reason: 'code = <data>.<checksum>');
      // 解回正文层（与 dsh-go decodeShareBody 同法：b64url→raw inflate→json）
      final code = envelope['code'] as String;
      final dot = code.indexOf('.');
      final body = ZLibDecoder(raw: true)
          .convert(base64Url.decode(code.substring(0, dot).padRight(
              (code.substring(0, dot).length + 3) ~/ 4 * 4, '=')));
      final share = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
      expect(share['v'], 2);
      expect(share['kind'], 'conversation');
      expect(share['schema'], 1);
      expect(share['title'], 'AGN 会话');
      final entries = share['entries'] as List;
      // system 跳过：只有 user + reply
      expect(entries.length, 2);
      expect((entries[0] as Map)['type'], 'user');
      expect((entries[0] as Map)['text'], '问题');
      expect((entries[0] as Map)['t'], 0);
      final reply = entries[1] as Map;
      expect(reply['type'], 'reply');
      expect(reply['text'], '回答');
      expect(reply['think'], '思考');
      expect(reply['cut'], true, reason: 'interrupted → cut');
      expect(reply['t'], 30000, reason: '相对 start 的毫秒数');
      // 校验和验证（sha256 前 6 字节 base64url）
      final sum = _b64Url(crypto.sha256.convert(body).bytes.sublist(0, 6));
      expect(code.substring(dot + 1), sum);
    });
    test('operit/rikkahub 转发既有 R2 实现（零漂移）', () {
      final ro = exportToTarget('operit', agnConvs());
      expect(ro['format'], 'operit');
      expect(ro['ok'], true);
      final chat = (ro['chats'] as List).first as Map;
      expect(chat['title'], 'AGN 会话');
      expect(((chat['messages'] as List).first as Map)['sender'], 'user');
      final rk = exportToTarget('rikkahub', agnConvs());
      expect(rk['format'], 'rikkahub');
      final rc = (rk['conversations'] as List).first as Map;
      expect(rc['title'], 'AGN 会话');
      expect((rc['nodes'] as List).length, 1);
    });
    test('未知格式如实报错 + 别名归一（dsh-go/dsh_go → dshgo）', () {
      final r = exportToTarget('linecode', []);
      expect(r['ok'], isFalse);
      expect(r['error'], contains('unknown format'));
      expect(exportToTarget('dsh-go', agnConvs())['format'], 'dshgo');
      expect(exportToTarget('DSH_GO', agnConvs())['format'], 'dshgo');
    });
    test('空会话边界：三家均 skipped 不伪造空文件', () {
      final empty = <Map<String, dynamic>>[
        {'id': 'e1', 'title': '空', 'messages': []},
      ];
      expect(exportToTarget('dshgo', empty)['exported'], 0);
      expect(exportToTarget('dshgo', empty)['skipped'], 1);
      expect(exportToTarget('operit', empty)['skipped'], 1);
      expect(exportToTarget('rikkahub', empty)['skipped'], 1);
    });
  });

  group('R. REST 端点（Router 直调）', () {
    late Store store;
    late shelf_router.Router router;
    setUp(() {
      store = Store(Directory.systemTemp.createTempSync('agn-b104-rest-').path)
        ..seed();
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });
    Future<Map<String, dynamic>> call(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null ? null : {'content-type': 'application/json'},
      );
      final res = await router(req);
      final payload = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      payload['#status'] = res.statusCode;
      return payload;
    }
    test('R1 GET /api/export：全量导出 + 敏感自检', () async {
      store.createConversation('REST 会话');
      store.config['extras'] = {
        'sync': {'kind': 'webdav', 'password': 'P'},
      };
      final r = await call('GET', '/api/export');
      expect(r['#status'], 200);
      expect(r['format'], 'agn-export');
      expect((r['conversations'] as List).length, 1);
      // 精确断言：extras 无 sync（凭据段已过滤）
      expect(((r['config'] as Map)['extras'] as Map?) ?? {},
          isNot(containsPair('sync', anything)));
      expect(jsonEncode(r).contains('SECRET'), isFalse);
    });
    test('R2 POST /api/import：导入成功 + 同 id 再导 → skipped', () async {
      final c = store.createConversation('已有会话');
      final r = await call('POST', '/api/import', {
        'format': 'agn-export',
        'version': 1,
        'conversations': [
          {'id': c['id'], 'title': '同名会话跳过', 'messages': []},
          {'id': 'new-1', 'title': '新会话', 'messages': [
            {'id': 'nm1', 'role': 'user', 'content': 'hi'},
          ]},
        ],
        'memories': [
          {'id': 'mm1', 'content': '记忆', 'title': '', 'time': 't', 'source': '导入'},
        ],
        'config': {'general': {'font_scale': '大'}},
      });
      expect(r['#status'], 200);
      expect(r['ok'], true);
      expect(r['conversations_imported'], 1);
      expect(r['conversations_skipped'], 1);
      expect(r['memories_imported'], 1);
      expect(store.conversations.any((x) => x['id'] == 'new-1'), isTrue);
      expect(store.memories.length, 1);
      expect((store.config['general'] as Map)['font_scale'], '大');
      // 第二次导入 → 全部跳过
      final r2 = await call('POST', '/api/import', {
        'format': 'agn-export',
        'version': 1,
        'conversations': [
          {'id': 'new-1', 'title': '新会话', 'messages': []},
        ],
        'memories': [],
      });
      expect(r2['conversations_skipped'], 1);
      expect(r2['conversations_imported'], 0);
    });
    test('R3 POST /api/import 中途坏：400 且零写入（事务回滚）', () async {
      final before = store.conversations.length;
      final r = await call('POST', '/api/import', {
        'format': 'agn-export',
        'version': 1,
        'conversations': [
          {'id': 'will-fail', 'title': 'x', 'messages': []},
          {'title': '缺 id', 'messages': []},
        ],
        'memories': [],
      });
      expect(r['#status'], 400);
      expect(r['ok'], false);
      expect(store.conversations.length, before,
          reason: '校验失败零写入（快照无需动用）');
    });
    test('R4 POST /api/export/target：dshgo 导出 + 未知 400 + 防误操作 400', () async {
      final c = store.createConversation('导出目标会话');
      (c['messages'] as List).addAll(<Map<String, dynamic>>[
        {
          'id': 'r4m1',
          'role': 'user',
          'content': '导出用消息',
          'timestamp': '2026-01-02T00:00:00.000',
        },
      ]);
      final r = await call('POST', '/api/export/target',
          {'format': 'dshgo', 'all': true});
      expect(r['#status'], 200);
      expect(r['exported'], 1);
      expect(((r['files'] as List).first as String).startsWith('{'), isTrue);
      final bad = await call('POST', '/api/export/target',
          {'format': 'linecode', 'all': true});
      expect(bad['#status'], 400);
      final noIds = await call('POST', '/api/export/target', {'format': 'dshgo'});
      expect(noIds['#status'], 400, reason: '不传 ids 且非 all → 400');
      final empty = await call('POST', '/api/export/target',
          {'format': 'dshgo', 'conversation_ids': ['nope']});
      expect(empty['#status'], 422);
    });
    test('R5 POST /api/import/deepseek：合法入库 + 非法 400 + 重复 422', () async {
      final r = await call('POST', '/api/import/deepseek', {
        'data': {
          'id': '66787dec-eeb3-4f78-9a8f-13fe09b00152',
          'title': '网页会话',
          'current_message_id': 2,
          'messages': [
            {'id': 1, 'parent_id': null, 'role': 'USER',
             'inserted_at': '2025-03-25T14:13:37.698Z',
             'fragments': [{'type': 'REQUEST', 'content': '问题'}]},
            {'id': 2, 'parent_id': 1, 'role': 'ASSISTANT',
             'inserted_at': '2025-03-25T14:13:38.698Z',
             'fragments': [{'type': 'RESPONSE', 'content': '回答'}]},
          ],
        },
      });
      expect(r['#status'], 200);
      expect(r['imported'], 1);
      expect(store.conversations.first['title'], '网页会话');
      // 非法
      final bad = await call('POST', '/api/import/deepseek', {
        'data': {'id': 'x', 'message_count': 3},
      });
      expect(bad['#status'], 400);
      expect((bad['error'] as String).contains('无法识别的 DeepSeek 导出格式'), isTrue);
      // 重复
      final dup = await call('POST', '/api/import/deepseek', {
        'data': {
          'id': '66787dec-eeb3-4f78-9a8f-13fe09b00152',
          'title': '重复',
          'messages': [],
        },
      });
      expect(dup['#status'], 422);
    });
  });
}

/// base64url 无填充（与 dsh-go / export_targets _b64 同规则）。
String _b64Url(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');
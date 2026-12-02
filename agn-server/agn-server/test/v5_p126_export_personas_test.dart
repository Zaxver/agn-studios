// v5 P1-26：导出补 personas 段回归测试。
//
// 覆盖：buildAgnExport 带 personas 段（含空）/ importAgnExport 校验导入
// personas / 旧格式无 personas 段零回归 / REST 全链路（GET /api/export
// 含 personas + POST /api/import 落库 + 事务回滚）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/agn_export.dart';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  Map<String, dynamic> convOf(String id) => {
        'id': id,
        'title': 't-$id',
        'createdAt': '2026-01-01T00:00:00',
        'messages': <Map<String, dynamic>>[
          {'id': 'm1', 'role': 'user', 'content': 'hi', 'timestamp': 'now'},
        ],
      };

  group('P1-26 纯函数', () {
    test('T1 buildAgnExport 带 personas 段（有卡导卡；空数组也落段）', () {
      final e = buildAgnExport(
        conversations: [convOf('c1')],
        memories: [
          {
            'id': 'mem1',
            'title': '记忆',
            'content': '内容',
            'createdAt': '2026-01-01T00:00:00',
          }
        ],
        config: <String, dynamic>{'agent': <String, dynamic>{}},
        personas: [
          {'id': 'p1', 'name': '角色A', 'prompt': '你是角色A'},
        ],
      );
      expect(e['personas'], isA<List>());
      expect((e['personas'] as List).length, 1);
      expect(((e['personas'] as List)[0] as Map)['name'], '角色A');
      // 空数组也落段（导入端见段即知语义）
      final e2 = buildAgnExport(
        conversations: [],
        memories: [],
        config: <String, dynamic>{},
        personas: [],
      );
      expect((e2['personas'] as List).isEmpty, isTrue);
    });

    test('T2 importAgnExport 导入 personas（校验 + commit 收到）', () {
      final data = {
        'format': 'agn-export',
        'version': kAgnExportVersion,
        'conversations': [convOf('cx')],
        'memories': <Map<String, dynamic>>[],
        'personas': [
          {'id': 'p1', 'name': '角色B', 'prompt': 'x'},
          {'id': 'p2', 'name': '角色C', 'prompt': 'y'},
        ],
        'config': <String, dynamic>{},
      };
      var gotPersonas = <Map<String, dynamic>>[];
      final r = importAgnExport(
        data,
        commit: ({required conversations, required memories, required config, personas = const []}) {
          gotPersonas = personas;
        },
      );
      expect(r.ok, isTrue);
      expect(r.personasImported, 2);
      expect(gotPersonas.length, 2);
      expect(gotPersonas[0]['name'], '角色B');
    });

    test('T3 旧格式无 personas 段：零回归（空导入成功）', () {
      final data = {
        'format': 'agn-export',
        'version': kAgnExportVersion,
        'conversations': [convOf('cy')],
        'memories': <Map<String, dynamic>>[],
        'config': <String, dynamic>{},
      };
      final r = importAgnExport(
        data,
        commit: ({required conversations, required memories, required config, personas = const []}) {},
      );
      expect(r.ok, isTrue);
      expect(r.personasImported, 0);
    });

    test('T4 personas 段非法类型：拒绝（不静默吞）', () {
      final data = {
        'format': 'agn-export',
        'version': kAgnExportVersion,
        'conversations': [convOf('cz')],
        'memories': <Map<String, dynamic>>[],
        'personas': 'not-a-list',
        'config': <String, dynamic>{},
      };
      final r = importAgnExport(
        data,
        commit: ({required conversations, required memories, required config, personas = const []}) {},
      );
      expect(r.ok, isFalse);
      expect(r.error, contains('personas 应为数组'));
    });
  });

  group('P1-26 REST 全链路', () {
    late Directory tmp;
    late Store store;
    late shelf_router.Router router;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('agn-v5-p126-');
      store = Store(tmp.path)..seed();
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });

    Future<Map<String, dynamic>> call(String method, String path,
        {Object? body}) async {
      final req = shelf.Request(method, Uri.parse('http://localhost:11828$path'),
          body: body == null ? null : jsonEncode(body));
      final resp = await router.call(req);
      return {
        'status': resp.statusCode,
        'json': jsonDecode(await resp.readAsString()),
      };
    }

    test('I1 GET /api/export 含 personas；POST /api/import 导入落库', () async {
      // 造数据：角色卡 + 会话（seed 预置 1 张 default 卡 → 导出含 2 张）
      store.personas.add({'id': 'p1', 'name': '导出角色', 'prompt': 'x'});
      store.conversations.add(convOf('c-exp'));
      var r = await call('GET', '/api/export');
      expect(r['status'], 200);
      final export = r['json'] as Map<String, dynamic>;
      expect(export['personas'], isA<List>(),
          reason: '导出应含 personas 段');
      expect((export['personas'] as List).length, 2,
          reason: 'default 预置卡 + 新增卡');

      // 新 store 导入：personas 落库
      final tmp2 = Directory.systemTemp.createTempSync('agn-v5-p126-2');
      addTearDown(() => tmp2.deleteSync(recursive: true));
      final store2 = Store(tmp2.path)..seed();
      final router2 = shelf_router.Router();
      ApiExtras(store2).register(router2);
      Future<Map<String, dynamic>> call2(String method, String path,
          {Object? body}) async {
        final req = shelf.Request(
            method, Uri.parse('http://localhost:11828$path'),
            body: body == null ? null : jsonEncode(body));
        final resp = await router2.call(req);
        return {
          'status': resp.statusCode,
          'json': jsonDecode(await resp.readAsString()),
        };
      }

      final ri = await call2('POST', '/api/import', body: export);
      expect(ri['status'], 200);
      final ij = ri['json'] as Map<String, dynamic>;
      expect(ij['ok'], isTrue);
      // store2.seed 预置了 p-default → 导入时按 id 去重：
      // 新卡「导出角色」导入 1，default 卡被 skip
      expect(ij['personas_imported'], 1, reason: 'default 重复卡应被去重跳过');
      expect(ij['personas_skipped'], 1);
      expect(store2.personas.length, 2, reason: '预置 default + 导入的导出角色');
      expect(store2.personas.any((p) => p['name'] == '导出角色'), isTrue);
      // 会话同链路验证
      expect(ij['conversations_imported'], 1);
      expect(store2.conversations.length, 1);
    });
  });
}
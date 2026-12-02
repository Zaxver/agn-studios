// v5 子代理 + Patch 域批（P0-1/2 + P1-16/17 + P2-1/30/31）后端测试。
//
// 验证（自包含：本地临时 dataDir + mock 上游 HTTP + shelf Router 直调）：
//  S1) 子会话纯函数层（sub_agent_session.dart）：创建/追加/收尾/子会话
//      树派生（P0-1/P0-2 数据层）；
//  S2) delegateToSubAgent 子会话化 + sa_ 事件转发（P0-1/P2-1）+ 结果带
//      sub_conv_id——mock 上游两轮（工具调用 → 纯文本）；
//  S3) /api/agents/children 树端点（P0-2）：按 parent 查询子会话节点；
//  S4) patch integrity（P2-31）：未声明 → notDeclared；声明匹配 →
//      matched；声明不匹配 → 导入明确拒绝；sha256- 前缀宽容；
//  S5) 激活确认闸（P1-17）：缺 confirm → 403；confirm=true → 200；
//      3s 冷却内连点 → 403；
//  S6) 事件环 + /api/patches/events 轮询（P1-16）：run 后事件可见、
//      since 增量、容量截断；
//  S7) rollback（P2-30）：REST 回滚 → 文件恢复原内容 + 状态 aborted。
@Timeout(Duration(seconds: 240))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/api_v1428.dart' show ApiV1428;
import 'package:agn_server/llm.dart';
import 'package:agn_server/patch_engine.dart';
import 'package:agn_server/store.dart';
import 'package:agn_server/sub_agent_session.dart' as sas;
import 'package:archive/archive.dart' as ziparc;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

/// 构造一个 patch zip 字节（[payloadHashable] 为 false 时用于纯 noop 包）。
Uint8List buildPatchZip(Map<String, dynamic> manifest,
    {Map<String, List<int>>? extra}) {
  final archive = ziparc.Archive();
  final bytes =
      utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest));
  archive.addFile(ziparc.ArchiveFile('manifest.json', bytes.length, bytes));
  extra?.forEach((k, v) {
    archive.addFile(ziparc.ArchiveFile(k, v.length, v));
  });
  return Uint8List.fromList(ziparc.ZipEncoder().encode(archive)!);
}

/// 计算 payload 条目联合 hash（与 patch_engine._patchPayloadSha256 同语义；
/// 测试侧重算：zip 内除 manifest.json 外条目按名排序「名+hash」拼接总 hash）。
String payloadSha256Of(Uint8List zipBytes) {
  final archive = ziparc.ZipDecoder().decodeBytes(zipBytes);
  final entries = <MapEntry<String, List<int>>>[];
  for (final f in archive.files) {
    if (f.isFile != true) continue;
    final name = f.name.replaceAll('\\', '/');
    if (name.split('/').last.toLowerCase() == 'manifest.json') continue;
    entries.add(MapEntry(name, f.content as List<int>));
  }
  entries.sort((a, b) => a.key.compareTo(b.key));
  final buf = StringBuffer();
  for (final e in entries) {
    buf.write(e.key);
    buf.write('\n');
    buf.write(patchSha256Hex(e.value));
    buf.write('\n');
  }
  return patchSha256Hex(utf8.encode(buf.toString()));
}

Map<String, dynamic> validManifest({int steps = 3}) => <String, dynamic>{
      'id': 'demo-patch',
      'name': '演示补丁',
      'version': '1.0.0',
      'description': 'v5 测试包',
      'steps': [
        for (var i = 0; i < steps; i++)
          <String, dynamic>{
            'id': 's$i',
            'name': '第${i + 1}步',
            'action': 'noop',
            'target': '',
          }
      ],
    };

void main() {
  late Directory tmp;
  late Store store;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v5-subagent-');
    store = Store(tmp.path)..seed();
  });
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  // ---------- S1：子会话纯函数层（P0-1/P0-2 数据层） ----------
  group('S1: 子会话层（sub_agent_session.dart）', () {
    test('T1: 创建 → group/parent/meta 落库；追加消息；收尾', () {
      final conv = sas.createSubAgentConversation(store,
          parentConvId: 'parent-conv',
          agentId: 'helper',
          task: '任务甲',
          depth: 0);
      expect(conv['group'], '子代理');
      expect(conv['parent'], 'parent-conv');
      expect(sas.isSubAgentConversation(conv), isTrue);
      final sa = sas.subAgentMetaOf(conv)!;
      expect(sa['agent_id'], 'helper');
      expect(sa['depth'], 0);
      expect(sa.containsKey('status'), isFalse,
          reason: '初始状态 running 由视图层默认提供，不预写');

      final id = conv['id'] as String;
      sas.appendSubAgentTurn(store, id,
          role: 'assistant', content: '中间结果', type: 'sub_round');
      final conv2 = store.convById(id)!;
      final msgs = conv2['messages'] as List;
      expect(msgs.length, 1);
      expect((msgs.last as Map)['role'], 'assistant');
      expect((msgs.last as Map)['type'], 'sub_round');

      sas.finishSubAgentConversation(store, id,
          ok: true, rounds: 2, elapsedMs: 123, summary: '全部完成');
      final conv3 = store.convById(id)!;
      expect(sas.subAgentMetaOf(conv3)!['status'], 'done');
      expect(sas.subAgentMetaOf(conv3)!['rounds'], 2);
      final msgs3 = conv3['messages'] as List;
      expect((msgs3.last as Map)['type'], 'delegation_result');
      expect(((msgs3.last as Map)['content'] as String), contains('全部完成'));
    });

    test('T2: subAgentChildIds 按 createdAt 正序派生子会话树', () {
      final c1 = sas.createSubAgentConversation(store,
          parentConvId: 'main', agentId: 'a1', task: 't1', depth: 0);
      final c2 = sas.createSubAgentConversation(store,
          parentConvId: 'main', agentId: 'a2', task: 't2', depth: 0);
      final ids = sas.subAgentChildIds(
          store.conversations.cast<Map<String, dynamic>>(), 'main');
      expect(ids, [c1['id'], c2['id']]);
      expect(
          sas.subAgentChildIds(
              store.conversations.cast<Map<String, dynamic>>(), 'other'),
          isEmpty);
    });

    test('T3: subAgentNodeOf 节点视图（P0-2 树数据）', () {
      final conv = sas.createSubAgentConversation(store,
          parentConvId: 'p', agentId: 'helper', task: 'task', depth: 1);
      final node = sas.subAgentNodeOf(conv);
      expect(node['id'], conv['id']);
      expect(node['agent_id'], 'helper');
      expect(node['status'], 'running', reason: '未收尾默认 running');
      expect(node['depth'], 1);
    });
  });

  // ---------- S2：delegateToSubAgent 子会话化 + sa_ 事件 ----------
  group('S2: delegateToSubAgent 子会话化（P0-1/P2-1）', () {
    late HttpServer server;
    late String base;
    final List<Map<String, dynamic>> queue = <Map<String, dynamic>>[];

    Map<String, dynamic> toolCall(String name, Map<String, dynamic> args) =>
        <String, dynamic>{
          'role': 'assistant',
          'content': '',
          'tool_calls': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'call_x',
              'type': 'function',
              'function': <String, dynamic>{
                'name': name,
                'arguments': jsonEncode(args),
              },
            },
          ],
        };

    Map<String, dynamic> text(String content) => <String, dynamic>{
          'role': 'assistant',
          'content': content,
        };

    setUp(() async {
      queue.clear();
      server = await HttpServer.bind('127.0.0.1', 0);
      base = 'http://127.0.0.1:${server.port}/v1';
      server.listen((HttpRequest req) async {
        await utf8.decoder.bind(req).join();
        final msg = queue.isNotEmpty
            ? queue.removeAt(0)
            : text('SUB_AGENT_FINAL');
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{'message': msg, 'finish_reason': 'stop'}
          ],
        }));
        await req.response.close();
      });
    });

    tearDown(() async => server.close(force: true));

    Store seedStore() {
      final s = Store(Directory.systemTemp.createTempSync('agn-v5-s2-').path)
        ..seed();
      s.providers.add(<String, dynamic>{
        'name': 'P1',
        'base': base,
        'protocol': 'openai_chat',
      });
      s.models.add(<String, dynamic>{
        'id': 'm1',
        'prov': 'P1',
        'on': true,
        'ctx': 4096,
      });
      s.keys.add(<String, dynamic>{
        'kid': 'k1',
        'realKey': 'KEY',
        'prov': 'P1',
        'status': 'available',
        'req': 0,
        'ok': 0,
        'fail': 0,
      });
      s.config['extras'] = <String, dynamic>{
        'v1428': <String, dynamic>{
          'sub_agents': <dynamic>[
            <String, dynamic>{
              'id': 'researcher',
              'name': '研究员',
              'description': '检索',
              'tools': <String>['query_memory'],
              'permissions': <String>['query_memory'],
              'maxDepth': 2,
            },
          ],
        },
      };
      return s;
    }

    test('T1: 真两轮 → 子会话落库 + sa_ 事件 + sub_conv_id', () async {
      queue.add(toolCall('query_memory', <String, dynamic>{'query': 'x'}));
      queue.add(text('FINAL_OUTPUT'));
      final s = seedStore();
      final events = <Map<String, dynamic>>[];
      final r = await LlmService(s).delegateToSubAgent(
        agentId: 'researcher',
        task: '整理记忆',
        depth: 0,
        onEvent: events.add,
      );
      expect(r['ok'], true);
      expect(r['sub_conv_id'], isA<String>(),
          reason: 'P0-1：结果必须携带子会话 id');
      final subId = r['sub_conv_id'] as String;
      final convs = s.conversations
          .whereType<Map>()
          .map((c) => Map<String, dynamic>.from(c))
          .toList();
      expect(convs.any((c) => c['id'] == subId), isTrue);
      final sub = convs.firstWhere((c) => c['id'] == subId);
      final msgs = sub['messages'] as List;
      expect(msgs.any((m) => (m as Map)['type'] == 'sub_round'), isTrue,
          reason: '每轮上游回复落库（sub_round）');
      expect(msgs.any((m) => (m as Map)['role'] == 'tool'), isTrue,
          reason: '工具执行结果落库（role=tool）');
      expect(
          msgs.any((m) => (m as Map)['type'] == 'delegation_result'), isTrue,
          reason: '收尾摘要落库');
      // P2-1：sa_ 前缀事件转发。
      expect(events.where((e) => e['type'] == 'sa_tool_call'), isNotEmpty);
      expect(events.where((e) => e['type'] == 'sa_tool_result'), isNotEmpty);
      expect(r['mode'], 'multi_round_tool_loop');
    });

    test('T2: 上游直接文本（无工具轮）→ 子会话仍建 + sa_round 事件', () async {
      final s = seedStore();
      final events = <Map<String, dynamic>>[];
      final r = await LlmService(s).delegateToSubAgent(
        agentId: 'researcher',
        task: '整理记忆',
        depth: 0,
        onEvent: events.add,
      );
      expect(r['ok'], true);
      expect(r['sub_conv_id'], isA<String>());
      // P2-1：纯文本轮也有 sa_round 心跳事件。
      expect(events.where((e) => e['type'] == 'sa_round'), isNotEmpty);
      final subId = r['sub_conv_id'] as String;
      final conv = s.conversations
          .whereType<Map>()
          .map((c) => Map<String, dynamic>.from(c))
          .firstWhere((c) => c['id'] == subId);
      expect(sas.subAgentMetaOf(conv)!['status'], 'done');
    });
  });

  // ---------- S3：/api/agents/children 树端点（P0-2 REST） ----------
  group('S3: /api/agents/children 树端点（P0-2）', () {
    late shelf_router.Router router;
    setUp(() {
      router = shelf_router.Router();
      ApiExtras(store).register(router);
      ApiV1428(store).register(router); // /api/agents/* 在 v1428 路由域
    });

    Future<shelf.Response> callResp(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null ? null : {'content-type': 'application/json'},
      );
      return router(req);
    }

    test('T1: 缺 parent 参数 → 400', () async {
      final res = await callResp('GET', '/api/agents/children');
      expect(res.statusCode, 400);
    });

    test('T2: 两个子会话 → 按 parent 查询返回节点列表（正序）', () async {
      sas.createSubAgentConversation(store,
          parentConvId: 'main', agentId: 'a1', task: 't1', depth: 0);
      sas.createSubAgentConversation(store,
          parentConvId: 'main', agentId: 'a2', task: 't2', depth: 0);

      final res = await callResp('GET', '/api/agents/children?parent=main');
      expect(res.statusCode, 200);
      final body =
          jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect(body['ok'], isTrue);
      expect(body['parent'], 'main');
      expect(body['total'], 2);
      final children = body['children'] as List;
      expect(children.length, 2);
      expect((children[0] as Map)['agent_id'], 'a1');
      expect((children[1] as Map)['agent_id'], 'a2');
      expect(((children[0] as Map)['id'] as String), startsWith('sub-'));
    });

    test('T3: 无子会话 → 空列表 + total 0', () async {
      final res = await callResp('GET', '/api/agents/children?parent=none');
      expect(res.statusCode, 200);
      final body =
          jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect(body['ok'], isTrue);
      expect(body['children'], isEmpty);
      expect(body['total'], 0);
    });
  });

  // ---------- S4：patch integrity（P2-31） ----------
  group('S4: patch integrity（P2-31）', () {
    late PatchEngine engine;
    setUp(() => engine = PatchEngine(store));

    test('T1: 未声明 integrity → notDeclared（向后兼容）', () {
      final m = validManifest();
      final zip = buildPatchZip(m);
      final check = checkPatchIntegrity(m, zip);
      expect(check.declared, isFalse);
      expect(check.ok, isTrue);
    });

    test('T2: 声明匹配（裸 hex，payload 联合 hash）→ matched + 导入成功',
        () async {
      // payload：一个 assets 条目（integrity 声明 payload 联合 hash）。
      final m = validManifest();
      final zip = buildPatchZip(m, extra: {
        'assets/blob.bin': [1, 2, 3],
      });
      m['integrity'] = payloadSha256Of(zip);
      final zip2 = buildPatchZip(m, extra: {
        'assets/blob.bin': [1, 2, 3],
      });
      final check = checkPatchIntegrity(m, zip2);
      expect(check.declared, isTrue);
      expect(check.ok, isTrue);
      final pkg = await engine.importZip(zip2);
      expect(pkg.id, 'demo-patch');
    });

    test('T3: 声明不匹配 → 导入明确拒绝', () async {
      final m = validManifest();
      final zip = buildPatchZip(m);
      m['integrity'] = patchSha256Hex(utf8.encode('tampered'));
      final zip2 = buildPatchZip(m);
      final check = checkPatchIntegrity(m, zip2);
      expect(check.declared, isTrue);
      expect(check.ok, isFalse);
      expect(check.error, contains('不匹配'));
      await expectLater(
          engine.importZip(zip2),
          throwsA(isA<PatchEngineException>().having(
              (e) => e.message, 'message', contains('integrity'))));
    });

    test('T4: sha256- 前缀宽容（对齐 npm 习惯）', () {
      final m = validManifest();
      final zip = buildPatchZip(m, extra: {
        'assets/blob.bin': [9, 9],
      });
      m['integrity'] = 'sha256-${payloadSha256Of(zip)}';
      final zip2 = buildPatchZip(m, extra: {
        'assets/blob.bin': [9, 9],
      });
      expect(checkPatchIntegrity(m, zip2).ok, isTrue);
    });

    test('T5: patchSha256Hex 已知向量', () {
      expect(patchSha256Hex(const []),
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
      expect(patchSha256Hex(utf8.encode('abc')),
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    });
  });

  // ---------- S5：激活确认闸（P1-17） ----------
  group('S5: 激活确认闸（P1-17）', () {
    late shelf_router.Router router;
    setUp(() {
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });

    Future<shelf.Response> callResp(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null ? null : {'content-type': 'application/json'},
      );
      return router(req);
    }

    Future<void> importDemo() async {
      final res = await callResp('POST', '/api/patches/import',
          {'zip_base64': base64Encode(buildPatchZip(validManifest(steps: 1)))});
      expect(res.statusCode, 200);
    }

    test('T1: 缺 confirm → 403', () async {
      await importDemo();
      expect(
          (await callResp('POST', '/api/patches/demo-patch/activate'))
              .statusCode,
          403);
    });

    test('T2: confirm=true → 200 激活成功', () async {
      await importDemo();
      expect(
          (await callResp('POST', '/api/patches/demo-patch/activate',
                  {'confirm': true}))
              .statusCode,
          200);
    });

    test('T3: 3 秒冷却内连点 → 403 + 明确错误', () async {
      await importDemo();
      await callResp(
          'POST', '/api/patches/demo-patch/activate', {'confirm': true});
      final res = await callResp(
          'POST', '/api/patches/demo-patch/activate', {'confirm': true});
      expect(res.statusCode, 403);
      final body =
          jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect(body['error'], contains('频繁'));
    });
  });

  // ---------- S6：事件环 + /api/patches/events（P1-16） ----------
  group('S6: 事件环 + /api/patches/events（P1-16）', () {
    late shelf_router.Router router;
    setUp(() {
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
      final txt = await res.readAsString();
      return txt.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(txt) as Map<String, dynamic>;
    }

    test('T1: run 后事件可见 + since 增量拉取', () async {
      await call('POST', '/api/patches/import',
          {'zip_base64': base64Encode(buildPatchZip(validManifest(steps: 2)))});
      await call('POST', '/api/patches/run', {'id': 'demo-patch'});

      final e1 = await call('GET', '/api/patches/events?since=0');
      expect(e1['ok'], isTrue);
      final events1 = e1['events'] as List;
      expect(events1, isNotEmpty);
      expect((events1.first as Map)['phase'], 'start');
      expect((events1.last as Map)['phase'], 'done');
      expect(events1.where((e) => (e as Map)['phase'] == 'step').length, 2);
      final seqs = events1.map((e) => (e as Map)['seq'] as int).toList();
      for (var i = 1; i < seqs.length; i++) {
        expect(seqs[i], greaterThan(seqs[i - 1]));
      }

      final e2 = await call('GET', '/api/patches/events?since=${seqs.last}');
      expect((e2['events'] as List), isEmpty);
      final e3 = await call('GET', '/api/patches/events?since=0');
      expect((e3['events'] as List).length, events1.length);
    });

    test('T2: 事件环容量截断（256 上限防泄漏）', () async {
      await call('POST', '/api/patches/import', {
        'zip_base64': base64Encode(buildPatchZip(validManifest(steps: 300)))
      });
      await call('POST', '/api/patches/run', {'id': 'demo-patch'});
      final e = await call('GET', '/api/patches/events?since=0');
      final events = e['events'] as List;
      expect(events.length, lessThanOrEqualTo(256));
      expect(e['next_seq'], greaterThan(256));
      expect((events.last as Map)['phase'], 'done',
          reason: '截断保最近——done 事件必须在窗口内');
    });

    test('T3: 未 run 前（引擎已挂接）查询 → 空事件 + next_seq=0', () async {
      final e = await call('GET', '/api/patches/events?since=0');
      expect(e['ok'], isTrue);
      expect(e['events'], isEmpty);
      expect(e['next_seq'], 0);
    });
  });

  // ---------- S7：rollback（P2-30） ----------
  group('S7: rollback（P2-30）', () {
    late shelf_router.Router router;
    setUp(() {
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
      final txt = await res.readAsString();
      return txt.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(txt) as Map<String, dynamic>;
    }

    test('T1: run 后 rollback → 文件恢复原内容 + 状态 aborted', () async {
      final orig = File('${store.dataDir}/settings.json')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{"orig":true}');
      final m = validManifest(steps: 1);
      (m['steps'] as List)[0] = {
        'id': 's0',
        'name': '改配置',
        'action': 'write_file',
        'target': 'settings.json',
        'content': '{"patched":true}',
      };
      await call('POST', '/api/patches/import',
          {'zip_base64': base64Encode(buildPatchZip(m))});
      await call('POST', '/api/patches/run', {'id': 'demo-patch'});
      expect(orig.readAsStringSync(), '{"patched":true}',
          reason: 'run 后文件应被补丁改写');

      final rb = await call('POST', '/api/patches/demo-patch/rollback');
      expect(rb['ok'], isTrue);
      expect(rb['rolled_back'], isTrue);
      expect(orig.readAsStringSync(), '{"orig":true}',
          reason: 'rollback 后应恢复原文件内容');

      final st = await call('GET', '/api/patches/state');
      expect((st['state'] as Map)['status'], 'aborted');

      final rb2 = await call('POST', '/api/patches/demo-patch/rollback');
      expect(rb2['ok'], isTrue);
    });

    test('T2: rollback 事件可见（phase=rollback）', () async {
      await call('POST', '/api/patches/import',
          {'zip_base64': base64Encode(buildPatchZip(validManifest(steps: 1)))});
      await call('POST', '/api/patches/run', {'id': 'demo-patch'});
      final rb = await call('POST', '/api/patches/demo-patch/rollback');
      expect(rb['ok'], isTrue);
      final e = await call('GET', '/api/patches/events?since=0');
      expect((e['events'] as List)
          .where((ev) => (ev as Map)['phase'] == 'rollback'), isNotEmpty);
    });
  });
}
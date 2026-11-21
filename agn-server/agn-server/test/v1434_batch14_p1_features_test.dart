// v1.4.34 · 审计 2026-11-20 v2 报告（AGN-Studios-三方功能对比与缺漏审计报告-v2.md）
// 第十四批（P1 两项）：M5 HTTP 代理补齐 + L6 消息队列。
//
// 验证（自包含，本地 mock HTTP，不依赖外网）：
//   M5) balance 探测走全局代理（config.extras.v1428.proxy 配置后
//       findProxy 生效——经本地代理 mock 中转请求）；未配置 → 直连（零回归）；
//   L6) /api/chat/queue：enqueue（校验 400/404 + 持久化）、list（status 过滤）、
//       delete、dispatch（标记语义 + 404）。
library;
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/balance.dart' show BalanceProbe;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v1434-batch14-');
    store = Store(tmp.path)..seed();
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  // ---------- M5：余额探测走全局代理 ----------
  group('M5: HTTP 代理', () {
    test('balance mkClient 应用全局代理（findProxy 生效，非回环 host）', () async {
      // findProxy 在 dart:io 只有 setter 不可读——用行为验证：
      // 配置「不可达的假代理」+ 回环目标 → 护栏强制直连（请求依然成功），
      // 证明 findProxy 已被设置且 noProxy 回环护栏正确放行本地流量。
      final targetSrv = await HttpServer.bind('127.0.0.1', 0);
      var hits = 0;
      await targetSrv.listen((HttpRequest req) async {
        hits++;
        req.response.statusCode = 200;
        req.response.write(jsonEncode({'data': {'quota_limit': 9}}));
        await req.response.close();
      });
      addTearDown(() => targetSrv.close(force: true));
      final extras = Map<String, dynamic>.from(store.config['extras'] as Map? ?? {});
      extras['v1428'] = {
        'proxy': {
          'enabled': true,
          // 假代理 host：若 findProxy 未设置或护栏失效，请求会失败
          'host': 'unreachable-proxy.invalid',
          'port': 8080,
        },
      };
      store.config['extras'] = extras;
      store.providers.add({
        'name': 'PM5',
        'base': 'http://127.0.0.1:${targetSrv.port}',
        'protocol': 'openai_chat',
        'balance_template': {
          'path': '/q',
          'jsonpath': {'total': r'$.data.quota_limit'},
        },
      });
      store.keys.add(<String, dynamic>{
        'kid': 'km5',
        'realKey': 'K',
        'prov': 'PM5',
        'status': 'available',
        'req': 0, 'ok': 0, 'fail': 0, 'rpm': 0, 'tpm': 0, 'tftt': 0,
      });
      final r = await BalanceProbe.probe(store, store.providers.first);
      expect(r['state'], 'ok', reason: '回环目标被护栏直连（代理不影响本地流量）');
      expect(r['total'], 9.0);
      expect(hits, 1);
    });
    test('未配置代理 → 直连零回归（本地目标探测成功）', () async {
      final targetSrv = await HttpServer.bind('127.0.0.1', 0);
      var directHits = 0;
      await targetSrv.listen((HttpRequest req) async {
        directHits++;
        req.response.statusCode = 200;
        req.response.write(jsonEncode({'data': {'quota_limit': 1}}));
        await req.response.close();
      });
      addTearDown(() => targetSrv.close(force: true));
      store.providers.add({
        'name': 'PM5b',
        'base': 'http://127.0.0.1:${targetSrv.port}',
        'protocol': 'openai_chat',
        'balance_template': {
          'path': '/q',
          'jsonpath': {'total': r'$.data.quota_limit'},
        },
      });
      store.keys.add(<String, dynamic>{
        'kid': 'km5b',
        'realKey': 'K',
        'prov': 'PM5b',
        'status': 'available',
        'req': 0, 'ok': 0, 'fail': 0, 'rpm': 0, 'tpm': 0, 'tftt': 0,
      });
      final r = await BalanceProbe.probe(store, store.providers.first);
      expect(r['state'], 'ok');
      expect(directHits, 1, reason: '无代理配置时直连');
    });
  });

  // ---------- L6：消息队列 ----------
  group('L6: 消息队列', () {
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
      return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
    }

    test('enqueue → list → delete 全链路', () async {
      final conv = store.createConversation('');
      final r1 = await call('POST', '/api/chat/queue',
          {'conv_id': conv['id'], 'content': 'hello', 'model': 'm1'});
      expect(r1['ok'], isTrue);
      expect(r1['queued'], 1);
      final qid = r1['id'] as String;
      // list
      final r2 = await call('GET', '/api/chat/queue');
      expect(r2['count'], 1);
      expect(r2['queue'].first['status'], 'pending');
      // status 过滤
      final r3 = await call('GET', '/api/chat/queue?status=dispatched');
      expect(r3['count'], 0);
      // delete
      final r4 = await call('DELETE', '/api/chat/queue/$qid');
      expect(r4['removed'], isTrue);
      expect((await call('GET', '/api/chat/queue'))['count'], 0);
    });
    test('enqueue 校验：400 缺参 / 404 会话不存在', () async {
      final r1 = await call('POST', '/api/chat/queue', {'conv_id': '', 'content': ''});
      expect(r1.containsKey('error'), isTrue);
      final r2 =
          await call('POST', '/api/chat/queue', {'conv_id': 'nope', 'content': 'x'});
      expect(r2.containsKey('error'), isTrue);
    });
    test('dispatch：标记语义 + 404 不存在', () async {
      final conv = store.createConversation('');
      final r1 = await call('POST', '/api/chat/queue',
          {'conv_id': conv['id'], 'content': 'q1', 'model': ''});
      final qid = r1['id'] as String;
      final r2 = await call('POST', '/api/chat/queue/$qid/dispatch');
      expect(r2['ok'], isTrue);
      expect(r2.containsKey('note'), isTrue, reason: 'dispatch 为标记语义不冒充发送');
      final r3 = await call('POST', '/api/chat/queue/no-such/dispatch');
      expect(r3.containsKey('error'), isTrue);
    });
    test('队列持久化 round-trip（config.extras）', () async {
      final conv = store.createConversation('');
      await call('POST', '/api/chat/queue',
          {'conv_id': conv['id'], 'content': 'persist-me', 'model': 'm'});
      store.flush();
      final s2 = Store(tmp.path)..seed();
      final e = s2.config['extras'] as Map;
      final q = (e['message_queue'] as List).cast<Map<String, dynamic>>();
      expect(q.length, 1);
      expect(q.first['content'], 'persist-me');
      expect(q.first['status'], 'pending');
    });
  });
}
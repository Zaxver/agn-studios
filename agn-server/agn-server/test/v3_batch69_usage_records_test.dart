// v3 审计报告不完整#13（第六十九批）：用量逐次记录（provider/tag 维）。
//
// RikkaHub UsageRecorder 四维（tag/provider/params/usage）对齐：
//   T1) addUsage 记 provider → stats.per_provider 聚合 + usageLog 含 v/g；
//   T2) 旧调用（无 provider/tag）→ 无 v/g 字段，per_provider 不建键（兼容）；
//   T3) REST /api/usage/records 过滤（provider/model/tag）+ 分页 + 长键展开；
//   T4) REST aggregate=provider/model/tag/day 聚合视图；
//   T5) offset 超界 → 空页不崩；limit 越界 clamp 1000。
library;
import 'dart:convert';
import 'dart:io';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Store store;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v3-batch69-');
    store = Store(tmp.path)..seed();
  });
  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('T1: addUsage 记 provider → per_provider 聚合 + usageLog 逐条含 v/g', () {
    store.addUsage(100, 50,
        model: 'gpt-test', provider: 'openai', tag: 'conv-1');
    store.addUsage(200, 0, model: 'gpt-test', provider: 'openai', tag: 'conv-2');
    store.addUsage(10, 10, model: 'glm', provider: 'zhipu', tag: 'conv-1');
    final pp = store.stats['per_provider'] as Map;
    expect(pp['openai'], isA<Map>());
    expect((pp['openai']['prompt'] as num).toInt(), 300);
    expect((pp['openai']['completion'] as num).toInt(), 50);
    expect((pp['openai']['requests'] as num).toInt(), 2);
    expect((pp['zhipu']['requests'] as num).toInt(), 1);
    expect(store.usageLog.length, 3);
    expect(store.usageLog[0]['v'], 'openai');
    expect(store.usageLog[0]['g'], 'conv-1');
    expect(store.usageLog[2]['v'], 'zhipu');
  });

  test('T2: 旧调用（无 provider/tag）无 v/g 键，per_provider 不建键', () {
    store.addUsage(5, 5, model: 'old-model');
    expect(store.usageLog.last.containsKey('v'), isFalse);
    expect(store.usageLog.last.containsKey('g'), isFalse);
    expect(store.stats.containsKey('per_provider'), isFalse);
  });

  test('T3: REST /api/usage/records 过滤 + 分页 + 长键展开', () async {
    final router = shelf_router.Router();
    ApiExtras(store).register(router);
    Future<Map<String, dynamic>> call(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null
            ? null
            : {'content-type': 'application/json'},
      );
      final resp = await router.call(req);
      return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
    }
    store.addUsage(100, 50, model: 'gpt-test', provider: 'openai', tag: 'c1');
    store.addUsage(200, 60, model: 'glm', provider: 'zhipu', tag: 'c1');
    store.addUsage(300, 70, model: 'gpt-test', provider: 'openai', tag: 'c2');
    // 过滤 provider=openai：2 条（conv c2 最新在前）。
    final r1 = await call('GET', '/api/usage/records?provider=openai');
    expect(r1['ok'], isTrue);
    expect(r1['total'], 2);
    final recs1 = (r1['records'] as List).cast<Map<String, dynamic>>();
    expect(recs1[0]['tag'], 'c2');
    expect(recs1[0]['provider'], 'openai');
    expect((recs1[0]['prompt_tokens'] as num).toInt(), 300);
    expect(recs1[0].containsKey('model'), isTrue);
    // 过滤 tag=c1 + model=gpt-test：恰 1 条。
    final r2 = await call(
        'GET', '/api/usage/records?tag=c1&model=gpt-test');
    expect(r2['total'], 1);
    expect((r2['records'] as List).first['prompt_tokens'], 100);
    // 分页：limit=1 → 1 条；offset=10 超界 → 空页。
    final r3 = await call('GET', '/api/usage/records?limit=1');
    expect((r3['records'] as List).length, 1);
    final r4 = await call('GET', '/api/usage/records?offset=10');
    expect((r4['records'] as List), isEmpty);
  });

  test('T4: REST aggregate=provider/model/tag/day 聚合视图', () async {
    final router = shelf_router.Router();
    ApiExtras(store).register(router);
    Future<Map<String, dynamic>> call(String method, String path) async {
      final req = shelf.Request(method, Uri.parse('http://localhost:11828$path'));
      final resp = await router.call(req);
      return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
    }
    store.addUsage(100, 50, model: 'gpt-test', provider: 'openai', tag: 'c1');
    store.addUsage(200, 60, model: 'glm', provider: 'zhipu', tag: 'c1');
    store.addUsage(300, 70, model: 'gpt-test', provider: 'openai', tag: 'c2');
    final g = await call('GET', '/api/usage/records?aggregate=provider');
    final groups = (g['groups'] as List).cast<Map<String, dynamic>>();
    expect(g['aggregate'], 'provider');
    // openai 400/120 tokens > zhipu 200/60 → openai 排第一。
    expect(groups.first['key'], 'openai');
    expect((groups.first['prompt'] as num).toInt(), 400);
    expect((groups.first['requests'] as num).toInt(), 2);
    final gm = await call('GET', '/api/usage/records?aggregate=model');
    expect((gm['groups'] as List).length, 2);
    final gt = await call('GET', '/api/usage/records?aggregate=tag');
    expect(((gt['groups'] as List)
            .cast<Map<String, dynamic>>()
            .map((x) => x['key'])
            .toSet()),
        {'c1', 'c2'});
    final gd = await call('GET', '/api/usage/records?aggregate=day');
    // 同日 3 条 → 1 组（t 前 10 字符 = 当天日期）。
    expect(((gd['groups'] as List).length), 1);
  });

  test('T5: limit clamp 与非法参数容错', () async {
    final router = shelf_router.Router();
    ApiExtras(store).register(router);
    Future<Map<String, dynamic>> call(String method, String path) async {
      final req = shelf.Request(method, Uri.parse('http://localhost:11828$path'));
      final resp = await router.call(req);
      return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
    }
    for (var i = 0; i < 3; i++) {
      store.addUsage(1, 1, model: 'm', provider: 'p', tag: 'c$i');
    }
    // limit=0 / 负数 → 默认 100；limit=99999 → clamp 1000。
    final r1 = await call('GET', '/api/usage/records?limit=0');
    expect(r1['limit'], 100);
    final r2 = await call('GET', '/api/usage/records?limit=99999');
    expect(r2['limit'], 1000);
    // offset 负数 → 0；aggregate 非法值 → 逐次列表视图（不崩）。
    final r3 = await call('GET', '/api/usage/records?offset=-5');
    expect(r3['offset'], 0);
    final r4 = await call(
        'GET', '/api/usage/records?aggregate=bogus');
    expect(r4['ok'], isTrue);
    expect(r4.containsKey('records'), isTrue);
  });
}
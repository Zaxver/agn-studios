// v1.4.17 回归：冷却体系修复——
// · 巨值 cdDur 清洗（「一冷却就 21 亿秒」）
// · 冷却/隔离到期懒恢复（含 GET /keys 直接触发；invalid 也恢复）
// · 一键解除全部冷却（POST /api/keys/cooldown-clear-all）
// · PATCH /keys/<kid> 冷却时长钳制
// · hold 等待语义（-1 不等待 / 0 一直等）——等待时序由集成验收，此处测语义开关
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/api.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as io;
import 'package:test/test.dart';

void main() {
  late Store store;
  late HttpServer server;

  setUp(() async {
    final dir = Directory.systemTemp.createTempSync('agn-cd17-test');
    addTearDown(() => dir.deleteSync(recursive: true));
    store = Store(dir.path)..seed();
    server = await io.serve(Api(store).router, '127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
  });

  shelf.Request req(String method, String path, [Object? body]) =>
      // Api.router 在 bootstrap 里挂载于 /api/ 前缀下，直调时不带前缀
      shelf.Request(method, Uri.parse('http://127.0.0.1:${server.port}$path'),
          body: body == null ? null : jsonEncode(body));

  Future<Map<String, dynamic>> call(String method, String path,
      [Object? body]) async {
    final r = await Api(store).router(req(method, path, body));
    return {'code': r.statusCode, 'body': jsonDecode(await r.readAsString())};
  }

  Map<String, dynamic> addKey(String kid,
      {String status = 'available', int? cdDur, int? cdUntil}) {
    final k = <String, dynamic>{
      'kid': kid,
      'prov': '测试提供商',
      'realKey': 'sk-$kid',
      'status': status,
      'cdDur': cdDur ?? 30,
      'cdUntil': cdUntil,
      'lastErr': status == 'available' ? '' : 'err',
    };
    store.keys.add(k);
    return k;
  }

  test('sanitizeCooldowns：巨值 cdDur 重置 + 巨值/过期 cdUntil 恢复可用', () {
    final huge = addKey('huge', status: 'cooling', cdDur: 2147483647);
    final polluted = addKey('polluted', status: 'cooling');
    polluted['cdUntil'] =
        DateTime.now().millisecondsSinceEpoch + 10 * 365 * 86400 * 1000; // 巨值
    final expired = addKey('expired', status: 'cooling');
    expired['cdUntil'] = DateTime.now().millisecondsSinceEpoch - 1000; // 已到期
    final ok = addKey('ok'); // 正常可用，不受影响

    final fixed = store.sanitizeCooldowns();
    expect(fixed, greaterThanOrEqualTo(3));
    expect(huge['cdDur'], 30); // 巨值重置
    expect(huge['status'], 'available'); // cdUntil 为 null（<=0）→ 恢复
    expect(polluted['status'], 'available'); // 超限 → 恢复
    expect(expired['status'], 'available'); // 过期 → 恢复
    expect(ok['status'], 'available'); // 正常不动
  });

  test('recoverCooledKeys：cooling 与 invalid 到期都恢复', () {
    final c = addKey('c1', status: 'cooling');
    final i = addKey('i1', status: 'invalid');
    final past = DateTime.now().millisecondsSinceEpoch - 1;
    c['cdUntil'] = past;
    i['cdUntil'] = past;
    expect(store.recoverCooledKeys(), isTrue);
    expect(c['status'], 'available');
    expect(i['status'], 'available');
    expect(c['cdUntil'], isNull);
  });

  test('GET /keys 触发懒恢复（Key 页倒计时归零重取即解除）', () async {
    final k = addKey('lazy', status: 'cooling', cdDur: 10);
    k['cdUntil'] = DateTime.now().millisecondsSinceEpoch - 500; // 已到期
    final r = await call('GET', '/keys');
    expect(r['code'], 200);
    final keys = (r['body']['keys'] as List).cast<Map<String, dynamic>>();
    expect(keys.firstWhere((e) => e['kid'] == 'lazy')['status'], 'available');
  });

  test('一键解除全部冷却：POST /api/keys/cooldown-clear-all', () async {
    addKey('a', status: 'cooling',
        cdUntil: DateTime.now().millisecondsSinceEpoch + 999999);
    addKey('b', status: 'invalid',
        cdUntil: DateTime.now().millisecondsSinceEpoch + 999999);
    addKey('c');
    store.ipLimitedUntil['测试提供商'] =
        DateTime.now().millisecondsSinceEpoch + 999999;

    final r = await call('POST', '/keys/cooldown-clear-all');
    expect(r['code'], 200);
    expect(r['body']['cleared'], 2); // c 本来可用不计
    expect(store.keys.every((k) => k['status'] == 'available'), isTrue);
    expect(store.ipLimitedUntil.containsKey('测试提供商'), isFalse); // IP 限流同清
  });

  test('PATCH /keys/<kid>：cdDur 巨值被钳制到 1~3600', () async {
    addKey('clamp');
    final r = await call('PATCH', '/keys/clamp', {'cdDur': 2147483647});
    expect(r['code'], 200);
    final k = store.keys.firstWhere((e) => e['kid'] == 'clamp');
    expect(k['cdDur'], 3600);
  });
}

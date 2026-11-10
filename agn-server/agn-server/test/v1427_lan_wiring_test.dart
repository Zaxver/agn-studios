/// v1.4.27 P0-2/P0-3 专项回归：Rust 端点 + 广播局域网 + 冷启动「别修坏」。
///
/// 用户明确点名：「广播局域网……这个得做。但别修坏，这个之前直接导致应用打不开。
/// 广播局域网自己也得能用。」本测试用真实 HttpServer 起停，逐项验证：
///  * 回环模式 / 全网卡模式都能启动并可访问 health（历史「打不开」故障口径）
///  * /agn.json 发现端点免鉴权、返回可访问 URL
///  * /api/lan/status 如实给出绑定、鉴权、自检与 Rust 状态
///  * /api/rust 与 /api/rust/bench 可用（无论 .so 是否存在都返回合法结构）
///  * 连续 start/stop 不残留、不抛异常
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/bootstrap.dart';
import 'package:test/test.dart';

Future<Map<String, dynamic>> _getJson(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  try {
    final req = await client.getUrl(uri).timeout(const Duration(seconds: 5));
    final resp = await req.close().timeout(const Duration(seconds: 5));
    final body = await resp
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 5));
    return <String, dynamic>{
      'status': resp.statusCode,
      'body': body,
      'json': body.trim().startsWith('{') ? jsonDecode(body) : null,
    };
  } finally {
    client.close(force: true);
  }
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('agn-v1427-lan-');
  });

  tearDown(() async {
    await AgnServer.stop();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('回环模式冷启动：health / agn.json / lan/status / rust 全部可达', () async {
    final port = await AgnServer.start(
      dataDir: tmp.path,
      port: 0,
      loopbackOnly: true,
    );
    expect(port, greaterThan(0));

    final health = await _getJson(
        Uri.parse('http://127.0.0.1:$port/api/health'));
    expect(health['status'], 200,
        reason: '回环 health 必须 200（历史「打不开」回归）');
    expect((health['json'] as Map)['ok'], isTrue);

    final disc = await _getJson(Uri.parse('http://127.0.0.1:$port/agn.json'));
    expect(disc['status'], 200, reason: '发现端点须免鉴权');
    final dj = disc['json'] as Map;
    expect(dj['service'], 'agn-server');
    expect(dj['loopback_only'], isTrue);
    expect(dj['version'], matches(RegExp(r'^1\.4\.\d+$')));
    expect(dj['auth_required'], isFalse);
    expect((dj['urls'] as List).isNotEmpty, isTrue);
    expect((dj['endpoints'] as List).contains('/v1/chat/completions'), isTrue);

    final lan = await _getJson(
        Uri.parse('http://127.0.0.1:$port/api/lan/status'));
    expect(lan['status'], 200);
    final lj = lan['json'] as Map;
    expect(lj['listening'], isTrue);
    expect(lj['loopback_only'], isTrue);
    expect(lj['port'], port);
    expect(lj['host'], '127.0.0.1');
    expect(lj['urls'], isA<List>());
    expect(lj['self_check'], isA<Map>());
    expect(lj['rust_core'], isA<Map>());
    expect((lj['rust_core'] as Map).containsKey('expected_abi'), isTrue);

    final rust = await _getJson(Uri.parse('http://127.0.0.1:$port/api/rust'));
    expect(rust['status'], 200);
    final rj = rust['json'] as Map;
    expect(rj['version'], matches(RegExp(r'^1\.4\.\d+$')));
    expect(rj['core'], isA<Map>());
    expect(rj['health'], isA<Map>());
  });

  test('全网卡模式（广播局域网）：自身可用且发现端点列出局域网 URL', () async {
    final port = await AgnServer.start(
      dataDir: tmp.path,
      port: 0,
      loopbackOnly: false,
    );
    expect(port, greaterThan(0));

    final health = await _getJson(
        Uri.parse('http://127.0.0.1:$port/api/health'));
    expect(health['status'], 200,
        reason: '全网卡绑定后回环仍须可达（不能修坏本机自连）');

    final disc = await _getJson(Uri.parse('http://127.0.0.1:$port/agn.json'));
    final dj = disc['json'] as Map;
    expect(dj['loopback_only'], isFalse);
    expect(dj['host'], '0.0.0.0');

    // 自检是后台异步的：轮询最多 3 秒，验证它真实完成且回环探测成功。
    Map? lan;
    for (var i = 0; i < 30; i++) {
      final r = await _getJson(
          Uri.parse('http://127.0.0.1:$port/api/lan/status'));
      lan = r['json'] as Map;
      final sc = lan['self_check'] as Map?;
      if (sc != null && sc['note'] != '自检进行中') break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(lan, isNotNull);
    expect(lan!['loopback_only'], isFalse);
    final sc = lan['self_check'] as Map;
    expect(sc['note'], isNot('自检进行中'), reason: '自检必须真实执行完成');
    expect(sc['loopback'], isA<Map>());
    expect((sc['loopback'] as Map)['ok'], isTrue,
        reason: '回环自检必须通过');
    expect(lan['warning'], isNotNull,
        reason: '未开鉴权时必须给出明确告警（不静默）');
  });

  test('从局域网 URL 真实访问 health（广播局域网自己也得能用）', () async {
    final port = await AgnServer.start(
      dataDir: tmp.path,
      port: 0,
      loopbackOnly: false,
    );
    final disc = await _getJson(Uri.parse('http://127.0.0.1:$port/agn.json'));
    final urls = (disc['json'] as Map)['urls'] as List;
    final nonLoopback = urls
        .whereType<String>()
        .where((u) => !u.contains('127.0.0.1'))
        .toList();
    if (nonLoopback.isEmpty) {
      // 沙箱可能只有回环网卡：如实标注跳过，不伪造通过
      markTestSkipped('当前环境无可用局域网 IPv4（仅回环），跳过外部地址访问');
      return;
    }
    for (final u in nonLoopback) {
      final r = await _getJson(Uri.parse('$u/api/health'));
      expect(r['status'], 200, reason: '局域网地址 $u 必须能访问 health');
    }
  });

  test('连续 start/stop 不残留、不抛异常（冷启动稳定性）', () async {
    for (var i = 0; i < 3; i++) {
      final p = await AgnServer.start(
        dataDir: tmp.path,
        port: 0,
        loopbackOnly: i.isEven,
      );
      expect(p, greaterThan(0));
      final h = await _getJson(
          Uri.parse('http://127.0.0.1:$p/api/health'));
      expect(h['status'], 200);
      await AgnServer.stop();
      expect(AgnServer.running, isFalse);
    }
  });

  test('/api/rust/bench 返回合法结构，非法入参 400', () async {
    final port = await AgnServer.start(
      dataDir: tmp.path,
      port: 0,
      loopbackOnly: true,
    );
    final client = HttpClient();
    try {
      final req = await client.postUrl(
          Uri.parse('http://127.0.0.1:$port/api/rust/bench'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({'name': 'token', 'iters': 200}));
      final resp = await req.close();
      final body = await resp.transform(utf8.decoder).join();
      expect(resp.statusCode, 200);
      final j = jsonDecode(body) as Map;
      expect(j['ok'], isTrue);
      expect(j['name'], 'token');
      expect(j['iters'], 200);
      expect(j.containsKey('micros'), isTrue);
      expect(j['available'], isA<bool>());
    } finally {
      client.close(force: true);
    }

    final client2 = HttpClient();
    try {
      final req = await client2.postUrl(
          Uri.parse('http://127.0.0.1:$port/api/rust/bench'));
      req.headers.contentType = ContentType.json;
      req.write('not-json');
      final resp = await req.close();
      expect(resp.statusCode, 400);
    } finally {
      client2.close(force: true);
    }
  });
}

// v1.4.21 P0 安全加固回归：
// · 鉴权覆盖 /api/*（除 health）/ /v1/* / /ws，回环豁免，三种 token 传参
// · CORS 收紧：不再无条件 `*`，仅同源/本地回显
// · JSON 原子写：flush 后无 .tmp 残留、主文件完整
// · 损坏不清空：损坏文件另存 .corrupt 备份、抛异常、原文件不被覆盖
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/bootstrap.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

/// 伪造 dart:io HttpConnectionInfo，用于向 shelf.Request.context 注入来源地址。
class _FakeConnInfo implements HttpConnectionInfo {
  @override
  final InternetAddress remoteAddress;
  @override
  final int remotePort = 54321;
  @override
  final int localPort = 11828;
  _FakeConnInfo(this.remoteAddress);
}

void main() {
  late Directory dir;
  late Store store;

  Store fresh({bool authEnabled = true, String token = 'secret-abc'}) {
    final s = Store(dir.path)..seed();
    s.config['gateway'] = <String, dynamic>{
      'auth_enabled': authEnabled,
      'auth_token': token,
    };
    return s;
  }

  shelf.Response okHandler(shelf.Request req) =>
      shelf.Response.ok('{"ok":true}');

  /// 构造请求；loopback=true 注入回环来源，否则注入非回环来源。
  shelf.Request req(String path,
      {String method = 'GET',
      Map<String, String> headers = const {},
      bool loopback = false}) {
    final addr = loopback
        ? InternetAddress.loopbackIPv4
        : InternetAddress('10.1.2.3');
    return shelf.Request(
      method,
      Uri.parse('http://agn-server$path'),
      headers: {'host': 'agn-server:11828', ...headers},
      context: {'shelf.io.connection_info': _FakeConnInfo(addr)},
    );
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('agn-p021-test');
    store = Store(dir.path)..seed();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('鉴权覆盖（v1.4.21 P0）', () {
    test('非回环未带 token 访问 /v1/models → 401（旧实现绕过）', () async {
      store = fresh();
      final h = authMiddleware(store)(okHandler);
      final res = await h(req('/v1/models'));
      expect(res.statusCode, 401);
    });

    test('非回环未带 token 连 /ws → 401（旧实现绕过）', () async {
      store = fresh();
      final h = authMiddleware(store)(okHandler);
      final res = await h(req('/ws'));
      expect(res.statusCode, 401);
    });

    test('非回环未带 token 访问 /api/config → 401', () async {
      store = fresh();
      final h = authMiddleware(store)(okHandler);
      final res = await h(req('/api/config'));
      expect(res.statusCode, 401);
    });

    test('/api/health 始终豁免', () async {
      store = fresh();
      final h = authMiddleware(store)(okHandler);
      final res = await h(req('/api/health'));
      expect(res.statusCode, 200);
    });

    test('回环来源（App 内嵌后端）无 token 也放行——前端零改动', () async {
      store = fresh();
      final h = authMiddleware(store)(okHandler);
      for (final p in ['/api/config', '/v1/models', '/ws']) {
        expect((await h(req(p, loopback: true))).statusCode, 200,
            reason: '$p 应回环豁免');
      }
    });

    test('三种 token 传参都放行：x-agn-token / Bearer / ?token=', () async {
      store = fresh();
      final h = authMiddleware(store)(okHandler);
      expect((await h(req('/v1/models',
              headers: {'x-agn-token': 'secret-abc'})))
          .statusCode, 200);
      expect((await h(req('/v1/models',
              headers: {'authorization': 'Bearer secret-abc'})))
          .statusCode, 200);
      expect((await h(req('/ws?token=secret-abc'))).statusCode, 200);
    });

    test('错误 token → 401', () async {
      store = fresh();
      final h = authMiddleware(store)(okHandler);
      expect((await h(req('/v1/models',
              headers: {'x-agn-token': 'wrong'})))
          .statusCode, 401);
    });

    test('auth_enabled=false 时全放行（默认行为不回归）', () async {
      store = fresh(authEnabled: false);
      final h = authMiddleware(store)(okHandler);
      for (final p in ['/api/config', '/v1/models', '/ws']) {
        expect((await h(req(p))).statusCode, 200);
      }
    });

    test('OPTIONS 预检放行', () async {
      store = fresh();
      final h = authMiddleware(store)(okHandler);
      expect((await h(req('/v1/models', method: 'OPTIONS'))).statusCode, 200);
    });
  });

  group('CORS 收紧（v1.4.21 P0）', () {
    test('第三方恶意 Origin → 不返回 ACAO（旧实现为 *）', () async {
      final h = corsMiddleware(okHandler);
      final res = await h(req('/api/keys',
          headers: {'origin': 'https://evil.example.com'}));
      expect(res.headers.containsKey('access-control-allow-origin'), isFalse);
    });

    test('本地 localhost Origin → 回显该 origin（非 *）', () async {
      final h = corsMiddleware(okHandler);
      final res = await h(req('/api/keys',
          headers: {'origin': 'http://localhost:8080'}));
      expect(res.headers['access-control-allow-origin'],
          'http://localhost:8080');
    });

    test('同源 Origin → 回显该 origin', () async {
      final h = corsMiddleware(okHandler);
      final res = await h(req('/api/keys',
          headers: {'origin': 'http://agn-server:11828'}));
      expect(res.headers['access-control-allow-origin'],
          'http://agn-server:11828');
    });

    test('无 Origin（原生客户端）→ 不返回 ACAO，功能不受影响', () async {
      final h = corsMiddleware(okHandler);
      final res = await h(req('/api/keys'));
      expect(res.headers.containsKey('access-control-allow-origin'), isFalse);
    });
  });

  group('数据持久化安全（v1.4.21 P0）', () {
    test('flush 原子写：主文件完整可解析，且不残留 .tmp', () {
      store.conversations.add({
        'id': 'conv-test',
        'title': '原子写验证',
        'messages': <Map<String, dynamic>>[],
      });
      store.flush();
      final file = File('${dir.path}/agn_data.json');
      expect(file.existsSync(), isTrue);
      final j = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      expect((j['conversations'] as List).length, 1);
      expect(File('${dir.path}/agn_data.json.tmp').existsSync(), isFalse);
    });

    test('损坏文件不静默清空：另存 .corrupt 备份 + 抛异常 + 原件不变', () {
      final file = File('${dir.path}/agn_data.json');
      const broken = '{"config": { this is truncated';
      file.writeAsStringSync(broken);

      final s2 = Store(dir.path);
      expect(() => s2.seed(), throwsA(anything));

      // 原文件字节不变（绝不覆盖）
      expect(file.readAsStringSync(), broken);
      // 生成了 .corrupt 备份，内容与损坏原件一致
      final baks = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('.corrupt.'))
          .toList();
      expect(baks, isNotEmpty, reason: '应生成损坏备份');
      expect(baks.first.readAsStringSync(), broken);
    });
  });
}

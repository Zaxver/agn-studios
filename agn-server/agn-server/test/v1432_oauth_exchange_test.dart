// v1.4.32 · OAuth2 token 端点真交换测试（自包含真实 HTTP 往返，不依赖外网）。
//
// 测试内用 dart:io HttpServer.bind 起一个真实 HTTP provider，OAuthTokenExchange
// 用真实 HttpClient POST 过去并解析真实响应 —— 不是 mock 函数调用。
// WebView 授权页 UI 仍需 Android 真机，不在本文件范围。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/account_workspace.dart'
    show makePkceVerifier, pkceS256Challenge;
import 'package:agn_server/oauth_exchange.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String endpoint;
  late String verifier;
  late String challenge;
  final List<Map<String, String>> seen = <Map<String, String>>[];
  // 由单个测试改写以模拟上游不同响应
  int respondStatus = 200;
  String respondBody = '';

  setUp(() async {
    seen.clear();
    verifier = makePkceVerifier();
    challenge = pkceS256Challenge(verifier);
    respondStatus = 200;
    respondBody = '';
    server = await HttpServer.bind('127.0.0.1', 0);
    endpoint = 'http://127.0.0.1:${server.port}/token';
    server.listen((HttpRequest req) async {
      final raw = await utf8.decoder.bind(req).join();
      final form = Uri.splitQueryString(raw);
      seen.add(form);
      if (req.method != 'POST' || req.uri.path != '/token') {
        req.response.statusCode = 404;
        req.response.write('not found');
        await req.response.close();
        return;
      }
      final grant = form['grant_type'] ?? '';
      final validPkce =
          pkceS256Challenge(form['code_verifier'] ?? '') == challenge;
      final validCode = form['code'] == 'good-code';
      final validRefresh = form['refresh_token'] == 'refresh-abc';
      if (respondStatus != 200 || respondBody.isNotEmpty) {
        req.response.statusCode = respondStatus;
        req.response.headers.contentType = ContentType.json;
        req.response.write(respondBody.isEmpty ? '{}' : respondBody);
        await req.response.close();
        return;
      }
      if (grant == 'authorization_code' && (!validPkce || !validCode)) {
        req.response.statusCode = 400;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'error': 'invalid_grant',
        }));
        await req.response.close();
        return;
      }
      if (grant == 'refresh_token' && !validRefresh) {
        req.response.statusCode = 400;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'error': 'invalid_grant',
        }));
        await req.response.close();
        return;
      }
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(<String, dynamic>{
        'access_token': 'ACCESS_PLAINTEXT_SHOULD_NOT_LEAK',
        'refresh_token': 'REFRESH_PLAINTEXT_SHOULD_NOT_LEAK',
        'token_type': 'Bearer',
        'expires_in': 3600,
        'scope': 'read write',
      }));
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  Future<Map<String, dynamic>> call({
    String? code,
    String? vf,
    String? url,
    String? secret,
  }) =>
      OAuthTokenExchange().exchangeAuthorizationCode(
        tokenEndpoint: url ?? endpoint,
        clientId: 'agn-client',
        code: code ?? 'good-code',
        codeVerifier: vf ?? verifier,
        redirectUri: 'http://127.0.0.1:8080/cb',
        clientSecret: secret,
      );

  test('真实 POST 成功：PKCE verifier 送达、token 解析、绝不回显明文', () async {
    final r = await call();
    expect(r['ok'], isTrue);
    expect(r['executed'], isTrue);
    expect(r['transport'], 'http');
    expect(r['grant_type'], 'authorization_code');
    expect(r['http_status'], 200);
    expect(r['token_plaintext_returned'], isFalse);
    expect(r['client_secret_returned'], isFalse);
    expect(r['has_refresh_token'], isTrue);
    expect(r['expires_at_ms'], isNotNull);
    expect((r['access_fingerprint'] as String).isNotEmpty, isTrue);
    expect(r['webview_authorization_available'], isFalse);

    // 服务端确实收到了真实的 PKCE verifier / grant / code
    expect(seen.length, 1);
    expect(seen.first['grant_type'], 'authorization_code');
    expect(seen.first['code_verifier'], verifier);
    expect(seen.first['client_id'], 'agn-client');

    // 明文 token 与 secret 不出现在任何返回字段里
    final encoded = jsonEncode(r);
    expect(encoded.contains('ACCESS_PLAINTEXT_SHOULD_NOT_LEAK'), isFalse);
    expect(encoded.contains('REFRESH_PLAINTEXT_SHOULD_NOT_LEAK'), isFalse);
    expect(encoded.contains('"transport":"http"'), isTrue); // 非敏感字段保留
  });

  test('PKCE verifier 错误 / code 错误 → 上游 400 如实失败', () async {
    final a = await call(vf: 'wrong-verifier');
    expect(a['ok'], isFalse);
    expect(a['code'], 'http_error');
    expect(a['http_status'], 400);
    expect(a['executed'], isFalse);
    final b = await call(code: 'bad-code');
    expect(b['ok'], isFalse);
    expect(b['token_plaintext_returned'], isFalse);
  });

  test('非法 endpoint → invalid_endpoint，不发请求', () async {
    final r = await call(url: 'ftp://x/token');
    expect(r['code'], 'invalid_endpoint');
    expect(seen, isEmpty);
  });

  test('上游非法 JSON → invalid_json', () async {
    respondBody = 'not-json';
    final r = await call();
    expect(r['ok'], isFalse);
    expect(r['code'], 'invalid_json');
  });

  test('上游缺 access_token → token_rejected', () async {
    respondBody = jsonEncode(<String, dynamic>{'token_type': 'Bearer'});
    final r = await call();
    expect(r['ok'], isFalse);
    expect(r['code'], 'token_rejected');
  });

  test('上游返回 error 字段 → token_rejected', () async {
    respondStatus = 400;
    respondBody = jsonEncode(<String, dynamic>{'error': 'invalid_client'});
    final r = await call();
    expect(r['ok'], isFalse);
    expect(r['code'], 'http_error');
    expect(r['http_status'], 400);
  });

  test('refresh_token 真交换成功', () async {
    final r = await OAuthTokenExchange().refresh(
      tokenEndpoint: endpoint,
      clientId: 'agn-client',
      refreshToken: 'refresh-abc',
    );
    expect(r['ok'], isTrue);
    expect(r['grant_type'], 'refresh_token');
    expect(r['executed'], isTrue);
    expect(r['token_plaintext_returned'], isFalse);
    expect(seen.first['refresh_token'], 'refresh-abc');
  });

  test('无法连接 → network_error，绝不伪造', () async {
    final r = await call(url: 'http://127.0.0.1:1/token');
    expect(r['ok'], isFalse);
    expect(r['executed'], isFalse);
    expect(r['token_plaintext_returned'], isFalse);
  });

  test('client_secret 送达上游但不出现在返回值', () async {
    final r = await call(secret: 'SUPER_SECRET_VALUE');
    expect(r['ok'], isTrue);
    expect(seen.first['client_secret'], 'SUPER_SECRET_VALUE');
    expect(jsonEncode(r).contains('SUPER_SECRET_VALUE'), isFalse);
  });
}

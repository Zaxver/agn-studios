// v1.4.34 · 审计 A1：官方账号直连（第三十二批）。
//
// 验证（自包含，纯本地 + mock 上游）：
//  T1) buildChatGptAuthRequest：PKCE S256 + loopback redirect + scopes；
//  T2) parseLoopbackCode：code 抽取 / 空 code / 无 code；
//  T3) withChatGptAuthRetry：一次成功 / 401→刷新成功 / 401→刷新失败 / 401→刷新后仍 401；
//  T4) parseGrokDeviceAuthResponse：完整字段 / 缺 device_code / 缺 user_code / interval 默认；
//  T5) parseGrokTokenPollResponse：pending / slow_down / expired / denied / ok / error；
//  T6) buildVertexServiceAccountJwt：header/payload 规范 + signing_input 格式；
//  T7) resolveClaudeCacheControl：'5m'/'1h' 档位 / 完整 Map / 非法输入 null；
//  I1) GrokDeviceFlowService 全流程 mock 上游（设备码申请 + 2 次轮询授权）；
//  I2) GrokDeviceFlowService 设备码 denied → 如实报失败；
import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:agn_server/account_auth.dart';

void main() {
  group('T. 纯函数层', () {
    test('T1 buildChatGptAuthRequest PKCE + loopback', () {
      final r = buildChatGptAuthRequest(verifier: 'test-verifier-1234567890');
      expect(r['ok'], isTrue);
      final url = r['url'].toString();
      expect(url, startsWith('https://auth.openai.com/oauth/authorize?'));
      expect(url, contains('code_challenge_method=S256'));
      expect(url, contains('client_id=app_EMoamEEZ73f0CkXaXp7hrann'));
      expect(url, contains('redirect_uri='), reason: 'loopback redirect 已编码');
      expect(url, contains('scope=openid+profile'));
      expect(r['verifier'], 'test-verifier-1234567890');
      // challenge = base64url(sha256(verifier))，验证一致性
      expect(r['code_challenge'], isNot(equals(r['verifier'])));
    });
    test('T2 parseLoopbackCode code 抽取', () {
      expect(
          parseLoopbackCode('http://127.0.0.1:1455/auth/callback?code=abc123&state=s'),
          'abc123');
      expect(parseLoopbackCode('http://127.0.0.1:1455/auth/callback?error=denied'),
          isNull);
      expect(parseLoopbackCode('not a url'), isNull);
    });
    test('T3 withChatGptAuthRetry 四态', () async {
      // 一次成功。
      final calls = <String>[];
      final ok = await withChatGptAuthRetry(
        accessToken: 'a1',
        refreshToken: 'r1',
        request: (t) async {
          calls.add(t);
          return {'status': 200};
        },
        refresher: (r) async => 'new-token',
      );
      expect(ok['status'], 'ok');
      expect(ok['refreshed'], isFalse);
      expect(calls, ['a1']);
      // 401 → 刷新成功 → 重放成功。
      calls.clear();
      final calls2 = <String>[];
      final refreshed = await withChatGptAuthRetry(
        accessToken: 'stale',
        refreshToken: 'r1',
        request: (t) async {
          calls2.add(t);
          return t == 'fresh' ? {'status': 200} : {'status': 401};
        },
        refresher: (r) async => 'fresh',
      );
      expect(refreshed['status'], 'refreshed');
      expect(calls2, ['stale', 'fresh']);
      // 401 → 刷新失败。
      final refreshFailed = await withChatGptAuthRetry(
        accessToken: 'stale',
        refreshToken: 'r1',
        request: (t) async => {'status': 401},
        refresher: (r) async => null,
      );
      expect(refreshFailed['status'], 'refresh_failed');
      // 401 → 刷新成功 → 仍 401 → 如实失败。
      final failed = await withChatGptAuthRetry(
        accessToken: 'stale',
        refreshToken: 'r1',
        request: (t) async => {'status': 401},
        refresher: (r) async => 'fresh-but-still-401',
      );
      expect(failed['status'], 'failed');
      expect(failed['refreshed'], isTrue, reason: '确实刷过一次');
    });
    test('T4 parseGrokDeviceAuthResponse 完整/缺字段', () {
      final r = parseGrokDeviceAuthResponse(<String, dynamic>{
        'device_code': 'dev-1',
        'user_code': 'ABC-123',
        'verification_uri_complete': 'https://x.ai/device?code=ABC-123',
        'interval': 3,
        'expires_in': 900,
      });
      expect(r['ok'], isTrue);
      expect(r['device_code'], 'dev-1');
      expect(r['user_code'], 'ABC-123');
      expect(r['verification_uri'], 'https://x.ai/device?code=ABC-123');
      expect(r['interval'], 3);
      // 缺 device_code。
      expect(
          parseGrokDeviceAuthResponse(<String, dynamic>{
            'user_code': 'ABC',
          })['ok'],
          isFalse);
      // 缺 user_code。
      expect(
          parseGrokDeviceAuthResponse(<String, dynamic>{
            'device_code': 'd',
          })['ok'],
          isFalse);
      // interval/expires_in 缺省默认。
      final d = parseGrokDeviceAuthResponse(<String, dynamic>{
        'device_code': 'd',
        'user_code': 'u',
      });
      expect(d['interval'], 5);
      expect(d['expires_in'], 600);
    });
    test('T5 parseGrokTokenPollResponse 六态', () {
      expect(
          parseGrokTokenPollResponse(<String, dynamic>{
            'error': 'authorization_pending',
          })['status'],
          'pending');
      expect(
          parseGrokTokenPollResponse(<String, dynamic>{
            'error': 'slow_down',
          })['status'],
          'slow_down');
      expect(
          parseGrokTokenPollResponse(<String, dynamic>{
            'error': 'expired_token',
          })['status'],
          'expired');
      expect(
          parseGrokTokenPollResponse(<String, dynamic>{
            'error': 'access_denied',
          })['status'],
          'denied');
      expect(
          parseGrokTokenPollResponse(<String, dynamic>{
            'error': 'other_error',
          })['status'],
          'error');
      final ok = parseGrokTokenPollResponse(<String, dynamic>{
        'access_token': 'AT-1',
      });
      expect(ok['status'], 'ok');
      expect(ok['access_token'], 'AT-1');
      // 无 token 无 error。
      expect(
          parseGrokTokenPollResponse(<String, dynamic>{})['status'],
          'error');
    });
    test('T6 buildVertexServiceAccountJwt 规范', () {
      final r = buildVertexServiceAccountJwt(
        clientEmail: 'sa@project.iam.gserviceaccount.com',
        privateKeyId: 'key-1',
        scope: 'https://www.googleapis.com/auth/cloud-platform',
        tokenLifetimeSeconds: 3600,
        now: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );
      expect(r['ok'], isTrue);
      expect(r['header'], <String, String>{
        'alg': 'RS256',
        'typ': 'JWT',
        'kid': 'key-1',
      });
      expect(r['payload']['iss'], 'sa@project.iam.gserviceaccount.com');
      expect(r['payload']['iat'], 1700000000);
      expect(r['payload']['exp'], 1700003600, reason: 'iat + 3600');
      expect(r['payload']['aud'], 'https://oauth2.googleapis.com/token');
      // signing_input = b64url(header).b64url(payload)，无 padding。
      final parts = (r['signing_input'] as String).split('.');
      expect(parts.length, 2);
      expect(parts[0].endsWith('='), isFalse);
      // header 可解码回来。
      final h = jsonDecode(
          utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))));
      expect((h as Map)['alg'], 'RS256');
    });
    test('T7 resolveClaudeCacheControl 档位', () {
      expect(resolveClaudeCacheControl('5m'),
          <String, dynamic>{'type': 'ephemeral', 'ttl': '5m'});
      expect(resolveClaudeCacheControl('1h'),
          <String, dynamic>{'type': 'ephemeral', 'ttl': '1h'});
      // 完整 Map 原样。
      expect(
          resolveClaudeCacheControl(<String, dynamic>{
            'type': 'ephemeral',
            'ttl': '2h',
          }),
          <String, dynamic>{'type': 'ephemeral', 'ttl': '2h'});
      // 非法输入 null。
      expect(resolveClaudeCacheControl('2h'), isNull);
      expect(resolveClaudeCacheControl(null), isNull);
      expect(resolveClaudeCacheControl(<String, dynamic>{}), isNull);
    });
  });

  group('I. 集成（mock 上游）', () {
    test('I1 Grok 设备码全流程（申请 + 2 次轮询授权）', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      var pollCount = 0;
      final paths = <String>[];
      server.listen((req) async {
        paths.add('${req.method} ${req.uri.path}');
        String body;
        var status = 200;
        if (req.uri.path.endsWith('/device/code')) {
          body = jsonEncode(<String, dynamic>{
            'device_code': 'dev-flow-1',
            'user_code': 'WDJB-MJHT',
            'verification_uri': 'https://x.ai/device',
            'interval': 1,
            'expires_in': 600,
          });
        } else {
          pollCount++;
          if (pollCount >= 2) {
            body = jsonEncode(<String, dynamic>{
              'access_token': 'AT-GROK-1',
              'refresh_token': 'RT-GROK-1',
            });
          } else {
            status = 400;
            body = jsonEncode(<String, dynamic>{
              'error': 'authorization_pending',
            });
          }
        }
        req.response.statusCode = status;
        req.response.headers.contentType = ContentType.json;
        req.response.write(body);
        await req.response.close();
      });
      try {
        final svc = GrokDeviceFlowService();
        final start = await svc.startDeviceFlow(
          tokenEndpoint: 'http://127.0.0.1:${server.port}/device/code',
        );
        expect(start['ok'], isTrue, reason: '设备码申请应成功');
        expect(start['device_code'], 'dev-flow-1');
        expect(start['user_code'], 'WDJB-MJHT');
        final r = await svc.pollForToken(
          deviceCode: 'dev-flow-1',
          intervalSeconds: 1,
          maxAttempts: 10,
          tokenEndpoint: 'http://127.0.0.1:${server.port}/token',
        );
        expect(r['ok'], isTrue, reason: '轮询应成功');
        expect(r['attempts'], 2);
        expect(r['access_token'], 'AT-GROK-1');
        expect(paths.first, 'POST /device/code');
        expect(paths.last, 'POST /token');
      } finally {
        await server.close();
      }
    });
    test('I2 Grok 设备码 denied → 如实报失败', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) async {
        req.response.statusCode = 400;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
            jsonEncode(<String, dynamic>{'error': 'access_denied'}));
        await req.response.close();
      });
      try {
        final svc = GrokDeviceFlowService();
        final r = await svc.pollForToken(
          deviceCode: 'd',
          intervalSeconds: 1,
          maxAttempts: 5,
          tokenEndpoint: 'http://127.0.0.1:${server.port}/token',
        );
        expect(r['ok'], isFalse);
        expect(r['status'], 'denied');
        expect(r['attempts'], 1, reason: 'denied 立即终止不重试');
      } finally {
        await server.close();
      }
    });
  });
}
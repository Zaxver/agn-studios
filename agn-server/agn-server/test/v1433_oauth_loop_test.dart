// v1.4.33 · P0-4：OAuth 账号闭环回归（自包含真实 HTTP 往返，不依赖外网/真机）。
//
// 断点（Latest-check.md §3.2）：v1.4.31/32 换到了 active token，但 llm.dart /
// gateway.dart 全文零引用 oauth，上游 Authorization 仍只取自 store.keys——
// 「换到 token」却「不用账号发请求」。本文件验证：
//  1) vault 脱敏与生命周期（明文只在内存、不回显、不落盘）；
//  2) token 端点真交换 → 写入 vault（按 provider 绑定）；
//  3) /api/v1432/oauth/status|revoke 端点闭环；
//  4) LlmService 真发上游请求时 Authorization 取自 vault（无 Key 池也能发），
//     过期真 refresh，失败如实回落 Key 池，vault 空时逐字零回归。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/account_workspace.dart' show parseTokenResponse;
import 'package:agn_server/api_v1432.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/oauth_exchange.dart';
import 'package:agn_server/oauth_token_vault.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf_router/shelf_router.dart' show Router;
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String tokenEndpoint;
  late String chatBase;
  final List<String> seenAuth = <String>[];
  final List<Map<String, String>> seenForms = <Map<String, String>>[];
  int tokenStatus = 200;
  String tokenAccess = 'AT_FROM_PROVIDER';
  String tokenRefresh = 'RT_FROM_PROVIDER';

  setUp(() async {
    oauthTokenVault.clear();
    seenAuth.clear();
    seenForms.clear();
    tokenStatus = 200;
    tokenAccess = 'AT_FROM_PROVIDER';
    tokenRefresh = 'RT_FROM_PROVIDER';
    server = await HttpServer.bind('127.0.0.1', 0);
    tokenEndpoint = 'http://127.0.0.1:${server.port}/token';
    chatBase = 'http://127.0.0.1:${server.port}/v1';
    server.listen((HttpRequest req) async {
      if (req.uri.path == '/token') {
        final raw = await utf8.decoder.bind(req).join();
        seenForms.add(Uri.splitQueryString(raw));
        req.response.statusCode = tokenStatus;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(tokenStatus == 200
            ? <String, dynamic>{
                'access_token': tokenAccess,
                'refresh_token': tokenRefresh,
                'token_type': 'Bearer',
                'expires_in': 3600,
              }
            : <String, dynamic>{'error': 'invalid_grant'}));
        await req.response.close();
        return;
      }
      // 模型上游：记录 Authorization，返回标准 OpenAI Chat 非流式响应。
      seenAuth.add(req.headers.value('authorization') ?? '<none>');
      await utf8.decoder.bind(req).join();
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(<String, dynamic>{
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'index': 0,
            'message': <String, dynamic>{
              'role': 'assistant',
              'content': 'OK_REPLY',
            },
            'finish_reason': 'stop',
          }
        ],
        'usage': <String, dynamic>{
          'prompt_tokens': 1,
          'completion_tokens': 1,
          'total_tokens': 2,
        },
      }));
      await req.response.close();
    });
  });

  tearDown(() async {
    oauthTokenVault.clear();
    await server.close(force: true);
  });

  Map<String, dynamic> parsed({
    String access = 'AT_ACTIVE',
    String? refresh = 'RT_ACTIVE',
    int? expiresAtMs,
  }) {
    final p = parseTokenResponse(<String, dynamic>{
      'access_token': access,
      if (refresh != null) 'refresh_token': refresh,
      'token_type': 'Bearer',
      'expires_in': 3600,
    });
    if (expiresAtMs != null) p['expires_at_ms'] = expiresAtMs;
    return p;
  }

  void bind(String provider, {int? expiresAtMs, String? endpoint}) {
    final stored = oauthTokenVault.storeFromParsed(
      provider,
      parsed(expiresAtMs: expiresAtMs),
      <String, dynamic>{
        'token_endpoint': endpoint ?? tokenEndpoint,
        'client_id': 'agn-client',
      },
    );
    expect(stored['stored'], true);
  }

  Store seedStore(String base, {bool withKey = false}) {
    final dir = Directory.systemTemp.createTempSync('agn-v1433-oauth-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = Store(dir.path)..seed();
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
    if (withKey) {
      s.keys.add(<String, dynamic>{
        'kid': 'k1',
        'realKey': 'KEY_POOL_SECRET',
        'prov': 'P1',
        'status': 'available',
        'req': 0,
        'ok': 0,
        'fail': 0,
        'rpm': 0,
        'tpm': 0,
        'tftt': 0,
      });
    }
    return s;
  }

  Future<Map<String, dynamic>> callApi(
      String method, String path, Map<String, dynamic> body) async {
    final router = Router();
    ApiV1432().register(router);
    final resp = await router.call(Request(
      method,
      Uri.parse('http://localhost$path'),
      body: jsonEncode(body),
    ));
    return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
  }

  Future<String?> complete(Store s) => LlmService(s).completeOnce(
        <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'hi'}
        ],
        64,
      );

  // ============ A. vault 状态机与脱敏 ============
  group('A. OAuthTokenVault 脱敏与生命周期', () {
    test('A1 无 provider / ok:false / 缺 access 一律不登记', () {
      final v = OAuthTokenVault();
      expect(v.storeFromParsed(null, parsed(), const {})['stored'], false);
      expect(v.storeFromParsed('  ', parsed(), const {})['stored'], false);
      expect(
          v.storeFromParsed('P', <String, dynamic>{'ok': false},
              const {})['stored'],
          false);
      expect(
          v.storeFromParsed('P', <String, dynamic>{'ok': true},
              const {})['stored'],
          false);
      expect(v.status()['bound_providers'], 0);
    });

    test('A2 正常登记只返回脱敏描述，绝不回显明文', () {
      final v = OAuthTokenVault();
      final r = v.storeFromParsed('P', parsed(), <String, dynamic>{
        'token_endpoint': tokenEndpoint,
        'client_id': 'cid',
      });
      expect(r['stored'], true);
      expect(jsonEncode(r), isNot(contains('AT_ACTIVE')));
      expect(jsonEncode(r), isNot(contains('RT_ACTIVE')));
      expect(r['token_plaintext_returned'], false);
      expect(r['access_fingerprint'], isA<String>());
    });

    test('A3 validAccessToken 供同进程后端取用，tokenType 正确', () {
      final v = OAuthTokenVault();
      v.storeFromParsed('P', parsed(), const {});
      expect(v.validAccessToken('P'), 'AT_ACTIVE');
      expect(v.validAccessToken(' P '), 'AT_ACTIVE');
      expect(v.validAccessToken('OTHER'), isNull);
      expect(v.tokenTypeOf('P'), 'Bearer');
    });

    test('A4 status 全脱敏：无明文 / 无持久化', () {
      final v = OAuthTokenVault();
      v.storeFromParsed('P', parsed(), const {});
      final st = v.status();
      expect(st['bound_providers'], 1);
      expect(st['token_plaintext_returned'], false);
      expect(st['persisted'], false);
      final raw = jsonEncode(st);
      expect(raw, isNot(contains('AT_ACTIVE')));
      expect(raw, isNot(contains('RT_ACTIVE')));
      final acc = (st['accounts'] as List).first as Map<String, dynamic>;
      expect(acc['has_refresh_token'], true);
      expect(acc['expired'], false);
    });

    test('A5 过期 token 判空；refresh 条件四要素齐全才成立', () {
      final v = OAuthTokenVault();
      final past = DateTime.now().millisecondsSinceEpoch - 60000;
      v.storeFromParsed('P', parsed(expiresAtMs: past), <String, dynamic>{
        'token_endpoint': tokenEndpoint,
        'client_id': 'cid',
      });
      expect(v.validAccessToken('P'), isNull);
      expect(v.isExpired('P'), true);
      expect(v.canRefresh('P'), true);
      final noRefresh = OAuthTokenVault();
      noRefresh.storeFromParsed(
          'P', parsed(refresh: null, expiresAtMs: past), <String, dynamic>{
        'token_endpoint': tokenEndpoint,
        'client_id': 'cid',
      });
      expect(noRefresh.canRefresh('P'), false);
      final noEndpoint = OAuthTokenVault();
      noEndpoint.storeFromParsed('P', parsed(expiresAtMs: past), const {});
      expect(noEndpoint.canRefresh('P'), false);
    });

    test('A6 refreshParams 只在内部暴露刷新凭据', () {
      final v = OAuthTokenVault();
      v.storeFromParsed('P', parsed(), <String, dynamic>{
        'token_endpoint': tokenEndpoint,
        'client_id': 'cid',
      });
      final p = v.refreshParams('P');
      expect(p, isNotNull);
      expect(p!['token_endpoint'], tokenEndpoint);
      expect(p['client_id'], 'cid');
      expect(p['refresh_token'], 'RT_ACTIVE');
      expect(v.refreshParams('MISSING'), isNull);
    });

    test('A7 revoke / clear 真实失效', () {
      final v = OAuthTokenVault();
      v.storeFromParsed('P1', parsed(), const {});
      v.storeFromParsed('P2', parsed(), const {});
      expect(v.revoke('P1'), true);
      expect(v.revoke('P1'), false);
      expect(v.validAccessToken('P1'), isNull);
      expect(v.validAccessToken('P2'), 'AT_ACTIVE');
      v.clear();
      expect(v.status()['bound_providers'], 0);
    });
  });

  // ============ B. token 端点真交换 ============
  group('B. OAuthTokenExchange 真 HTTP 交换写入 vault', () {
    test('B1 授权码交换成功 → vault_bound=true、响应脱敏、token 可用', () async {
      final r = await OAuthTokenExchange(vault: oauthTokenVault)
          .exchangeAuthorizationCode(
        tokenEndpoint: tokenEndpoint,
        clientId: 'cid',
        code: 'auth-code',
        codeVerifier: 'verifier',
        redirectUri: 'http://127.0.0.1/cb',
        provider: 'P1',
      );
      expect(r['ok'], true);
      expect(r['executed'], true);
      expect(r['vault_bound'], true);
      expect(r['token_plaintext_returned'], false);
      expect(jsonEncode(r), isNot(contains(tokenAccess)));
      expect(jsonEncode(r), isNot(contains(tokenRefresh)));
      expect(oauthTokenVault.validAccessToken('P1'), tokenAccess);
    });

    test('B2 refresh 交换成功 → vault 内 token 被真更新', () async {
      bind('P1', expiresAtMs: DateTime.now().millisecondsSinceEpoch - 60000);
      tokenAccess = 'AT_RENEWED';
      final r = await OAuthTokenExchange(vault: oauthTokenVault).refresh(
        tokenEndpoint: tokenEndpoint,
        clientId: 'cid',
        refreshToken: 'RT_ACTIVE',
        provider: 'P1',
      );
      expect(r['vault_bound'], true);
      expect(seenForms.single['grant_type'], 'refresh_token');
      expect(oauthTokenVault.validAccessToken('P1'), 'AT_RENEWED');
    });

    test('B3 不注入 vault（v1.4.32 路径）行为逐字保持', () async {
      final r = await OAuthTokenExchange().exchangeAuthorizationCode(
        tokenEndpoint: tokenEndpoint,
        clientId: 'cid',
        code: 'auth-code',
        codeVerifier: 'verifier',
        redirectUri: 'http://127.0.0.1/cb',
        provider: 'P1',
      );
      expect(r['ok'], true);
      expect(r['vault_bound'], false);
      expect(r['token_plaintext_returned'], false);
      expect(oauthTokenVault.status()['bound_providers'], 0);
    });
  });

  // ============ C. REST 端点闭环 ============
  group('C. /api/v1432/oauth/* 端点', () {
    test('C1 health 零回归（未破坏 v1.4.32 既有路由）', () async {
      final j = await callApi('GET', '/api/v1432/health', const {});
      expect(j['version'], isA<String>());
      expect(j['oauth_exchange_available'], true);
    });

    test('C2 status 端点全脱敏', () async {
      bind('P1');
      final j = await callApi('GET', '/api/v1432/oauth/status', const {});
      expect(j['ok'], true);
      expect(j['bound_providers'], 1);
      expect(j['token_plaintext_returned'], false);
      expect(j['persisted'], false);
      expect(jsonEncode(j), isNot(contains('AT_ACTIVE')));
    });

    test('C3 token 端点带 provider 真绑定，响应无明文', () async {
      final j = await callApi('POST', '/api/v1432/oauth/token',
          <String, dynamic>{
            'token_endpoint': tokenEndpoint,
            'client_id': 'cid',
            'code': 'auth-code',
            'code_verifier': 'verifier',
            'redirect_uri': 'http://127.0.0.1/cb',
            'provider': 'P1',
          });
      expect(j['ok'], true);
      expect(j['vault_bound'], true);
      expect(jsonEncode(j), isNot(contains(tokenAccess)));
      expect(oauthTokenVault.validAccessToken('P1'), tokenAccess);
      final st = await callApi('GET', '/api/v1432/oauth/status', const {});
      expect(st['bound_providers'], 1);
    });

    test('C4 revoke 解绑并回落到零绑定', () async {
      bind('P1');
      final j = await callApi('POST', '/api/v1432/oauth/revoke',
          <String, dynamic>{'provider': 'P1'});
      expect(j['revoked'], true);
      expect(j['token_plaintext_returned'], false);
      expect(oauthTokenVault.validAccessToken('P1'), isNull);
      final st = await callApi('GET', '/api/v1432/oauth/status', const {});
      expect(st['bound_providers'], 0);
    });
  });

  // ============ D. LlmService 真上游闭环 ============
  group('D. LlmService 上游 Authorization 真取 vault', () {
    test('D1 无 Key 池但有 active token：仍真发请求且用 OAuth token', () async {
      final s = seedStore(chatBase);
      bind('P1');
      expect(await complete(s), 'OK_REPLY');
      expect(seenAuth, isNotEmpty);
      expect(seenAuth.last, 'Bearer AT_ACTIVE');
      expect(s.keys, isEmpty, reason: '虚拟 Key 绝不污染 Key 池');
    });

    test('D2 有 Key 池 + active token：OAuth 优先于 Key 池', () async {
      final s = seedStore(chatBase, withKey: true);
      bind('P1');
      expect(await complete(s), 'OK_REPLY');
      expect(seenAuth.last, 'Bearer AT_ACTIVE');
      expect(seenAuth.last, isNot(contains('KEY_POOL_SECRET')));
    });

    test('D3 vault 空 + 有 Key 池：严格回落 Key 池（零回归）', () async {
      final s = seedStore(chatBase, withKey: true);
      expect(await complete(s), 'OK_REPLY');
      expect(seenAuth.last, 'Bearer KEY_POOL_SECRET');
    });

    test('D4 过期 token：真 refresh 后以新 token 发请求', () async {
      final s = seedStore(chatBase);
      bind('P1', expiresAtMs: DateTime.now().millisecondsSinceEpoch - 60000);
      tokenAccess = 'AT_REFRESHED';
      expect(await complete(s), 'OK_REPLY');
      expect(seenForms, isNotEmpty);
      expect(seenForms.last['grant_type'], 'refresh_token');
      expect(seenForms.last['client_id'], 'agn-client');
      expect(seenForms.last['refresh_token'], 'RT_ACTIVE');
      expect(seenAuth.last, 'Bearer AT_REFRESHED');
      expect(oauthTokenVault.validAccessToken('P1'), 'AT_REFRESHED');
    });

    test('D5 refresh 失败：如实回落 Key 池，不弄坏可用 Key', () async {
      final s = seedStore(chatBase, withKey: true);
      bind('P1', expiresAtMs: DateTime.now().millisecondsSinceEpoch - 60000);
      tokenStatus = 400;
      expect(await complete(s), 'OK_REPLY');
      expect(seenAuth.last, 'Bearer KEY_POOL_SECRET');
      expect(s.keys.single['status'], 'available');
    });

    test('D6 vault 空 + 无 Key 池：返回 null，绝不伪造结果', () async {
      final s = seedStore(chatBase);
      expect(await complete(s), isNull);
      expect(seenAuth, isEmpty);
    });
  });
}

// v3 审计报告 7.3（第七十七批）：订阅登录完整链路——usage 余额查询端点。
//
// 模式沿 batch31 / v1433_oauth_loop_test：HttpServer.bind 本地随机端口
// 做 mock 上游 + shelf Router 直调端点。
//  T1 usage 端点注册在位（Router 可解析 /api/account/<id>/usage 且 4xx
//     为可控失败而非 404 路由缺失）+ _chatgptAuth verifier 回显修正锁定；
//  T2 ChatGPT provider 分派正确（mock /me 返回 email/plan → 解析断言）+
//     Bearer 头真来自 vault token；
//  T3 401（刷新失败后仍 401）→ ok:false 引导「请重新授权」；
//  T4 未知 provider 如实报错（unsupported provider，不伪造余额）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/account_workspace.dart' show parseTokenResponse;
import 'package:agn_server/api_v1431.dart';
import 'package:agn_server/oauth_token_vault.dart' show oauthTokenVault;
import 'package:shelf/shelf.dart' show Request;
import 'package:shelf_router/shelf_router.dart' show Router;
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String meEndpoint;
  late String tokenEndpoint;
  final List<String> seenAuth = <String>[];
  final List<String> seenRefresh = <String>[];
  int meStatus = 200;

  setUp(() async {
    oauthTokenVault.clear();
    seenAuth.clear();
    seenRefresh.clear();
    meStatus = 200;
    server = await HttpServer.bind('127.0.0.1', 0);
    meEndpoint = 'http://127.0.0.1:${server.port}/backend-api/me';
    tokenEndpoint = 'http://127.0.0.1:${server.port}/oauth/token';
    server.listen((HttpRequest req) async {
      if (req.uri.path == '/backend-api/me') {
        seenAuth.add(req.headers.value('authorization') ?? '<none>');
        await req.drain<void>();
        if (meStatus == 200) {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(<String, dynamic>{
            'email': 'user@example.com',
            'chatgpt_plan_type': 'plus',
          }));
        } else {
          req.response.statusCode = meStatus;
        }
        await req.response.close();
        return;
      }
      if (req.uri.path == '/oauth/token') {
        final raw = await utf8.decoder.bind(req).join();
        final form = Uri.splitQueryString(raw);
        seenRefresh.add(form['grant_type'] ?? '');
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        // 刷新失败场景：返回 invalid_grant → refresh 不落新 token → 重放仍 401。
        req.response.write(jsonEncode(
          form['grant_type'] == 'refresh_token'
              ? <String, dynamic>{'error': 'invalid_grant'}
              : <String, dynamic>{
                  'access_token': 'AT_REFRESHED_77',
                  'refresh_token': 'RT_77',
                  'token_type': 'Bearer',
                  'expires_in': 3600,
                }));
        await req.response.close();
        return;
      }
      req.response.statusCode = 404;
      await req.response.close();
    });
  });

  tearDown(() async {
    oauthTokenVault.clear();
    await server.close(force: true);
  });

  // Router 直调（account_usage mock 端点经 ApiV1431 可注入字段替换）。
  Router buildRouter() {
    final api = ApiV1431();
    // 测试注入：把 chatgpt usage 端点指向 mock（默认常量打不开外网，
    // 测试必须可离线）。
    (api.accountUsageForTest as dynamic).chatgptEndpoint = meEndpoint;
    final router = Router();
    api.register(router);
    return router;
  }

  Future<Map<String, dynamic>> callGet(String path) async {
    final router = buildRouter();
    final resp = await router.call(Request('GET', Uri.parse('http://localhost$path')));
    return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> callPost(String path, Map<String, dynamic> body) async {
    final router = buildRouter();
    final resp = await router.call(Request('POST',
        Uri.parse('http://localhost$path'),
        body: jsonEncode(body),
        headers: {'content-type': 'application/json'}));
    return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
  }

  void bindChatGpt({String access = 'AT_USAGE_77'}) {
    final parsed = parseTokenResponse(<String, dynamic>{
      'access_token': access,
      'refresh_token': 'RT_USAGE_77',
      'token_type': 'Bearer',
      'expires_in': 3600,
    });
    final stored = oauthTokenVault.storeFromParsed(
      'chatgpt',
      parsed,
      <String, dynamic>{
        'token_endpoint': tokenEndpoint,
        'client_id': 'agn-test-client',
      },
    );
    expect(stored['stored'], true);
  }

  test('T1 usage 端点注册在位 + _chatgptAuth verifier 回显修正', () async {
    // a) 未知 provider 走到 handler（400 而非 404 路由缺失）
    final r = await callGet('/api/account/whoever/usage');
    expect(r['ok'], false);
    expect(r['error'].toString(), contains('unsupported provider'));
    // b) v3 第七十七批修正锁定：_chatgptAuth 必须回显 verifier
    //    （否则前端拿不到 verifier，exchange 死链）
    final auth = await callPost('/api/account/chatgpt/auth', <String, dynamic>{});
    expect(auth['ok'], true);
    expect(auth['verifier'].toString(), isNotEmpty);
    expect(auth['url'].toString(), startsWith('https://auth.openai.com/oauth/authorize'));
  });

  test('T2 ChatGPT provider 分派正确：mock /me 返回 email/plan → 解析断言', () async {
    bindChatGpt();
    final r = await callGet('/api/account/chatgpt/usage');
    expect(r['ok'], true, reason: 'r=$r');
    expect(r['provider'], 'chatgpt');
    expect(r['email'], 'user@example.com');
    expect(r['plan'], 'plus');
    expect(r['raw_truncated'].toString(), contains('user@example.com'));
    // Bearer 真来自 vault token
    expect(seenAuth, ['Bearer AT_USAGE_77']);
    // 明文 token 不回显
    expect(jsonEncode(r), isNot(contains('AT_USAGE_77')));
  });

  test('T3 401（刷新失败后仍 401）→ ok:false 引导重新授权', () async {
    bindChatGpt();
    meStatus = 401;
    final r = await callGet('/api/account/chatgpt/usage');
    expect(r['ok'], false);
    expect(r['status_code'], 401);
    expect(r['error'].toString(), contains('重新授权'));
    // 401 → 真刷新尝试（invalid_grant 失败）→ 不重放旧 token
    //（withChatGptAuthRetry 既有语义：刷新失败立即终止，重放已知 401 的
    //  token 无意义）。
    expect(seenAuth.length, 1);
    expect(seenRefresh, ['refresh_token']);
  });

  test('T4 未知 provider 如实报错', () async {
    final r = await callGet('/api/account/deepseek/usage');
    expect(r['ok'], false);
    expect(r['error'].toString(), contains('unsupported provider'));
    // 无 vault 绑定但 provider 未知 → 不触发任何上游请求
    expect(seenAuth, isEmpty);
  });
}

// v3 审计报告修复批（第六十四批）：不完整#12 OAuth 授权页设置入口 + B1 vault 断链。
//
// 动手前逐个核验（「部分 bug 可能已被前期修复」预警）的结论：
//  - B1 断链（api_v1431.dart OAuthTokenExchange 构造未传 vault）：
//    已由第五十五批（fe751a9）修复——v1.4.31 聚合层构造行已注入
//    OAuthTokenExchange(vault: oauthTokenVault)，换到的 token 落进
//    llm.dart _effectiveApiKey 读取的同一进程内存态单例。本文件把该
//    接线锁定为回归护栏（B1 bug 类不得再回退）。
//  - 不完整#12（设置页无 OAuthAuthorizeScreen 入口）：
//    当前基线（57816c0）设置页「其他」tab 已有「OAuth 授权」tile，与
//    BrowserAgentScreen 同一 _tile 模式直达 OAuthAuthorizeScreen
//    （源码同步 607b68e 起即存在；Latest-check.md 的自曝基于旧基线
//    5922e1b）。前端入口属 UI 跳转，按本批要求不写 widget 测试，
//    由前端全量回归确认零挂。
//
// T1 覆盖（参照 v1433_oauth_loop_test / v1434_batch55_v3_bugfix_test 模式）：
//  T1a 源码锁定：api_v1431.dart 的 OAuthTokenExchange 构造必须带
//      vault: oauthTokenVault（正则容忍空白差异）；
//  T1b 无漏网构造：api_v1431.dart 内 OAuthTokenExchange 构造点总数与
//      带 vault 的构造数一致——防止后续再冒出第二个断链构造点；
//  T1c 行为锁定：按 v1431 修复行的同一构造（vault: oauthTokenVault 单例）
//      走一次真实本地 mock token 端点交换（provider: chatgpt，与
//      _chatgptExchange → exchangeChatGptCode 的 provider 一致），断言
//      token 真落 llm.dart 所读的 oauthTokenVault 单例、响应全程脱敏
//      无明文——官方账号直连闭环成立。
library;

import 'dart:convert';
import 'dart:io';

import 'package:agn_server/oauth_exchange.dart';
import 'package:agn_server/oauth_token_vault.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late String tokenEndpoint;

  setUp(() async {
    oauthTokenVault.clear();
    server = await HttpServer.bind('127.0.0.1', 0);
    tokenEndpoint = 'http://127.0.0.1:${server.port}/token';
    server.listen((HttpRequest req) async {
      if (req.uri.path == '/token') {
        await utf8.decoder.bind(req).join();
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, dynamic>{
          'access_token': 'AT_V1431_PATH',
          'refresh_token': 'RT_V1431_PATH',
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

  String v1431Source() => File('lib/api_v1431.dart').readAsStringSync();

  test('T1a api_v1431 OAuthTokenExchange 构造带 vault（B1 修复锁定）', () {
    expect(
      v1431Source(),
      contains(RegExp(
          r'OAuthTokenExchange\s*\(\s*vault:\s*oauthTokenVault\s*\)')),
      reason: 'v3 报告 B1：v1.4.31 构造未传 vault → 换到的 token 不落 '
          'oauthTokenVault，llm.dart _effectiveApiKey 永远拿不到，官方账号'
          '直连整体不可用；此处锁定修复不回退',
    );
  });

  test('T1b api_v1431 内无第二处不带 vault 的构造（防同类回归）', () {
    final src = v1431Source();
    final all =
        RegExp(r'OAuthTokenExchange\s*\(').allMatches(src).length;
    final withVault = RegExp(
            r'OAuthTokenExchange\s*\(\s*vault:\s*oauthTokenVault\s*\)')
        .allMatches(src)
        .length;
    expect(all, greaterThanOrEqualTo(1));
    expect(withVault, all,
        reason: 'api_v1431.dart 内 OAuthTokenExchange 的每一处构造都必须带 '
            'vault: oauthTokenVault（进程内存态单例），不得出现第二个断链'
            '构造点');
  });

  test('T1c v1431 构造行为：换到的 token 落 llm.dart 所读 vault 单例，响应脱敏',
      () async {
    // 与 api_v1431.dart 修复行同一构造：vault 必须是 oauthTokenVault 单例
    //（llm.dart _effectiveApiKey 读的就是它，非独立实例）。
    final exchange = OAuthTokenExchange(vault: oauthTokenVault);
    final r = await exchange.exchangeAuthorizationCode(
      tokenEndpoint: tokenEndpoint,
      clientId: 'app_EMoamEEZ73f0CkXaXp7hrann',
      code: 'auth-code',
      codeVerifier: 'verifier-v1431',
      redirectUri: 'http://127.0.0.1:1455/auth/callback',
      // 与 _chatgptExchange → exchangeChatGptCode 的 provider 一致
      provider: 'chatgpt',
    );
    expect(r['ok'], true);
    expect(r['executed'], true);
    expect(r['vault_bound'], true);
    expect(r['token_plaintext_returned'], false);
    // 响应全程脱敏：明文 token / refresh 绝不出现在返回值里
    expect(jsonEncode(r), isNot(contains('AT_V1431_PATH')));
    expect(jsonEncode(r), isNot(contains('RT_V1431_PATH')));
    // 断链修复的核心断言：token 真落到 oauthTokenVault 单例——
    // llm.dart _effectiveApiKey 能取到，官方账号直连闭环成立。
    expect(oauthTokenVault.validAccessToken('chatgpt'), 'AT_V1431_PATH');
    final st = oauthTokenVault.status();
    expect(st['bound_providers'], 1);
    expect(st['token_plaintext_returned'], false);
    expect(st['persisted'], false);
  });
}

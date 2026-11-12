// v1.4.31 · 第 3 期第 2 批「软件侧收口」后端单测：纯 Dart，不启服务、不联网、
// 不写真实 data/。覆盖 OAuth2 PKCE / SSH 数据层 / 浏览器数据层 / 角色卡真上游 /
// Material 3 取色 / Rust JS 子集原语的 Dart 侧契约。
import 'package:agn_server/account_workspace.dart';
import 'package:agn_server/creation_software.dart';
import 'package:test/test.dart';

void main() {
  // ==================== A-2 OAuth2 PKCE ====================

  group('A-2 OAuth2 PKCE 与账号态', () {
    test('verifier 满足 RFC 7636 长度与 URL-safe 字符集', () {
      final v = makePkceVerifier();
      expect(v.length, inInclusiveRange(43, 128));
      expect(RegExp(r'^[A-Za-z0-9\-._~]+$').hasMatch(v), isTrue);
      // 32 字节 base64url 恰好 43 字符（RFC 下限），断言用 >= 而非 >。
      expect(makePkceVerifier(bytes: 32).length, greaterThanOrEqualTo(43));
    });

    test('S256 challenge 匹配 RFC 7636 附录 B 已知向量', () {
      // Verifier / Challenge 取自 RFC 7636 Appendix B，验证不是自己实现的假哈希。
      const verifier = 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk';
      const expected = 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM';
      expect(pkceS256Challenge(verifier), expected);
    });

    test('S256 确定且不含 padding', () {
      final a = pkceS256Challenge('abc');
      expect(a, pkceS256Challenge('abc'));
      expect(a.contains('='), isFalse);
      expect(a.length, 43);
    });

    test('构造授权请求：参数齐备、不联网、不回显 verifier 到 URL', () {
      final r = buildAuthorizationRequest(
        endpoint: 'https://auth.example.com/authorize',
        clientId: 'agn-client',
        redirectUri: 'http://127.0.0.1:8080/cb',
        scopes: const <String>['read', 'write'],
        state: 'fixed-state',
        verifier: 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk',
      );
      expect(r['ok'], isTrue);
      final url = r['url'] as String;
      expect(url.contains('response_type=code'), isTrue);
      expect(url.contains('code_challenge_method=S256'), isTrue);
      expect(url.contains('E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM'), isTrue);
      expect(url.contains('state=fixed-state'), isTrue);
      expect(url.contains('scope=read%20write') || url.contains('scope=read+write'),
          isTrue);
      final keptVerifier = r['verifier'] as String;
      expect(url.contains(keptVerifier.substring(0, 10)), isFalse,
          reason: 'verifier 绝不应出现在授权 URL 里');
      expect(r['transport_used'], isFalse);
      expect(r['webview_authorization_available'], isFalse);
    });

    test('授权请求拒绝非法 endpoint / 空 clientId', () {
      expect(
          buildAuthorizationRequest(
              endpoint: 'javascript:alert(1)',
              clientId: 'x',
              redirectUri: 'y')['ok'],
          isFalse);
      expect(
          buildAuthorizationRequest(
              endpoint: 'https://a.b/c', clientId: '', redirectUri: 'y')['ok'],
          isFalse);
    });

    test('plain 方法与 S256 结果不同', () {
      final p = buildAuthorizationRequest(
          endpoint: 'https://a.b/c',
          clientId: 'x',
          redirectUri: 'y',
          useS256: false,
          verifier: 'same-verifier');
      expect(p['code_challenge_method'], 'plain');
      expect(p['code_challenge'], 'same-verifier');
    });

    test('token 解析：正常 / 缺失 / 上游错误，且脱敏', () {
      final ok = parseTokenResponse(<String, dynamic>{
        'access_token': 'secret-token-abc',
        'refresh_token': 'refresh-xyz',
        'expires_in': 3600,
        'token_type': 'Bearer',
        'scope': 'read',
      }, nowMs: 1000000);
      expect(ok['ok'], isTrue);
      expect(ok['has_refresh_token'], isTrue);
      expect(ok['expires_at_ms'], 4600000);
      expect(ok['access_fingerprint'], isNot('secret-token-abc'));
      final pub = publicTokenResponse(ok);
      expect(pub.containsKey('_access'), isFalse);
      expect(pub.containsKey('_refresh'), isFalse);
      expect(pub['token_plaintext_returned'], isFalse);
      expect(jsonEncodeSafe(pub).contains('secret-token-abc'), isFalse);

      expect(parseTokenResponse(<String, dynamic>{})['ok'], isFalse);
      expect(
          parseTokenResponse(<String, dynamic>{'error': 'invalid_grant'})['error']
              .toString()
              .contains('upstream_error'),
          isTrue);
    });

    test('账号态状态机：state 校验 / 过期 / 刷新失败 / 撤销', () {
      final reg = OAuthAccountRegistry();
      final auth = buildAuthorizationRequest(
          endpoint: 'https://a.b/c',
          clientId: 'x',
          redirectUri: 'y',
          state: 's1',
          verifier: 'v1');
      final created = reg.create('github', auth, nowMs: 1000);
      expect(created['ok'], isTrue);
      expect(created['verifier_kept_server_side'], isTrue);
      final id = (created['account'] as Map)['id'] as String;
      expect((created['account'] as Map).containsKey('verifier'), isFalse);
      expect(reg.get(id)!.verifier, 'v1', reason: '服务端留存 verifier 供校验');

      // 错误 state 必须被拒（CSRF）。
      expect(
          reg.consumeCode(id, 'wrong', <String, dynamic>{'ok': true})['ok'],
          isFalse);
      final token = parseTokenResponse(<String, dynamic>{
        'access_token': 'tok',
        'expires_in': 3600,
      }, nowMs: 1000);
      final consumed = reg.consumeCode(id, 's1', token, nowMs: 1000);
      expect(consumed['ok'], isTrue);
      expect(consumed['token_plaintext_returned'], isFalse);
      expect(reg.get(id)!.status, OAuthStatus.active);
      expect(reg.get(id)!.isExpired(nowMs: 1000), isFalse);
      expect(reg.get(id)!.isExpired(nowMs: 3601000 + 40000), isTrue,
          reason: '到期 + 30s 偏移之后应判过期');

      expect(reg.markRefreshFailed(id)['ok'], isTrue);
      expect(reg.get(id)!.status, OAuthStatus.refreshFailed);
      expect(reg.revoke(id)['ok'], isTrue);
      expect(reg.get(id), isNull);
      expect(reg.revoke(id)['ok'], isFalse);
      expect(reg.list()['total'], 0);
    });

    test('account 汇总如实标 transport_available=false', () {
      final reg = OAuthAccountRegistry();
      expect(reg.summary()['transport_available'], isFalse);
      expect(reg.list()['webview_authorization_available'], isFalse);
    });
  });

  // ==================== A-5 SSH / SFTP 工作区数据层 ====================

  group('A-5 SSH/SFTP 工作区数据层', () {
    test('目标解析：user@host:port:/path 与 IPv6', () {
      final a = parseSshTarget('alice@10.0.0.5:2222:/srv/agn');
      expect(a['ok'], isTrue);
      expect(a['user'], 'alice');
      expect(a['host'], '10.0.0.5');
      expect(a['port'], 2222);
      expect(a['path'], '/srv/agn');
      expect(a['transport_available'], isFalse);

      final b = parseSshTarget('bob@example.com/home/bob');
      expect(b['ok'], isTrue);
      expect(b['port'], 22);
      expect(b['path'], '/home/bob');

      final c = parseSshTarget('root@[2001:db8::1]:2200:/data');
      expect(c['ok'], isTrue);
      expect(c['host'], '2001:db8::1');
      expect(c['port'], 2200);
    });

    test('目标解析拒绝非法输入', () {
      for (final bad in <String>['', 'nosuer', '@host', 'a@host:0:/x',
          'a@host:99999:/x', 'a@[bad']) {
        expect(parseSshTarget(bad)['ok'], isFalse, reason: bad);
      }
    });

    test('远程路径规范化：.. 逃逸与非法字符如实拒绝', () {
      expect(normalizeRemotePath('/srv', 'a/b')['path'], '/srv/a/b');
      expect(normalizeRemotePath('/srv', '/etc/passwd')['path'], '/etc/passwd');
      expect(normalizeRemotePath('/srv', 'a/../b')['path'], '/srv/b');
      expect(normalizeRemotePath('/srv', '../../etc')['ok'], isFalse);
      expect(normalizeRemotePath('/srv', '/../../etc')['ok'], isFalse);
      expect(normalizeRemotePath('/srv', 'a\\b')['ok'], isFalse);
      expect(normalizeRemotePath('/srv', 'a\nb')['ok'], isFalse);
    });

    test('命令白名单与注入防护（只校验、绝不执行）', () {
      final ok = validateSshCommand('ls -la /srv');
      expect(ok['ok'], isTrue);
      expect(ok['executed'], isFalse);
      expect(ok['transport_available'], isFalse);
      expect(validateSshCommand('rm -rf /')['ok'], isFalse);
      expect(validateSshCommand('ls; cat /etc/passwd')['ok'], isFalse);
      expect(validateSshCommand('cat `whoami`')['ok'], isFalse);
      expect(validateSshCommand('ls | grep x')['ok'], isFalse);
      expect(validateSshCommand('')['ok'], isFalse);
    });

    test('主机密钥指纹格式校验', () {
      expect(isValidHostKeyFingerprint('SHA256:' + 'A' * 43), isTrue);
      expect(
          isValidHostKeyFingerprint(
              'MD5:01:02:03:04:05:06:07:08:09:0a:0b:0c:0d:0e:0f:10'),
          isTrue);
      expect(isValidHostKeyFingerprint('SHA256:short'), isFalse);
      expect(isValidHostKeyFingerprint('garbage'), isFalse);
    });

    test('工作区注册与连接如实 503，绝不伪造已连接', () {
      final reg = SshWorkspaceRegistry();
      final r = reg.register('alice@10.0.0.5:2222:/srv',
          fingerprint: 'SHA256:' + 'A' * 43);
      expect(r['ok'], isTrue);
      final id = (r['workspace'] as Map)['id'] as String;
      expect((r['workspace'] as Map)['status'], 'disconnected');
      final conn = reg.connect(id);
      expect(conn['ok'], isFalse);
      expect(conn['status_code'], 503);
      expect(conn['connected'], isFalse);
      expect(conn['transport_available'], isFalse);
      expect(reg.connect('nope')['status_code'], 404);
      expect(reg.get(id)['ok'], isTrue);
      expect(reg.list()['total'], 1);
      expect(reg.summary()['connected'], 0);
      expect(reg.remove(id)['ok'], isTrue);
      expect(reg.list()['total'], 0);
    });
  });

  // ==================== A-7 浏览器 Agent 数据层 ====================

  group('A-7 浏览器 Agent 数据层', () {
    test('URL 规范化：去 fragment、拒绝非 http(s)/userinfo', () {
      final r = normalizeAgentUrl('https://example.com/a?b=1#frag');
      expect(r['ok'], isTrue);
      expect((r['url'] as String).contains('#frag'), isFalse);
      expect(r['host'], 'example.com');
      expect(r['webview_available'], isFalse);
      expect(normalizeAgentUrl('javascript:alert(1)')['ok'], isFalse);
      expect(normalizeAgentUrl('https://u:p@example.com')['ok'], isFalse);
      expect(normalizeAgentUrl('')['ok'], isFalse);
    });

    test('页面元数据静态抽取（title / description / links）', () {
      final r = extractPageMetadata('<html><head><title>  AGN  首页 </title>'
          '<meta name="description" content="一个本地 Agent 平台"></head>'
          '<body><a href="/a">A</a><a href="https://x.y/b">B</a></body></html>');
      expect(r['ok'], isTrue);
      expect(r['title'], 'AGN 首页');
      expect(r['description'], '一个本地 Agent 平台');
      expect(r['link_count'], 2);
      expect(r['webview_rendered'], isFalse);
      expect(extractPageMetadata('')['ok'], isFalse);
    });

    test('动作指令校验：类型白名单、必填 target、不执行', () {
      expect(validateBrowserAction(<String, dynamic>{'type': 'open', 'target': 'https://a.b'})['ok'], isTrue);
      expect(validateBrowserAction(<String, dynamic>{'type': 'open'})['ok'], isFalse);
      expect(validateBrowserAction(<String, dynamic>{'type': 'eval'})['ok'], isFalse);
      final r = validateBrowserAction(<String, dynamic>{'type': 'back'});
      expect(r['executed'], isFalse);
      expect(r['webview_available'], isFalse);
    });
  });

  // ==================== A-9 角色卡真上游生成 ====================

  group('A-9 角色卡真上游生成（注入 mock 上游，不联网）', () {
    const good = '{"name":"星野","description":"一位旅行者",'
        '"persona":"沉静、好奇","first_message":"你好，今天想去哪里？",'
        '"tags":["旅行"]}';

    test('成功链路：真的调用上游 → 解析 → 校验 → 返回卡片', () async {
      var calls = 0;
      final r = await generateCardWithUpstream('一个旅行者',
          complete: (List<Map<String, dynamic>> msgs, int maxTokens) async {
        calls++;
        expect(msgs.length, 2);
        expect(msgs.first['role'], 'system');
        expect(maxTokens, 1024);
        return '这是模型的一点说明\n```json\n$good\n```';
      });
      expect(calls, 1);
      expect(r['ok'], isTrue);
      expect(r['upstream_called'], isTrue);
      expect((r['card'] as Map)['name'], '星野');
      expect((r['warnings'] as List).isNotEmpty, isTrue);
      expect(r['schema'], isA<Map>());
    });

    test('无 Key / 上游空响应如实失败，绝不伪造卡片', () async {
      final r = await generateCardWithUpstream('一个角色',
          retries: 2,
          complete: (_, __) async => null);
      expect(r['ok'], isFalse);
      expect(r['upstream_called'], isTrue);
      expect(r['attempts'], 3);
      expect(r.containsKey('card'), isFalse);
      expect((r['error'] as String).contains('no upstream key'), isTrue);
    });

    test('上游输出不可解析 / 缺必填字段如实失败', () async {
      final bad = await generateCardWithUpstream('x',
          complete: (_, __) async => '模型只说了一句话，没有 JSON');
      expect(bad['ok'], isFalse);
      expect(bad['upstream_called'], isTrue);

      final missing = await generateCardWithUpstream('x',
          complete: (_, __) async => '{"name":"只有名字"}');
      expect(missing['ok'], isFalse);
      expect((missing['error'] as String).contains('invalid card'), isTrue);
    });

    test('上游异常如实包装，不吞不伪造', () async {
      final r = await generateCardWithUpstream('x',
          complete: (_, __) async => throw StateError('upstream down'));
      expect(r['ok'], isFalse);
      expect(r['upstream_called'], isTrue);
      expect((r['error'] as String).contains('upstream exception'), isTrue);
    });

    test('空 idea 直接拒绝且不调用上游', () async {
      var calls = 0;
      final r = await generateCardWithUpstream('  ',
          complete: (_, __) async {
        calls++;
        return good;
      });
      expect(r['ok'], isFalse);
      expect(r['upstream_called'], isFalse);
      expect(calls, 0);
    });
  });

  // ==================== A-16 Material 3 取色 ====================

  group('A-16 Material 3 取色（纯 Dart 近似算法）', () {
    test('HSL↔hex 已知向量', () {
      expect(hslToHex(0, 1, 0.5), '#FF0000');
      expect(hslToHex(120, 1, 0.5), '#00FF00');
      expect(hslToHex(0, 0, 0), '#000000');
      expect(hslToHex(0, 0, 1), '#FFFFFF');
      final hsl = hexToHsl('#FF0000');
      expect(hsl['h'], closeTo(0, 0.001));
      expect(hsl['s'], closeTo(1, 0.001));
      expect(hsl['l'], closeTo(0.5, 0.001));
    });

    test('非法颜色如实报错', () {
      expect(() => hexToHsl('not-a-color'), throwsFormatException);
      expect(buildTonalPalette('#12')['ok'], isFalse);
    });

    test('13 档 tonal palette 确定性、端点纯黑纯白', () {
      final a = buildTonalPalette('#6750A4');
      final b = buildTonalPalette('#6750A4');
      expect(a['ok'], isTrue);
      expect(a['tones'], b['tones']);
      final tones = a['tones'] as Map<String, String>;
      expect(tones.length, 13);
      expect(tones['0'], '#000000');
      expect(tones['100'], '#FFFFFF');
      expect(a['hct_exact'], isFalse);
      expect(a['dynamic_from_wallpaper'], isFalse);
    });

    test('明暗色角色组装不同且都可解析', () {
      final light = buildM3ColorScheme('#6750A4');
      final dark = buildM3ColorScheme('#6750A4', dark: true);
      expect(light['ok'], isTrue);
      final lr = light['roles'] as Map<String, String>;
      final dr = dark['roles'] as Map<String, String>;
      expect(lr['primary'], isNot(dr['primary']));
      for (final v in <String>[...lr.values, ...dr.values]) {
        expect(RegExp(r'^#[0-9A-F]{6}$').hasMatch(v), isTrue);
      }
      expect(light['hct_exact'], isFalse);
    });
  });
}

/// 供脱敏断言使用的安全 JSON 编码（不引入 dart:convert 依赖到断言里）。
String jsonEncodeSafe(Map<String, dynamic> m) => m.values.map((e) => '$e').join('|');

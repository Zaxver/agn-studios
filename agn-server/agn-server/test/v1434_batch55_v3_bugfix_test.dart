// v3 报告修复批（第五十五批）：B1 OAuth vault 断链 / B2 版本号漂移 /
// 401 被动刷新接线（§7.3）。
library;
import 'dart:io';
import 'package:agn_server/llm.dart';
import 'package:agn_server/oauth_token_vault.dart';
import 'package:agn_server/store.dart';
import 'package:agn_server/version.dart';
import 'package:test/test.dart';

void main() {
  test('B2 版本常量对齐 pubspec 1.4.34', () {
    expect(agnSoftwareVersion, '1.4.34');
  });

  test('B1 v1431 OAuthTokenExchange 已注入 vault（源码断言）', () {
    final src = File('lib/api_v1431.dart').readAsStringSync();
    expect(src, contains('OAuthTokenExchange(vault: oauthTokenVault)'));
  });

  test('401 接线：无凭据时如实 false（不伪造刷新）', () async {
    final dir = Directory.systemTemp.createTempSync('agn-b55-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = Store(dir.path)..seed();
    final svc = LlmService(s);
    oauthTokenVault.clear();
    expect(await svc.refreshVaultTokenForTest('chatgpt'), isFalse);
    expect(await svc.refreshVaultTokenForTest(''), isFalse);
  });
}

// v1.4.34 审计 B11（第五十四批）：Userscript 用户脚本引擎测试。
//
// B1：元数据解析（==UserScript== 块 @name/@match/@exclude/@run-at）
// B2：@match 匹配引擎（精确/子域通配/scheme 通配/排除）
// B3：安装/同名升级覆盖/空脚本拒绝
// B4：shouldInject 语义（enabled=false 不注入、无 @match 不自动注入）
// B5：store.userscripts 持久化往返
library;

import 'dart:io';
import 'package:agn_server/userscripts.dart';
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  const sampleScript = '''
// ==UserScript==
// @name         test-cleaner
// @version      1.2
// @description  清理页面广告
// @match        https://example.com/*
// @match        https://*.example.org/*
// @exclude     https://example.com/admin*
// @run-at       document-end
// @grant        none
// ==/UserScript==
console.log('injected');
''';

  test('B1 元数据解析', () {
    final meta = parseUserscriptMeta(sampleScript);
    expect(meta['name'], 'test-cleaner');
    expect(meta['version'], '1.2');
    expect(meta['description'], '清理页面广告');
    expect(meta['run_at'], 'document-end');
    expect(meta['matches'], ['https://example.com/*', 'https://*.example.org/*']);
    expect(meta['excludes'], ['https://example.com/admin*']);
  });

  test('B2 @match 匹配引擎', () {
    // 精确 host + 路径通配
    expect(matchUrl('https://example.com/*', 'https://example.com/page'), isTrue);
    expect(matchUrl('https://example.com/*', 'https://other.com/page'), isFalse);
    // 子域通配
    expect(matchUrl('https://*.example.org/*', 'https://a.example.org/x'), isTrue);
    expect(matchUrl('https://*.example.org/*', 'https://example.org/x'), isTrue);
    expect(matchUrl('https://*.example.org/*', 'https://bad.org/x'), isFalse);
    // scheme 通配
    expect(matchUrl('*://example.com/*', 'http://example.com/x'), isTrue);
    expect(matchUrl('*://example.com/*', 'https://example.com/x'), isTrue);
  });

  test('B3 安装与升级覆盖', () {
    final store = <Map<String, dynamic>>[];
    final r1 = installUserscript(store, sampleScript);
    expect(r1['ok'], isTrue);
    expect(r1['updated'], isFalse);
    expect(store, hasLength(1));
    expect(store[0]['name'], 'test-cleaner');
    // 同名升级
    final r2 = installUserscript(store, sampleScript);
    expect(r2['ok'], isTrue);
    expect(r2['updated'], isTrue);
    expect(store, hasLength(1), reason: '同名覆盖不新增');
    // 空脚本拒绝
    final r3 = installUserscript(store, '   ');
    expect(r3['ok'], isFalse);
    expect(r3['error'], contains('空'));
  });

  test('B4 shouldInject 语义', () {
    final store = <Map<String, dynamic>>[];
    installUserscript(store, sampleScript);
    final s = store[0];
    // 命中 match
    expect(shouldInject(s, 'https://example.com/page'), isTrue);
    // exclude 优先
    expect(shouldInject(s, 'https://example.com/admin/panel'), isFalse);
    // enabled=false 不注入
    s['enabled'] = false;
    expect(shouldInject(s, 'https://example.com/page'), isFalse);
    s['enabled'] = true;
    // 无 @match 不自动注入
    final bare = Map<String, dynamic>.from(s)
      ..['matches'] = <String>[];
    expect(shouldInject(bare, 'https://example.com/'), isFalse);
  });

  test('B5 store.userscripts 持久化往返', () {
    final dir = Directory.systemTemp.createTempSync('agn-b54-us-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s1 = Store(dir.path)..seed();
    installUserscript(s1.userscripts, sampleScript);
    // markDirty 是 800ms 延迟 flush；测试直接显式落盘（flush 总是写）
    s1.flush();
    final s2 = Store(dir.path);
    s2.load();
    expect(s2.userscripts, hasLength(1), reason: '应从磁盘恢复');
    expect(s2.userscripts[0]['name'], 'test-cleaner');
    expect(s2.userscripts[0]['code'], contains('console.log'));
  });
}

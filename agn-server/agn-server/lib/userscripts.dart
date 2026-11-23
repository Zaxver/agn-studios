// v1.4.34 审计 B11（第五十四批）：Userscript 用户脚本引擎（后端数据层）。
//
// 断点（v2 报告 B11）：AGN 无用户脚本能力——WebView 页面注入只有手工
// _jsCtrl 调试入口，无脚本管理/match 匹配/自动注入。
//
// 本模块（纯 Dart，可离线完整验证）：
//   1) 脚本元数据解析：Userscript metadata block（==UserScript== 注释块
//      内 @name/@match/@exclude/@run-at/@version/@description/@grant）；
//   2) @match 匹配引擎（*. 通配 / 精确 host / 路径前缀），@exclude 排除；
//   3) store.userscripts 持久化（CRUD 由 api_extras REST 提供）；
//   4) 前端注入协议：BrowserAgentScreen onPageFinished 拉取启用脚本
//      → @match 命中 → WebView runJavaScript 注入（真执行，非 QuickJS）。
//
// 如实边界：本层不做 JS 语法校验（注入即浏览器执行，语法错误由页面
// console 如实呈现）；无 GM_* 油猴 API（油猴兼容属后续长线）。
library;

/// 解析 Userscript metadata block（==UserScript== ... ==/UserScript==）。
/// 返回元数据 Map；无 metadata 块返回空 Map（纯脚本仍可安装）。
Map<String, dynamic> parseUserscriptMeta(String code) {
  final start = code.indexOf('// ==UserScript==');
  final end = code.indexOf('// ==/UserScript==');
  if (start < 0 || end < 0 || end <= start) return <String, dynamic>{};
  final block = code.substring(start, end);
  final meta = <String, dynamic>{};
  final matches = <String>[];
  final excludes = <String>[];
  for (final line in block.split('\n')) {
    final t = line.trim();
    if (!t.startsWith('// @')) continue;
    final body = t.substring(4).trim(); // 去掉 "// @"
    final sp = body.indexOf(RegExp(r'[ \t]'));
    final key = sp < 0 ? body : body.substring(0, sp);
    final value = sp < 0 ? '' : body.substring(sp).trim();
    switch (key) {
      case 'name':
        meta['name'] = value;
      case 'match':
        if (value.isNotEmpty) matches.add(value);
      case 'exclude':
        if (value.isNotEmpty) excludes.add(value);
      case 'run-at':
        meta['run_at'] = value; // document-start|document-end|document-idle（注入统一 onPageFinished，此处仅记录）
      case 'version':
        meta['version'] = value;
      case 'description':
        meta['description'] = value;
      case 'grant':
        meta['grant'] = value;
    }
  }
  meta['matches'] = matches;
  meta['excludes'] = excludes;
  return meta;
}

/// @match 模式匹配（Greasemonkey 语义子集，如实现用）。
/// 支持形态：
///   https://example.com/*      精确 host + 路径通配
///   https://*.example.com/*   子域通配
///   *://example.com/*          scheme 通配
/// 其余形态按 host+path 双段前缀匹配（宽松兜底）。
bool matchUrl(String pattern, String url) {
  try {
    final u = Uri.parse(url);
    var p = pattern.trim();
    if (p.isEmpty) return false;
    // scheme 段
    final schemeColon = p.indexOf('://');
    final pScheme = schemeColon < 0 ? '*' : p.substring(0, schemeColon);
    p = schemeColon < 0 ? p : p.substring(schemeColon + 3);
    if (pScheme != '*' && !u.scheme.equalsIgnoreCase(pScheme)) return false;
    // host 段（到第一个 /）
    final slash = p.indexOf('/');
    var pHost = slash < 0 ? p : p.substring(0, slash);
    final pPath = slash < 0 ? '*' : p.substring(slash);
    if (pHost.startsWith('*.')) {
      final base = pHost.substring(2);
      if (!(u.host == base || u.host.endsWith('.$base'))) return false;
    } else if (pHost != '*') {
      if (!u.host.equalsIgnoreCase(pHost)) return false;
    }
    // path 段（* = 全匹配；否则前缀匹配含通配 *）
    if (pPath == '*') return true;
    final pp = pPath.replaceAll('*', '');
    return u.path.startsWith(pp) || (u.path + '/').startsWith(pp);
  } catch (_) {
    return false;
  }
}

extension _IgnoreCase on String {
  bool equalsIgnoreCase(String other) =>
      toLowerCase() == other.toLowerCase();
}

/// 判定 URL 是否命中脚本（matches 任一命中 且 excludes 全不命中）。
bool shouldInject(Map<String, dynamic> script, String url) {
  if (script['enabled'] == false) return false;
  final matches = (script['matches'] as List? ?? const [])
      .map((e) => e.toString())
      .toList();
  if (matches.isEmpty) return false; // 无 @match 不自动注入
  final excludes = (script['excludes'] as List? ?? const [])
      .map((e) => e.toString())
      .toList();
  if (excludes.any((p) => matchUrl(p, url))) return false;
  return matches.any((p) => matchUrl(p, url));
}

/// 安装脚本（解析元数据 + 落 store）。
/// 返回 REST/工具共用的结果 Map。
Map<String, dynamic> installUserscript(
    List<Map<String, dynamic>> store, String code) {
  if (code.trim().isEmpty) {
    return <String, dynamic>{'ok': false, 'error': '脚本内容为空'};
  }
  final meta = parseUserscriptMeta(code);
  final name = (meta['name'] as String?)?.isNotEmpty == true
      ? meta['name'] as String
      : 'script-${DateTime.now().millisecondsSinceEpoch}';
  // 同名覆盖安装（升级语义）
  final idx = store.indexWhere((s) => (s['name'] ?? '') == name);
  final record = <String, dynamic>{
    'name': name,
    'version': meta['version'] ?? '',
    'description': meta['description'] ?? '',
    'run_at': meta['run_at'] ?? '',
    'matches': meta['matches'] ?? <String>[],
    'excludes': meta['excludes'] ?? <String>[],
    'grant': meta['grant'] ?? '',
    'enabled': true,
    'code': code,
    'installed_at': DateTime.now().toIso8601String(),
  };
  if (idx >= 0) {
    store[idx] = record;
    return <String, dynamic>{'ok': true, 'name': name, 'updated': true};
  }
    store.add(record);
  return <String, dynamic>{'ok': true, 'name': name, 'updated': false};
}

// v1.4.34 审计 B11（第五十四批）：Userscript @match 前端匹配引擎。
//
// 与后端 userscripts.dart 的 matchUrl/shouldInject 语义一致（纯函数复制，
// 前端无法 import 后端包——agn-server 是独立 package）。
// 改动时需两侧同步（回归测试 batch54 双侧覆盖）。
library;

/// @match 模式匹配（与后端 matchUrl 同语义）。
bool userscriptMatchUrl(String pattern, String url) {
  try {
    final u = Uri.parse(url);
    var p = pattern.trim();
    if (p.isEmpty) return false;
    final schemeColon = p.indexOf('://');
    final pScheme = schemeColon < 0 ? '*' : p.substring(0, schemeColon);
    p = schemeColon < 0 ? p : p.substring(schemeColon + 3);
    if (pScheme != '*' &&
        u.scheme.toLowerCase() != pScheme.toLowerCase()) {
      return false;
    }
    final slash = p.indexOf('/');
    final pHost = slash < 0 ? p : p.substring(0, slash);
    final pPath = slash < 0 ? '*' : p.substring(slash);
    if (pHost.startsWith('*.')) {
      final base = pHost.substring(2);
      if (!(u.host == base || u.host.endsWith('.$base'))) return false;
    } else if (pHost != '*') {
      if (u.host.toLowerCase() != pHost.toLowerCase()) return false;
    }
    if (pPath == '*') return true;
    final pp = pPath.replaceAll('*', '');
    return u.path.startsWith(pp) || (u.path + '/').startsWith(pp);
  } catch (_) {
    return false;
  }
}

/// 脚本是否命中 URL（与后端 shouldInject 同语义）。
bool userscriptMatches(Map<String, dynamic> script, String url) {
  if (script['enabled'] == false) return false;
  final matches = (script['matches'] as List? ?? const [])
      .map((e) => e.toString())
      .toList();
  if (matches.isEmpty) return false;
  final excludes = (script['excludes'] as List? ?? const [])
      .map((e) => e.toString())
      .toList();
  if (excludes.any((p) => userscriptMatchUrl(p, url))) return false;
  return matches.any((p) => userscriptMatchUrl(p, url));
}

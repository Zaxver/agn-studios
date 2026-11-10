// 纯配置/数据层；真实代理应用与每日拉取由主 agent 接线；内置快照非实时。
//
// v1.4.28 路线清单 P2-1「HTTP 代理（含账号密码）」的纯函数层。
// provider_spec.dart 只负责上游协议转换、无 proxy 字段，本文件补齐「协议层唯一
// 漏项」中的「代理配置解析 / 校验 / URI 构造」部分。
//
// 【零 IO 约束】本文件只依赖 dart:core（且连 dart:convert 都不 import，
// base64 与 UTF-8 均为手写实现），不 import dart:io / dart:isolate，
// 不创建 HttpClient、不发请求、不读环境变量、不写文件。全部为纯函数。
//
// ─────────────────────────────────────────────────────────────────────────────
// 【接线契约 · 给主 agent】本层只产出配置与描述，真正把代理应用到 HttpClient
// 由调用方在 dart:io 一侧完成，示意（调用方代码，不在本文件内）：
//
//   final ProxyConfig? cfg = parseProxyConfig(rawJson['proxy']);
//   if (cfg == null || !cfg.enabled) {
//     client.findProxy = (Uri _) => 'DIRECT';
//   } else {
//     // 1) findProxy 需要 'PROXY host:port'（不含 scheme / userinfo），
//     //    直接从 cfg 取，不要用 proxyUri()（那个带 http:// 与凭据，供诊断/其它客户端用）。
//     final String proxyLine = 'PROXY ${cfg.host}:${cfg.port}';
//     client.findProxy = (Uri url) =>
//         shouldBypassProxy(cfg, url.host) ? 'DIRECT' : proxyLine;
//
//     // 2) 若 basicAuthHeader(cfg) 非空，注入代理凭据（二选一）：
//     //    a) client.addProxyCredentials(cfg.host, cfg.port, 'Basic', creds);
//     //    b) 在 client.authenticateProxy 回调里回传 basicAuthHeader(cfg)。
//     final String? auth = basicAuthHeader(cfg);
//     // ...由调用方据 auth 组装 BasicAuthCredentials ...
//   }
//
// 护栏：shouldBypassProxy 对 localhost / 127.* / ::1 强制直连（即便未配置
// noProxy），避免「把内网/回环流量也塞进代理」导致本地服务不通。
// 诊断：proxyDiagnostics(cfg) 如实标注「仅配置层，真实连接由调用方应用」。
// ─────────────────────────────────────────────────────────────────────────────
library;

// ---------------------------------------------------------------------------
// 容错小工具（零异常外泄；与 agent_tools.dart 同风格）
// ---------------------------------------------------------------------------

String _s(dynamic v) => v == null ? '' : v.toString();

int _toInt(dynamic v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

bool _toBool(dynamic v, bool fallback) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    switch (v.trim().toLowerCase()) {
      case 'true':
      case '1':
      case 'yes':
      case 'on':
        return true;
      case 'false':
      case '0':
      case 'no':
      case 'off':
        return false;
    }
  }
  return fallback;
}

/// 从若干别名里取第一个「存在且非 null」的字段值。
dynamic _firstField(Map<String, dynamic> m, List<String> keys) {
  for (final String k in keys) {
    if (m.containsKey(k) && m[k] != null) return m[k];
  }
  return null;
}

/// 凭据：取第一个「存在、非 null 且非空串」的别名值；不做 trim，避免改动密码。
String? _credential(Map<String, dynamic> m, List<String> keys) {
  for (final String k in keys) {
    if (m.containsKey(k) && m[k] != null) {
      final String s = m[k].toString();
      if (s.isNotEmpty) return s;
    }
  }
  return null;
}

List<String> _toNoProxy(dynamic v) {
  final List<String> out = <String>[];
  if (v is List) {
    for (final dynamic e in v) {
      final String s = _s(e).trim();
      if (s.isNotEmpty) out.add(s);
    }
  } else if (v is String) {
    for (final String part in v.split(',')) {
      final String s = part.trim();
      if (s.isNotEmpty) out.add(s);
    }
  }
  return out;
}

/// host 合法性：非空、不含空白/URL 分隔符、不是整条 URL。
/// 允许 ':'（IPv6 / 端口）与 '.' / '-' / 字母数字。
bool _isValidHost(String h) {
  if (h.isEmpty) return false;
  if (h.contains('://')) return false;
  const List<String> forbidden = <String>[
    ' ', '\t', '\n', '\r', '/', '\\', '@', '?', '#', '%',
  ];
  for (final String c in forbidden) {
    if (h.contains(c)) return false;
  }
  return true;
}

// ---------------------------------------------------------------------------
// 手写 UTF-8 + 手写 Base64（不依赖 dart:convert 的 Base64，也不引入其它依赖）
// ---------------------------------------------------------------------------

const String _kBase64Chars =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

/// 把字符串按 UTF-8 编码为字节；用 String.runes 拿到 Unicode code point，
/// 天然合并代理对，无需处理 UTF-16 surrogate。
List<int> _utf8Bytes(String s) {
  final List<int> out = <int>[];
  for (final int cp in s.runes) {
    if (cp <= 0x7F) {
      out.add(cp);
    } else if (cp <= 0x7FF) {
      out.add(0xC0 | (cp >> 6));
      out.add(0x80 | (cp & 0x3F));
    } else if (cp <= 0xFFFF) {
      out.add(0xE0 | (cp >> 12));
      out.add(0x80 | ((cp >> 6) & 0x3F));
      out.add(0x80 | (cp & 0x3F));
    } else {
      out.add(0xF0 | (cp >> 18));
      out.add(0x80 | ((cp >> 12) & 0x3F));
      out.add(0x80 | ((cp >> 6) & 0x3F));
      out.add(0x80 | (cp & 0x3F));
    }
  }
  return out;
}

/// 标准 Base64（含 '=' 补齐），输入为字节列表。
String _base64Encode(List<int> bytes) {
  final StringBuffer buf = StringBuffer();
  var i = 0;
  while (i + 3 <= bytes.length) {
    final int n = (bytes[i] << 16) | (bytes[i + 1] << 8) | bytes[i + 2];
    buf.write(_kBase64Chars[(n >> 18) & 0x3F]);
    buf.write(_kBase64Chars[(n >> 12) & 0x3F]);
    buf.write(_kBase64Chars[(n >> 6) & 0x3F]);
    buf.write(_kBase64Chars[n & 0x3F]);
    i += 3;
  }
  final int rem = bytes.length - i;
  if (rem == 1) {
    final int n = bytes[i] << 16;
    buf.write(_kBase64Chars[(n >> 18) & 0x3F]);
    buf.write(_kBase64Chars[(n >> 12) & 0x3F]);
    buf.write('==');
  } else if (rem == 2) {
    final int n = (bytes[i] << 16) | (bytes[i + 1] << 8);
    buf.write(_kBase64Chars[(n >> 18) & 0x3F]);
    buf.write(_kBase64Chars[(n >> 12) & 0x3F]);
    buf.write(_kBase64Chars[(n >> 6) & 0x3F]);
    buf.write('=');
  }
  return buf.toString();
}

// ---------------------------------------------------------------------------
// 代理配置对象
// ---------------------------------------------------------------------------

/// 纯数据类：一台 HTTP 代理的配置。字段全部不可变。
/// [enabled] 为策略开关（默认 true）；[noProxy] 为直连白名单；
/// [username]/[password] 为空表示无凭据。
class ProxyConfig {
  final String host;
  final int port;
  final String? username;
  final String? password;
  final bool enabled;
  final List<String> noProxy;

  const ProxyConfig({
    required this.host,
    required this.port,
    this.username,
    this.password,
    this.enabled = true,
    this.noProxy = const <String>[],
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'host': host,
        'port': port,
        'username': username,
        'password': password,
        'enabled': enabled,
        'noProxy': List<String>.from(noProxy),
      };
}

bool _hasAuth(ProxyConfig c) => c.username != null || c.password != null;

// ---------------------------------------------------------------------------
// 解析 / 校验
// ---------------------------------------------------------------------------

/// 把任意动态值解析为 [ProxyConfig]；非法输入返回 null，全程不抛异常。
///
/// 字段别名：
///   host     → host / addr / server
///   port     → port（必填；缺失、无法解析、越界 [1,65535] 一律返回 null）
///   username → username / user
///   password → password / pass / token
///   enabled  → enabled（缺省 true）
///   noProxy  → noProxy / bypass / exclude（List 或逗号分隔字符串）
///
/// 「非法/空 host」与「port 越界」返回 null；缺失 port 因无法构造代理地址同样
/// 返回 null（不伪造默认端口，避免把流量静默导向错误端口）。
ProxyConfig? parseProxyConfig(dynamic v) {
  if (v is! Map) return null;
  final Map<String, dynamic> m = <String, dynamic>{};
  v.forEach((dynamic k, dynamic val) => m[_s(k)] = val);

  final String host = _s(_firstField(m, <String>['host', 'addr', 'server'])).trim();
  if (!_isValidHost(host)) return null;

  final int port = _toInt(_firstField(m, <String>['port']), -1);
  if (port < 1 || port > 65535) return null;

  final String? username = _credential(m, <String>['username', 'user']);
  final String? password = _credential(m, <String>['password', 'pass', 'token']);
  final bool enabled = _toBool(_firstField(m, <String>['enabled']), true);
  final List<String> noProxy = _toNoProxy(
      _firstField(m, <String>['noProxy', 'bypass', 'exclude']));

  return ProxyConfig(
    host: host,
    port: port,
    username: username,
    password: password,
    enabled: enabled,
    noProxy: noProxy,
  );
}

// ---------------------------------------------------------------------------
// URI / 凭据构造
// ---------------------------------------------------------------------------

/// 返回 `http://[user:pass@]host:port`；凭据逐段 percent-encode，无凭据不带 @。
/// host 为空或 port 越界（直接构造的非法 [ProxyConfig]）返回 null。
/// 注意：这是「带 scheme / userinfo」的诊断用形式；dart:io 的
/// HttpClient.findProxy 需要的是 `PROXY host:port`，请直接取 cfg.host/cfg.port。
String? proxyUri(ProxyConfig c) {
  if (!_isValidHost(c.host) || c.port < 1 || c.port > 65535) return null;
  final String userInfo = _hasAuth(c)
      ? '${Uri.encodeComponent(c.username ?? '')}:'
          '${Uri.encodeComponent(c.password ?? '')}@'
      : '';
  return 'http://$userInfo${c.host}:${c.port}';
}

/// 返回 `Basic base64(UTF-8(user:pass))`；无凭据返回 null。
/// 凭据为 null 时按空串处理（例如只有用户名 → `user:`）。
String? basicAuthHeader(ProxyConfig c) {
  if (!_hasAuth(c)) return null;
  final String raw = '${c.username ?? ''}:${c.password ?? ''}';
  return 'Basic ${_base64Encode(_utf8Bytes(raw))}';
}

// ---------------------------------------------------------------------------
// 直连判定（护栏）
// ---------------------------------------------------------------------------

bool _allDigits(String s) {
  if (s.isEmpty) return false;
  for (final int u in s.codeUnits) {
    if (u < 0x30 || u > 0x39) return false;
  }
  return true;
}

/// 归一化主机名：trim、小写、去末尾点、剥离 `:port`、解开 `[ipv6]`。
String _normalizeHost(String raw) {
  var h = raw.trim().toLowerCase();
  while (h.isNotEmpty && h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  if (h.startsWith('[')) {
    final int close = h.indexOf(']');
    if (close > 1) return h.substring(1, close);
  }
  final int colon = h.indexOf(':');
  if (colon != -1 && colon == h.lastIndexOf(':')) {
    final String maybePort = h.substring(colon + 1);
    if (_allDigits(maybePort)) h = h.substring(0, colon);
  }
  return h;
}

bool _isLoopback(String h) =>
    h == 'localhost' ||
    h == '::1' ||
    h == '0:0:0:0:0:0:0:1' ||
    h.startsWith('127.');

/// noProxy 单条匹配（entry 已归一化）：
///   '*'                → 全放行
///   '*.example.com'    → 匹配 example.com 及其任意子域
///   '.example.com'     → 同上（兼容前导点写法）
///   'example.com'      → 仅精确匹配
/// 采用「宽松放行」：宁可多直连，也不把内网/回环流量误送代理。
bool _entryMatches(String host, String entry) {
  if (entry.isEmpty) return false;
  if (entry == '*') return true;
  var pattern = entry;
  if (pattern.startsWith('*.')) pattern = pattern.substring(1);
  if (pattern.startsWith('.')) {
    final String bare = pattern.substring(1);
    return host == bare || host.endsWith(pattern);
  }
  return host == pattern;
}

/// 是否应绕过代理直连。
/// 回环地址 localhost / 127.* / ::1 强制直连（即使未配置 noProxy），
/// 这是「别把内网/本地服务修坏」的护栏；其余按 noProxy 白名单判定。
bool shouldBypassProxy(ProxyConfig c, String targetHost) {
  final String host = _normalizeHost(targetHost);
  if (_isLoopback(host)) return true;
  for (final String rawEntry in c.noProxy) {
    if (_entryMatches(host, _normalizeHost(rawEntry))) return true;
  }
  return false;
}

// ---------------------------------------------------------------------------
// 诊断
// ---------------------------------------------------------------------------

/// 返回 `{configured, host, port, hasAuth, bypassCount, note}`。
/// note 如实说明「仅配置层，真实连接由调用方应用」，不谎称已建立连接。
Map<String, dynamic> proxyDiagnostics(ProxyConfig? c) {
  const String note =
      '仅配置层，真实连接由调用方应用；本模块不发起任何网络连接。';
  if (c == null) {
    return <String, dynamic>{
      'configured': false,
      'host': null,
      'port': null,
      'hasAuth': false,
      'bypassCount': 0,
      'note': note,
    };
  }
  return <String, dynamic>{
    'configured': true,
    'host': c.host,
    'port': c.port,
    'hasAuth': _hasAuth(c),
    'bypassCount': c.noProxy.length,
    'note': note,
  };
}

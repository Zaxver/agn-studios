// v1.4.31 · 第 3 期第 2 批「软件侧收口」：A-2 OAuth2 账号态 / A-5 SSH-SFTP 工作区 /
// A-7 内置浏览器 Agent 数据层。纯 Dart、零新增依赖（SHA-256 复用已有的 package:crypto，
// 与 agn-core Rust 原语同算法、结果可交叉验证）。
//
// G7 边界（绝不冒充完成）：本文件只交付**可离线完整验证的数据层 / 状态机**。
// WebView 真授权页、真实 SSH/SFTP 传输、浏览器页面真渲染与交互均需设备 / 网络 /
// 新依赖，本版绝不伪造「已授权 / 已连接 / 已打开」，相关字段恒为 false / null 并附说明。
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'version.dart';

const String kSoftwareVersion = agnSoftwareVersion;

// ==================== 通用小工具 ====================

String _randomUrlSafe(int bytes, [Random? rng]) {
  final r = rng ?? Random.secure();
  final data = List<int>.generate(bytes, (_) => r.nextInt(256));
  return base64Url.encode(data).replaceAll('=', '');
}

/// 敏感串的 8 位指纹（只用于展示，绝不回显 token / verifier 明文）。
String secretFingerprint(String secret) {
  final hex = crypto.sha256.convert(utf8.encode(secret)).toString();
  return hex.length >= 8 ? hex.substring(0, 8) : hex;
}

// ==================== A-2 OAuth2 PKCE 账号态 ====================

/// RFC 7636 verifier：43..128 chars，URL-safe base64url 无 padding。
String makePkceVerifier({Random? rng, int bytes = 48}) {
  final v = _randomUrlSafe(bytes.clamp(32, 96), rng);
  return v.length > 128 ? v.substring(0, 128) : v;
}

/// S256 challenge = base64url(sha256(ascii(verifier)))，无 padding。
String pkceS256Challenge(String verifier) {
  final digest = crypto.sha256.convert(utf8.encode(verifier)).bytes;
  return base64Url.encode(digest).replaceAll('=', '');
}

/// 构造授权请求（不联网）。返回的 verifier / state 由调用方保存在服务端，
/// REST 层只允许回显 url / challenge / state，绝不回显 verifier。
Map<String, dynamic> buildAuthorizationRequest({
  required String endpoint,
  required String clientId,
  required String redirectUri,
  List<String> scopes = const <String>[],
  bool useS256 = true,
  Random? rng,
  String? state,
  String? verifier,
}) {
  Uri parsed;
  try {
    parsed = Uri.parse(endpoint);
  } catch (_) {
    return <String, dynamic>{'ok': false, 'error': 'invalid endpoint'};
  }
  if (parsed.scheme != 'https' && parsed.scheme != 'http') {
    return <String, dynamic>{'ok': false, 'error': 'endpoint must be http(s)'};
  }
  if (clientId.trim().isEmpty || redirectUri.trim().isEmpty) {
    return <String, dynamic>{
      'ok': false,
      'error': 'client_id / redirect_uri required'
    };
  }
  final v = verifier ?? makePkceVerifier(rng: rng);
  final s = state ?? _randomUrlSafe(24, rng);
  final challenge = useS256 ? pkceS256Challenge(v) : v;
  final qp = <String, String>{
    'response_type': 'code',
    'client_id': clientId,
    'redirect_uri': redirectUri,
    'scope': scopes.join(' '),
    'state': s,
    'code_challenge': challenge,
    'code_challenge_method': useS256 ? 'S256' : 'plain',
  };
  return <String, dynamic>{
    'ok': true,
    'version': kSoftwareVersion,
    'url': parsed.replace(queryParameters: qp).toString(),
    'state': s,
    'verifier': v,
    'code_challenge': challenge,
    'code_challenge_method': useS256 ? 'S256' : 'plain',
    'transport_used': false,
    'webview_authorization_available': false,
  };
}

/// 解析 token 响应（不联网、不回显明文）。`_access` / `_refresh` 仅供 Registry 内部
/// 保存，REST 必须经 publicTokenResponse() 剔除后再返回。
Map<String, dynamic> parseTokenResponse(Map<String, dynamic> raw,
    {int? nowMs}) {
  if (raw['error'] != null) {
    return <String, dynamic>{
      'ok': false,
      'error': 'upstream_error: ${raw['error']}'
    };
  }
  final access = raw['access_token'];
  if (access is! String || access.isEmpty) {
    return <String, dynamic>{'ok': false, 'error': 'missing access_token'};
  }
  final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final expiresIn = raw['expires_in'];
  final expMs = expiresIn is num ? now + (expiresIn * 1000).round() : null;
  final refresh = raw['refresh_token'];
  return <String, dynamic>{
    'ok': true,
    'token_type': (raw['token_type'] ?? 'Bearer').toString(),
    'scope': (raw['scope'] ?? '').toString(),
    'expires_at_ms': expMs,
    'has_refresh_token': refresh is String && refresh.isNotEmpty,
    'access_fingerprint': secretFingerprint(access),
    '_access': access,
    '_refresh': refresh is String ? refresh : null,
  };
}

/// 剔除所有明文敏感字段后的可公开 token 描述。
Map<String, dynamic> publicTokenResponse(Map<String, dynamic> parsed) {
  final out = Map<String, dynamic>.from(parsed)
    ..remove('_access')
    ..remove('_refresh');
  out['token_plaintext_returned'] = false;
  return out;
}

enum OAuthStatus { pending, active, expired, refreshFailed, revoked }

String oauthStatusLabel(OAuthStatus s) => const <OAuthStatus, String>{
      OAuthStatus.pending: 'pending',
      OAuthStatus.active: 'active',
      OAuthStatus.expired: 'expired',
      OAuthStatus.refreshFailed: 'refresh_failed',
      OAuthStatus.revoked: 'revoked',
    }[s]!;

class OAuthAccount {
  OAuthAccount({
    required this.id,
    required this.provider,
    required this.state,
    required this.verifier,
    required this.codeChallenge,
    required this.createdAtMs,
  });

  final String id;
  final String provider;
  final String state;
  final String verifier;
  final String codeChallenge;
  final int createdAtMs;
  OAuthStatus status = OAuthStatus.pending;
  String? accessFingerprint;
  String? tokenType;
  String? scope;
  int? expiresAtMs;
  bool hasRefreshToken = false;

  /// 无 expires_at 时视为不过期（由上游决定是否提供）；带 30s 时钟偏移提前判过期。
  bool isExpired({int? nowMs, int skewMs = 30000}) {
    final exp = expiresAtMs;
    if (exp == null) return false;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return now + skewMs >= exp;
  }

  Map<String, dynamic> publicJson({int? nowMs}) => <String, dynamic>{
        'id': id,
        'provider': provider,
        'status': oauthStatusLabel(status),
        'has_access_token': accessFingerprint != null,
        'access_fingerprint': accessFingerprint,
        'token_type': tokenType,
        'scope': scope,
        'expires_at_ms': expiresAtMs,
        'expired': isExpired(nowMs: nowMs),
        'has_refresh_token': hasRefreshToken,
        'created_at_ms': createdAtMs,
        'verifier_returned': false,
        'webview_authorization_available': false,
      };
}

class OAuthAccountRegistry {
  final Map<String, OAuthAccount> _items = <String, OAuthAccount>{};
  int _seq = 0;

  /// 从 buildAuthorizationRequest 的结果登记账号；verifier 服务端留存但不回显。
  Map<String, dynamic> create(String provider, Map<String, dynamic> auth,
      {int? nowMs}) {
    if (auth['ok'] != true) {
      return <String, dynamic>{'ok': false, 'error': 'invalid auth request'};
    }
    final id = 'oauth_${++_seq}';
    final a = OAuthAccount(
      id: id,
      provider: provider,
      state: auth['state'].toString(),
      verifier: auth['verifier'].toString(),
      codeChallenge: auth['code_challenge'].toString(),
      createdAtMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
    _items[id] = a;
    return <String, dynamic>{
      'ok': true,
      'account': a.publicJson(nowMs: nowMs),
      'verifier_kept_server_side': true,
    };
  }

  OAuthAccount? get(String id) => _items[id];

  /// 用授权码回传的 state + token 响应完成账号态转换（不联网、不伪造）。
  Map<String, dynamic> consumeCode(
      String id, String state, Map<String, dynamic> token,
      {int? nowMs}) {
    final a = _items[id];
    if (a == null) {
      return <String, dynamic>{
        'ok': false,
        'error': 'unknown account',
        'status_code': 404
      };
    }
    if (state != a.state) {
      return <String, dynamic>{
        'ok': false,
        'error': 'state mismatch (CSRF rejected)',
        'status_code': 400
      };
    }
    if (token['ok'] != true) {
      return <String, dynamic>{
        'ok': false,
        'error': 'token exchange failed: ${token['error']}',
        'status_code': 422
      };
    }
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    a.status = OAuthStatus.active;
    a.accessFingerprint = token['access_fingerprint']?.toString();
    a.tokenType = token['token_type']?.toString();
    a.scope = token['scope']?.toString();
    a.expiresAtMs = token['expires_at_ms'] as int?;
    a.hasRefreshToken = token['has_refresh_token'] == true;
    if (a.isExpired(nowMs: now)) a.status = OAuthStatus.expired;
    return <String, dynamic>{
      'ok': true,
      'account': a.publicJson(nowMs: now),
      'token_stored': true,
      'token_plaintext_returned': false,
    };
  }

  /// 刷新失败如实置 refresh_failed（不保持 active 假装成功）。
  Map<String, dynamic> markRefreshFailed(String id) {
    final a = _items[id];
    if (a == null) {
      return <String, dynamic>{'ok': false, 'error': 'unknown account'};
    }
    a.status = OAuthStatus.refreshFailed;
    return <String, dynamic>{'ok': true, 'account': a.publicJson()};
  }

  Map<String, dynamic> revoke(String id) {
    final a = _items.remove(id);
    if (a == null) {
      return <String, dynamic>{'ok': false, 'error': 'unknown account'};
    }
    return <String, dynamic>{'ok': true, 'id': id, 'status': 'revoked'};
  }

  Map<String, dynamic> list({int? nowMs}) => <String, dynamic>{
        'ok': true,
        'version': kSoftwareVersion,
        'total': _items.length,
        'accounts': _items.values
            .map((a) => a.publicJson(nowMs: nowMs))
            .toList(growable: false),
        'webview_authorization_available': false,
        'disclaimer':
            '账号态为纯软件状态机；WebView 真授权页与 token 端点真交换需设备 / 上游服务，本版不伪造已授权',
      };

  Map<String, dynamic> summary() => <String, dynamic>{
        'total': _items.length,
        'active': _items.values
            .where((a) => a.status == OAuthStatus.active && !a.isExpired())
            .length,
        'pending': _items.values
            .where((a) => a.status == OAuthStatus.pending)
            .length,
        'transport_available': false,
      };
}

// ==================== A-5 SSH / SFTP 工作区数据层 ====================

/// 解析 `user@host:port:/path`（支持 `[ipv6]:port:/path` 与显式路径）。
Map<String, dynamic> parseSshTarget(String raw) {
  final s = raw.trim();
  if (s.isEmpty) {
    return <String, dynamic>{'ok': false, 'error': 'empty target'};
  }
  var user = '';
  var rest = s;
  final at = s.lastIndexOf('@');
  if (at > 0) {
    user = s.substring(0, at);
    rest = s.substring(at + 1);
  }
  String hostPart;
  var tail = '';
  if (rest.startsWith('[')) {
    final close = rest.indexOf(']');
    if (close < 0) {
      return <String, dynamic>{'ok': false, 'error': 'malformed ipv6 host'};
    }
    hostPart = rest.substring(1, close);
    tail = rest.substring(close + 1);
  } else {
    final slash = rest.indexOf('/');
    final colon = rest.indexOf(':');
    if (slash >= 0 && (colon < 0 || slash < colon)) {
      hostPart = rest.substring(0, slash);
      tail = rest.substring(slash);
    } else if (colon >= 0) {
      hostPart = rest.substring(0, colon);
      tail = rest.substring(colon);
    } else {
      hostPart = rest;
    }
  }
  var port = 22;
  var path = '/';
  if (tail.startsWith(':')) {
    // 兼容三种写法：`:2222`、`:2222/path`、`:2222:/path`（SCP 风格冒号分隔）。
    final t = tail.substring(1);
    var j = 0;
    while (j < t.length &&
        t.codeUnitAt(j) >= 0x30 &&
        t.codeUnitAt(j) <= 0x39) {
      j++;
    }
    final portStr = t.substring(0, j);
    if (portStr.isNotEmpty) {
      final p = int.tryParse(portStr);
      if (p == null || p < 1 || p > 65535) {
        return <String, dynamic>{'ok': false, 'error': 'invalid port'};
      }
      port = p;
    }
    var restPath = t.substring(j);
    if (restPath.startsWith(':')) restPath = restPath.substring(1);
    if (restPath.isNotEmpty) path = restPath;
  } else if (tail.startsWith('/')) {
    path = tail;
  }
  if (hostPart.isEmpty) {
    return <String, dynamic>{'ok': false, 'error': 'empty host'};
  }
  if (user.isEmpty) {
    return <String, dynamic>{'ok': false, 'error': 'user required'};
  }
  return <String, dynamic>{
    'ok': true,
    'user': user,
    'host': hostPart,
    'port': port,
    'path': path,
    'transport_available': false,
    'disclaimer':
        '仅解析目标；真实 SSH/SFTP 传输需 dartssh2 依赖 + 网络 + 凭据，本版不建立连接、不冒充已连接',
  };
}

/// 远程路径规范化：拒绝 `..` 逃逸 root、NUL / 换行 / 反斜杠 / 控制字符。
Map<String, dynamic> normalizeRemotePath(String base, String input) {
  if (input.contains('\u0000') ||
      input.contains('\n') ||
      input.contains('\r') ||
      input.contains('\\')) {
    return <String, dynamic>{
      'ok': false,
      'error': 'illegal characters in path'
    };
  }
  final prefix = base.endsWith('/') ? base : '$base/';
  final joined = input.startsWith('/') ? input : '$prefix$input';
  final segs = <String>[];
  for (final seg in joined.split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..') {
      if (segs.isEmpty) {
        return <String, dynamic>{
          'ok': false,
          'error': 'path escapes root (..)'
        };
      }
      segs.removeLast();
    } else {
      segs.add(seg);
    }
  }
  return <String, dynamic>{
    'ok': true,
    'path': '/${segs.join('/')}',
    'segments': segs.length,
  };
}

const Set<String> kAllowedSshCommands = <String>{
  'ls', 'pwd', 'cat', 'head', 'tail', 'wc', 'find', 'grep', 'df', 'du',
  'stat', 'file', 'echo', 'uname', 'id', 'whoami',
};

/// 命令静态校验：白名单 + 拒绝 shell 元字符（防注入）。只校验、绝不执行。
Map<String, dynamic> validateSshCommand(String cmd) {
  final s = cmd.trim();
  if (s.isEmpty) {
    return <String, dynamic>{'ok': false, 'error': 'empty command'};
  }
  if (s.contains(RegExp(r'[;|&`$><\n\r]'))) {
    return <String, dynamic>{
      'ok': false,
      'error': 'shell metacharacters rejected'
    };
  }
  final parts = s.split(RegExp(r'\s+'));
  if (!kAllowedSshCommands.contains(parts.first)) {
    return <String, dynamic>{
      'ok': false,
      'error': 'command not in whitelist',
      'command': parts.first,
      'allowed': kAllowedSshCommands.toList()..sort(),
    };
  }
  return <String, dynamic>{
    'ok': true,
    'command': s,
    'argv': parts,
    'executed': false,
    'transport_available': false,
    'disclaimer': '仅静态校验；真执行需 dartssh2 + 网络，本版不执行',
  };
}

/// 主机密钥指纹格式校验（OpenSSH SHA256:base64 或 MD5:hex）。
bool isValidHostKeyFingerprint(String fp) {
  final s = fp.trim();
  if (s.startsWith('SHA256:')) {
    final b = s.substring(7);
    return b.length >= 40 && RegExp(r'^[A-Za-z0-9+/=]+$').hasMatch(b);
  }
  if (s.startsWith('MD5:')) {
    return RegExp(r'^([0-9a-fA-F]{2}:){15}[0-9a-fA-F]{2}$')
        .hasMatch(s.substring(4));
  }
  return false;
}

class SshWorkspaceRegistry {
  final Map<String, Map<String, dynamic>> _items =
      <String, Map<String, dynamic>>{};
  int _seq = 0;

  Map<String, dynamic> register(String target, {String? fingerprint}) {
    final parsed = parseSshTarget(target);
    if (parsed['ok'] != true) return parsed;
    if (fingerprint != null && fingerprint.isNotEmpty &&
        !isValidHostKeyFingerprint(fingerprint)) {
      return <String, dynamic>{
        'ok': false,
        'error': 'invalid host key fingerprint'
      };
    }
    final id = 'ssh_${++_seq}';
    final item = <String, dynamic>{
      'id': id,
      'user': parsed['user'],
      'host': parsed['host'],
      'port': parsed['port'],
      'base_path': parsed['path'],
      'host_key_fingerprint': fingerprint,
      'status': 'disconnected',
      'transport_available': false,
      'created_at_ms': DateTime.now().millisecondsSinceEpoch,
    };
    _items[id] = item;
    return <String, dynamic>{'ok': true, 'workspace': item};
  }

  /// 如实拒绝连接：本版没有 dartssh2 传输层，绝不返回「已连接」。
  Map<String, dynamic> connect(String id) {
    if (!_items.containsKey(id)) {
      return <String, dynamic>{
        'ok': false,
        'error': 'unknown workspace',
        'status_code': 404
      };
    }
    return <String, dynamic>{
      'ok': false,
      'error': 'ssh_transport_not_available',
      'transport_available': false,
      'connected': false,
      'status_code': 503,
      'disclaimer':
          '真实 SSH/SFTP 传输需 dartssh2 依赖 + 网络 + 凭据；本版只交付数据层，绝不伪造连接成功',
    };
  }

  Map<String, dynamic> get(String id) {
    final v = _items[id];
    if (v == null) {
      return <String, dynamic>{
        'ok': false,
        'error': 'unknown workspace',
        'status_code': 404
      };
    }
    return <String, dynamic>{'ok': true, 'workspace': v};
  }

  Map<String, dynamic> list() => <String, dynamic>{
        'ok': true,
        'version': kSoftwareVersion,
        'total': _items.length,
        'workspaces': _items.values.toList(growable: false),
        'transport_available': false,
      };

  Map<String, dynamic> remove(String id) => _items.remove(id) == null
      ? <String, dynamic>{'ok': false, 'error': 'unknown workspace'}
      : <String, dynamic>{'ok': true, 'id': id, 'removed': true};

  Map<String, dynamic> summary() => <String, dynamic>{
        'total': _items.length,
        'connected': 0,
        'transport_available': false,
      };
}

// ==================== A-7 内置浏览器 Agent 数据层 ====================

/// URL 规范化：仅 http/https、去 fragment、拒绝缺 host / userinfo。
Map<String, dynamic> normalizeAgentUrl(String raw) {
  final s = raw.trim();
  if (s.isEmpty) {
    return <String, dynamic>{'ok': false, 'error': 'empty url'};
  }
  Uri u;
  try {
    u = Uri.parse(s);
  } catch (_) {
    return <String, dynamic>{'ok': false, 'error': 'invalid url'};
  }
  if (u.scheme != 'http' && u.scheme != 'https') {
    return <String, dynamic>{
      'ok': false,
      'error': 'only http/https allowed'
    };
  }
  if (u.host.isEmpty) {
    return <String, dynamic>{'ok': false, 'error': 'missing host'};
  }
  if (u.userInfo.isNotEmpty) {
    return <String, dynamic>{
      'ok': false,
      'error': 'userinfo in url rejected'
    };
  }
  return <String, dynamic>{
    'ok': true,
    'url': u.replace(fragment: '').toString(),
    'host': u.host,
    'scheme': u.scheme,
    'webview_available': false,
    'disclaimer':
        '仅 URL 规范化；页面真渲染 / JS 交互需 WebView + 设备，本版不冒充已打开',
  };
}

String _stripTags(String s) => s
    .replaceAll(RegExp(r'<[^>]*>'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// 从 HTML 文本抽取 title / meta description / 链接（静态解析，不渲染页面）。
Map<String, dynamic> extractPageMetadata(String html) {
  if (html.trim().isEmpty) {
    return <String, dynamic>{'ok': false, 'error': 'empty html'};
  }
  String? title;
  final t = RegExp(r'<title[^>]*>(.*?)</title>',
          caseSensitive: false, dotAll: true)
      .firstMatch(html);
  if (t != null) title = _stripTags(t.group(1) ?? '');
  String? description;
  // Dart 原始字符串 r'...' 里的 `'` 会提前结束字面量，正则用 `\x27` 表示单引号。
  final d = RegExp(
          r'<meta[^>]+name\s*=\s*["\x27]description["\x27][^>]+content\s*=\s*["\x27]([^"\x27]*)["\x27]',
          caseSensitive: false)
      .firstMatch(html);
  if (d != null) description = _stripTags(d.group(1) ?? '');
  final links = RegExp(r'<a[^>]+href\s*=\s*["\x27]([^"\x27]+)["\x27]',
          caseSensitive: false)
      .allMatches(html)
      .map((m) => m.group(1) ?? '')
      .where((l) => l.isNotEmpty)
      .toSet()
      .toList()
    ..sort();
  return <String, dynamic>{
    'ok': true,
    'title': title,
    'description': description,
    'links': links,
    'link_count': links.length,
    'webview_rendered': false,
    'disclaimer': '静态文本抽取，非 DOM 渲染结果',
  };
}

const Set<String> kBrowserActionTypes = <String>{
  'open', 'search', 'click', 'scroll', 'extract', 'back',
  // v1.4.34 审计 B10：深度动作类型（evaluate/type/hover/drag/
  // console/network/dialog），与 browser_* 工具族一一对应。
  'evaluate', 'type', 'hover', 'drag', 'console', 'network', 'dialog',
  // v3 审计报告不完整#2（第六十六批）：补 8 个动作类型
  // （fill_form/select_option/file_upload/run_code/wait_for/resize/
  // network_requests/tabs）。
  'fill_form', 'select_option', 'file_upload', 'run_code', 'wait_for',
  'resize', 'network_requests', 'tabs',
};

/// 浏览器动作指令规范化（只校验、不执行）。
Map<String, dynamic> validateBrowserAction(Map<String, dynamic> action) {
  final type = (action['type'] ?? '').toString();
  if (!kBrowserActionTypes.contains(type)) {
    return <String, dynamic>{
      'ok': false,
      'error': 'unknown action type',
      'allowed': kBrowserActionTypes.toList()..sort(),
    };
  }
  final target = (action['target'] ?? '').toString();
  // v1.4.34 审计 B10：evaluate/type/hover/drag 同样要求非空 target
  // （type 动作 target=selector、drag 动作 target=from_selector）。
  if (const <String>[
        'open', 'search', 'click', 'evaluate', 'type', 'hover', 'drag',
      ].contains(type) &&
      target.trim().isEmpty) {
    return <String, dynamic>{'ok': false, 'error': 'target required'};
  }
  return <String, dynamic>{
    'ok': true,
    'type': type,
    'target': target,
    'executed': false,
    'webview_available': false,
    'disclaimer': '仅指令规范化；真交互需 WebView + 设备，本版不执行',
  };
}

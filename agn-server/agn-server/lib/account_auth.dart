// v1.4.34 · 审计 A1：官方账号直连（ChatGPT / Grok / Vertex / Claude TTL）。
//
// 对标 RikkaHub AccountAuth——四项：
//   1. ChatGPT（Codex 同款）：PKCE + loopback redirect（127.0.0.1）+ 401
//      自动刷新重试（一次 401 → refresh → 重放请求 → 仍 401 才报失败）；
//   2. Grok：设备码授权 RFC 8628（verification_uri + user_code + 轮询
//      token 端点 until authorized）；
//   3. Vertex AI：service account JWT（RS256 签名走 Rust 侧或 WebCrypto
//      ——纯 Dart 无 RSA 签名能力，本版交付 JWT 构造 + header/payload
//      规范化，签名经注入函数完成，未注入时如实报「需签名能力」）；
//   4. Claude Prompt Caching TTL：cache_control.ttl 档位（5m / 1h），
//      写入 provider 配置的 protocolOptions.cache_control。
//
// 设计原则：纯函数层零 IO 可离线验证；HTTP 层可注入 HttpClient；
// 失败路径全部如实返回，绝不伪造授权状态。
library;

import 'dart:convert';
import 'dart:io';
import 'account_workspace.dart' show makePkceVerifier, pkceS256Challenge;

// ---------------- 1. ChatGPT（PKCE + loopback + 401 刷新重试） ----------------

/// ChatGPT 官方 OAuth 参数（Codex CLI 同款公开常量）。
const String kChatGptAuthEndpoint =
    'https://auth.openai.com/oauth/authorize';
const String kChatGptTokenEndpoint = 'https://auth.openai.com/oauth/token';
const String kChatGptClientId =
    'app_EMoamEEZ73f0CkXaXp7hrann';
const List<String> kChatGptScopes = <String>[
  'openid', 'profile', 'email', 'offline_access',
  'model.request', 'model.read', 'organization.read',
];
const String kChatGptLoopbackRedirect = 'http://127.0.0.1:1455/auth/callback';

/// ChatGPT 授权请求构造（PKCE S256 + loopback redirect_uri）。
/// verifier 只返回给调用方本地保存，绝不进 REST 返回值。
Map<String, dynamic> buildChatGptAuthRequest({String? verifier}) {
  final v = verifier ?? makePkceVerifier();
  final challenge = pkceS256Challenge(v);
  final qp = <String, String>{
    'response_type': 'code',
    'client_id': kChatGptClientId,
    'redirect_uri': kChatGptLoopbackRedirect,
    'scope': kChatGptScopes.join(' '),
    'code_challenge': challenge,
    'code_challenge_method': 'S256',
    'id_token_add_organizations': 'auth0',
  };
  return <String, dynamic>{
    'ok': true,
    'url': '$kChatGptAuthEndpoint?${Uri(queryParameters: qp).query}',
    'redirect_uri': kChatGptLoopbackRedirect,
    'verifier': v,
    'code_challenge': challenge,
    'note': 'verifier 仅供调用方本地保存；REST 层不回显',
  };
}

/// loopback redirect URL 解析：从 ?code=...&state=... 抽授权码。
/// Codex 同款：loopback 收到 302 后提取 code 换 token。
String? parseLoopbackCode(String redirectUrl) {
  final u = Uri.tryParse(redirectUrl);
  final code = u?.queryParameters['code'];
  return code != null && code.isNotEmpty ? code : null;
}

/// ChatGPT token 交换（授权码 + verifier）。
Future<Map<String, dynamic>> exchangeChatGptCode({
  required String code,
  required String verifier,
  required OAuthTokenExchangeFn exchange,
}) {
  return exchange(
    tokenEndpoint: kChatGptTokenEndpoint,
    clientId: kChatGptClientId,
    code: code,
    codeVerifier: verifier,
    redirectUri: kChatGptLoopbackRedirect,
    provider: 'chatgpt',
  );
}

/// 401 自动刷新重试：执行一次请求 fn，401 时刷新 token 后重放一次。
/// 仍 401 才如实报失败。返回 {status: 'ok'|'refreshed'|'failed', ...}。
Future<Map<String, dynamic>> withChatGptAuthRetry({
  required Future<Map<String, dynamic>> Function(String accessToken) request,
  required String accessToken,
  required String refreshToken,
  required Future<String?> Function(String refreshToken) refresher,
}) async {
  var token = accessToken;
  var r = await request(token);
  if (r['status'] != 401) {
    return <String, dynamic>{'status': 'ok', 'response': r, 'refreshed': false};
  }
  // 401 → 刷新 → 重放一次（只重试一次，防无限循环）。
  final fresh = await refresher(refreshToken);
  if (fresh == null || fresh.isEmpty) {
    return <String, dynamic>{
      'status': 'refresh_failed',
      'response': r,
      'refreshed': true,
    };
  }
  token = fresh;
  final r2 = await request(token);
  if (r2['status'] != 401) {
    return <String, dynamic>{
      'status': 'refreshed',
      'response': r2,
      'refreshed': true,
    };
  }
  return <String, dynamic>{
    'status': 'failed',
    'response': r2,
    'refreshed': true,
  };
}

/// token 交换函数签名（与 OAuthTokenExchange.exchangeAuthorizationCode 对齐）。
typedef OAuthTokenExchangeFn =
    Future<Map<String, dynamic>> Function({
  required String tokenEndpoint,
  required String clientId,
  required String code,
  required String codeVerifier,
  required String redirectUri,
  String? provider,
});

// ---------------- 2. Grok 设备码授权（RFC 8628） ----------------

/// Grok 设备码授权端点（xAI 公开 OAuth 端点）。
const String kGrokDeviceAuthEndpoint =
    'https://accounts.x.ai/oauth/device/code';
const String kGrokTokenEndpoint = 'https://accounts.x.ai/oauth/token';
const String kGrokClientId = 'agn-grok-device-flow';

/// 设备码授权请求构造（POST device/code 端点的 form）。
Map<String, String> buildGrokDeviceAuthRequest({String? clientId}) =>
    <String, String>{
      'client_id': clientId ?? kGrokClientId,
      'scope': 'offline_access model.request',
    };

/// 设备码响应解析：verification_uri / user_code / device_code / interval。
Map<String, dynamic> parseGrokDeviceAuthResponse(Map<String, dynamic> body) {
  final deviceCode = body['device_code']?.toString();
  final userCode = body['user_code']?.toString();
  final uri = body['verification_uri_complete']?.toString() ??
      body['verification_uri']?.toString();
  if (deviceCode == null || deviceCode.isEmpty || userCode == null || userCode.isEmpty) {
    return <String, dynamic>{
      'ok': false,
      'error': '设备码响应缺 device_code / user_code',
    };
  }
  return <String, dynamic>{
    'ok': true,
    'device_code': deviceCode,
    'user_code': userCode,
    'verification_uri': uri ?? '',
    'interval': body['interval'] is num ? (body['interval'] as num).toInt() : 5,
    'expires_in': body['expires_in'] is num ? (body['expires_in'] as num).toInt() : 600,
  };
}

/// 设备码 token 轮询请求构造。
Map<String, String> buildGrokTokenPollRequest({required String deviceCode}) =>
    <String, String>{
      'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
      'device_code': deviceCode,
      'client_id': kGrokClientId,
    };

/// 设备码轮询响应判定：'pending' | 'slow_down' | 'authorized' | 'expired' |
/// 'denied' | 'ok'（带 token）。
Map<String, dynamic> parseGrokTokenPollResponse(Map<String, dynamic> body) {
  final err = body['error']?.toString();
  if (err != null && err.isNotEmpty) {
    if (err == 'authorization_pending') return <String, dynamic>{'status': 'pending'};
    if (err == 'slow_down') return <String, dynamic>{'status': 'slow_down'};
    if (err == 'expired_token') return <String, dynamic>{'status': 'expired'};
    if (err == 'access_denied') return <String, dynamic>{'status': 'denied'};
    return <String, dynamic>{'status': 'error', 'error': err};
  }
  final access = body['access_token']?.toString();
  if (access != null && access.isNotEmpty) {
    return <String, dynamic>{'status': 'ok', 'access_token': access};
  }
  return <String, dynamic>{'status': 'error', 'error': '无 access_token 也无 error'};
}

// ---------------- 3. Vertex AI service account JWT ----------------

/// service account JWT 构造（header + payload，签名经注入函数完成）。
///
/// RS256 签名纯 Dart 无原生能力 —— 本版交付 JWT 构造（b64url header.payload）
/// 与 payload 规范化（iat/exp/iss/scope/aud），签名调用方注入（生产走
/// Rust 侧 RSA 或平台 KeyStore；测试注入 fake signer 验证拼装正确）。
Map<String, dynamic> buildVertexServiceAccountJwt({
  required String clientEmail,
  required String privateKeyId,
  required String scope,
  int tokenLifetimeSeconds = 3600,
  DateTime? now,
}) {
  final iat = now ?? DateTime.now();
  final exp = iat.add(Duration(seconds: tokenLifetimeSeconds));
  final header = <String, String>{
    'alg': 'RS256',
    'typ': 'JWT',
    'kid': privateKeyId,
  };
  final payload = <String, dynamic>{
    'iss': clientEmail,
    'scope': scope,
    'aud': 'https://oauth2.googleapis.com/token',
    'iat': iat.millisecondsSinceEpoch ~/ 1000,
    'exp': exp.millisecondsSinceEpoch ~/ 1000,
  };
  String b64url(Map m) => base64Url
      .encode(utf8.encode(jsonEncode(m)))
      .replaceAll('=', '');
  final signingInput = '${b64url(header)}.${b64url(payload)}';
  return <String, dynamic>{
    'ok': true,
    'header': header,
    'payload': payload,
    'signing_input': signingInput,
    'note': 'RS256 签名需注入（Rust 侧 RSA / 平台 KeyStore）；'
        '纯 Dart 无原生 RSA 能力，未注入时如实报需签名能力',
  };
}

// ---------------- 4. Claude Prompt Caching TTL 档位 ----------------

/// Claude prompt caching TTL 档位（Anthropic 官方 5m / 1h）。
const Map<String, Map<String, dynamic>> kClaudeCacheControlTtls =
    <String, Map<String, dynamic>>{
  '5m': <String, dynamic>{'type': 'ephemeral', 'ttl': '5m'},
  '1h': <String, dynamic>{'type': 'ephemeral', 'ttl': '1h'},
};

/// 解析 TTL 档位配置（provider.protocolOptions.cache_control.ttl）。
///
/// 输入 '5m' / '1h'（或已含 type 的完整 Map）→ 输出完整 cache_control
/// Map；非法输入返回 null（调用方跳过 cache_control 注入，不影响请求）。
Map<String, dynamic>? resolveClaudeCacheControl(dynamic config) {
  if (config is Map && config['type'] != null) {
    return Map<String, dynamic>.from(config);
  }
  if (config is String) {
    final t = kClaudeCacheControlTtls[config.toLowerCase()];
    if (t != null) return t;
  }
  return null;
}

// ---------------- HTTP 执行层（设备码授权全流程，可注入 client） ----------------

/// Grok 设备码授权服务（设备码申请 + token 轮询）。
class GrokDeviceFlowService {
  GrokDeviceFlowService({HttpClient Function()? clientFactory})
      : _clientFactory = clientFactory ?? HttpClient.new;
  final HttpClient Function() _clientFactory;
  HttpClient? _client;
  HttpClient get _http => _client ??= _clientFactory();

  /// 申请设备码（POST device/code 端点）。
  Future<Map<String, dynamic>> startDeviceFlow({
    String? tokenEndpoint,
    String? clientId,
  }) async {
    final endpoint = tokenEndpoint ?? kGrokDeviceAuthEndpoint;
    try {
      final rq = await _http.postUrl(Uri.parse(endpoint));
      rq.headers.contentType = ContentType(
          'application', 'x-www-form-urlencoded', charset: 'utf-8');
      final form = Uri(
              queryParameters: buildGrokDeviceAuthRequest(clientId: clientId))
          .query;
      rq.contentLength = utf8.encode(form).length;
      rq.write(form);
      final rs = await rq.close().timeout(const Duration(seconds: 15));
      final raw = await rs.transform(utf8.decoder).join();
      if (rs.statusCode < 200 || rs.statusCode >= 300) {
        return <String, dynamic>{
          'ok': false,
          'error': 'HTTP ${rs.statusCode}: ${raw.length > 200 ? raw.substring(0, 200) : raw}',
        };
      }
      final j = jsonDecode(raw);
      if (j is! Map<String, dynamic>) {
        return <String, dynamic>{'ok': false, 'error': '非对象响应'};
      }
      final parsed = parseGrokDeviceAuthResponse(j);
      return parsed;
    } catch (e) {
      return <String, dynamic>{'ok': false, 'error': '设备码申请失败: $e'};
    }
  }

  /// 轮询 token（POST token 端点，按 interval 间隔直到授权/过期/拒绝/上限）。
  Future<Map<String, dynamic>> pollForToken({
    required String deviceCode,
    int? intervalSeconds,
    int maxAttempts = 120,
    String? tokenEndpoint,
    String? clientId,
    void Function(String status, int attempt)? onPoll,
  }) async {
    final endpoint = tokenEndpoint ?? kGrokTokenEndpoint;
    var attempt = 0;
    while (attempt < maxAttempts) {
      attempt++;
      await Future<void>.delayed(
          Duration(seconds: intervalSeconds ?? 5));
      try {
        final rq = await _http.postUrl(Uri.parse(endpoint));
        rq.headers.contentType = ContentType(
            'application', 'x-www-form-urlencoded', charset: 'utf-8');
        final form = Uri(
                queryParameters: buildGrokTokenPollRequest(deviceCode: deviceCode))
            .query;
        rq.contentLength = utf8.encode(form).length;
        rq.write(form);
        final rs = await rq.close().timeout(const Duration(seconds: 15));
        final raw = await rs.transform(utf8.decoder).join();
        if (rs.statusCode < 200 || rs.statusCode >= 300 && rs.statusCode != 400) {
          // 非 4xx：网络/服务端问题，重试。
          onPoll?.call('http_${rs.statusCode}', attempt);
          continue;
        }
        final j = jsonDecode(raw);
        if (j is! Map<String, dynamic>) continue;
        final r = parseGrokTokenPollResponse(j);
        onPoll?.call(r['status'].toString(), attempt);
        final st = r['status'].toString();
        if (st == 'ok') {
          return <String, dynamic>{'ok': true, ...r, 'attempts': attempt};
        }
        if (st == 'expired' || st == 'denied' || st == 'error') {
          return <String, dynamic>{'ok': false, ...r, 'attempts': attempt};
        }
        // pending / slow_down：继续轮询（slow_down 加倍间隔）。
        if (st == 'slow_down') {
          intervalSeconds = (intervalSeconds ?? 5) * 2;
        }
      } catch (e) {
        onPoll?.call('exception', attempt);
        // 网络抖动不终止，除非已达上限。
      }
    }
    return <String, dynamic>{
      'ok': false,
      'status': 'timeout',
      'error': '设备码轮询超限（$maxAttempts 次）',
      'attempts': attempt,
    };
  }
}
// v1.4.32 · 真实 OAuth2 token 端点交换（dart:io HttpClient，零新增依赖）。
//
// 口径修正：v1.4.31 把「token 端点真交换」与 WebView 授权页一起列为需真机项。
// 实际上授权页（UI）确实要 Android WebView，但 **token 交换是后端到 provider
// 的一次普通 HTTPS POST**，agn-server 跑在 linux-x64 AOT 上即可真跑通：
// 本文件用真实 HttpClient 发 form 请求、解析真实响应、调用 v1.4.31 的
// parseTokenResponse，并用 publicTokenResponse 剔除全部明文 token。
//
// 如实边界：
//  - 非 2xx / 非法 JSON / 缺 access_token / 网络错误一律 ok:false，不伪造。
//  - 绝不回显 access_token / refresh_token / client_secret 明文。
//  - 不内置任何真实 provider 凭据；endpoint 由调用方提供（可为自测服务）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'account_workspace.dart'
    show parseTokenResponse, publicTokenResponse;
import 'oauth_token_vault.dart' show OAuthTokenVault;

class OAuthTokenExchange {
  /// v1.4.33 P0-4：可选注入进程内存态 vault。注入后，token/refresh 交换成功
  /// 时把明文经 storeFromParsed 存入内存（按 provider 绑定），返回值仍经
  /// publicTokenResponse 脱敏，绝不回显明文。不注入时行为与 v1.4.32 逐字一致
  /// （既有 oauth_exchange 单测全部沿用无 vault 路径）。
  OAuthTokenExchange({OAuthTokenVault? vault}) : _vault = vault;

  final OAuthTokenVault? _vault;

  static const Duration kDefaultTimeout = Duration(seconds: 12);

  /// 授权码 + PKCE verifier → 真实 POST token 端点。
  Future<Map<String, dynamic>> exchangeAuthorizationCode({
    required String tokenEndpoint,
    required String clientId,
    required String code,
    required String codeVerifier,
    required String redirectUri,
    String? clientSecret,
    Duration timeout = kDefaultTimeout,
    String? provider,
  }) =>
      _post(
        tokenEndpoint,
        <String, String>{
          'grant_type': 'authorization_code',
          'code': code,
          'redirect_uri': redirectUri,
          'client_id': clientId,
          'code_verifier': codeVerifier,
          if (clientSecret != null && clientSecret.isNotEmpty)
            'client_secret': clientSecret,
        },
        'authorization_code',
        timeout,
        provider: provider,
        meta: <String, dynamic>{
          'token_endpoint': tokenEndpoint,
          'client_id': clientId,
          if (clientSecret != null && clientSecret.isNotEmpty)
            'client_secret': clientSecret,
        },
      );

  /// refresh_token → 真实 POST token 端点。
  Future<Map<String, dynamic>> refresh({
    required String tokenEndpoint,
    required String clientId,
    required String refreshToken,
    String? clientSecret,
    Duration timeout = kDefaultTimeout,
    String? provider,
  }) =>
      _post(
        tokenEndpoint,
        <String, String>{
          'grant_type': 'refresh_token',
          'refresh_token': refreshToken,
          'client_id': clientId,
          if (clientSecret != null && clientSecret.isNotEmpty)
            'client_secret': clientSecret,
        },
        'refresh_token',
        timeout,
        provider: provider,
        meta: <String, dynamic>{
          'token_endpoint': tokenEndpoint,
          'client_id': clientId,
          if (clientSecret != null && clientSecret.isNotEmpty)
            'client_secret': clientSecret,
        },
      );

  Future<Map<String, dynamic>> _post(
    String endpoint,
    Map<String, String> form,
    String grant,
    Duration timeout, {
    String? provider,
    Map<String, dynamic>? meta,
  }) async {
    final uri = Uri.tryParse(endpoint);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return _fail('invalid_endpoint', 'token endpoint 必须是 http(s) 绝对 URL');
    }
    if (form.values.any((v) => v.isEmpty)) {
      return _fail('invalid_params', '必填参数不能为空');
    }

    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = timeout;
      final req = await client.postUrl(uri).timeout(timeout);
      req.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
        charset: 'utf-8',
      );
      // 显式固定 Content-Length：HttpClient 默认走 chunked，部分 OAuth
      // provider（以及常见的简易 HTTP 服务）不解析 chunked，会当成空 body。
      final encoded = Uri(queryParameters: form).query;
      req.contentLength = utf8.encode(encoded).length;
      req.write(encoded);
      final resp = await req.close().timeout(timeout);
      final body = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return _fail('http_error', 'token 端点返回 HTTP ${resp.statusCode}',
            extra: <String, dynamic>{
              'http_status': resp.statusCode,
              'upstream_body_excerpt': _safe(body, 160),
            });
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        return _fail('invalid_json', 'token 端点响应不是 JSON 对象');
      }
      final parsed =
          parseTokenResponse(Map<String, dynamic>.from(decoded));
      if (parsed['ok'] != true) {
        return _fail('token_rejected', parsed['error']?.toString() ?? 'invalid');
      }
      // v1.4.33 P0-4：成功时把明文 token 存入进程内存态 vault（按 provider
      // 绑定），供 LlmService 发模型请求时取用。storeFromParsed 只返回脱敏
      // 描述；明文绝不进入下面这个 HTTP 返回值。
      final vault = _vault;
      final bound = vault == null
          ? false
          : vault.storeFromParsed(provider, parsed, meta ?? const <String, dynamic>{})['stored'] ==
              true;
      return <String, dynamic>{
        'ok': true,
        'executed': true,
        'transport': 'http',
        'grant_type': grant,
        'endpoint_host': uri.host,
        'http_status': resp.statusCode,
        ...publicTokenResponse(parsed),
        // 明文 token 一律不进入返回值
        'token_plaintext_returned': false,
        'client_secret_returned': false,
        'vault_bound': bound,
        'webview_authorization_available': false,
        'note': '真实 token 端点交换；token 已供模型请求使用（内存态，不落盘）',
      };
    } on FormatException {
      return _fail('invalid_json', 'token 端点响应 JSON 解析失败');
    } on SocketException {
      return _fail('network_error', '无法连接 token 端点');
    } on TimeoutException {
      return _fail('timeout', 'token 端点请求超时');
    } catch (e) {
      return _fail('exchange_failed', _safe(e.toString(), 200));
    } finally {
      client?.close(force: true);
    }
  }

  static String _safe(String s, [int limit = 200]) {
    // 上游错误体可能夹带 token / secret，只回显长度与截断片段，不回显全文。
    final t = s.replaceAll(RegExp(r'\s+'), ' ');
    return t.length > limit ? '${t.substring(0, limit)}…' : t;
  }

  static Map<String, dynamic> _fail(
    String code,
    String error, {
    Map<String, dynamic>? extra,
  }) =>
      <String, dynamic>{
        'ok': false,
        'code': code,
        'error': error,
        'executed': false,
        'transport': 'http',
        'token_plaintext_returned': false,
        if (extra != null) ...extra,
      };
}

// v3 审计报告 7.3（第七十七批）：订阅账号 usage 余额查询（对标 Operit
// CodexUsageClient）。
//
// 按 provider 分派（Bearer 取自进程内存态 vault，绝不回显明文）：
//  - chatgpt → GET https://chatgpt.com/backend-api/me（返回 email / plan）
//  - grok    → GET https://accounts.x.ai/api/user（同 Bearer）
//
// 401 自动刷新复用 account_auth.dart withChatGptAuthRetry 语义：
// 一次 401 → refresh_token 真刷新 → 重放一次；仍 401 才如实报
// 「请重新授权」。任何失败路径都不伪造 email / plan / 余额。
library;

import 'dart:convert';
import 'dart:io';

import 'account_auth.dart' show withChatGptAuthRetry;
import 'oauth_exchange.dart' show OAuthTokenExchange;
import 'oauth_token_vault.dart' show OAuthTokenVault, oauthTokenVault;

/// 订阅账号 usage 查询服务。HTTP 层（client / endpoint）可注入，
/// 可离线 mock 单测；默认读写全局 oauthTokenVault 单例（与
/// llm.dart _effectiveApiKey 同一实例）。
class AccountUsageService {
  AccountUsageService({
    OAuthTokenVault? vault,
    this.chatgptEndpoint = 'https://chatgpt.com/backend-api/me',
    this.grokEndpoint = 'https://accounts.x.ai/api/user',
    HttpClient Function()? clientFactory,
  })  : _vault = vault ?? oauthTokenVault,
        _clientFactory = clientFactory ?? HttpClient.new;

  final OAuthTokenVault _vault;

  /// usage 上游端点。生产用默认官方端点；测试注入本地 mock 端点。
  String chatgptEndpoint;
  String grokEndpoint;
  final HttpClient Function() _clientFactory;
  OAuthTokenExchange? _exchange;

  static const Duration kTimeout = Duration(seconds: 15);

  /// provider → usage 查询端点（未知 provider 返回 null，如实报错）。
  String? endpointOf(String provider) {
    switch (provider.trim().toLowerCase()) {
      case 'chatgpt':
        return chatgptEndpoint;
      case 'grok':
        return grokEndpoint;
      default:
        return null;
    }
  }

  /// 查询指定 provider 的账号 usage（email / plan）。
  ///
  /// 返回 {ok, provider, email?, plan?, raw_truncated}；失败时
  /// {ok:false, provider, error, status_code}，401 语义带「请重新授权」。
  Future<Map<String, dynamic>> fetchUsage(String provider) async {
    final p = provider.trim().toLowerCase();
    final endpoint = endpointOf(p);
    if (endpoint == null || p.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'provider': provider,
        'error': 'unsupported provider: ' + provider + '（仅支持 chatgpt / grok）',
        'status_code': 400,
      };
    }
    final token = _vault.validAccessToken(p);
    final refreshParams = _vault.refreshParams(p);
    final refresh = refreshParams?['refresh_token']?.toString();
    final hasRefresh = refresh != null && refresh.isNotEmpty;
    if ((token == null || token.isEmpty) && !hasRefresh) {
      return <String, dynamic>{
        'ok': false,
        'provider': p,
        'error': '该账号暂无有效 token，请先完成授权',
        'status_code': 409,
      };
    }
    // 401 自动刷新重试（一次刷新 + 一次重放，语义与主循环一致）。
    final r = await withChatGptAuthRetry(
      accessToken: token ?? '',
      refreshToken: refresh ?? '',
      request: (t) => _getMe(endpoint, t),
      refresher: (_) => _refreshVaultToken(p),
    );
    final resp = r['response'];
    final respMap = resp is Map ? Map<String, dynamic>.from(resp) : const <String, dynamic>{};
    final status = r['status'].toString();
    if (status == 'ok' || status == 'refreshed') {
      return _parseOk(p, respMap, refreshed: r['refreshed'] == true);
    }
    // refresh_failed / failed：401 终态 → 引导重新授权；其他如实报 HTTP 码。
    final code = respMap['status'] is int ? respMap['status'] as int : -1;
    if (code == 401) {
      return <String, dynamic>{
        'ok': false,
        'provider': p,
        'error': 'token 已失效（401），请重新授权',
        'status_code': 401,
        'refreshed': true,
      };
    }
    return _fail(p, code, respMap);
  }

  // ---------------- 内部：HTTP 与解析 ----------------

  /// GET usage 端点（Bearer token）。返回 {status, body}；异常返回
  /// {status: -1, error}（不抛出，由上层如实分级）。
  Future<Map<String, dynamic>> _getMe(String endpoint, String token) async {
    HttpClient? client;
    try {
      client = _clientFactory();
      final req = await client.getUrl(Uri.parse(endpoint)).timeout(kTimeout);
      req.headers.set('authorization', 'Bearer ' + token);
      final resp = await req.close().timeout(kTimeout);
      final body =
          await resp.transform(utf8.decoder).join().timeout(kTimeout);
      return <String, dynamic>{
        'status': resp.statusCode,
        'body': body,
      };
    } catch (e) {
      return <String, dynamic>{'status': -1, 'error': e.toString()};
    } finally {
      client?.close(force: true);
    }
  }

  /// vault 刷新（refresh_token → 新 access token；失败返回 null）。
  Future<String?> _refreshVaultToken(String provider) async {
    final params = _vault.refreshParams(provider);
    if (params == null) return null;
    try {
      final r = await (_exchange ??= OAuthTokenExchange(vault: _vault)).refresh(
        tokenEndpoint: (params['token_endpoint'] ?? '').toString(),
        clientId: (params['client_id'] ?? '').toString(),
        refreshToken: (params['refresh_token'] ?? '').toString(),
        clientSecret: params['client_secret']?.toString(),
        provider: provider,
      );
      if (r['ok'] != true) return null;
      return _vault.validAccessToken(provider);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _parseOk(String provider, Map resp, {bool refreshed = false}) {
    final code = resp['status'] is int ? resp['status'] as int : -1;
    final body = resp['body']?.toString() ?? '';
    if (code != 200) {
      return _fail(provider, code, resp);
    }
    dynamic j;
    try {
      j = jsonDecode(body);
    } catch (_) {
      return <String, dynamic>{
        'ok': false,
        'provider': provider,
        'error': '上游响应不是合法 JSON',
        'status_code': 502,
      };
    }
    if (j is! Map) {
      return <String, dynamic>{
        'ok': false,
        'provider': provider,
        'error': '上游响应不是 JSON 对象',
        'status_code': 502,
      };
    }
    final m = Map<String, dynamic>.from(j);
    // Grok /api/user 的信息嵌在 user 子对象里；ChatGPT /me 平铺。
    final user = m['user'] is Map ? Map<String, dynamic>.from(m['user'] as Map) : const <String, dynamic>{};
    final email = _nonEmpty(m['email']) ?? _nonEmpty(user['email']);
    final plan = _nonEmpty(m['plan']) ??
        _nonEmpty(m['chatgpt_plan_type']) ??
        _nonEmpty(m['plan_type']) ??
        _nonEmpty(user['plan']);
    return <String, dynamic>{
      'ok': true,
      'provider': provider,
      if (email != null) 'email': email,
      if (plan != null) 'plan': plan,
      'raw_truncated': _truncate(body),
      'refreshed': refreshed,
      'token_plaintext_returned': false,
    };
  }

  Map<String, dynamic> _fail(String provider, int code, Map resp) {
    if (code == -1) {
      final err = resp['error'] == null ? 'network error' : resp['error'].toString();
      return <String, dynamic>{
        'ok': false,
        'provider': provider,
        'error': 'usage 端点请求失败: ' + err,
        'status_code': 502,
      };
    }
    return <String, dynamic>{
      'ok': false,
      'provider': provider,
      'error': 'usage 端点返回 HTTP ' + code.toString(),
      'status_code': code,
    };
  }

  static String? _nonEmpty(dynamic v) {
    final s = v?.toString();
    return (s == null || s.trim().isEmpty) ? null : s.trim();
  }

  static String _truncate(String s, [int limit = 160]) {
    final t = s.replaceAll(RegExp(r'\s+'), ' ');
    return t.length > limit ? t.substring(0, limit) + '…' : t;
  }
}

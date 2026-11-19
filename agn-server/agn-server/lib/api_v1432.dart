// v1.4.32 · 真实 SSH/SFTP 传输 REST 层。
//
// 与 v1.4.31 的 `/api/workspace/ssh/*`（纯数据层 + 状态机，connect 如实 503）
// 完全隔离：这里是**真连、真执行、真 SFTP**，端点统一挂在 /api/v1432/ 下，
// 不改动任何旧路由（G4 别修坏）。无 SSH 服务端 / 认证失败 / 缺凭据时
// 一律如实返回 ok:false，绝不伪造已连接或已执行。
library;

import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'oauth_exchange.dart' show OAuthTokenExchange;
import 'oauth_token_vault.dart' show OAuthTokenVault, oauthTokenVault;
import 'ssh_transport.dart' show SshTransportRegistry;
import 'version.dart';

class ApiV1432 {
  /// v1.4.33 P0-4：默认注入进程内存态 vault，与 LlmService 共享同一实例，
  /// 使「换到 token」→「用账号发模型请求」闭环。测试可注入独立 vault 做隔离。
  ApiV1432({
    SshTransportRegistry? transport,
    OAuthTokenExchange? oauth,
    OAuthTokenVault? vault,
  })  : _ssh = transport ?? SshTransportRegistry(),
        _vault = vault ?? oauthTokenVault,
        _oauth = oauth ?? OAuthTokenExchange(vault: vault ?? oauthTokenVault);

  final SshTransportRegistry _ssh;
  final OAuthTokenExchange _oauth;
  final OAuthTokenVault _vault;
  static const String _version = agnSoftwareVersion;

  static const Map<String, int> _status = <String, int>{
    'invalid_params': 400,
    'missing_credentials': 400,
    'invalid_key': 400,
    'command_rejected': 400,
    'path_rejected': 400,
    'unsupported_op': 400,
    'no_session': 404,
    'host_key_mismatch': 502,
    'connect_failed': 503,
    'sftp_failed': 503,
    'exec_failed': 503,
    'exec_timeout': 504,
    'invalid_endpoint': 400,
    'invalid_json': 502,
    'token_rejected': 502,
    'http_error': 502,
    'exchange_failed': 503,
    'network_error': 503,
    'timeout': 504,
  };

  void register(Router root) {
    root.get('/api/v1432/health', _health);
    root.get('/api/v1432/ssh/sessions', _sessions);
    root.post('/api/v1432/ssh/connect', _connect);
    root.post('/api/v1432/ssh/exec', _exec);
    root.post('/api/v1432/ssh/sftp', _sftp);
    root.post('/api/v1432/ssh/disconnect', _disconnect);

    // v1.4.32：真实 OAuth2 token 端点交换（后端 HTTP，WebView 授权页 UI 仍需真机）
    root.post('/api/v1432/oauth/token', _oauthToken);
    root.post('/api/v1432/oauth/refresh', _oauthRefresh);
    // v1.4.33 P0-4：账号闭环——脱敏状态查询 / 解绑（绝不回显明文 token）
    root.get('/api/v1432/oauth/status', _oauthStatus);
    root.post('/api/v1432/oauth/revoke', _oauthRevoke);
  }

  Future<Response> _health(Request req) async => _ok(<String, dynamic>{
        'version': _version,
        ..._ssh.health(),
        'oauth_exchange_available': true,
        'oauth_webview_authorization_available': true,
        'note': '真实 dartssh2 传输 + 真实 OAuth token 端点交换 + WebView 授权页已接线；'
            'Android 12+ 动态取色 UI 已接线，真机验证',
      });

  Future<Response> _sessions(Request req) async {
    final h = _ssh.health();
    return _ok(<String, dynamic>{
      'ok': true,
      'version': _version,
      'authenticated_sessions': h['authenticated_sessions'],
      'transport': h['transport'],
      'note': '会话凭据不回显',
    });
  }

  Future<Response> _connect(Request req) async {
    final body = await _body(req);
    if (body == null) return _badRequest('请求体必须是 JSON 对象');
    final host = body['host'];
    final username = body['username'];
    if (host is! String || username is! String) {
      return _badRequest('host / username 必须为字符串');
    }
    final port = body['port'] is int ? body['port'] as int : 22;
    final r = await _ssh.connect(
      host: host,
      port: port,
      username: username,
      password: body['password'] is String ? body['password'] as String : null,
      privateKeyPem: body['private_key_pem'] is String
          ? body['private_key_pem'] as String
          : null,
      basePath: body['base_path'] is String
          ? body['base_path'] as String
          : '/tmp/agn_workspace',
      expectedHostKeyFingerprint: body['expected_host_key_fingerprint'] is String
          ? body['expected_host_key_fingerprint'] as String
          : null,
    );
    return _from(r);
  }

  Future<Response> _exec(Request req) async {
    final body = await _body(req);
    if (body == null) return _badRequest('请求体必须是 JSON 对象');
    final sid = body['session_id'];
    final cmd = body['command'];
    if (sid is! String || cmd is! String) {
      return _badRequest('session_id / command 必须为字符串');
    }
    final r = await _ssh.exec(
      sid,
      cmd,
      enforceWhitelist: body['enforce_whitelist'] is bool
          ? body['enforce_whitelist'] as bool
          : true,
    );
    return _from(r);
  }

  Future<Response> _sftp(Request req) async {
    final body = await _body(req);
    if (body == null) return _badRequest('请求体必须是 JSON 对象');
    final sid = body['session_id'];
    if (sid is! String) return _badRequest('session_id 必须为字符串');
    final action = body['action'];
    if (action is! Map) return _badRequest('action 必须为 JSON 对象');
    final r = await _ssh.sftp(sid, Map<String, dynamic>.from(action));
    return _from(r);
  }

  Future<Response> _disconnect(Request req) async {
    final body = await _body(req);
    if (body == null) return _badRequest('请求体必须是 JSON 对象');
    final sid = body['session_id'];
    if (sid is! String) return _badRequest('session_id 必须为字符串');
    return _from(await _ssh.disconnect(sid));
  }

  Future<Response> _oauthToken(Request req) async {
    final body = await _body(req);
    if (body == null) return _badRequest('请求体必须是 JSON 对象');
    for (final k in <String>[
      'token_endpoint',
      'client_id',
      'code',
      'code_verifier',
      'redirect_uri',
    ]) {
      if (body[k] is! String || (body[k] as String).isEmpty) {
        return _badRequest('$k 必须为非空字符串');
      }
    }
    return _from(await _oauth.exchangeAuthorizationCode(
      tokenEndpoint: body['token_endpoint'] as String,
      clientId: body['client_id'] as String,
      code: body['code'] as String,
      codeVerifier: body['code_verifier'] as String,
      redirectUri: body['redirect_uri'] as String,
      clientSecret: body['client_secret'] is String
          ? body['client_secret'] as String
          : null,
      // v1.4.33 P0-4：绑定 AGN 提供商名，vault 才能把 token 用于该 provider 的
      // 模型请求。不传则不绑定（保持 v1.4.32 行为），绝不猜测/伪造 provider。
      provider: body['provider'] is String
          ? body['provider'] as String
          : null,
    ));
  }

  Future<Response> _oauthRefresh(Request req) async {
    final body = await _body(req);
    if (body == null) return _badRequest('请求体必须是 JSON 对象');
    for (final k in <String>[
      'token_endpoint',
      'client_id',
      'refresh_token',
    ]) {
      if (body[k] is! String || (body[k] as String).isEmpty) {
        return _badRequest('$k 必须为非空字符串');
      }
    }
    return _from(await _oauth.refresh(
      tokenEndpoint: body['token_endpoint'] as String,
      clientId: body['client_id'] as String,
      refreshToken: body['refresh_token'] as String,
      clientSecret: body['client_secret'] is String
          ? body['client_secret'] as String
          : null,
      provider: body['provider'] is String
          ? body['provider'] as String
          : null,
    ));
  }

  /// 脱敏状态：只回显 provider / 指纹 / 过期标记，绝不回显明文 token。
  Future<Response> _oauthStatus(Request req) async =>
      _ok(<String, dynamic>{'ok': true, ..._vault.status()});

  Future<Response> _oauthRevoke(Request req) async {
    final body = await _body(req);
    if (body == null) return _badRequest('请求体必须是 JSON 对象');
    final provider = body['provider'];
    if (provider is! String || provider.isEmpty) {
      return _badRequest('provider 必须为非空字符串');
    }
    return _ok(<String, dynamic>{
      'ok': true,
      'revoked': _vault.revoke(provider),
      'token_plaintext_returned': false,
    });
  }

  Response _from(Map<String, dynamic> r) {
    if (r['ok'] == true) return _ok(r);
    final code = r['code'] as String? ?? 'unknown';
    return _json(_status[code] ?? 503, r);
  }

  Response _ok(Map<String, dynamic> r) => _json(200, r);

  Response _badRequest(String error) => _json(400, <String, dynamic>{
        'ok': false,
        'code': 'invalid_request',
        'error': error,
        'executed': false,
      });

  Response _json(int status, Map<String, dynamic> body) => Response(
        status,
        body: jsonEncode(body),
        headers: <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );

  Future<Map<String, dynamic>?> _body(Request req) async {
    try {
      final raw = await req.readAsString();
      if (raw.trim().isEmpty) return <String, dynamic>{};
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return null;
    } catch (_) {
      return null;
    }
  }
}

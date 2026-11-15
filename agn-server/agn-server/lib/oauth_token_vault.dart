// v1.4.33 · P0-4：OAuth2 账号闭环——把「换到的 active token」真正用于模型请求。
//
// 断点（见仓库根 Latest-check.md §3.2）：v1.4.31/32 已实现 OAuthAccountRegistry
// 状态机、OAuthTokenExchange 真 HTTP 交换、前端 WebView 授权页，但 llm.dart /
// gateway.dart 全文零引用 oauth，上游 Authorization 仍只取自 store.keys——
// 账号「换到 token」却「不用账号发请求」。
//
// 本文件 = 进程内存态 token 保管（vault）。安全铁律（G7 / v1.4.31 口径）：
//  - 明文 access/refresh token 与 client_secret **只存在于本对象内存**；
//  - 绝不写入 store / 磁盘 / 日志 / 任何 REST 返回值；
//  - status()/toJson 只给脱敏指纹与状态；明文 getter 仅供同进程后端构造
//    Authorization header 使用，绝不进入 HTTP 响应体；
//  - 进程重启即全部失效（不持久化，符合「无后门、自用」边界）。
//
// 主循环接线：llm.dart._effectiveApiKey(provider, fallback) 优先取本 vault 的
// 有效 token；过期且有 refresh_token 时真调用 token 端点 refresh；任何失败
// 都如实回落既有 store.keys，绝不因为 OAuth 配置错误把可用 Key 弄坏。
library;

import 'account_workspace.dart' show secretFingerprint;

/// 进程内全局单例：ApiV1432（写入）与 LlmService（读取）在同一 AOT isolate，
/// 共享同一实例。library 顶层 final 在 Dart 中天然单例。
final OAuthTokenVault oauthTokenVault = OAuthTokenVault();

class _VaultEntry {
  _VaultEntry({
    required this.accessToken,
    required this.refreshToken,
    required this.tokenType,
    required this.expiresAtMs,
    required this.tokenEndpoint,
    required this.clientId,
    required this.clientSecret,
    required this.createdAtMs,
  });

  String accessToken;
  String? refreshToken;
  String tokenType;
  int? expiresAtMs;
  String tokenEndpoint;
  String clientId;
  String? clientSecret;
  final int createdAtMs;
}

class OAuthTokenVault {
  final Map<String, _VaultEntry> _items = <String, _VaultEntry>{};

  /// 从 `parseTokenResponse` 的内部结果（含 `_access`/`_refresh` 明文）登记。
  /// [provider] 为 AGN 提供商名；为空则不登记（保证无绑定时不污染任何请求）。
  /// [meta] 携带后续自动 refresh 所需的端点 / 凭据。
  /// 返回脱敏描述，绝不回显明文。
  Map<String, dynamic> storeFromParsed(
    String? provider,
    Map<String, dynamic> parsed,
    Map<String, dynamic> meta,
  ) {
    if (provider == null || provider.trim().isEmpty || parsed['ok'] != true) {
      return <String, dynamic>{'stored': false, 'reason': 'no_provider_or_not_ok'};
    }
    final access = parsed['_access'];
    if (access is! String || access.isEmpty) {
      return <String, dynamic>{'stored': false, 'reason': 'missing_access_token'};
    }
    final p = provider.trim();
    final now = DateTime.now().millisecondsSinceEpoch;
    final prior = _items[p];
    final refresh = parsed['_refresh'] is String
        ? parsed['_refresh'] as String
        : prior?.refreshToken;
    _items[p] = _VaultEntry(
      accessToken: access,
      refreshToken: refresh,
      tokenType: (parsed['token_type'] ?? prior?.tokenType ?? 'Bearer').toString(),
      expiresAtMs: parsed['expires_at_ms'] as int?,
      tokenEndpoint: (meta['token_endpoint'] ?? prior?.tokenEndpoint ?? '').toString(),
      clientId: (meta['client_id'] ?? prior?.clientId ?? '').toString(),
      clientSecret: (meta['client_secret'] ?? prior?.clientSecret)?.toString(),
      createdAtMs: prior?.createdAtMs ?? now,
    );
    return <String, dynamic>{
      'stored': true,
      'provider': p,
      'access_fingerprint': secretFingerprint(access),
      'token_plaintext_returned': false,
    };
  }

  bool _expired(_VaultEntry e, int now, int skewMs) {
    final exp = e.expiresAtMs;
    return exp != null && now + skewMs >= exp;
  }

  /// 后端内部：取未过期的明文 access token；无绑定 / 已过期返回 null。
  /// 返回值只用于构造上游 Authorization header，绝不写入任何响应。
  String? validAccessToken(String provider, {int? nowMs, int skewMs = 30000}) {
    final e = _items[provider.trim()];
    if (e == null || e.accessToken.isEmpty) return null;
    if (_expired(e, nowMs ?? DateTime.now().millisecondsSinceEpoch, skewMs)) {
      return null;
    }
    return e.accessToken;
  }

  bool isExpired(String provider, {int? nowMs, int skewMs = 30000}) {
    final e = _items[provider.trim()];
    if (e == null) return false;
    return _expired(e, nowMs ?? DateTime.now().millisecondsSinceEpoch, skewMs);
  }

  /// 是否具备真刷新条件（过期 + 有 refresh_token + 有端点 + 有 client_id）。
  bool canRefresh(String provider, {int? nowMs, int skewMs = 30000}) {
    final e = _items[provider.trim()];
    if (e == null) return false;
    return _expired(e, nowMs ?? DateTime.now().millisecondsSinceEpoch, skewMs) &&
        (e.refreshToken?.isNotEmpty ?? false) &&
        e.tokenEndpoint.isNotEmpty &&
        e.clientId.isNotEmpty;
  }

  /// 后端内部：刷新所需的明文参数（绝不进 REST 响应）。
  Map<String, dynamic>? refreshParams(String provider) {
    final e = _items[provider.trim()];
    if (e == null || e.refreshToken == null) return null;
    return <String, dynamic>{
      'token_endpoint': e.tokenEndpoint,
      'client_id': e.clientId,
      'client_secret': e.clientSecret,
      'refresh_token': e.refreshToken,
    };
  }

  String? tokenTypeOf(String provider) => _items[provider.trim()]?.tokenType;

  /// 全脱敏状态汇总，供 health / 诊断端点使用。
  Map<String, dynamic> status({int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return <String, dynamic>{
      'bound_providers': _items.length,
      'accounts': <Map<String, dynamic>>[
        for (final e in _items.entries)
          <String, dynamic>{
            'provider': e.key,
            'access_fingerprint': secretFingerprint(e.value.accessToken),
            'token_type': e.value.tokenType,
            'has_refresh_token': e.value.refreshToken?.isNotEmpty ?? false,
            'expired': _expired(e.value, now, 30000),
            'expires_at_ms': e.value.expiresAtMs,
            'created_at_ms': e.value.createdAtMs,
          },
      ],
      'token_plaintext_returned': false,
      'persisted': false, // 明确：只内存，进程重启即失效
      'note': '明文 token 仅存于进程内存，绝不写盘/回显/落 store',
    };
  }

  bool revoke(String provider) => _items.remove(provider.trim()) != null;

  void clear() => _items.clear();
}
